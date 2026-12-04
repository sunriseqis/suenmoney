/**
 * 网络恢复触发同步（H8）。
 *
 * 为什么需要它：`onForeground` 只能覆盖「切回前台」这一种情况。
 * Wi-Fi 断掉又恢复时应用一直在前台，不会触发任何生命周期回调 ——
 * 那三笔离线账会一直躺在队列里，直到用户手动点「立即同步」或切后台再回来。
 *
 * 所以订阅 `connection` 的 netAvailable 事件：从「无网」变「有网」时补一次推送。
 */
import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

import { SyncEngine } from './SyncEngine';
import { ServerRouter } from '../net/ServerRouter';

const DOMAIN = 0x0004;
const TAG = 'NetworkMonitor';

export class NetworkMonitor {
  private static netHandle: connection.NetConnection | null = null;
  private static wasAvailable: boolean = true;
  private static lastNetId: number = -1;

  private static readDefaultNetId(): number {
    try {
      if (!connection.hasDefaultNetSync()) {
        return 0;
      }
      const net = connection.getDefaultNetSync();
      return net.netId;
    } catch (e) {
      return -1;
    }
  }

  /**
   * 回到前台时主动核对默认网络 netId：
   * 应用在后台被系统冻结期间，Wi-Fi ↔ 5G 切换回调可能漏送；
   * 发现 netId 变化即重置选路并解除冷却，让本轮同步按优先级重新选路。
   */
  static checkOnForeground(): void {
    const netId = NetworkMonitor.readDefaultNetId();
    if (netId === 0) {
      NetworkMonitor.wasAvailable = false;
      return;
    }
    if (netId > 0) {
      const switched = NetworkMonitor.lastNetId > 0 && NetworkMonitor.lastNetId !== netId;
      const recovered = !NetworkMonitor.wasAvailable;
      NetworkMonitor.lastNetId = netId;
      NetworkMonitor.wasAvailable = true;
      if (switched || recovered) {
        hilog.info(DOMAIN, TAG, '前台检测到网络变化 netId=%{public}d recovered=%{public}s switched=%{public}s',
          netId, String(recovered), String(switched));
        ServerRouter.reset();
        return;
      }
    }
    ServerRouter.clearCooldown();
  }

  static start(): void {
    if (NetworkMonitor.netHandle !== null) {
      return;
    }
    const initNetId = NetworkMonitor.readDefaultNetId();
    if (initNetId > 0) {
      NetworkMonitor.lastNetId = initNetId;
      NetworkMonitor.wasAvailable = true;
    } else if (initNetId === 0) {
      NetworkMonitor.wasAvailable = false;
    }

    const handle = connection.createNetConnection();
    handle.on('netAvailable', (data: connection.NetHandle) => {
      const netId = data.netId;
      if (netId <= 0) {
        return;
      }
      const switched = NetworkMonitor.lastNetId > 0 && NetworkMonitor.lastNetId !== netId;
      const recovered = !NetworkMonitor.wasAvailable;
      NetworkMonitor.lastNetId = netId;
      NetworkMonitor.wasAvailable = true;
      hilog.info(DOMAIN, TAG, '网络可用 netId=%{public}d recovered=%{public}s switched=%{public}s',
        netId, String(recovered), String(switched));
      if (recovered || switched) {
        // 断网恢复或 Wi-Fi ↔ 移动网络切换：重置选路与离线冷却，让下一轮请求按优先级重新选路
        ServerRouter.reset();
        void SyncEngine.syncNow();
      }
    });
    handle.on('netLost', (data: connection.NetHandle) => {
      const lostId = data.netId;
      // 切换网络时新网的 netAvailable 往往先于旧网的 netLost 到达：
      // 忽略已经过时的旧 netId，避免把新网刚发起的选路与同步打断。
      if (NetworkMonitor.lastNetId > 0 && lostId > 0 && lostId !== NetworkMonitor.lastNetId) {
        hilog.info(DOMAIN, TAG, '忽略旧网络断开 netId=%{public}d current=%{public}d',
          lostId, NetworkMonitor.lastNetId);
        return;
      }
      const currentDefault = NetworkMonitor.readDefaultNetId();
      if (currentDefault > 0 && currentDefault !== lostId) {
        NetworkMonitor.lastNetId = currentDefault;
        NetworkMonitor.wasAvailable = true;
        ServerRouter.reset();
        void SyncEngine.syncNow();
        return;
      }
      hilog.info(DOMAIN, TAG, '网络断开 netId=%{public}d', lostId);
      NetworkMonitor.wasAvailable = false;
      ServerRouter.reset();
    });
    handle.on('netUnavailable', () => {
      const currentDefault = NetworkMonitor.readDefaultNetId();
      if (currentDefault <= 0) {
        NetworkMonitor.wasAvailable = false;
      }
    });
    try {
      handle.register((err: BusinessError) => {
        if (err) {
          hilog.warn(DOMAIN, TAG, '注册网络监听失败：%{public}s', JSON.stringify(err));
        }
      });
      NetworkMonitor.netHandle = handle;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '注册网络监听异常');
    }
  }

  static stop(): void {
    const handle = NetworkMonitor.netHandle;
    if (handle === null) {
      return;
    }
    try {
      handle.unregister((err: BusinessError) => {
        if (err) {
          hilog.warn(DOMAIN, TAG, '注销网络监听失败');
        }
      });
    } catch (e) {
      // 忽略：进程即将退出
    }
    NetworkMonitor.netHandle = null;
  }
}
