/**
 * 登录页（H1）。
 *
 * 与 Web 一致的三件事：
 *   1. 登录与「首次初始化」共用一张表单 —— 首次部署的用户还没有账号，
 *      直接给「登录」会让他以为要用别人的账号。
 *   2. 服务器地址只在这里出现（多地址 + 顺序探活 + 4s 快失败）。
 *   3. 错误按类型说人话：口令错就说口令错，别把 401 说成「网络不好」。
 */


import { router } from '@kit.ArkUI';
import { SyncEngine } from '../common/sync/SyncEngine';
import { AuthStore } from '../common/auth/AuthStore';
import { ApiError } from '../common/net/ApiError';
import { ServerConfig, normalizeServerUrl } from '../common/net/ServerConfig';
import { ProbeResult, ServerRouter } from '../common/net/ServerRouter';
import { THEME_STORAGE_KEY, ThemeManager } from '../common/theme/ThemeManager';
import { FOCUS_RING, radiusOf, outlineStrongOf, fontMonoOf, fieldTextColor, fieldHintColor } from '../common/ui/UiStyle';
import { BrandMark } from '../components/BrandMark';
import { CANDY, CYBER, ThemeTokens } from '../common/theme/AppTheme';
import { displayFont, bodyFont } from '../common/theme/Fonts';
import { ensureFonts } from '../common/theme/FontRegistry';

@Entry
@Component
struct LoginPage {
  /** 订阅全局主题名：切换后本屏立即重绘（不能存 tokens 快照，见 ThemeManager 注释） */
  @StorageLink(THEME_STORAGE_KEY) themeName: string = ThemeManager.get().name;
  @State username: string = '';
  @State password: string = '';
  /** 登录页只保留**一个**服务端输入口；多地址由用户在设置页自己增删 */
  @State serverUrl: string = '';
  /** 连通状态：'' 未测 / 'ok' 通 / 'bad' 不通 */
  @State probeState: string = '';
  @State newServer: string = '';
  @State probeText: string = '';
  @State errorText: string = '';
  @State busy: boolean = false;
  @State usernameFocus: boolean = false;
  @State passwordFocus: boolean = false;

  aboutToAppear(): void {
    ensureFonts(this.getUIContext());
    // 预填当前生效地址；改地址就在这一个框里改
    this.serverUrl = ServerConfig.get().baseUrl;
  }

  /** 当前输入的有效地址（空串表示没填） */
  private filledServer(): string {
    return this.serverUrl.trim();
  }

  /** 合并手填地址到候选列表首位（保留其余备用地址，不把设置页配好的多地址清空） */
  private mergedServers(primary: string): string[] {
    const clean = normalizeServerUrl(primary);
    const merged: string[] = [clean];
    for (const u of ServerConfig.get().allServers) {
      const item = normalizeServerUrl(u);
      if (item !== '' && !merged.includes(item)) {
        merged.push(item);
      }
    }
    return merged;
  }

  /** 保存这一个地址（登录前手填的地址，作为候选列表首项） */
  private async saveServer(): Promise<void> {
    const url = normalizeServerUrl(this.filledServer());
    if (url === '') {
      return;
    }
    await ServerConfig.get().setServers(this.mergedServers(url), url);
    ServerRouter.reset();
    this.probeText = '已保存';
  }

  /** 探活这一个地址，点亮连通指示 */
  private async testServer(): Promise<void> {
    const url = normalizeServerUrl(this.filledServer());
    if (url === '') {
      this.probeText = '请先填地址';
      return;
    }
    try {
      const r: ProbeResult = await ServerRouter.probe(url);
      this.probeState = r.ok ? 'ok' : 'bad';
      this.probeText = r.ok ? '地址可用' : '连不上这个地址';
    } catch (e) {
      this.probeState = 'bad';
      this.probeText = '连不上这个地址';
    }
  }

