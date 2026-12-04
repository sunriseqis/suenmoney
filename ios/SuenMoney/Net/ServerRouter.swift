//
//  ServerRouter.swift
//  SuenMoney
//
//  多服务端选路。
//
//  语义照 Web `web/src/api/client.ts` 与鸿蒙 `ServerRouter.ets` 重写，不是重新发明：
//    1. 按用户配置的**顺序**逐个探活（同源优先 → 内网 → 备用/公网）
//    2. 每次探活 **connect 4s 失败即换下一个** —— 地址不通时快速失败，
//       否则用户要等 3 个 10s 才看到「连不上」
//    3. 选定后记住，后续请求直接用；再次失败才重新选路
//    4. 全部失败 → 进离线冷却（10s 内不再探，避免每个请求都等一圈）
//
//  为什么不用「并发探活取最快」：家用环境里备用地址通常不可达，
//  并发会让每次启动都白等最慢的那个超时；顺序 + 快失败更可预测。
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ProbeResult: Sendable {
    public let url: String
    public let ok: Bool
    public let latencyMs: Int
    /// 失败原因（ok == false 时）
    public let reason: String
}

public enum ServerRouter {
    /// `chosen` / `cooldownUntil` / `inflight` 会被多个并发请求读写，
    /// Swift 6 下用同步锁 helper 串行化，绝不在 `async` 上下文里直接持锁跨 await。
    private static let stateLock = NSLock()
    private nonisolated(unsafe) static var chosen: String = ""
    private nonisolated(unsafe) static var cooldownUntil: Date = .distantPast
    private nonisolated(unsafe) static var generation: Int = 0
    private nonisolated(unsafe) static var inflight: Task<String, Never>?
    private nonisolated(unsafe) static var inflightKey: String = ""
    private static let probeTimeout: TimeInterval = 4
    private static let cooldown: TimeInterval = 10

