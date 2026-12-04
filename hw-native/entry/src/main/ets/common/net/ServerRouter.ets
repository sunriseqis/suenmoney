/**
 * 多服务端选路（H1）。
 *
 * 语义照 Web 的 `web/src/api/client.ts` 重写，不是重新发明：
 *   1. 按用户配置的**顺序**逐个探活（同源优先 → 内网 → 备用/公网）
 *   2. 每次探活 **connect 4s 失败即换下一个** —— 地址不通时快速失败，
 *      否则用户要等 3 个 10s 才看到「连不上」
 *   3. 选定后记住，后续请求直接用；再次失败才重新选路
 *   4. 全部失败 → 进离线冷却（10s 内不再探，避免每个请求都等一圈）
 *
 * 为什么不用「并发探活取最快」：家用环境里备用地址通常不可达，
 * 并发会让每次启动都白等最慢的那个超时；顺序 + 快失败更可预测。
 */
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

import { ServerConfig, normalizeServerUrl } from './ServerConfig';

const DOMAIN = 0x0003;
const TAG = 'ServerRouter';
const PROBE_TIMEOUT_MS = 4000;
const PROBE_HARD_TIMEOUT_MS = 4500;
const COOLDOWN_MS = 10000;

/**
 * 为 `@kit.NetworkKit` 的 `http.HttpRequest.request()` 包一层 JS 硬超时兜底：
 * 部分系统版本在 DNS/TLS/黑洞 IP 场景下底层超时可能显著晚于 `connectTimeout`，
 * 导致 `inflight` 或 `SyncEngine.running` 长期挂死。超时后主动 `destroy()` 并立刻 reject。
 */
export function requestWithHardTimeout(
  client: http.HttpRequest,
  url: string,
  reqOptions: http.HttpRequestOptions,
  hardTimeoutMs: number
): Promise<http.HttpResponse> {
  return new Promise<http.HttpResponse>((resolve, reject) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) {
        return;
      }
      settled = true;
      try {
        client.destroy();
      } catch (e) {
        // 忽略销毁异常
      }
      reject(new Error('HARD_TIMEOUT'));
    }, hardTimeoutMs);

    client.request(url, reqOptions).then((res: http.HttpResponse) => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timer);
      resolve(res);
    }).catch((err: Object) => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timer);
      reject(err);
    });
  });
}

export interface ProbeResult {
  url: string;
  ok: boolean;
  latencyMs: number;
  /** 失败原因（ok=false 时） */
  reason: string;
}

export class ServerRouter {
  private static chosen: string = '';
  private static cooldownUntil: number = 0;
  /** 并发选路合并：同一时刻相同候选列表只探一轮，避免惊群 */
  private static inflight: Promise<string> | null = null;
  private static inflightKey: string = '';
  /** 代际计数：reset() 时递增，防止旧一轮慢探活结果覆写新配置/新网络状态 */
  private static generation: number = 0;

  /** 当前是否处于离线冷却期 */
  static get isCoolingDown(): boolean {
    return Date.now() < ServerRouter.cooldownUntil;
  }

  static get current(): string {
    return ServerRouter.chosen !== '' ? ServerRouter.chosen : ServerConfig.get().baseUrl;
  }

  /** 单地址探活（登录页 / 设置页「测试」按钮也用它） */
  static async probe(url: string): Promise<ProbeResult> {
    const clean = normalizeServerUrl(url);
    if (clean === '') {
      return { url: url, ok: false, latencyMs: 0, reason: '地址为空' };
    }
    const client = http.createHttp();
    const start = Date.now();
    try {
      const res = await requestWithHardTimeout(client, `${clean}/api/health`, {
        method: http.RequestMethod.GET,
        connectTimeout: PROBE_TIMEOUT_MS,
        readTimeout: PROBE_TIMEOUT_MS
      }, PROBE_HARD_TIMEOUT_MS);
      const ms = Date.now() - start;
      const ok = (res.responseCode as number) === 200;
      return { url: clean, ok: ok, latencyMs: ms, reason: ok ? '' : `HTTP ${res.responseCode}` };
    } catch (e) {
      const err = e as BusinessError;
      const msg = (e as Error).message === 'HARD_TIMEOUT'
        ? '连接超时'
        : `连接失败(${err.code ?? '?'})`;
      return { url: clean, ok: false, latencyMs: Date.now() - start, reason: msg };
    } finally {
      try {
        client.destroy();
      } catch (e) {
        // 已超时销毁时忽略二次销毁异常
      }
    }
  }

  /**
   * 按顺序选路：返回第一个可用的地址，全失败返回 ''。
   * 只更新 ServerConfig.active（不覆盖候选列表），并安全合并并发调用。
   */
  static async choose(servers: string[]): Promise<string> {
    const cleanList: string[] = [];
    for (const raw of servers) {
      const clean = normalizeServerUrl(raw);
      if (clean !== '' && !cleanList.includes(clean)) {
        cleanList.push(clean);
      }
    }
    if (cleanList.length === 0) {
      return '';
    }
    const key = cleanList.join('\n');

    for (let round = 0; round < 2; round++) {
      if (ServerRouter.inflight !== null) {
        const activeInflight = ServerRouter.inflight;
        const activeKey = ServerRouter.inflightKey;
        const settled = await activeInflight;
        if (activeKey === key) {
          return settled;
        }
        // 另一组候选刚探活完成：若已选出的地址就在本轮候选里，直接复用，否则按本轮候选继续探
        if (settled !== '' && cleanList.includes(settled)) {
          return settled;
        }
        if (ServerRouter.chosen !== '' && cleanList.includes(ServerRouter.chosen)) {
          return ServerRouter.chosen;
        }
      }

      const gen = ServerRouter.generation;
      const task: Promise<string> = ServerRouter.runChoose(cleanList, gen);
      ServerRouter.inflight = task;
      ServerRouter.inflightKey = key;
      const result = await task;
      if (ServerRouter.generation === gen) {
        return result;
      }
      // 探活途中恰好发生网络切换 reset()：若新网络尚未选出地址，用新代际再探一轮
      if (ServerRouter.chosen !== '' && cleanList.includes(ServerRouter.chosen)) {
        return ServerRouter.chosen;
      }
    }
    return '';
  }

