/**
 * HTTP 客户端（H0-3）。
 *
 * 三条设计约束，都来自踩过的坑：
 *   1. **超时分开设**：connect 4s / read 10s。连接阶段慢说明地址不通，快点失败
 *      才能尽快换下一个服务端；读阶段慢说明服务端在算（报表聚合），给足时间。
 *   2. **错误必须分类**（见 ApiError）：401 要跳登录，网络错误要进离线模式，
 *      两者混成一句「请求失败」会让后续逻辑全部走错分支。
 *   3. **非 2xx 也要读出服务端 message**：服务端的错误文案是中文、可读的，
 *      直接显示比我们自己编「操作失败」有用。
 *
 * 认证：`POST /api/auth/login` 拿 token，之后一律 `Authorization: Bearer <token>`。
 */
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';

import { ApiError, ApiErrorKind } from './ApiError';
import { ServerConfig } from './ServerConfig';
import { ServerRouter, requestWithHardTimeout } from './ServerRouter';

const CONNECT_TIMEOUT_MS = 4000;
const READ_TIMEOUT_MS = 10000;

/** 服务端统一错误体：{ error, details } */
interface ServerErrorBody {
  error?: string;
  details?: string;
  code?: string;
}

export type HttpMethod = 'GET' | 'POST' | 'PATCH' | 'DELETE';

class RequestOptions {
  method: HttpMethod = 'GET';
  body: string | null = null;
  /** 覆盖读超时（报表聚合、批量导入这类长事务型请求用） */
  readTimeoutMs: number = READ_TIMEOUT_MS;
  /** 是否带 Bearer（登录、status 不需要） */
  withAuth: boolean = true;
}

export class ApiClient {
  private static instance: ApiClient | null = null;

  static get(): ApiClient {
    if (ApiClient.instance === null) {
      ApiClient.instance = new ApiClient();
    }
    return ApiClient.instance;
  }

  /** 请求并反序列化成 T（内置多服务端自动选路与故障切换） */
  async request<T>(path: string, options: RequestOptions): Promise<T> {
    // 绝对地址直接发，不参与多服务端路由
    if (path.startsWith('http://') || path.startsWith('https://')) {
      return await this.sendOnce<T>(path, options);
    }

    // 离线冷却期快速失败（健康检查例外，确保能恢复）
    if (ServerRouter.isCoolingDown && !path.includes('/api/health')) {
      throw new ApiError('network', '当前处于离线状态，稍后重试', 0, 'OFFLINE_COOLDOWN');
    }

    let currentUrl = await ServerRouter.ensureServer();
    if (currentUrl === '') {
      if (ServerConfig.get().allServers.length === 0) {
        throw new ApiError('client', '未配置服务端地址');
      }
      throw new ApiError('network', '所有服务端地址均无法连接', 0, 'NO_SERVER');
    }

    const tried: string[] = [];
    const maxAttempts = Math.max(1, ServerConfig.get().allServers.length);
    for (let attempt = 0; attempt < maxAttempts; attempt++) {
      tried.push(currentUrl);
      try {
        const result = await this.sendOnce<T>(`${currentUrl}${path}`, options);
        ServerRouter.markOnline(currentUrl);
        return result;
      } catch (e) {
        const err = e as ApiError;
        const isGatewayDown = options.method === 'GET'
          && (err.status === 502 || err.status === 503 || err.status === 504);

        // 4xx / 401 / 403 / 业务 500：服务端确实活着，直接抛给上层，绝不切换重试
        if (err.kind !== 'network' && !isGatewayDown) {
          if (err.status > 0) {
            ServerRouter.markOnline(currentUrl);
          }
          throw err;
        }

        // 网络层失败（或 GET 遇到反代 502/503/504）：自动切到其余可用候选并重试
        const fallback = await ServerRouter.failover(currentUrl, tried);
        if (fallback === '' || tried.includes(fallback)) {
          throw err;
        }
        currentUrl = fallback;
      }
    }

    ServerRouter.markOffline();
    throw new ApiError('network', '所有服务端地址均无法连接', 0, 'NO_SERVER');
  }