    /// 专用探活 Session：严格 4s 超时、无网不挂起、不走缓存
    private static let probeSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = probeTimeout
        cfg.timeoutIntervalForResource = probeTimeout
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        #if !canImport(FoundationNetworking)
        cfg.waitsForConnectivity = false
        #endif
        return URLSession(configuration: cfg)
    }()

    private static func withState<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    /// 当前是否处于离线冷却期
    public static var isCoolingDown: Bool {
        withState { Date() < cooldownUntil }
    }

    public static var current: String {
        let c = withState { chosen }
        return c.isEmpty ? ServerConfig.shared.baseUrl : c
    }

    /// 单地址探活（登录页 / 设置页「测试」按钮也用它）
    public static func probe(_ url: String) async -> ProbeResult {
        let clean = normalizeServerUrl(url)
        guard !clean.isEmpty, let healthURL = URL(string: "\(clean)/api/health") else {
            return ProbeResult(url: url, ok: false, latencyMs: 0, reason: "地址格式不合法")
        }
        let start = Date()
        var req = URLRequest(url: healthURL)
        req.httpMethod = "GET"
        req.timeoutInterval = probeTimeout
        // 探活不要走缓存：上一次的 200 会让「已经断了」误判成还活着
        req.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (_, response) = try await probeSession.data(for: req)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ok = status == 200
            return ProbeResult(url: clean, ok: ok, latencyMs: ms, reason: ok ? "" : "HTTP \(status)")
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            return ProbeResult(url: clean, ok: false, latencyMs: ms, reason: "连接失败")
        }
    }

    /// 按顺序选路：返回第一个可用的地址，全失败返回 ""。
    /// 只更新 ServerConfig.active（不覆盖候选列表），并安全合并并发调用。
    @discardableResult
    public static func choose(_ servers: [String]) async -> String {
        var cleanList: [String] = []
        for raw in servers {
            let clean = normalizeServerUrl(raw)
            if !clean.isEmpty && !cleanList.contains(clean) {
                cleanList.append(clean)
            }
        }
        guard !cleanList.isEmpty else { return "" }
        let key = cleanList.joined(separator: "\n")

        for _ in 0..<2 {
            enum InflightAction {
                case join(Task<String, Never>, String)
                case start(Task<String, Never>, Int)
            }
            let action: InflightAction = withState {
                if let existing = inflight {
                    return .join(existing, inflightKey)
                }
                let gen = generation
                let created = Task<String, Never> {
                    await runChoose(cleanList, generation: gen)
                }
                inflight = created
                inflightKey = key
                return .start(created, gen)
            }

            switch action {
            case .join(let existing, let activeKey):
                let settled = await existing.value
                if activeKey == key {
                    return settled
                }
                if !settled.isEmpty && cleanList.contains(settled) {
                    return settled
                }
                let currentChosen = withState { chosen }
                if !currentChosen.isEmpty && cleanList.contains(currentChosen) {
                    return currentChosen
                }
            case .start(let created, let gen):
                let result = await created.value
                let sameGen = withState { generation == gen }
                if sameGen {
                    return result
                }
                let currentChosen = withState { chosen }
                if !currentChosen.isEmpty && cleanList.contains(currentChosen) {
                    return currentChosen
                }
            }
        }
        return ""
    }

    private static func runChoose(_ servers: [String], generation gen: Int) async -> String {
        defer {
            withState {
                if generation == gen {
                    inflight = nil
                    inflightKey = ""
                }
            }
        }

        for url in servers {
            if withState({ generation != gen }) {
                return withState { chosen }
            }
            let result = await probe(url)
            #if DEBUG
            print("[ServerRouter] probe \(url) → \(result.ok ? "ok" : result.reason) \(result.latencyMs)ms")
            #endif

            let stale = withState { generation != gen }
            if stale {
                return withState { chosen }
            }

            if result.ok {
                withState {
                    chosen = url
                    cooldownUntil = .distantPast
                }
                ServerConfig.shared.setActive(url)
                return url
            }
        }

        withState {
            if generation == gen {
                chosen = ""
                cooldownUntil = Date().addingTimeInterval(cooldown)
            }
        }
        return ""
    }

    /// 为即将发出的业务请求解析目标基地址：
    ///   - 本次会话已选定 → 0ms 直接返回；
    ///   - 仅配了 1 个地址 → 直接返回，不额外多走一次 /api/health；
    ///   - 配了多个地址且尚未选定（冷启动 / 网络切换后）→ 按配置顺序探活选出最优地址。
    public static func ensureServer() async -> String {
        let currentChosen = withState { chosen }
        if !currentChosen.isEmpty {
            return currentChosen
        }
        let servers = ServerConfig.shared.allServers
        if servers.count <= 1 {
            return servers.first ?? ServerConfig.shared.baseUrl
        }
        return await choose(servers)
    }

    /// 请求在 `failedUrl` 上发生网络失败时调用：自动切换到其他可用候选。
    ///   - 若并发请求已经切到了别的新地址（且不在已试失败列表里），直接复用，不重复探活；
    ///   - 否则按配置顺序探活其余候选；全不通则进 10s 离线冷却并返回 ""。
    public static func failover(from failedUrl: String, excluding excludeUrls: [String] = []) async -> String {
        let failed = normalizeServerUrl(failedUrl)
        var excluded: [String] = []
        for raw in excludeUrls {
            let clean = normalizeServerUrl(raw)
            if !clean.isEmpty && !excluded.contains(clean) {
                excluded.append(clean)
            }
        }
        if !failed.isEmpty && !excluded.contains(failed) {
            excluded.append(failed)
        }

        let alreadySwitched: String? = withState {
            if !chosen.isEmpty && !excluded.contains(chosen) {
                return chosen
            }
            return nil
        }
        if let switched = alreadySwitched {
            return switched
        }

        var others: [String] = []
        for u in ServerConfig.shared.allServers {
            let clean = normalizeServerUrl(u)
            if !clean.isEmpty && !excluded.contains(clean) && !others.contains(clean) {
                others.append(clean)
            }
        }
        if others.isEmpty {
            markOffline()
            return ""
        }

        withState {
            if excluded.contains(chosen) {
                chosen = ""
            }
        }
        return await choose(others)
    }

    /// 任意地址成功拿到服务端响应：记住它并解除离线冷却
    public static func markOnline(_ url: String) {
        let clean = normalizeServerUrl(url)
        guard !clean.isEmpty else { return }
        withState {
            chosen = clean
            cooldownUntil = .distantPast
        }
        if ServerConfig.shared.baseUrl != clean {
            ServerConfig.shared.setActive(clean)
        }
    }

    /// 全部候选不可达：清空当前选择并进入 10s 离线冷却
    public static func markOffline() {
        withState {
            chosen = ""
            cooldownUntil = Date().addingTimeInterval(cooldown)
        }
    }

    /// 仅解除离线冷却（切回前台时用，不丢弃已选定的可用地址）
    public static func clearCooldown() {
        withState {
            cooldownUntil = .distantPast
        }
    }

    /// 手动触发同步前调用：若正处于离线冷却则重置选路，确保立刻按优先级重新探活
    public static func prepareManualRetry() {
        if isCoolingDown {
            reset()
        } else {
            clearCooldown()
        }
    }

    /// 重置选路状态与冷却（网络切换 / 用户修改服务器列表时调用）
    public static func reset() {
        withState {
            generation += 1
            chosen = ""
            cooldownUntil = .distantPast
            inflight = nil
            inflightKey = ""
        }
    }

    /// 请求失败时调用：清掉当前选择，下次请求会重新选路
    public static func invalidate() {
        markOffline()
    }
}