  private static async runChoose(servers: string[], gen: number): Promise<string> {
    try {
      for (const url of servers) {
        if (ServerRouter.generation !== gen) {
          return ServerRouter.chosen;
        }
        const result = await ServerRouter.probe(url);
        hilog.info(DOMAIN, TAG, 'probe %{public}s → %{public}s %{public}dms',
          url, result.ok ? 'ok' : result.reason, result.latencyMs);
        if (ServerRouter.generation !== gen) {
          return ServerRouter.chosen;
        }
        if (result.ok) {
          ServerRouter.chosen = url;
          ServerRouter.cooldownUntil = 0;
          await ServerConfig.get().setActive(url);
          return url;
        }
      }
      if (ServerRouter.generation === gen) {
        ServerRouter.chosen = '';
        ServerRouter.cooldownUntil = Date.now() + COOLDOWN_MS;
      }
      return '';
    } finally {
      if (ServerRouter.generation === gen) {
        ServerRouter.inflight = null;
        ServerRouter.inflightKey = '';
      }
    }
  }

  /**
   * 为即将发出的业务请求解析目标基地址：
   *   - 本次会话已选定 → 0ms 直接返回；
   *   - 仅配了 1 个地址 → 直接返回，不额外多走一次 /api/health；
   *   - 配了多个地址且尚未选定（冷启动 / 网络切换后）→ 按配置顺序探活选出最优地址。
   */
  static async ensureServer(): Promise<string> {
    if (ServerRouter.chosen !== '') {
      return ServerRouter.chosen;
    }
    const cfg = ServerConfig.get();
    const servers = cfg.allServers;
    if (servers.length <= 1) {
      return servers.length === 1 ? servers[0] : cfg.baseUrl;
    }
    return await ServerRouter.choose(servers);
  }

  /**
   * 请求在 `failedUrl` 上发生网络失败时调用：自动切换到其他可用候选。
   *   - 若并发请求已经切到了别的新地址（且不在已试失败列表里），直接复用；
   *   - 否则按配置顺序探活其余候选；全不通则进 10s 离线冷却并返回 ''。
   */
  static async failover(failedUrl: string, excludeUrls: string[] = []): Promise<string> {
    const failed = normalizeServerUrl(failedUrl);
    const excluded: string[] = [];
    for (const raw of excludeUrls) {
      const clean = normalizeServerUrl(raw);
      if (clean !== '' && !excluded.includes(clean)) {
        excluded.push(clean);
      }
    }
    if (failed !== '' && !excluded.includes(failed)) {
      excluded.push(failed);
    }

    if (ServerRouter.chosen !== '' && !excluded.includes(ServerRouter.chosen)) {
      return ServerRouter.chosen;
    }
    const others: string[] = [];
    for (const u of ServerConfig.get().allServers) {
      const clean = normalizeServerUrl(u);
      if (clean !== '' && !excluded.includes(clean) && !others.includes(clean)) {
        others.push(clean);
      }
    }
    if (others.length === 0) {
      ServerRouter.markOffline();
      return '';
    }
    if (excluded.includes(ServerRouter.chosen)) {
      ServerRouter.chosen = '';
    }
    return await ServerRouter.choose(others);
  }

  /** 任意地址成功拿到服务端响应：记住它并解除离线冷却 */
  static markOnline(url: string): void {
    const clean = normalizeServerUrl(url);
    if (clean === '') {
      return;
    }
    ServerRouter.chosen = clean;
    ServerRouter.cooldownUntil = 0;
    if (ServerConfig.get().baseUrl !== clean) {
      void ServerConfig.get().setActive(clean);
    }
  }

  /** 全部候选不可达：清空当前选择并进入 10s 离线冷却 */
  static markOffline(): void {
    ServerRouter.chosen = '';
    ServerRouter.cooldownUntil = Date.now() + COOLDOWN_MS;
  }

  /** 仅解除离线冷却（切回前台 / 手动同步时用，不丢弃已选定的可用地址） */
  static clearCooldown(): void {
    ServerRouter.cooldownUntil = 0;
  }

  /** 手动触发同步前调用：若正处于离线冷却则重置选路，确保立刻按优先级重新探活 */
  static prepareManualRetry(): void {
    if (ServerRouter.isCoolingDown) {
      ServerRouter.reset();
    } else {
      ServerRouter.clearCooldown();
    }
  }

  /** 重置选路状态与冷却（网络切换 / 用户修改服务器列表时调用） */
  static reset(): void {
    ServerRouter.generation += 1;
    ServerRouter.chosen = '';
    ServerRouter.cooldownUntil = 0;
    ServerRouter.inflight = null;
    ServerRouter.inflightKey = '';
  }

  /** 请求失败时调用：清掉当前选择，下次请求会重新选路 */
  static invalidate(): void {
    ServerRouter.markOffline();
  }
}