  /** 向单个具体 URL 发起一次 HTTP 请求（每次创建独立 HttpRequest + JS 硬超时兜底） */
  private async sendOnce<T>(url: string, options: RequestOptions): Promise<T> {
    const cfg = ServerConfig.get();

    // Content-Type 只在**真的有 body** 时发。
    // 之前无条件带 application/json，DELETE（如删流水）没 body 时服务端 Fastify 会直接
    // 报 `Body cannot be empty when content-type is set to 'application/json'`。
    const headers: Record<string, string> = {};
    if (options.body !== null) {
      headers['Content-Type'] = 'application/json';
    }
    if (options.withAuth && cfg.authToken !== '') {
      headers['Authorization'] = `Bearer ${cfg.authToken}`;
    }

    // ArkTS 不允许把对象字面量展开进另一个字面量（arkts-no-spread），
    // 所以先建好再按需赋值 —— 顺手也让「有没有 body」这件事显式。
    const reqOptions: http.HttpRequestOptions = {
      method: this.toMethod(options.method),
      header: headers,
      connectTimeout: CONNECT_TIMEOUT_MS,
      readTimeout: options.readTimeoutMs,
      expectDataType: http.HttpDataType.STRING
    };
    if (options.body !== null) {
      reqOptions.extraData = options.body;
    }

    const hardTimeoutMs = CONNECT_TIMEOUT_MS + options.readTimeoutMs + 1000;
    const client = http.createHttp();
    let response: http.HttpResponse;
    try {
      response = await requestWithHardTimeout(client, url, reqOptions, hardTimeoutMs);
    } catch (e) {
      const err = e as BusinessError;
      if ((e as Error).message === 'HARD_TIMEOUT') {
        throw new ApiError('network', '连接服务端超时', 0, 'TIMEOUT');
      }
      throw new ApiError('network', `连不上服务端（${err.code ?? '未知'}）`, 0, String(err.code ?? ''));
    } finally {
      try {
        client.destroy();
      } catch (e) {
        // 已超时销毁时忽略二次销毁异常
      }
    }

    const status = response.responseCode as number;
    const text = typeof response.result === 'string' ? response.result : '';

    if (status >= 200 && status < 300) {
      if (text === '') {
        // 204 / 空体：调用方按 void 用
        return undefined as T;
      }
      try {
        return JSON.parse(text) as T;
      } catch (e) {
        throw new ApiError('parse', '服务端返回的不是合法 JSON', status);
      }
    }

    throw this.toError(status, text);
  }

  /** 便捷方法 */
  get<T>(path: string): Promise<T> {
    return this.request<T>(path, this.options('GET'));
  }

  post<T>(path: string, body: object): Promise<T> {
    const o = this.options('POST');
    o.body = JSON.stringify(body);
    return this.request<T>(path, o);
  }

  patch<T>(path: string, body: object): Promise<T> {
    const o = this.options('PATCH');
    o.body = JSON.stringify(body);
    return this.request<T>(path, o);
  }

  del<T>(path: string): Promise<T> {
    return this.request<T>(path, this.options('DELETE'));
  }

  options(method: HttpMethod): RequestOptions {
    const o = new RequestOptions();
    o.method = method;
    return o;
  }

  private toMethod(method: HttpMethod): http.RequestMethod {
    if (method === 'POST') return http.RequestMethod.POST;
    if (method === 'PATCH') return http.RequestMethod.PATCH;
    if (method === 'DELETE') return http.RequestMethod.DELETE;
    return http.RequestMethod.GET;
  }

  /** 把 HTTP 状态码与错误体归到四类之一 */
  private toError(status: number, text: string): ApiError {
    let message = `请求失败（${status}）`;
    let code = '';
    if (text !== '') {
      try {
        const body = JSON.parse(text) as ServerErrorBody;
        if (body.error !== undefined && body.error !== '') {
          message = body.error;
        }
        code = body.code ?? '';
      } catch (e) {
        // 非 JSON 错误体：保留状态码文案
      }
    }

    let kind: ApiErrorKind = 'client';
    // ⚠ 401 与 403 必须分开：
    //   401 = 令牌失效 → 清令牌回登录页；
    //   403 = 权限不足（成员点管理员功能）→ **登录仍然有效**，只提示无权限。
    //   曾经两者都归到 unauthorized，导致成员点一下管理员入口就被踢下线。
    if (status === 401) {
      kind = 'unauthorized';
    } else if (status === 403) {
      kind = 'forbidden';
    } else if (status >= 500) {
      kind = 'server';
    }
    return new ApiError(kind, message, status, code);
  }
}