  /** 登录：先选路（4s 快失败），再登录 */
  private async doLogin(): Promise<void> {
    this.errorText = '';
    if (this.username === '' || this.password === '') {
      this.errorText = '请填写登录名与口令';
      return;
    }
    this.busy = true;
    try {
      const url = normalizeServerUrl(this.filledServer());
      if (url === '') {
        this.errorText = '请填写服务端地址';
        return;
      }
      // 登录前把地址放到候选列表首位（保留已有备用地址），再按顺序选路
      const candidates = this.mergedServers(url);
      await ServerConfig.get().setServers(candidates, url);
      ServerRouter.reset();
      const chosen: string = await ServerRouter.choose(candidates);
      if (chosen === '') {
        this.errorText = '所有服务器地址都连不上';
        return;
      }
      await AuthStore.login(this.username, this.password);
      /*
       登录成功后立刻拉一次（新设备本地库是空的 → 会走全量快照）。
       不 await：首屏先用本地/空态渲染出来，同步在后台跑，写完广播数据版本。
       */
      void SyncEngine.syncNow().catch(() => {
      });
      router.replaceUrl({ url: 'pages/MainPage' });
    } catch (e) {
      const err = e as ApiError;
      if (err.kind === 'unauthorized') {
        this.errorText = '登录名或口令不对';
      } else if (err.kind === 'network') {
        this.errorText = '连不上服务端（网络或地址有问题）';
      } else {
        this.errorText = err.message !== '' ? err.message : '登录失败';
      }
    } finally {
      this.busy = false;
    }
  }

  /** 逐个探活并显示每条的结果（与选路同一套逻辑，用户能看见哪条通） */

  /** 当前主题令牌（每次 build 都重新取，跟随 themeName 变化） */
  private tok(): ThemeTokens {
    return this.themeName === 'candy' ? CANDY : CYBER;
  }

  /** 是否深色（cyber）—— 决定圆角/阴影/切角/字体族 */
  private isCyber(): boolean {
    return this.themeName === 'cyber';
  }

  build() {
    Column({ space: 14 }) {
      // 品牌块（Web LoginView.vue:113-119）：徽标 56 + 名称 + 英文副标
      Column({ space: 8 }) {
        BrandMark({ markSize: 56 })
        Text('SuenMoney')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontFamily(displayFont(ThemeManager.get().name === 'candy'))
          .fontColor(this.tok().ink)
        Text('FAMILY LEDGER · 单账本')
          .fontSize(9.5)
          .fontFamily(fontMonoOf())
          .letterSpacing(1.6)
          .fontColor(this.tok().ink3)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)

      // 卡头：标题 + 一句说明（Web：`登录` + cap `家庭共用`）
      Text('登录')
        .fontSize(12)
        .fontFamily(bodyFont(ThemeManager.get().name === 'candy'))
        .fontColor(this.tok().ink3)
      Text('用你的账号进入账本。')
        .fontSize(10.5)
        .fontColor(this.tok().ink3)
        .width('100%')

      TextInput({ placeholder: '登录名' })
        .border({ width: this.usernameFocus ? 2 : (this.isCyber() ? 1.5 : 1), color: this.usernameFocus ? FOCUS_RING : outlineStrongOf(this.isCyber()) })
        .onFocus(() => {
          this.usernameFocus = true;
        })
        .onBlur(() => {
          this.usernameFocus = false;
        })
        .onChange((v: string) => {
          this.username = v;
        })
        .height(44)
        // cyber 下 surface(#12121a) 贴在 bg(#0a0a0f) 上几乎看不出边界 →
        // 输入框体改用 surface2(#1c1c2e)，描边加粗到 1.5
        .backgroundColor(this.isCyber() ? this.tok().surface2 : this.tok().surface)
        .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rMd))
        // 原生 TextInput 不继承颜色：不给色，深色底上输入的字就是近黑，等于看不见
        .fontColor(fieldTextColor(this.tok().ink, this.isCyber()))
        .placeholderColor(fieldHintColor(this.tok().ink3, this.tok().ink2, this.isCyber()))

      TextInput({ placeholder: '口令' })
        .border({ width: this.passwordFocus ? 2 : (this.isCyber() ? 1.5 : 1), color: this.passwordFocus ? FOCUS_RING : outlineStrongOf(this.isCyber()) })
        .onFocus(() => {
          this.passwordFocus = true;
        })
        .onBlur(() => {
          this.passwordFocus = false;
        })
        .type(InputType.Password)
        .onChange((v: string) => {
          this.password = v;
        })
        .height(44)
        // cyber 下 surface(#12121a) 贴在 bg(#0a0a0f) 上几乎看不出边界 →
        // 输入框体改用 surface2(#1c1c2e)，描边加粗到 1.5
        .backgroundColor(this.isCyber() ? this.tok().surface2 : this.tok().surface)
        .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rMd))
        .fontColor(fieldTextColor(this.tok().ink, this.isCyber()))
        .placeholderColor(fieldHintColor(this.tok().ink3, this.tok().ink2, this.isCyber()))

      if (this.errorText !== '') {
        Text(this.errorText)
          .fontSize(12)
          .fontColor(this.tok().danger)
          .width('100%')
      }

      Button(this.busy ? '登录中…' : '登录')
        .width('100%')
        .height(44)
        .backgroundColor(this.tok().accent)
        .fontColor(this.tok().accentInk)
        .enabled(!this.busy)
        .onClick(() => {
          this.doLogin();
        })

      Divider().color(this.tok().line)

      // 只保留**一个**服务端输入口：多地址是用户在设置页自己添加的候选，
      // 这里只改「当前要连哪一个」。
      Text('服务端').fontSize(11).fontColor(this.tok().ink3).width('100%')

      Row({ space: 8 }) {
        // 连通指示：通=绿、不通=红、未测=灰
        Row()
          .width(8)
          .height(8)
          .borderRadius(4)
          .backgroundColor(this.probeState === 'ok'
            ? this.tok().ok
            : (this.probeState === 'bad' ? this.tok().danger : this.tok().ink3))
        TextInput({ placeholder: 'http://主机:端口', text: this.serverUrl })
          .height(40)
          .layoutWeight(1)
          .fontSize(12.5)
          .fontFamily(fontMonoOf())
          // 这里原先**一个颜色都没给**：装包自带的那串地址就显示成深底黑字，
          // 整块看起来像「空的输入框」（用户反馈）。
          .fontColor(fieldTextColor(this.tok().ink, this.isCyber()))
          .placeholderColor(fieldHintColor(this.tok().ink3, this.tok().ink2, this.isCyber()))
          .backgroundColor(this.isCyber() ? this.tok().surface3 : this.tok().surface2)
          .border({ width: this.isCyber() ? 1.5 : this.tok().borderW, color: outlineStrongOf(this.isCyber()) })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rMd))
          .onChange((v: string) => {
            this.serverUrl = v;
          })
        Button('测试')
          .fontSize(12).height(40)
          .backgroundColor(this.tok().surface)
          .border({ width: this.tok().borderW, color: outlineStrongOf(this.isCyber()) })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rMd))
          .fontColor(this.tok().ink2)
          .onClick(() => {
            this.testServer();
          })
        Button('保存')
          .fontSize(12).height(40)
          .backgroundColor(this.tok().surface)
          .border({ width: this.tok().borderW, color: outlineStrongOf(this.isCyber()) })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rMd))
          .fontColor(this.tok().ink2)
          .onClick(() => {
            this.saveServer();
          })
      }
      .width('100%')

      if (this.probeText !== '') {
        Text(this.probeText)
          .fontSize(10)
          .fontColor(this.tok().ink3)
          .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .padding(20)
    .justifyContent(FlexAlign.Start)
    .backgroundColor(this.tok().bg)
  }
}

