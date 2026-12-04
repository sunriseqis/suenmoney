/**
 * 设置屏（对齐 web SettingsView 移动端）：三区 —— 账目 / 计划与还款 / 设备。
 *
 * 用户裁决（2026-10-25）：hw 端把 web 的「数据 + 家庭」合并为「设备」，
 * 仅保留 主题 / 修改密码 / 检查更新；文件流（导出/导入/备份/快照/WebDAV/
 * 账单导入）与成员、登录设备在 hw 端不渲染。
 *
 * 危险动作一律收进「更多」菜单（more-menu）：跳过不可逆，不能与正常操作同权重。
 */

import { cardShadow, fontBodyOf, fontMonoOf, outlineStrongOf, parseShadow, radiusOf } from '../../common/ui/UiStyle';
import { PlanActions } from '../../common/store/PlanActions';
import { LengthMetrics } from '@kit.ArkUI';
import { bundleManager } from '@kit.AbilityKit';
import { common } from '@kit.AbilityKit';
import { ApiError } from '../../common/net/ApiError';
import { router } from '@kit.ArkUI';
import { THEME_STORAGE_KEY, ThemeManager } from '../../common/theme/ThemeManager';
import { CANDY, CYBER, ThemeTokens } from '../../common/theme/AppTheme';
import { formatYuan } from '../../common/contract/Contract';

import { fieldBgOf, fieldBorderWOf, fieldTextColor, fieldHintColor } from '../../common/ui/UiStyle';
import { CatIconView } from '../../common/ui/CatIconView';
import { PayIconView } from '../../common/ui/PayIconView';
import { categoryColorOf, categoryPalette } from '../../common/ui/CategoryIcon';
import { ServerConfig, normalizeServerUrl } from '../../common/net/ServerConfig';
import { AuthStore, SESSION_EXPIRED_KEY } from '../../common/auth/AuthStore';
import { Db } from '../../common/store/Db';
import { DictionaryDao } from '../../common/store/DictionaryDao';
import { PlanDao } from '../../common/store/PlanDao';
import { DATA_VERSION_KEY } from '../../common/sync/SyncEngine';
import { ProbeResult, ServerRouter } from '../../common/net/ServerRouter';
import { PAY_OPTIONS, PayOption } from '../../common/ui/PaymentIcon';
import {
  Api,
  CategoryNode,
  PaymentMethodItem,
  PlanCreateRequest,
  PlanItem,
  PlanTodoItem
} from '../../common/net/Api';

/** 图标选择项（存 lucide 名字，web 端可直接解析；hw 端用内置 Symbol 近似渲染） */
/**
 * 服务器地址单槽的渲染参数。
 * ArkUI 的多参数 @Builder 不会随状态刷新，所以统一用「单对象 + $$」传递。
 */
interface DueRowModel {
  todo: PlanTodoItem;
  isLast: boolean;
}

interface PlanRowModel {
  plan: PlanItem;
  isLast: boolean;
}

interface SrvSlot {
  index: number;
  value: string;
  state: string;
}

interface CatIconOption {
  name: string;
  label: string;
  res: Resource;
}

/** 分类图标精选（名字必须是 web ICON_REGISTRY 里的键；res 必须是已验证的 sys.symbol 字面量） */
const CAT_ICON_OPTIONS: CatIconOption[] = [
  { name: 'utensils', label: '餐饮', res: $r('sys.symbol.fork_knife') },
  { name: 'shopping-basket', label: '买菜', res: $r('sys.symbol.cart') },
  { name: 'shopping-cart', label: '购物', res: $r('sys.symbol.bag') },
  { name: 'car-front', label: '打车', res: $r('sys.symbol.car') },
  { name: 'bus', label: '公交', res: $r('sys.symbol.subway') },
  { name: 'fuel', label: '加油', res: $r('sys.symbol.fuelpump') },
  { name: 'house', label: '居住', res: $r('sys.symbol.house') },
  { name: 'zap', label: '水电', res: $r('sys.symbol.bolt') },
  { name: 'hand-coins', label: '红包', res: $r('sys.symbol.moneybag') },
  { name: 'stethoscope', label: '医疗', res: $r('sys.symbol.hospital') },
  { name: 'pill', label: '药品', res: $r('sys.symbol.drug') },
  { name: 'gamepad-2', label: '娱乐', res: $r('sys.symbol.gamecontroller') },
  { name: 'film', label: '电影', res: $r('sys.symbol.movie') },
  { name: 'dumbbell', label: '健身', res: $r('sys.symbol.dumbbell') },
  { name: 'book-open', label: '书籍', res: $r('sys.symbol.book') },
  { name: 'graduation-cap', label: '教育', res: $r('sys.symbol.graduationcap') },
  { name: 'gift', label: '礼物', res: $r('sys.symbol.gift') },
  { name: 'cat', label: '宠物', res: $r('sys.symbol.pawprint') },
  { name: 'smartphone', label: '话费', res: $r('sys.symbol.phone') },
  { name: 'laptop', label: '电脑', res: $r('sys.symbol.computer') },
  { name: 'shirt', label: '服饰', res: $r('sys.symbol.shirt') },
  { name: 'credit-card', label: '信用卡', res: $r('sys.symbol.creditcard') },
  { name: 'wallet', label: '钱包', res: $r('sys.symbol.wallet') },
  { name: 'circle-ellipsis', label: '其他', res: $r('sys.symbol.doc_text') }
];

/** 待办紧急度（与概况页同口径）：迟到 danger / 明日 warn / 其余 ok */
function urgencyColorOf(date: string, tokens: ThemeTokens): string {
  const a = new Date();
  const t = new Date(`${date}T00:00:00`);
  const days = Math.round((Date.UTC(t.getFullYear(), t.getMonth(), t.getDate())
    - Date.UTC(a.getFullYear(), a.getMonth(), a.getDate())) / 86400000);
  if (days < 0) {
    return tokens.danger;
  }
  if (days <= 1) {
    return tokens.warn;
  }
  return tokens.ok;
}

/** 今天（YYYY-MM-DD，本地时区） */
function todayKey(): string {
  const d = new Date();
  const m = `${d.getMonth() + 1}`.padStart(2, '0');
  const day = `${d.getDate()}`.padStart(2, '0');
  return `${d.getFullYear()}-${m}-${day}`;
}

/** web formatMonthDay：'3月5日' */
function formatMonthDay(date: string): string {
  const parts = date.split('-');
  if (parts.length < 3) {
    return date;
  }
  return `${Number(parts[1])}月${Number(parts[2])}日`;
}

@Component
export struct SettingsScreen {
  /** 订阅全局主题名：切换后本屏立即重绘（不能存 tokens 快照） */
  @StorageLink(THEME_STORAGE_KEY) themeName: string = ThemeManager.get().name;
  /** 三档：dark / light / system */
  @State themeMode: string = ThemeManager.get().themeMode;
  /** 0=账目 1=计划与还款 2=设备 */
  @State section: number = 0;
  @State categories: CategoryNode[] = [];
  @State payments: PaymentMethodItem[] = [];
  @State plans: PlanItem[] = [];
  /** 待处理期次（web plansStore.dueTodos） */
  @State todos: PlanTodoItem[] = [];
  /** 已处理期次（skipped 在前 + confirmed 在后，web 顺序） */
  @State doneTodos: PlanTodoItem[] = [];
  @State errorText: string = '';
  @State loading: boolean = false;
  @State toastText: string = '';
  /** 弹层：'' | cat | pay | merge | plan */
  @State sheetKind: string = '';
  @State sheetOpen: boolean = false;
  @State busy: boolean = false;
  @State formError: string = '';
  // ── 分类表单 ──
  @State railRootId: string = '';
  /** 还款计划卡：「已完成」折叠开关（已结束的计划默认收起） */
  @State endedPlansOpen: boolean = false;
  /** 已处理卡：「显示更多」开关（只显示含本月前 2 月共 3 个月） */
  @State doneMoreOpen: boolean = false;
  /** 待处理卡：「显示更多」开关（只显示含本月后 2 月共 3 个月） */
  @State dueMoreOpen: boolean = false;
  // ── 多服务器（R98 的三槽，登录后要能改，否则换了地址就永远进不去）──
  /** 用户自己维护的候选服务器列表（不是几个空框） */
  @State srvList: string[] = [];
  /**
   * 输入中的实时值（**普通成员，不是 @State**）。
   *
   * 为什么不直接写 `srvList`：`TextInput({ text })` 是**受控**的 ——
   * 一旦 onChange 里改了 @State，组件树重渲染，`text` 又被旧值覆盖，
   * 光标就跳到别的行（表现为「第 2 行输 1，光标跳回第 1 行输 2…」）。
   * 草稿不进状态，输入过程零重渲染；只在测试/保存时合并回 srvList。
   */
  private srvDraft: string[] = [];
  /** 每项的连通状态：'' 未测 / 'ok' / 'bad' */
  @State srvProbe: string[] = [];
  @State srvMsg: string = '';
  @State srvActive: string = '';
  @State srvBusy: boolean = false;
  /** 会话失效（令牌被服务端拒了）：只在设置页显示一行小字 */
  @StorageLink(SESSION_EXPIRED_KEY) sessionExpired: boolean = false;
  @State editingCategoryId: string = '';
  /** 本地数据版本：同步写完后 +1，本屏据此重读（否则停在本页看不到更新） */
  @StorageLink(DATA_VERSION_KEY) @Watch('onDataVersion') dataVersion: number = 0;
  @State formName: string = '';
  @State formIcon: string = '';
  /** '' = 自动；'1'..'16' = 色号（存索引不存色值，换主题整体重排） */
  @State formColor: string = '';
  @State formParent: string = '';
  // ── 支付表单 ──
  @State editingPaymentId: string = '';
  @State formType: string = 'cash';
  @State formBillingDay: string = '1';
  @State formRepaymentDay: string = '20';
  @State formPayIcon: string = '';
  // ── 合并 ──
  @State mergeFromId: string = '';
  @State mergeIntoId: string = '';
  // ── 计划表单 ──
  @State formCategoryId: string = '';
  @State formPaymentId: string = '';
  @State formAmount: string = '';
  @State formPeriods: string = '12';
  @State formFirstDue: string = '';
  @State formAutoPost: boolean = false;
  // ── 设备区 ──
  @State pwdCurrent: string = '';
  @State pwdNew: string = '';
  @State updateChecking: boolean = false;
  @State updateMessage: string = '';
  /** R126 跨月撤销警告（状态驱动，不用 AlertDialog） */
  @State revertWarnOpen: boolean = false;
  @State revertWarnText: string = '';
  private pendingRevertId: string = '';

  /** 同步写完了：重读本页数据 */
  private onDataVersion(): void {
    this.reload();
  }

  aboutToAppear(): void {
    this.loadServers();
    this.reload();
  }

  // ── 数据 ────────────────────────────────────────────────────────────────
  private async reload(): Promise<void> {
    this.loading = true;
    this.errorText = '';
    try {
      /*
       分类 / 支付方式 / 待办全部读**本地**：都是「看」的视图，离线也必须能看，
       而且分类的颜色图标是本地个性化值，只有本地库有正确的。

       计划列表仍走接口：这是「管理视图」（新建/终止计划要联网且需权限），
       本地有 plans 表但展示要算进度，改成纯本地会引入两套进度算法。
       */
      this.categories = await DictionaryDao.categoriesTree();
      if (this.categories.length > 0 && this.railRootId === '') {
        this.railRootId = this.categories[0].id;
      }
      this.payments = await DictionaryDao.paymentsList();
      // 设置页是「计划任务」管理页：要能看见并手动处理**所有**待处理期次，
      // 不做提醒窗口过滤（提醒窗口只用于流水页顶卡/概况页的提醒）。
      this.todos = await PlanDao.pendingTodos();
      this.doneTodos = (await PlanDao.todosByStatus('skipped'))
        .concat(await PlanDao.todosByStatus('confirmed'));

      try {
        const planBody = await Api.plans();
        this.plans = planBody.plans;
      } catch (e) {
        const err = e as ApiError;
        this.plans = [];
        if (err.kind === 'network') {
          // 计划区离线不可用是可接受的（改不了），不打断其它区
          this.errorText = '';
        } else {
          this.errorText = err.message;
        }
      }
      this.srvActive = ServerRouter.current;
    } catch (e) {
      const err = e as ApiError;
      this.errorText = err.message;
    } finally {
      this.loading = false;
    }
  }

  private showToast(text: string): void {
    this.toastText = text;
    setTimeout(() => {
      this.toastText = '';
    }, 2000);
  }

  private tok(): ThemeTokens {
    return this.themeName === 'candy' ? CANDY : CYBER;
  }

  private isCyber(): boolean {
    return this.themeName === 'cyber';
  }

  private async switchTheme(mode: string): Promise<void> {
    this.themeMode = mode;
    if (mode === 'light') {
      await ThemeManager.get().setMode('light');
    } else if (mode === 'system') {
      await ThemeManager.get().setMode('system');
    } else {
      await ThemeManager.get().setMode('dark');
    }
  }

  // ── 分类 ────────────────────────────────────────────────────────────────
  /** 当前 rail 选中的一级分类 */
  private railRoot(): CategoryNode | null {
    for (const r of this.categories) {
      if (r.id === this.railRootId) {
        return r;
      }
    }
    return null;
  }

  private railChildren(): CategoryNode[] {
    const root = this.railRoot();
    return root === null ? [] : root.children;
  }

  /** 正在编辑的是否一级类别（决定颜色选择器 / 归属类别谁出现） */
  private editingRoot(): boolean {
    if (this.editingCategoryId === '') {
      return this.formParent === '';
    }
    for (const r of this.categories) {
      if (r.id === this.editingCategoryId) {
        return r.parentId === null;
      }
      for (const kid of r.children) {
        if (kid.id === this.editingCategoryId) {
          return false;
        }
      }
    }
    return false;
  }

  /** web openCatCreate：新增类别（parent 落到第一个一级 —— 与 web 现状一致） */
  private openCatCreate(): void {
    this.formError = '';
    this.editingCategoryId = '';
    this.formName = '';
    this.formParent = this.categories.length > 0 ? this.categories[0].id : '';
    this.formIcon = '';
    this.formColor = '';
    this.sheetKind = 'cat';
    this.sheetOpen = true;
  }

  /** 新增二级：父级用当前 rail 选中的一级 */
  private openCatCreateChild(): void {
    this.formError = '';
    this.editingCategoryId = '';
    this.formName = '';
    this.formParent = this.railRootId;
    this.formIcon = '';
    this.formColor = '';
    this.sheetKind = 'cat';
    this.sheetOpen = true;
  }

  private openCatEdit(cat: CategoryNode): void {
    this.formError = '';
    this.editingCategoryId = cat.id;
    this.formName = cat.name;
    this.formParent = cat.parentId ?? '';
    this.formIcon = cat.icon;
    this.formColor = cat.color;
    this.sheetKind = 'cat';
    this.sheetOpen = true;
  }

  /**
   * 保存分类的**个性化**（颜色 / 图标）。
   *
   * ⚠ 名称与增删改都是**服务端管理员的权限**（2026-11-03 裁定）：
   *   两个客户端只读名称，只有颜色和图标属于本地个性化 ——
   *   写进本地 `categories` 表，**不回推服务端**。
   *   所以这里不发任何网络请求。
   */
  private async saveCat(): Promise<void> {
    this.formError = '';
    if (this.editingCategoryId === '') {
      this.formError = '分类只能由管理员在服务端添加';
      return;
    }
    this.busy = true;
    try {
      const isRoot = this.editingRoot();
      await Db.get().executeSql(
        'UPDATE categories SET icon = ?, color = ? WHERE id = ?',
        [this.formIcon, isRoot ? this.formColor : '', this.editingCategoryId]
      );
      this.showToast('外观已更新（仅本机）');
      this.sheetOpen = false;
      await this.reload();
    } catch (e) {
      this.formError = (e as Error).message;
    } finally {
      this.busy = false;
    }
  }

  /** 客户端不允许删除分类（管理权限在服务端） */
  private removeCat(cat: CategoryNode): void {
    this.showToast('分类只能由管理员在服务端删除');
  }

  // ── 支付方式 ────────────────────────────────────────────────────────────
  private openPayCreate(): void {
    this.formError = '';
    this.editingPaymentId = '';
    this.formName = '';
    this.formType = 'credit';
    this.formBillingDay = '1';
    this.formRepaymentDay = '20';
    this.formPayIcon = '';
    this.sheetKind = 'pay';
    this.sheetOpen = true;
  }

  private openPayEdit(p: PaymentMethodItem): void {
    this.formError = '';
    this.editingPaymentId = p.id;
    this.formName = p.name;
    this.formType = p.type;
    this.formBillingDay = `${p.billingDay ?? 1}`;
    this.formRepaymentDay = `${p.repaymentDay ?? 20}`;
    this.formPayIcon = p.icon;
    this.sheetKind = 'pay';
    this.sheetOpen = true;
  }

  /**
   * 保存支付方式的**个性化图标**。
   *
   * 与分类同理：名称、账单日、还款日、增删合并都是**服务端管理员权限**，
   * 客户端只读；只有图标属于本地个性化，写本地、不回推。
   */
  private async savePay(): Promise<void> {
    this.formError = '';
    if (this.editingPaymentId === '') {
      this.formError = '支付方式只能由管理员在服务端添加';
      return;
    }
    this.busy = true;
    try {
      await Db.get().executeSql(
        'UPDATE payment_methods SET icon = ? WHERE id = ?',
        [this.formPayIcon, this.editingPaymentId]
      );
      this.showToast('图标已更新（仅本机）');
      this.sheetOpen = false;
      await this.reload();
    } catch (e) {
      this.formError = (e as Error).message;
    } finally {
      this.busy = false;
    }
  }

  private openMerge(p: PaymentMethodItem): void {
    this.formError = '';
    this.mergeFromId = p.id;
    this.mergeIntoId = '';
    for (const x of this.payments) {
      if (x.id !== p.id) {
        this.mergeIntoId = x.id;
        break;
      }
    }
    this.sheetKind = 'merge';
    this.sheetOpen = true;
  }

  private mergeFromName(): string {
    for (const p of this.payments) {
      if (p.id === this.mergeFromId) {
        return p.name;
      }
    }
    return '';
  }

  private async runMerge(): Promise<void> {
    if (this.mergeFromId === '' || this.mergeIntoId === '') {
      return;
    }
    this.busy = true;
    try {
      this.showToast('合并只能由管理员在服务端操作');
      this.busy = false;
      return;
      this.showToast('已合并');
      this.sheetOpen = false;
      await this.reload();
    } catch (e) {
      this.formError = '合并失败';
    } finally {
      this.busy = false;
    }
  }

  private async removePay(p: PaymentMethodItem): Promise<void> {
    try {
      this.showToast('支付方式只能由管理员在服务端删除');
      this.busy = false;
      return;
      this.showToast('支付方式已删除');
      await this.reload();
    } catch (e) {
      this.showToast('该支付方式已有流水引用，请改为停用');
    }
  }

  // ── 计划 ────────────────────────────────────────────────────────────────
  private planTotal(p: PlanItem): number {
    return p.progress.paidCount + p.progress.pendingCount;
  }

  private activePlansCount(): number {
    let n = 0;
    for (const p of this.plans) {
      if (p.state === 'active') {
        n++;
      }
    }
    return n;
  }

  private endedPlansCount(): number {
    let n = 0;
    for (const p of this.plans) {
      if (p.state !== 'active') {
        n++;
      }
    }
    return n;
  }

  private openPlanSheet(): void {
    this.formError = '';
    this.formName = '';
    this.formCategoryId = this.categories.length > 0 ? this.categories[0].id : '';
    this.formPaymentId = '';
    for (const p of this.payments) {
      if (p.isEnabled) {
        this.formPaymentId = p.id;
        break;
      }
    }
    this.formAmount = '';
    this.formPeriods = '12';
    this.formFirstDue = todayKey();
    this.formAutoPost = false;
    this.sheetKind = 'plan';
    this.sheetOpen = true;
  }

  private async savePlan(): Promise<void> {
    this.formError = '';
    if (this.formName.trim() === '' || this.formCategoryId === '' || this.formPaymentId === '') {
      this.formError = '名称、分类、支付方式都要填';
      return;
    }
    const cents = Math.round(Number(this.formAmount) * 100);
    if (!Number.isFinite(cents) || cents <= 0) {
      this.formError = '请填写名称与每期金额';
      return;
    }
    this.busy = true;
    try {
      const req: PlanCreateRequest = {
        name: this.formName.trim(),
        categoryId: this.formCategoryId,
        paymentMethodId: this.formPaymentId,
        source: 'manual',
        amountCents: cents,
        totalAmountCents: 0,
        periods: Number(this.formPeriods),
        firstDueDate: this.formFirstDue,
        remindDaysBefore: 3,
        autoPost: this.formAutoPost,
        note: ''
      };
      // TODO(offline): 计划写操作仍走在线接口，断网时不可用；后续接入 outbox 离线队列。
      await Api.createPlan(req);
      this.showToast('计划已创建');
      this.sheetOpen = false;
      await this.reload();
    } catch (e) {
      this.formError = (e as ApiError).message;
    } finally {
      this.busy = false;
    }
  }

  private async endPlan(p: PlanItem): Promise<void> {
    try {
      // TODO(offline): 计划写操作仍走在线接口，断网时不可用；后续接入 outbox 离线队列。
      await Api.endPlan(p.id);
      this.showToast('计划已终止');
      await this.reload();
    } catch (e) {
      this.reportError((e as ApiError).message);
    }
  }

  /**
   * 操作失败出口。
   * 之前只写 `errorText`，而它是渲染在整个设置滚动区的**最底部**——
   * 在计划卡上点删除失败时，用户什么都看不到，表现为「不报错也不成功」。
   * 现在同时弹 toast（底部居中、2 秒消失，一定在视野内）。
   */
  private reportError(message: string): void {
    this.errorText = message;
    this.showToast(message);
  }

  private async removePlan(p: PlanItem): Promise<void> {
    try {
      // TODO(offline): 计划写操作仍走在线接口，断网时不可用；后续接入 outbox 离线队列。
      await Api.deletePlan(p.id);
      this.showToast('计划已删除');
      await this.reload();
    } catch (e) {
      this.reportError((e as ApiError).message);
    }
  }

  // ── 期次 ────────────────────────────────────────────────────────────────
  private async actTodo(t: PlanTodoItem): Promise<void> {
    try {
      if (t.willAutoPost) {
        await PlanActions.ack(t.id);
        this.showToast('已确认并自动入账');
      } else {
        await PlanActions.confirm(t.id, '');
        this.showToast('已手动入账');
      }
      await this.reload();
    } catch (e) {
      this.reportError((e as ApiError).message);
    }
  }

  /**
   * 「忽略」：别再提醒我（账怎么算看计划类型，与流水页顶卡同一口径）。
   * - 自动入账 → `ackTodo`：只摘提醒，`status` 仍 pending，到期照旧自动入账；
   * - 非自动入账 → `skipTodo`：这一期不提醒也不入账；逾期后会以「逾期」形态重现。
   */
  private async skipTodo(t: PlanTodoItem): Promise<void> {
    try {
      if (t.willAutoPost) {
        await PlanActions.ack(t.id);
        this.showToast('已忽略提醒，到期自动入账');
      } else {
        await PlanActions.skip(t.id);
        this.showToast('已忽略本期，不会入账');
      }
      await this.reload();
    } catch (e) {
      this.reportError((e as ApiError).message);
    }
  }

  /** 撤销入账 / 恢复跳过；R126：撤销跨月入账先警告（不阻止） */
  private restoreOrRevert(t: PlanTodoItem): void {
    if (t.status !== 'skipped') {
      const crossMonth = t.expenseMonth !== undefined && t.expenseMonth !== ''
        && t.expenseMonth !== todayKey().substring(0, 7);
      if (crossMonth) {
        this.revertWarnText = `这笔 ${formatYuan(t.amountCents)} 记在 ${t.expenseMonth}，撤销后 ${t.expenseMonth} 的报表会跟着变。`;
        this.pendingRevertId = t.id;
        this.revertWarnOpen = true;
        return;
      }
      this.doRevert(t.id);
    } else {
      this.doRestore(t.id);
    }
  }

  private async doRevert(id: string): Promise<void> {
    try {
      await PlanActions.revert(id);
      this.showToast('已撤销入账');
      await this.reload();
    } catch (e) {
      this.reportError((e as ApiError).message);
    }
  }

  private async doRestore(id: string): Promise<void> {
    try {
      await PlanActions.restore(id);
      this.showToast('已恢复为待处理');
      await this.reload();
    } catch (e) {
      this.reportError((e as ApiError).message);
    }
  }

  // ── 设备区 ──────────────────────────────────────────────────────────────
  private async changePassword(): Promise<void> {
    if (this.pwdNew.length < 8) {
      this.showToast('新口令至少 8 位');
      return;
    }
    try {
      const res = await Api.changePassword(this.pwdCurrent, this.pwdNew);
      this.pwdCurrent = '';
      this.pwdNew = '';
      this.showToast(res.message !== '' ? res.message : '口令已修改');
    } catch (e) {
      this.showToast('修改失败：当前口令不对？');
    }
  }

  /**
   * 检查更新（对齐 suenmusic）。
   *
   * 服务端从 GitHub Releases 把产物拉到本地缓存，客户端只问「有没有比我新的」，
   * 有新版本就把**带文件名后缀的下载直链**交给系统浏览器 —— 应用内不做静默安装
   *（HAP 是未签名产物，得用户自己侧载）。
   */
  private async checkUpdate(): Promise<void> {
    if (this.updateChecking) {
      return;
    }
    this.updateChecking = true;
    this.updateMessage = '检查中…';
    try {
      const vName = this.selfVersionName();
      const vCode = this.selfVersionCode();
      let r = await Api.checkUpdate('harmony', vName, vCode, true);
      if ((!r.available || r.latest === null) && r.preparing === true) {
        const verLabel = (r.latestVersion !== undefined && r.latestVersion !== null && r.latestVersion !== '')
          ? r.latestVersion
          : '新版本';
        for (let i = 0; i < 3; i++) {
          this.updateMessage = `发现新版本 ${verLabel}，服务端正在准备安装包…`;
          await new Promise<void>((resolve) => setTimeout(resolve, 3000));
          r = await Api.checkUpdate('harmony', vName, vCode, false);
          if (r.available && r.latest !== null) {
            break;
          }
          if (r.preparing !== true) {
            break;
          }
        }
      }
      if (!r.available || r.latest === null) {
        if (r.preparing === true) {
          const verLabel = (r.latestVersion !== undefined && r.latestVersion !== null && r.latestVersion !== '')
            ? r.latestVersion
            : '新版本';
          this.updateMessage = `发现新版本 ${verLabel}，服务端仍在后台下载，请稍后再点一次`;
        } else {
          this.updateMessage = `已是最新版本（v${vName}）`;
        }
        return;
      }
      const latest = r.latest;
      const ver = latest.versionName;
      this.updateMessage = `发现新版本 ${ver}，正在打开下载…`;
      // 必须把 fileName 拼进路径：浏览器/侧签工具靠 URL 后缀认安装包类型
      const base = ServerRouter.current !== '' ? ServerRouter.current : ServerConfig.get().baseUrl;
      const url = `${base}${r.downloadPath}/${encodeURIComponent(latest.fileName)}`
        + `?platform=harmony&token=${encodeURIComponent(r.downloadToken)}`;
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await ctx.startAbility({ action: 'ohos.want.action.viewData', uri: url });
      this.updateMessage = `新版本 ${ver}：已交给浏览器下载，装好后自行侧载安装`;
    } catch (e) {
      this.updateMessage = (e as ApiError).message;
    } finally {
      this.updateChecking = false;
    }
  }

  /** 当前 App 的版本名（来自打包时注入的 app.json5） */
  private selfVersionName(): string {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionName;
    } catch (e) {
      return '1.0.0';
    }
  }

  private selfVersionCode(): number {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionCode;
    } catch (e) {
      return 0;
    }
  }

  // ── 弹层标题 ────────────────────────────────────────────────────────────
  private sheetTitle(): string {
    if (this.sheetKind === 'cat') {
      return this.editingCategoryId === '' ? '新增分类' : '编辑分类';
    }
    if (this.sheetKind === 'pay') {
      return this.editingPaymentId === '' ? '新增支付方式' : '编辑支付方式';
    }
    if (this.sheetKind === 'merge') {
      return '合并支付方式';
    }
    return '新建计划';
  }

  // ══ UI ═════════════════════════════════════════════════════════════════
  /** 从 ServerConfig 读出三个槽（已填的地址 + 当前生效地址） */
  private loadServers(): void {
    this.srvList = ServerConfig.get().allServers.slice();
    this.srvActive = ServerConfig.get().baseUrl;
    this.srvProbe = [];
    for (let i = 0; i < this.srvList.length; i++) {
      this.srvProbe.push('');
    }
    this.srvMsg = '';
  }

  /** 第 i 行当前的真实值（草稿优先，没编辑过就用状态里的值） */
  private srvValueAt(i: number): string {
    const draft = i < this.srvDraft.length ? this.srvDraft[i] : undefined;
    if (draft !== undefined) {
      return draft;
    }
    return i < this.srvList.length ? this.srvList[i] : '';
  }

  /** 三个槽派生出的有效地址（草稿优先） */
  private srvFilled(): string[] {
    const out: string[] = [];
    for (let i = 0; i < this.srvList.length; i++) {
      const v = this.srvValueAt(i).trim();
      if (v !== '') {
        out.push(v);
      }
    }
    return out;
  }

  /** 把草稿合并回状态（测试 / 保存 / 增删之前调用） */
  private commitSrvDraft(): void {
    for (let i = 0; i < this.srvList.length; i++) {
      this.srvList[i] = this.srvValueAt(i);
    }
    this.srvDraft = [];
  }

  /** 追加一条空候选（用户点「添加服务器」） */
  private addServer(): void {
    this.commitSrvDraft();
    this.srvList.push('');
    this.srvProbe.push('');
    this.srvMsg = '';
  }

  /** 删除第 i 条候选 */
  private removeServer(i: number): void {
    this.commitSrvDraft();
    if (i < this.srvList.length) {
      this.srvList.splice(i, 1);
      this.srvProbe.splice(i, 1);
      this.srvMsg = '';
    }
  }

  /** 逐槽探活 */
  private async testServers(): Promise<void> {
    if (this.srvBusy) {
      return;
    }
    this.srvBusy = true;
    try {
      const states: string[] = [];
      let okCount = 0;
      this.commitSrvDraft();
      this.srvMsg = '正在测试…';
      for (let i = 0; i < this.srvList.length; i++) {
        const url = this.srvList[i].trim();
        if (url === '') {
          states.push('');
          continue;
        }
        try {
          const r: ProbeResult = await ServerRouter.probe(url);
          states.push(r.ok ? 'ok' : 'bad');
          if (r.ok) {
            okCount += 1;
          }
        } catch (e) {
          states.push('bad');
        }
      }
      this.srvProbe = states;
      this.srvMsg = okCount > 0 ? `${okCount} 个地址可用` : '所有地址都连不上';
    } finally {
      this.srvBusy = false;
    }
  }

  /** 保存候选列表并按顺序选出当前可用地址 */
  private async saveServers(): Promise<void> {
    if (this.srvBusy) {
      return;
    }
    this.commitSrvDraft();
    const raw = this.srvFilled();
    if (raw.length === 0) {
      this.srvMsg = '至少填一个地址';
      return;
    }
    this.srvBusy = true;
    try {
      // 与 suenmusic 的模型一致：候选列表指向**同一套后端**（同 DB / 同 JWT），
      // 换路径不需要重新登录，所以这里只落库，不清 token。
      await ServerConfig.get().setServers(raw, raw[0]);
      const saved = ServerConfig.get().allServers.slice();
      this.srvList = saved;
      this.srvActive = ServerConfig.get().baseUrl;
      this.srvProbe = [];
      for (let i = 0; i < saved.length; i++) {
        this.srvProbe.push('');
      }
      // 清掉旧选路缓存与冷却，立即按新列表顺序探活，把「生效」标签切到实际可达的地址
      ServerRouter.reset();
      this.srvMsg = '已保存，正在选路…';
      const chosen: string = await ServerRouter.choose(saved);
      if (chosen !== '') {
        this.srvActive = chosen;
        const probes: string[] = [];
        let hit = false;
        for (let i = 0; i < saved.length; i++) {
          if (saved[i] === chosen) {
            probes.push('ok');
            hit = true;
          } else {
            probes.push(hit ? '' : 'bad');
          }
        }
        this.srvProbe = probes;
        this.srvMsg = chosen === saved[0] ? '已保存' : '已保存，已自动切至可用地址';
      } else {
        this.srvActive = ServerConfig.get().baseUrl;
        const probes: string[] = [];
        for (let i = 0; i < saved.length; i++) {
          probes.push('bad');
        }
        this.srvProbe = probes;
        this.srvMsg = '已保存（当前均不可达，联网后自动切换）';
      }
    } finally {
      this.srvBusy = false;
    }
  }

  /** 服务器地址单槽（连通点 + 输入框） */
  @Builder
  serverSlot($$: SrvSlot) {
    Row({ space: 8 }) {
      // 连通指示：未测=空心，可用=accent，不可用=danger
      Row()
        .width(7)
        .height(7)
        .borderRadius(4)
        .backgroundColor($$.state === 'ok'
          ? this.tok().ok
          : ($$.state === 'bad' ? this.tok().danger : this.tok().line))
      TextInput({ text: $$.value, placeholder: 'http://主机:端口' })
        .fontSize(11.5)
        .fontFamily(fontMonoOf())
        .layoutWeight(1)
        .height(34)
        .backgroundColor(this.isCyber() ? this.tok().surface3 : this.tok().surface2)
        .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rSm))
        .border({ width: fieldBorderWOf(1, this.isCyber()), color: this.tok().line })
        .fontColor(fieldTextColor(this.tok().ink, this.isCyber()))
        .placeholderColor(fieldHintColor(this.tok().ink3, this.tok().ink2, this.isCyber()))
        .onChange((v: string) => {
          // 只写草稿：写 @State 会让 TextInput 被重置、光标跳走
          this.srvDraft[$$.index] = v;
        })
      if (normalizeServerUrl($$.value) !== '' && normalizeServerUrl($$.value) === this.srvActive) {
        Text('生效')
          .fontSize(9)
          .fontColor(this.tok().accent)
      }
      Text('×')
        .fontSize(14)
        .fontColor(this.tok().ink3)
        .width(26)
        .height(26)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.removeServer($$.index);
        })
    }
    .width('100%')
    .margin({ bottom: 8 })
  }

  /** 当前左栏选中一级分类的颜色（二级分类继承它） */
  private parentColor(): string {
    for (const root of this.categories) {
      if (root.id === this.railRootId) {
        return categoryColorOf(root.name, root.color);
      }
    }
    return categoryColorOf('', '');
  }

  build() {
    // ⚠ 必须给 Stack 显式尺寸：否则 Scroll 的 height('100%') 没有参照，
    //   内容短的 tab（设备区）会被 Alignment.Bottom 推向底部居中，切 tab 就来回跳。
    Stack({ alignContent: Alignment.TopStart }) {
      // Scroll 必须放在一个「高度确定」的容器里（layoutWeight 撑满）：
      // 直接把 Scroll 当 Stack 子节点时，内容比视口短会被居中（设备区就是这样跳的）
      Column() {
      Scroll() {
        Column({ space: 12 }) {
          this.settingsTabs()
          if (this.section === 0) {
            this.catCard()
            this.payCard()
          } else if (this.section === 1) {
            this.plansCard()
            if (this.doneTodos.length > 0) {
              this.doneCard()
            }
            this.dueCard()
          } else {
            this.themeCard()
            this.serverCard()
            this.passwordCard()
            this.updateCard()
          }
          if (this.errorText !== '') {
            Text(this.errorText)
              .fontSize(11)
              .fontColor(this.tok().danger)
              .width('100%')
              .textAlign(TextAlign.Center)
          }
          if (this.loading) {
            Text('加载中…')
              .fontSize(10.5)
              .fontColor(this.tok().ink2)
              .width('100%')
              .textAlign(TextAlign.Center)
          }
        }
        .width('100%')
        // 内容比视口短时（设备区），Scroll 会把内容列垂直居中 → 切 tab 整屏跳动。
        // 给一个「至少占满视口」的下限，内容就永远从顶部开始。
        .constraintSize({ minHeight: '100%' })
        .justifyContent(FlexAlign.Start)
        .alignItems(HorizontalAlign.Start)
        .padding({ bottom: 8 })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      }
      .width('100%')
      .height('100%')

      // 浮层兜底容器：撑满高度 + 底对齐，替代原来 Stack 的 Alignment.Bottom
      // （Bottom 对齐会把「设备」这种内容短的 tab 整屏推到底部居中，切 tab 就跳）
      Column() {
      // 轻提示（web .toast）：底部居中、2 秒消失
      if (this.toastText !== '') {
        Text(this.toastText)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.tok().bg)
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          .backgroundColor(this.tok().ink)
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
          .border({ width: 2, color: this.tok().line2 })
          .shadow(parseShadow('4px 4px 0 rgba(0,0,0,0.18)') as ShadowOptions)
          .margin({ bottom: 26 })
      }

      // R126 跨月撤销警告（状态驱动弹层）
      if (this.revertWarnOpen) {
        Column({ space: 10 }) {
          Text('撤销跨月入账')
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.tok().ink)
          Text(this.revertWarnText)
            .fontSize(11)
            .fontColor(this.tok().ink2)
          Row({ space: 8 }) {
            Button('再想想')
              .fontSize(11)
              .height(32)
              .layoutWeight(1)
              .backgroundColor(this.tok().surface2)
              .fontColor(this.tok().ink2)
              .onClick(() => {
                this.revertWarnOpen = false;
              })
            Button('仍然撤销')
              .fontSize(11)
              .height(32)
              .layoutWeight(1)
              .backgroundColor(this.tok().danger)
              .fontColor('#FFFFFF')
              .onClick(() => {
                this.revertWarnOpen = false;
                this.doRevert(this.pendingRevertId);
              })
          }
          .width('100%')
        }
        .width('86%')
        .padding(14)
        .backgroundColor(this.tok().surface)
        .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
        .border({ width: 2, color: this.tok().danger })
        .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
      }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.End)
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.sheetOpen, this.settingsSheet(), {
      height: SheetSize.LARGE,
      radius: this.isCyber() ? LengthMetrics.vp(0) : LengthMetrics.vp(22),
      dragBar: true,
      // 和记账抽屉一致：不要系统关闭按钮（它压住内容右上角，会盖到表单第一行）
      showClose: false,
      backgroundColor: this.tok().bg
    })
  }

  /** 分区页签（web .settings-tabs / .stab：下划线式） */
  @Builder
  settingsTabs() {
    Row({ space: 4 }) {
      this.stab('账目', 0)
      this.stab('计划与还款', 1)
      this.stab('设备', 2)
    }
    .width('100%')
    .border({ width: { bottom: 1 }, color: this.tok().line })
  }

  @Builder
  stab(label: string, value: number) {
    Text(label)
      .fontSize(11.5)
      .fontWeight(FontWeight.Bold)
      .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
      .fontColor(this.section === value ? this.tok().ink : this.tok().ink3)
      .padding({ left: 10, right: 10, top: 7, bottom: 4 })
      .border({
        width: { bottom: 3 },
        color: this.section === value ? this.tok().accent : Color.Transparent
      })
      .onClick(() => {
        this.section = value;
      })
  }

  /** 悬浮圆图标（web .orb） */
  @Builder
  orb(tone: string, icon: Resource) {
    Stack() {
      SymbolGlyph(icon)
        .fontSize(16)
        .fontColor([this.isCyber() ? this.tok().accent : '#1E293B'])
    }
    .width(34)
    .height(34)
    .borderRadius(this.isCyber() ? 1 : 17)
    .backgroundColor(this.isCyber() ? Color.Transparent : tone)
    .border({
      width: this.isCyber() ? 1 : 2,
      color: this.isCyber() ? this.tok().accent : this.tok().line2
    })
    .shadow(this.isCyber()
      ? { radius: 10, offsetX: 0, offsetY: -2, color: 'rgba(0,255,136,0.4)' } as ShadowOptions
      : parseShadow(`2px 2px 0 ${this.tok().line2}`) as ShadowOptions)
  }

  /** 卡片标题（web .card-h：orb + card-t + 右侧动作） */
  @Builder
  cardHead(title: string, hasOrb: boolean, orbTone: string, orbIcon: Resource) {
    Row({ space: 10 }) {
      if (hasOrb) {
        this.orb(orbTone, orbIcon)
      }
      Text(title)
        .fontSize(this.isCyber() ? 12.5 : 15)
        .fontWeight(FontWeight.Bold)
        .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
        .letterSpacing(this.isCyber() ? 1.25 : 0)
        .fontColor(this.tok().ink)
        .layoutWeight(1)
    }
    .width('100%')
    .margin({ bottom: 13 })
  }

  /** 空态（web .empty） */
  @Builder
  emptyState(icon: Resource, text: string) {
    Column({ space: 8 }) {
      SymbolGlyph(icon)
        .fontSize(18)
        .fontColor([this.tok().ink3])
      Text(text)
        .fontSize(12)
        .fontColor(this.tok().ink3)
    }
    .width('100%')
    .padding({ top: 34, bottom: 34, left: 10, right: 10 })
    .alignItems(HorizontalAlign.Center)
  }

  /** 小按钮（web .btn--sm）：默认变体 */
  @Builder
  smBtn(label: string) {
    Text(label)
      .fontSize(this.isCyber() ? 10 : 11.5)
      .fontWeight(FontWeight.Bold)
      .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
      .fontColor(this.isCyber() ? this.tok().accent : this.tok().ink)
      .padding({ left: 11, right: 11, top: 4, bottom: 4 })
      .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
      .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
      .border({
        width: this.tok().borderW,
        color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line2
      })
      .shadow(this.isCyber()
        ? { radius: 0, offsetX: 0, offsetY: 0, color: Color.Transparent } as ShadowOptions
        : parseShadow('3px 3px 0 #1E293B') as ShadowOptions)
  }

  /** 幽灵小按钮（web .btn--ghost.btn--sm） */
  @Builder
  ghostSmBtn(label: string) {
    Text(label)
      .fontSize(11.5)
      .fontWeight(FontWeight.Bold)
      .fontColor(this.tok().ink2)
      .padding({ left: 11, right: 11, top: 4, bottom: 4 })
  }

  /** 图标圆按钮（web .icon-btn：38px 胶囊） */
  @Builder
  iconBtn(icon: Resource) {
    Stack() {
      SymbolGlyph(icon)
        .fontSize(15)
        .fontColor([this.tok().ink2])
    }
    .width(34)
    .height(34)
    .borderRadius(this.isCyber() ? 1 : 17)
    .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
    .border({
      width: this.tok().borderW,
      color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line
    })
  }

  /** 药丸标签（web .tag） */
  @Builder
  tag(text: string, tone: string) {
    Text(text)
      .fontSize(10)
      .fontWeight(FontWeight.Medium)
      .fontFamily(fontMonoOf())
      .fontColor(tone === 'accent' ? this.tok().accent
        : (tone === 'warn' ? this.tok().warn : this.tok().ink2))
      .padding({ left: 8, right: 8, top: 2, bottom: 2 })
      .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
      .border({
        width: 1,
        style: tone === 'dash' ? BorderStyle.Dashed : BorderStyle.Solid,
        color: tone === 'accent' ? this.tok().accent
          : (tone === 'warn' ? this.tok().warn : this.tok().line)
      })
      .backgroundColor(tone === '' || tone === 'dash' ? this.tok().surface2 : Color.Transparent)
  }

  // ── 账目区 ──────────────────────────────────────────────────────────────
  /** 分类管理卡（web cat-admin 移动端：rail 横排换行 + 子类列表） */
  @Builder
  catCard() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        this.orb(this.tok().accent, $r('sys.symbol.label'))
        Text('分类管理')
          .fontSize(this.isCyber() ? 12.5 : 15)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .letterSpacing(this.isCyber() ? 1.25 : 0)
          .fontColor(this.tok().ink)
          .layoutWeight(1)
        Text('新增类别')
          .fontSize(this.isCyber() ? 10 : 11.5)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .fontColor(this.isCyber() ? this.tok().accent : this.tok().ink)
          .padding({ left: 11, right: 11, top: 4, bottom: 4 })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
          .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
          .border({
            width: this.tok().borderW,
            color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line2
          })
          .onClick(() => {
            // 客户端不承载分类新增（服务端管理员权限）
            this.showToast('分类只能由管理员在服务端添加');
          })
      }
      .width('100%')
      .margin({ bottom: 3 })

      // 左侧一级导航（移动端：横排换行）
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.px(4), cross: LengthMetrics.px(4) } }) {
        ForEach(this.categories, (root: CategoryNode) => {
          Row({ space: 8 }) {
            CatIconView({
              catName: root.name,
              iconSize: 18,
              color: categoryColorOf(root.name, root.color)
            })
            Text(root.name)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.railRootId === root.id ? this.tok().ink : this.tok().ink2)
              .maxLines(1)
            Text(`${root.children.length}`)
              .fontSize(10)
              .fontFamily(fontMonoOf())
              .fontColor(this.tok().ink3)
          }
          .padding({ left: 9, right: 9, top: 7, bottom: 7 })
          .borderRadius(this.isCyber() ? 1 : 9)
          .backgroundColor(this.railRootId === root.id ? this.tok().surface2 : Color.Transparent)
          .border({
            width: this.railRootId === root.id ? this.tok().borderW : 2,
            color: this.railRootId === root.id
              ? (this.isCyber() ? this.tok().accent : this.tok().line2)
              : Color.Transparent
          })
          .onClick(() => {
            this.railRootId = root.id;
          })
        }, (root: CategoryNode) => root.id)
      }
      .width('100%')

      // 右侧：当前一级下的二级分类（split 头 + 列表）
      Column({ space: 8 }) {
        Row({ space: 10 }) {
          Text(this.railRootName() !== '' ? `${this.railRootName()} · 分类` : '分类')
            .fontSize(10.5)
            .fontFamily(fontMonoOf())
            .fontColor(this.tok().ink3)
            .layoutWeight(1)
          Text('新增分类')
            .fontSize(11.5)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.tok().ink3)
            .onClick(() => {
              this.showToast('分类只能由管理员在服务端添加');
            })
          Text('编辑类别')
            .fontSize(11.5)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.tok().ink2)
            .onClick(() => {
              const root = this.railRoot();
              if (root !== null) {
                this.openCatEdit(root);
              }
            })
          Text('删除')
            .fontSize(11.5)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.tok().ink2)
            .onClick(() => {
              const root = this.railRoot();
              if (root !== null) {
                this.removeCat(root);
              }
            })
        }
        .width('100%')

        if (this.railChildren().length === 0) {
          this.emptyState($r('sys.symbol.label'), '这个一级分类下还没有二级分类')
        } else {
          ForEach(this.railChildren(), (kid: CategoryNode) => {
            Row({ space: 8 }) {
              // 二级分类的**颜色跟随一级**（Web PCatIcon 的 colorName = 父分类名），
              // 图标本身仍按二级自己的名字解析
              CatIconView({
                catName: kid.name,
                iconSize: 26,
                color: this.parentColor()
              })
              Column({ space: 2 }) {
                Row({ space: 6 }) {
                  Text(kid.name)
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.tok().ink)
                    .maxLines(1)
                  if (!kid.isEnabled) {
                    this.tag('已停用', 'warn')
                  }
                }
                Text(`${kid.expenseCount} 笔引用`)
                  .fontSize(10.5)
                  .fontColor(this.tok().ink3)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Stack() {
                SymbolGlyph($r('sys.symbol.square_and_pencil'))
                  .fontSize(14)
                  .fontColor([this.tok().ink2])
              }
              .width(34)
              .height(34)
              .borderRadius(this.isCyber() ? 1 : 17)
              .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
              .border({
                width: this.tok().borderW,
                color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line
              })
              .onClick(() => {
                this.openCatEdit(kid);
              })
              Stack() {
                SymbolGlyph($r('sys.symbol.trash'))
                  .fontSize(14)
                  .fontColor([this.tok().ink2])
              }
              .width(34)
              .height(34)
              .borderRadius(this.isCyber() ? 1 : 17)
              .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
              .border({
                width: this.tok().borderW,
                color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line
              })
              .onClick(() => {
                this.removeCat(kid);
              })
            }
            .width('100%')
            .padding({ left: 10, right: 10, top: 8, bottom: 8 })
            .borderRadius(this.isCyber() ? 1 : 10)
            .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
            .border({ width: 1, color: this.tok().line })
          }, (kid: CategoryNode) => kid.id)
        }

        Text('分类与支付方式均为软删除：已有流水引用时拒绝删除，只能停用。')
          .fontSize(11)
          .fontColor(this.tok().ink3)
          .lineHeight(18)
          .width('100%')
          .margin({ top: 2 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.tok().surface)
    .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
    .border({ width: this.tok().borderW, color: this.tok().line })
    .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
  }

  /** rail 一级分类名（builder 内避免可空链） */
  private railRootName(): string {
    const root = this.railRoot();
    return root === null ? '' : root.name;
  }

  /** 支付方式卡（web set-row） */
  @Builder
  payCard() {
    Column() {
      Row({ space: 10 }) {
        this.orb(this.tok().sky, $r('sys.symbol.creditcard'))
        Text('支付方式')
          .fontSize(this.isCyber() ? 12.5 : 15)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .letterSpacing(this.isCyber() ? 1.25 : 0)
          .fontColor(this.tok().ink)
          .layoutWeight(1)
        Text('新增')
          .fontSize(this.isCyber() ? 10 : 11.5)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .fontColor(this.isCyber() ? this.tok().accent : this.tok().ink)
          .padding({ left: 11, right: 11, top: 4, bottom: 4 })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
          .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
          .border({
            width: this.tok().borderW,
            color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line2
          })
          .onClick(() => {
            // 客户端不承载支付方式新增（服务端管理员权限）
            this.showToast('支付方式只能由管理员在服务端添加');
          })
      }
      .width('100%')
      .margin({ bottom: 13 })

      if (this.payments.length === 0) {
        this.emptyState($r('sys.symbol.wallet'), '还没有支付方式')
      } else {
        ForEach(this.payments, (p: PaymentMethodItem, idx: number) => {
          Row({ space: 12 }) {
            Stack() {
              PayIconView({
                payName: p.name,
                payIcon: p.icon,
                iconSize: 18,
                colorOverride: ''
              })
            }
            .width(32)
            .height(32)
            .borderRadius(this.isCyber() ? 1 : 9)
            .backgroundColor(this.tok().surface2)
            .border({ width: 1, color: this.tok().line })

            Column({ space: 2 }) {
              Text(p.name)
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.tok().ink)
                .maxLines(1)
              if (p.type === 'credit') {
                Text(`${p.billingDay ?? 1} 日账单 · ${p.repaymentDay ?? 20} 日还款`)
                  .fontSize(10.5)
                  .fontColor(this.tok().ink3)
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text('合并')
              .fontSize(11.5)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.tok().ink2)
              .onClick(() => {
                this.openMerge(p);
              })
            Stack() {
              SymbolGlyph($r('sys.symbol.square_and_pencil'))
                .fontSize(14)
                .fontColor([this.tok().ink2])
            }
            .width(34)
            .height(34)
            .borderRadius(this.isCyber() ? 1 : 17)
            .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
            .border({
              width: this.tok().borderW,
              color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line
            })
            .onClick(() => {
              this.openPayEdit(p);
            })
            Stack() {
              SymbolGlyph($r('sys.symbol.trash'))
                .fontSize(14)
                .fontColor([this.tok().ink2])
            }
            .width(34)
            .height(34)
            .borderRadius(this.isCyber() ? 1 : 17)
            .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
            .border({
              width: this.tok().borderW,
              color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line
            })
            .onClick(() => {
              this.removePay(p);
            })
          }
          .width('100%')
          .padding({ top: 11, bottom: 11 })
          .border(idx < this.payments.length - 1
            ? { width: { bottom: 1 }, color: this.tok().line }
            : { width: 0 })
        }, (p: PaymentMethodItem) => p.id)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.tok().surface)
    .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
    .border({ width: this.tok().borderW, color: this.tok().line })
    .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
  }

  // ── 计划区 ──────────────────────────────────────────────────────────────
  /** 还款计划卡 */
  /** 单条待处理期次行 */
  @Builder
  dueRow($$: DueRowModel) {
    Row({ space: 12 }) {
      Row()
        .width(4)
        .height(24)
        .borderRadius(2)
        .backgroundColor(urgencyColorOf($$.todo.repaymentDate, this.tok()))
      Column({ space: 2 }) {
        Text(`${$$.todo.periodSeq}期 · ${$$.todo.planName}`)
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.tok().ink)
          .maxLines(1)
        Text(`${formatMonthDay($$.todo.repaymentDate)} · ${formatYuan($$.todo.amountCents)}`)
          .fontSize(10.5)
          .fontColor(this.tok().ink3)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text($$.todo.willAutoPost ? '确认' : '入账')
        .fontSize(11.5)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.isCyber() ? '#04170d' : this.tok().accentInk)
        .padding({ left: 11, right: 11, top: 4, bottom: 4 })
        .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
        .backgroundColor(this.tok().accent)
        .onClick(() => {
          this.actTodo($$.todo);
        })

      // 「更多」里只有一个「忽略本期」→ 直接做成按钮（用户 2026-10-29 裁决）
      // 逾期不给忽略：已经拖过一次了，再给忽略等于无限延期（与流水页顶卡同一规则）
      if (!this.isTodoOverdue($$.todo)) {
        Text('忽略')
          .fontSize(11)
          .fontFamily(fontMonoOf())
          .fontColor(this.tok().ink3)
          .padding({ left: 9, right: 9, top: 4, bottom: 4 })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
          .border({ width: 1, color: this.tok().line })
          .onClick(() => {
            this.skipTodo($$.todo);
          })
      }
    }
    .width('100%')
    .padding({ top: 11, bottom: 11 })
    .border($$.isLast === false
      ? { width: { bottom: 1 }, color: this.tok().line }
      : { width: 0 })
  }

  /** 单条计划行（进行中与已完成共用） */
  @Builder
  planRow($$: PlanRowModel) {
      Row({ space: 12 }) {
        Stack() {
          CatIconView({
            catName: $$.plan.categoryName !== undefined ? $$.plan.categoryName : $$.plan.name,
            iconSize: 18,
            color: categoryColorOf($$.plan.categoryName !== undefined ? $$.plan.categoryName : $$.plan.name, '')
          })
        }
        .width(26)
        .height(26)
        .borderRadius(this.isCyber() ? 1 : 9)
        .backgroundColor(Color.Transparent)

        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text($$.plan.name)
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.tok().ink)
              .maxLines(1)
            if ($$.plan.state !== 'active') {
              this.tag('已结束', 'dash')
            } else if ($$.plan.autoPost) {
              this.tag('自动', 'accent')
            }
          }
          Text(this.planSeqText($$.plan))
            .fontSize(10.5)
            .fontColor(this.tok().ink3)
          // 进度刻度：最多 12 段（360 期逐期画只会变一片灰点）
          Row({ space: 2 }) {
            ForEach(this.planTicks($$.plan), (filled: boolean, tIdx: number) => {
              Row()
                .layoutWeight(1)
                .height(4)
                .borderRadius(2)
                .backgroundColor(filled ? this.tok().accent : this.tok().surface3)
            }, (filled: boolean, tIdx: number) => `${$$.plan.id}-${tIdx}`)
          }
          .width('100%')
          .margin({ top: 4 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        // more-menu：危险动作（终止/删除）收进「更多」
        Text('更多')
          .fontSize(11)
          .fontFamily(fontMonoOf())
          .fontColor(this.tok().ink3)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rSm))
          .border({ width: 1, color: this.tok().line })
          .bindMenu([
            {
              value: $$.plan.state === 'active' ? '终止计划' : '已结束',
              action: () => {
                if ($$.plan.state === 'active') {
                  this.endPlan($$.plan);
                }
              }
            },
            {
              value: '删除计划',
              action: () => {
                this.removePlan($$.plan);
              }
            }
          ])
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .padding({ top: 11, bottom: 11 })
      .border($$.isLast === false
        ? { width: { bottom: 1 }, color: this.tok().line }
        : { width: 0 })
  }

  // ── 计划与期次的可见范围（用户 2026-10-29 裁决）────────────────────────
  //
  // · 还款计划卡：计划本身没有日期属性，不按月份折叠；
  //   但**已结束**的计划收进「已完成」按钮里，默认收起。
  // · 已处理/已忽略卡：只显示 **含本月的前 2 月共 3 个月**，其余进「显示更多」。
  // · 待处理期次卡：只显示 **含本月的后 2 月共 3 个月**，其余进「显示更多」；
  //   **逾期期次永远置顶**，且不受窗口限制。

  /** 本月 + offset 的 'YYYY-MM' */
  private monthKeyOffset(offset: number): string {
    const base = todayKey();
    const y = Number(base.substring(0, 4));
    const m = Number(base.substring(5, 7));
    const total = y * 12 + (m - 1) + offset;
    const ny = Math.floor(total / 12);
    const nm = total % 12 + 1;
    return `${ny}-${nm < 10 ? '0' + nm : String(nm)}`;
  }

  /** 进行中的计划 */
  private activePlans(): PlanItem[] {
    const out: PlanItem[] = [];
    for (const p of this.plans) {
      if (p.state === 'active') {
        out.push(p);
      }
    }
    return out;
  }

  /** 已结束的计划（收进「已完成」） */
  private endedPlans(): PlanItem[] {
    const out: PlanItem[] = [];
    for (const p of this.plans) {
      if (p.state !== 'active') {
        out.push(p);
      }
    }
    return out;
  }

  /** 已处理：窗口内（本月-2 ~ 本月） */
  private doneVisible(): PlanTodoItem[] {
    const lo = this.monthKeyOffset(-2);
    const hi = this.monthKeyOffset(0);
    const out: PlanTodoItem[] = [];
    for (const t of this.doneTodos) {
      const m = t.repaymentDate.substring(0, 7);
      if (m >= lo && m <= hi) {
        out.push(t);
      }
    }
    return out;
  }

  /** 已处理：窗口外（进「显示更多」） */
  private doneHidden(): PlanTodoItem[] {
    const lo = this.monthKeyOffset(-2);
    const hi = this.monthKeyOffset(0);
    const out: PlanTodoItem[] = [];
    for (const t of this.doneTodos) {
      const m = t.repaymentDate.substring(0, 7);
      if (!(m >= lo && m <= hi)) {
        out.push(t);
      }
    }
    return out;
  }

  /**
   * 「已处理」列表的日期：**实际入账日**（postedDate），没有才回退还款日。
   * 用户 2026-10-29：「设置页的计划页按实际付款日期显示」。
   */
  private doneDateOf(t: PlanTodoItem): string {
    return t.postedDate !== undefined && t.postedDate !== null && t.postedDate !== ''
      ? t.postedDate
      : t.repaymentDate;
  }

  /** 该期次是否已逾期 */
  private isTodoOverdue(t: PlanTodoItem): boolean {
    return t.repaymentDate < todayKey();
  }

  /** 待处理：逾期期次（永远置顶，不受窗口限制） */
  private dueOverdue(): PlanTodoItem[] {
    const today = todayKey();
    const out: PlanTodoItem[] = [];
    for (const t of this.todos) {
      if (t.repaymentDate < today) {
        out.push(t);
      }
    }
    out.sort((a: PlanTodoItem, b: PlanTodoItem) => (a.repaymentDate < b.repaymentDate ? -1 : 1));
    return out;
  }

  /** 待处理：窗口内（本月 ~ 本月+2）且未逾期 */
  private dueVisible(): PlanTodoItem[] {
    const today = todayKey();
    const lo = this.monthKeyOffset(0);
    const hi = this.monthKeyOffset(2);
    const out: PlanTodoItem[] = [];
    for (const t of this.todos) {
      if (t.repaymentDate < today) {
        continue;
      }
      const m = t.repaymentDate.substring(0, 7);
      if (m >= lo && m <= hi) {
        out.push(t);
      }
    }
    return out;
  }

  /** 待处理：窗口外且未逾期（进「显示更多」） */
  private dueHidden(): PlanTodoItem[] {
    const today = todayKey();
    const lo = this.monthKeyOffset(0);
    const hi = this.monthKeyOffset(2);
    const out: PlanTodoItem[] = [];
    for (const t of this.todos) {
      if (t.repaymentDate < today) {
        continue;
      }
      const m = t.repaymentDate.substring(0, 7);
      if (!(m >= lo && m <= hi)) {
        out.push(t);
      }
    }
    return out;
  }

  /** 「显示更多 N 条」按钮 */
  @Builder
  moreRow(hidden: number, open: boolean, label: string, onToggle: () => void) {
    if (hidden > 0 || open) {
      Row({ space: 6 }) {
        Text(open ? `收起${label}` : `显示更多${label}（${hidden}）`)
          .fontSize(11)
          .fontColor(this.tok().ink2)
        Text(open ? '⌃' : '⌄')
          .fontSize(10)
          .fontColor(this.tok().ink3)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ top: 10, bottom: 4 })
      .onClick(() => {
        onToggle();
      })
    }
  }

  @Builder
  plansCard() {
    Column() {
      Row({ space: 10 }) {
        Text('还款计划')
          .fontSize(this.isCyber() ? 12.5 : 15)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .letterSpacing(this.isCyber() ? 1.25 : 0)
          .fontColor(this.tok().ink)
          .layoutWeight(1)
        Text(`进行中 ${this.activePlansCount()} · 已结束 ${this.endedPlansCount()}`)
          .fontSize(9.5)
          .fontFamily(fontMonoOf())
          .fontColor(this.tok().ink3)
        Text('新建计划')
          .fontSize(this.isCyber() ? 10 : 11.5)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .fontColor(this.isCyber() ? this.tok().accent : this.tok().ink)
          .padding({ left: 11, right: 11, top: 4, bottom: 4 })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
          .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
          .border({
            width: this.tok().borderW,
            color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line2
          })
          .onClick(() => {
            this.openPlanSheet();
          })
      }
      .width('100%')
      .margin({ bottom: 13 })

      if (this.plans.length === 0) {
        this.emptyState($r('sys.symbol.calendar'), '还没有计划')
      } else {
        ForEach(this.activePlans(), (p: PlanItem, idx: number) => {
          this.planRow({ plan: p, isLast: idx === this.activePlans().length - 1 && !this.endedPlansOpen })
        }, (p: PlanItem) => p.id)
        // 已结束的计划收进「已完成」（默认收起）
        this.moreRow(this.endedPlans().length, this.endedPlansOpen, '已完成', () => {
          this.endedPlansOpen = !this.endedPlansOpen;
        })
        if (this.endedPlansOpen) {
          ForEach(this.endedPlans(), (p: PlanItem, idx: number) => {
            this.planRow({ plan: p, isLast: idx === this.endedPlans().length - 1 })
          }, (p: PlanItem) => `ended-${p.id}`)
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.tok().surface)
    .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
    .border({ width: this.tok().borderW, color: this.tok().line })
    .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
  }

  /** 期次文案（web planSeq） */
  private planSeqText(p: PlanItem): string {
    const total = this.planTotal(p);
    const seq = total > 0 ? `${p.progress.paidCount}/${total} 期` : '—';
    const next = p.progress.nextDueDate !== null ? ` · 下次 ${formatMonthDay(p.progress.nextDueDate)}` : '';
    return `${seq} · 每期 ${formatYuan(p.amountCents)}${next}`;
  }

  /** 12 段进度刻度 */
  private planTicks(p: PlanItem): boolean[] {
    const total = Math.max(1, this.planTotal(p));
    const done = Math.round((p.progress.paidCount / total) * 12);
    const out: boolean[] = [];
    for (let i = 0; i < 12; i++) {
      out.push(i < done);
    }
    return out;
  }

  /** 已处理 / 已忽略卡 */
  @Builder
  doneCard() {
    Column() {
      Row({ space: 10 }) {
        Text('已处理 / 已忽略')
          .fontSize(this.isCyber() ? 12.5 : 15)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .letterSpacing(this.isCyber() ? 1.25 : 0)
          .fontColor(this.tok().ink)
          .layoutWeight(1)
        Text(`${this.doneVisible().length} 条`)
          .fontSize(9.5)
          .fontFamily(fontMonoOf())
          .fontColor(this.tok().ink3)
      }
      .width('100%')
      .margin({ bottom: 13 })

      ForEach(this.doneVisible(), (t: PlanTodoItem, idx: number) => {
        Row({ space: 12 }) {
          Column({ space: 2 }) {
            Row({ space: 6 }) {
              Text(`${t.planName} · ${t.periodSeq} 期`)
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.tok().ink)
                .maxLines(1)
              this.tag(t.status === 'skipped' ? '已忽略' : '已入账', t.status === 'skipped' ? 'dash' : 'accent')
            }
            Text(`${this.doneDateOf(t)} · ${formatYuan(t.amountCents)}`)
              .fontSize(10.5)
              .fontColor(this.tok().ink3)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text(t.status === 'skipped' ? '恢复' : '撤销')
            .fontSize(11.5)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.tok().ink2)
            .onClick(() => {
              this.restoreOrRevert(t);
            })
        }
        .width('100%')
        .padding({ top: 11, bottom: 11 })
        .border(idx < this.doneVisible().length - 1 || this.doneMoreOpen
          ? { width: { bottom: 1 }, color: this.tok().line }
          : { width: 0 })
      }, (t: PlanTodoItem) => `done-${t.id}`)

      // 只显示含本月前 2 月共 3 个月，其余收进「显示更多」
      this.moreRow(this.doneHidden().length, this.doneMoreOpen, '', () => {
        this.doneMoreOpen = !this.doneMoreOpen;
      })
      if (this.doneMoreOpen) {
        ForEach(this.doneHidden(), (t: PlanTodoItem, idx: number) => {
          Row({ space: 12 }) {
            Column({ space: 2 }) {
              Row({ space: 6 }) {
                Text(`${t.planName} · ${t.periodSeq} 期`)
                  .fontSize(12.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.tok().ink)
                  .maxLines(1)
                this.tag(t.status === 'skipped' ? '已忽略' : '已入账', t.status === 'skipped' ? 'dash' : 'accent')
              }
              Text(`${this.doneDateOf(t)} · ${formatYuan(t.amountCents)}`)
                .fontSize(10.5)
                .fontColor(this.tok().ink3)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text(t.status === 'skipped' ? '恢复' : '撤销')
              .fontSize(11.5)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.tok().ink2)
              .onClick(() => {
                this.restoreOrRevert(t);
              })
          }
          .width('100%')
          .padding({ top: 11, bottom: 11 })
          .border(idx < this.doneHidden().length - 1
            ? { width: { bottom: 1 }, color: this.tok().line }
            : { width: 0 })
        }, (t: PlanTodoItem) => `doneh-${t.id}`)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.tok().surface)
    .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
    .border({ width: this.tok().borderW, color: this.tok().line })
    .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
  }

  /** 待处理期次卡 */
  @Builder
  dueCard() {
    Column() {
      Row({ space: 10 }) {
        Text('待处理期次')
          .fontSize(this.isCyber() ? 12.5 : 15)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .letterSpacing(this.isCyber() ? 1.25 : 0)
          .fontColor(this.tok().ink)
          .layoutWeight(1)
        Text(`${this.dueOverdue().length + this.dueVisible().length} 笔`)
          .fontSize(9.5)
          .fontFamily(fontMonoOf())
          .fontColor(this.tok().ink3)
      }
      .width('100%')
      .margin({ bottom: 13 })

      if (this.dueOverdue().length === 0 && this.dueVisible().length === 0 && this.dueHidden().length === 0) {
        this.emptyState($r('sys.symbol.checkmark'), '没有待处理的期次')
      } else {
        // 逾期永远置顶（不受 3 个月窗口限制）
        ForEach(this.dueOverdue(), (t: PlanTodoItem, idx: number) => {
          this.dueRow({ todo: t, isLast: idx === this.dueOverdue().length - 1 && this.dueVisible().length === 0 && this.dueHidden().length === 0 })
        }, (t: PlanTodoItem) => `od-${t.id}`)
        // 窗口内：含本月后 2 月共 3 个月
        ForEach(this.dueVisible(), (t: PlanTodoItem, idx: number) => {
          this.dueRow({ todo: t, isLast: idx === this.dueVisible().length - 1 && this.dueHidden().length === 0 })
        }, (t: PlanTodoItem) => t.id)
        this.moreRow(this.dueHidden().length, this.dueMoreOpen, '', () => {
          this.dueMoreOpen = !this.dueMoreOpen;
        })
        if (this.dueMoreOpen) {
          ForEach(this.dueHidden(), (t: PlanTodoItem, idx: number) => {
            this.dueRow({ todo: t, isLast: idx === this.dueHidden().length - 1 })
          }, (t: PlanTodoItem) => `dh-${t.id}`)
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.tok().surface)
    .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
    .border({ width: this.tok().borderW, color: this.tok().line })
    .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
  }

  // ── 设备区 ──────────────────────────────────────────────────────────────

  /** 主题选项（紧凑版：一排三个 pill，替代原来 56px 大预览的 theme-card） */
  @Builder
  themeChip(value: string, label: string) {
    Text(label)
      .fontSize(this.isCyber() ? 10.5 : 12)
      .fontWeight(FontWeight.Bold)
      .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
      .letterSpacing(this.isCyber() ? 0.8 : 0)
      .maxLines(1)
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .padding({ top: 9, bottom: 9 })
      .fontColor(this.themeMode === value
        ? (this.isCyber() ? this.tok().accent : this.tok().accentInk)
        : this.tok().ink2)
      .backgroundColor(this.themeMode === value
        ? (this.isCyber() ? 'rgba(0,255,136,0.1)' : this.tok().accent)
        : this.tok().surface2)
      .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
      .border({
        width: this.tok().borderW,
        color: this.themeMode === value ? this.tok().accent : this.tok().line
      })
      .onClick(() => {
        this.switchTheme(value);
      })
  }

  /** 主题卡（web theme-cards--3：移动端单列，56px 预览 + 标签 + 描述） */
  @Builder
  themeCard() {
    Column() {
      Row({ space: 10 }) {
        Text('主题')
          .fontSize(this.isCyber() ? 12.5 : 15)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .letterSpacing(this.isCyber() ? 1.25 : 0)
          .fontColor(this.tok().ink)
          .layoutWeight(1)
      }
      .width('100%')
      .margin({ bottom: 13 })

      // 主题收敛成三个横排选项（用户裁决：不要大预览块），一排占满宽度
      Row({ space: 8 }) {
        this.themeChip('light', '水果硬糖')
        this.themeChip('dark', '赛博朋克')
        this.themeChip('system', '跟随系统')
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.tok().surface)
    .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
    .border({ width: this.tok().borderW, color: this.tok().line })
    .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
  }





  /** 退出登录（先确认：会清空本机账目） */
  private confirmLogout(): void {
    AlertDialog.show({
      title: '退出登录',
      message: '将清空本机缓存的账目数据（服务端数据不受影响）。\n'
        + '下次登录会重新拉取全量数据。',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '退出',
        fontColor: this.tok().danger,
        action: () => {
          AuthStore.logout().then(() => {
            router.replaceUrl({ url: 'pages/LoginPage' });
          }).catch(() => {
            router.replaceUrl({ url: 'pages/LoginPage' });
          });
        }
      }
    });
  }

  /** 修改口令卡（web「我的账号」口令部分） */
  @Builder
  passwordCard() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text('修改密码')
          .fontSize(this.isCyber() ? 12.5 : 15)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .letterSpacing(this.isCyber() ? 1.25 : 0)
          .fontColor(this.tok().ink)
          .layoutWeight(1)
      }
      .width('100%')

      // 登录失效只在设置里以一行小字体现 —— 主界面绝不打扰。
      // 记账用户关心的是账目，服务器在不在与他无关。
      if (this.sessionExpired) {
        Text('登录已失效，重新登录后可同步（本地账目不受影响）')
          .fontSize(10)
          .fontColor(this.tok().ink3)
          .width('100%')
      }

      Column({ space: 6 }) {
        Text('当前口令')
          .fontSize(9.5)
          .fontFamily(fontMonoOf())
          .fontColor(this.tok().ink3)
        TextInput({ text: this.pwdCurrent, placeholder: '••••••' })
          .type(InputType.Password)
          .height(40)
          .fontSize(13)
          .fontColor(fieldTextColor(this.tok().ink, this.isCyber()))
          .placeholderColor(fieldHintColor(this.tok().ink3, this.tok().ink2, this.isCyber()))
          .backgroundColor(fieldBgOf(this.tok().surface, this.tok().surface2, this.isCyber()))
          .border({ width: fieldBorderWOf(this.tok().borderW, this.isCyber()), color: outlineStrongOf(this.isCyber()) })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rMd))
          .onChange((v: string) => {
            this.pwdCurrent = v;
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 6 }) {
        Text('新口令（至少 8 位）')
          .fontSize(9.5)
          .fontFamily(fontMonoOf())
          .fontColor(this.tok().ink3)
        TextInput({ text: this.pwdNew, placeholder: '至少 8 位' })
          .type(InputType.Password)
          .height(40)
          .fontSize(13)
          .fontColor(fieldTextColor(this.tok().ink, this.isCyber()))
          .placeholderColor(fieldHintColor(this.tok().ink3, this.tok().ink2, this.isCyber()))
          .backgroundColor(fieldBgOf(this.tok().surface, this.tok().surface2, this.isCyber()))
          .border({ width: fieldBorderWOf(this.tok().borderW, this.isCyber()), color: outlineStrongOf(this.isCyber()) })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rMd))
          .onChange((v: string) => {
            this.pwdNew = v;
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Text('修改口令')
        .fontSize(this.isCyber() ? 10 : 11.5)
        .fontWeight(FontWeight.Bold)
        .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
        .fontColor(this.isCyber() ? '#04170d' : this.tok().accentInk)
        .padding({ left: 16, right: 16, top: 8, bottom: 8 })
        .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
        .backgroundColor(this.tok().accent)
        .onClick(() => {
          this.changePassword();
        })

      Text('改口令后其他设备会被退出登录。')
        .fontSize(11)
        .fontColor(this.tok().ink3)
        .lineHeight(18)
        .width('100%')

      // 退出登录：家庭共用设备时换人用。
      // 会清空本地业务数据（防串号），下次登录重新拉全量快照。
      Divider().color(this.tok().line).margin({ top: 4 })

      Row({ space: 10 }) {
        Text('退出登录')
          .fontSize(12.5)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.tok().danger)
          .layoutWeight(1)
        Text('清空本机账目，重新登录后重新同步')
          .fontSize(9.5)
          .fontColor(this.tok().ink3)
      }
      .width('100%')
      .padding({ top: 10, bottom: 4 })
      .onClick(() => {
        this.confirmLogout();
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.tok().surface)
    .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
    .border({ width: this.tok().borderW, color: this.tok().line })
    .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
  }

  /**
   * 服务器（多地址）：登录页的 R98 三槽在这里也能改。
   * 之前只有登录页能改地址，而登录页仅在未登录时加载、「退出登录」又没做，
   * 等于登录后**永远换不了服务器**。
   */
  @Builder
  serverCard() {
    Column() {
      Row({ space: 10 }) {
        Text('服务器')
          .fontSize(this.isCyber() ? 12.5 : 15)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .letterSpacing(this.isCyber() ? 1.25 : 0)
          .fontColor(this.tok().ink)
          .layoutWeight(1)
      }
      .width('100%')
      .margin({ bottom: 13 })

      // 用户自己添加的候选（第一条优先级最高）；没有就显示空态引导
      if (this.srvList.length === 0) {
        Text('还没有服务器，点下面「添加服务器」')
          .fontSize(11)
          .fontColor(this.tok().ink3)
          .width('100%')
          .margin({ bottom: 8 })
      } else {
        ForEach(this.srvList, (url: string, i: number) => {
          this.serverSlot({ index: i, value: url, state: i < this.srvProbe.length ? this.srvProbe[i] : '' })
          // ⚠ key 里**不能带 url 本身**。
          //    带上的话每敲一个字符 key 就变，ArkUI 认为换了一个元素 →
          //    销毁重建整行 → TextInput 失去焦点，光标跳到别的行。
          //    表现就是「第 2 行输 1，光标跳回第 1 行输 2，再跳回第 2 行输 3」。
          //    行位置（index）在「只改内容、不增删」时是稳定的，用它做 key 即可。
        }, (_url: string, i: number) => `srv-${i}`)
      }

      Row({ space: 8 }) {
        Text('+ 添加服务器')
          .fontSize(11)
          .fontColor(this.tok().accent)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .border({ width: 1, color: this.tok().accent })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
          .onClick(() => {
            this.addServer();
          })
        Blank()
      }
      .width('100%')
      .margin({ bottom: 8 })

      Row({ space: 8 }) {
        Text(this.srvMsg)
          .fontSize(10)
          .fontFamily(fontMonoOf())
          .fontColor(this.tok().ink3)
          .layoutWeight(1)
        Button('测试')
          .fontSize(11)
          .height(30)
          .backgroundColor(this.tok().surface2)
          .fontColor(this.tok().ink2)
          .enabled(!this.srvBusy)
          .onClick(() => {
            this.testServers();
          })
        Button(this.srvBusy ? '处理中…' : '保存')
          .fontSize(11)
          .height(30)
          .backgroundColor(this.tok().accent)
          .fontColor(this.tok().accentInk)
          .enabled(!this.srvBusy)
          .onClick(() => {
            this.saveServers();
          })
      }
      .width('100%')
      .margin({ top: 2 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.tok().surface)
    .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
    .border({ width: this.tok().borderW, color: this.tok().line })
    .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
  }

  /** 检查更新卡 */
  @Builder
  updateCard() {
    Column() {
      Row({ space: 10 }) {
        Text('检查更新')
          .fontSize(this.isCyber() ? 12.5 : 15)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .letterSpacing(this.isCyber() ? 1.25 : 0)
          .fontColor(this.tok().ink)
          .layoutWeight(1)
      }
      .width('100%')
      .margin({ bottom: 13 })

      Row({ space: 10 }) {
        Text(this.updateChecking ? '检查中…' : '检查更新')
          .fontSize(this.isCyber() ? 10 : 11.5)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .fontColor(this.isCyber() ? this.tok().accent : this.tok().ink)
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
          .backgroundColor(this.isCyber() ? Color.Transparent : this.tok().surface)
          .border({
            width: this.tok().borderW,
            color: this.isCyber() ? 'rgba(0,255,136,0.55)' : this.tok().line2
          })
          .shadow(this.isCyber()
        ? { radius: 0, offsetX: 0, offsetY: 0, color: Color.Transparent } as ShadowOptions
        : parseShadow('3px 3px 0 #1E293B') as ShadowOptions)
          .onClick(() => {
            this.checkUpdate();
          })
        Text(this.updateMessage)
          .fontSize(10.5)
          .fontColor(this.tok().ink3)
          .layoutWeight(1)
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(this.tok().surface)
    .borderRadius(radiusOf(this.tok(), this.isCyber(), 16))
    .border({ width: this.tok().borderW, color: this.tok().line })
    .shadow(cardShadow(this.tok(), this.isCyber()) as ShadowOptions)
  }

  // ── 弹层 ────────────────────────────────────────────────────────────────
  /** 设置弹层（web PSheet 移动端：底部上滑 93dvh；bindSheet LARGE 近似） */
  @Builder
  settingsSheet() {
    Column() {
      // sheet-head
      Text(this.sheetTitle())
        .fontSize(this.isCyber() ? 13 : 15)
        .fontWeight(FontWeight.Bold)
        .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
        .fontColor(this.isCyber() ? this.tok().accent : this.tok().ink)
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 12 })
        .border({ width: { bottom: 1 }, color: this.tok().line })

      Scroll() {
        Column({ space: 12 }) {
          if (this.sheetKind === 'cat') {
            this.catForm()
          } else if (this.sheetKind === 'pay') {
            this.payForm()
          } else if (this.sheetKind === 'merge') {
            this.mergeForm()
          } else {
            this.planForm()
          }
          if (this.formError !== '') {
            Text(this.formError)
              .fontSize(10.5)
              .fontColor(this.tok().danger)
              .width('100%')
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 8 })
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)

      // sheet-foot
      Row({ space: 8 }) {
        Text(this.footPrimaryLabel())
          .fontSize(this.isCyber() ? 10 : 12.5)
          .fontWeight(FontWeight.Bold)
          .fontFamily(this.isCyber() ? fontMonoOf() : fontBodyOf(false))
          .fontColor(this.isCyber() ? '#04170d' : this.tok().accentInk)
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
          .backgroundColor(this.tok().accent)
          .onClick(() => {
            this.runFootPrimary();
          })
        Text('取消')
          .fontSize(12.5)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.tok().ink2)
          .onClick(() => {
            this.sheetOpen = false;
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 14 })
      .border({ width: { top: 1 }, color: this.tok().line })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.tok().bg)
  }

  private footPrimaryLabel(): string {
    if (this.sheetKind === 'merge') {
      return '合并';
    }
    if (this.sheetKind === 'plan') {
      return '创建';
    }
    return '保存';
  }

  private runFootPrimary(): void {
    if (this.sheetKind === 'cat') {
      this.saveCat();
    } else if (this.sheetKind === 'pay') {
      this.savePay();
    } else if (this.sheetKind === 'merge') {
      this.runMerge();
    } else {
      this.savePlan();
    }
  }

  /** 表单字段标签（web .field-l） */
  @Builder
  fieldLabel(text: string) {
    Text(text)
      .fontSize(9.5)
      .fontFamily(fontMonoOf())
      .fontColor(this.tok().ink3)
      .width('100%')
  }

  /** 表单输入框（web .input） */
  @Builder
  fieldInput(text: string, placeholder: string, password: boolean, onChange: (v: string) => void) {
    TextInput({ text: text, placeholder: placeholder })
      .type(password ? InputType.Password : InputType.Normal)
      .height(40)
      .fontSize(13)
      // 文字/示例都必须显式给色：原生 TextInput 不继承，深色底上默认是近黑
      .fontColor(fieldTextColor(this.tok().ink, this.isCyber()))
      .placeholderColor(fieldHintColor(this.tok().ink3, this.tok().ink2, this.isCyber()))
      // cyber 下输入框体要走 surface2，否则贴在 bg 上看不出边界（用户反馈可见性差）
      .backgroundColor(fieldBgOf(this.tok().surface, this.tok().surface2, this.isCyber()))
      .border({ width: fieldBorderWOf(this.tok().borderW, this.isCyber()), color: outlineStrongOf(this.isCyber()) })
      .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rMd))
      .onChange((v: string) => {
        onChange(v);
      })
      .width('100%')
  }

  /** 分类表单：**只能改外观**（名称、层级、增删都是服务端管理员权限） */
  @Builder
  catForm() {
    Column({ space: 12 }) {
      Column({ space: 6 }) {
        this.fieldLabel('名称')
        // 只读展示：名称由管理员在服务端维护，客户端改了也提交不上去，
        // 做成可编辑输入框会让人以为能改（点了保存却什么都不变）
        Text(this.formName)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.tok().ink)
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .backgroundColor(this.tok().surface2)
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rSm))
          .border({ width: 1, color: this.tok().line })
        Text('名称与层级由管理员在服务端维护，本机只能调整外观')
          .fontSize(9.5)
          .fontColor(this.tok().ink3)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 6 }) {
        this.fieldLabel('图标')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.px(6), cross: LengthMetrics.px(6) } }) {
          Text('自动')
            .fontSize(11)
            .fontFamily(fontMonoOf())
            .fontColor(this.formIcon === '' ? this.tok().accent : this.tok().ink2)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
            .border({
              width: 1,
              color: this.formIcon === '' ? this.tok().accent : this.tok().line
            })
            .onClick(() => {
              this.formIcon = '';
            })
          ForEach(CAT_ICON_OPTIONS, (opt: CatIconOption) => {
            Stack() {
              SymbolGlyph(opt.res)
                .fontSize(17)
                .fontColor([this.formIcon === opt.name ? this.tok().accent : this.tok().ink2])
            }
            .width(38)
            .height(38)
            .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rSm))
            .backgroundColor(this.tok().surface)
            .border({
              width: this.formIcon === opt.name ? 2 : 1,
              color: this.formIcon === opt.name ? this.tok().accent : this.tok().line
            })
            .onClick(() => {
              this.formIcon = opt.name;
            })
          }, (opt: CatIconOption) => opt.name)
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      // 只有一级类别能选颜色；二级分类的颜色跟随一级
      if (this.editingRoot()) {
        Column({ space: 6 }) {
          this.fieldLabel('颜色')
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.px(6), cross: LengthMetrics.px(6) } }) {
            Text('自动')
              .fontSize(11)
              .fontFamily(fontMonoOf())
              .fontColor(this.formColor === '' ? this.tok().accent : this.tok().ink2)
              .padding({ left: 10, right: 10, top: 6, bottom: 6 })
              .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
              .border({
                width: 1,
                color: this.formColor === '' ? this.tok().accent : this.tok().line
              })
              .onClick(() => {
                this.formColor = '';
              })
            ForEach(categoryPalette(), (hex: string, cIdx: number) => {
              Row()
                .width(26)
                .height(26)
                .borderRadius(radiusOf(this.tok(), this.isCyber(), 8))
                .backgroundColor(hex)
                .border({
                  width: this.formColor === `${cIdx + 1}` ? 2 : 0,
                  color: this.tok().ink
                })
                .onClick(() => {
                  this.formColor = `${cIdx + 1}`;
                })
            }, (hex: string, cIdx: number) => `color-${cIdx}`)
          }
          .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }

      // 二级分类可以移动到别的类别下（同深度平移）
      if (!this.editingRoot() && this.editingCategoryId !== '') {
        Column({ space: 6 }) {
          this.fieldLabel('归属类别')
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.px(6), cross: LengthMetrics.px(6) } }) {
            ForEach(this.categories, (root: CategoryNode) => {
              Text(root.name)
                .fontSize(11.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.formParent === root.id ? this.tok().ink : this.tok().ink2)
                .padding({ left: 11, right: 11, top: 5, bottom: 5 })
                .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
                .backgroundColor(this.formParent === root.id ? '#FBBF24' : this.tok().surface)
                .border({
                  width: 2,
                  color: this.formParent === root.id ? this.tok().line2 : this.tok().line
                })
                .onClick(() => {
                  this.formParent = root.id;
                })
            }, (root: CategoryNode) => `parent-${root.id}`)
          }
          .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 支付方式表单：**只能改图标**（名称/账单日/还款日都是服务端管理员权限） */
  @Builder
  payForm() {
    Column({ space: 12 }) {
      Column({ space: 6 }) {
        this.fieldLabel('名称')
        Text(this.formName)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.tok().ink)
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .backgroundColor(this.tok().surface2)
          .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rSm))
          .border({ width: 1, color: this.tok().line })
        Text('名称与账单周期由管理员在服务端维护，本机只能调整图标')
          .fontSize(9.5)
          .fontColor(this.tok().ink3)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 6 }) {
        this.fieldLabel('图标')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.px(6), cross: LengthMetrics.px(6) } }) {
          Text('自动')
            .fontSize(11)
            .fontFamily(fontMonoOf())
            .fontColor(this.formPayIcon === '' ? this.tok().accent : this.tok().ink2)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
            .border({
              width: 1,
              color: this.formPayIcon === '' ? this.tok().accent : this.tok().line
            })
            .onClick(() => {
              this.formPayIcon = '';
            })
          ForEach(PAY_OPTIONS, (opt: PayOption) => {
            Row({ space: 6 }) {
              PayIconView({
                payName: opt.label,
                payIcon: opt.id,
                iconSize: 18,
                colorOverride: ''
              })
              Text(opt.label)
                .fontSize(10.5)
                .fontColor(this.formPayIcon === opt.id ? this.tok().ink : this.tok().ink2)
                .maxLines(1)
            }
            .constraintSize({ minWidth: 84 })
            .padding({ left: 8, right: 8, top: 7, bottom: 7 })
            .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rSm))
            .backgroundColor(this.tok().surface)
            .border({
              width: 1,
              color: this.formPayIcon === opt.id ? this.tok().accent : this.tok().line
            })
            .shadow(this.formPayIcon === opt.id
              ? { radius: 4, offsetX: 0, offsetY: 0, color: `#38${this.tok().accent.substring(1)}` } as ShadowOptions
              : { radius: 0, offsetX: 0, offsetY: 0, color: Color.Transparent } as ShadowOptions)
            .onClick(() => {
              this.formPayIcon = opt.id;
            })
          }, (opt: PayOption) => opt.id)
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 6 }) {
        this.fieldLabel('类型')
        Row({ space: 8 }) {
          Text('信用卡（有账单/还款日）')
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.formType === 'credit' ? this.tok().ink : this.tok().ink2)
            .padding({ left: 11, right: 11, top: 5, bottom: 5 })
            .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
            .backgroundColor(this.formType === 'credit' ? '#FBBF24' : this.tok().surface)
            .border({
              width: 2,
              color: this.formType === 'credit' ? this.tok().line2 : this.tok().line
            })
            .onClick(() => {
              this.formType = 'credit';
            })
          Text('即时结算')
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.formType === 'cash' ? this.tok().ink : this.tok().ink2)
            .padding({ left: 11, right: 11, top: 5, bottom: 5 })
            .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
            .backgroundColor(this.formType === 'cash' ? '#FBBF24' : this.tok().surface)
            .border({
              width: 2,
              color: this.formType === 'cash' ? this.tok().line2 : this.tok().line
            })
            .onClick(() => {
              this.formType = 'cash';
            })
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      if (this.formType === 'credit') {
        Column({ space: 6 }) {
          this.fieldLabel('账单日')
          this.fieldInput(this.formBillingDay, '1-31', false, (v: string) => {
            this.formBillingDay = v;
          })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Column({ space: 6 }) {
          this.fieldLabel('还款日')
          this.fieldInput(this.formRepaymentDay, '1-31', false, (v: string) => {
            this.formRepaymentDay = v;
          })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 合并支付方式表单 */
  @Builder
  mergeForm() {
    Column({ space: 12 }) {
      Text(`把「${this.mergeFromName()}」下的全部流水转到另一个支付方式，然后停用「${this.mergeFromName()}」。这一步在服务端一个事务里完成，不会出现「转了一半」。`)
        .fontSize(11)
        .fontColor(this.tok().ink3)
        .lineHeight(18)
        .width('100%')

      Column({ space: 6 }) {
        this.fieldLabel('转到')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.px(6), cross: LengthMetrics.px(6) } }) {
          ForEach(this.payments, (p: PaymentMethodItem) => {
            if (p.id !== this.mergeFromId) {
              Text(p.name)
                .fontSize(11.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.mergeIntoId === p.id ? this.tok().ink : this.tok().ink2)
                .padding({ left: 11, right: 11, top: 5, bottom: 5 })
                .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
                .backgroundColor(this.mergeIntoId === p.id ? '#FBBF24' : this.tok().surface)
                .border({
                  width: 2,
                  color: this.mergeIntoId === p.id ? this.tok().line2 : this.tok().line
                })
                .onClick(() => {
                  this.mergeIntoId = p.id;
                })
            }
          }, (p: PaymentMethodItem) => `merge-${p.id}`)
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 新建计划表单 */
  @Builder
  planForm() {
    Column({ space: 12 }) {
      Column({ space: 6 }) {
        this.fieldLabel('名称')
        this.fieldInput(this.formName, '如：房贷', false, (v: string) => {
          this.formName = v;
        })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 6 }) {
        this.fieldLabel('分类')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.px(6), cross: LengthMetrics.px(6) } }) {
          ForEach(this.categories, (root: CategoryNode) => {
            Text(root.name)
              .fontSize(11.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.formCategoryId === root.id ? this.tok().ink : this.tok().ink2)
              .padding({ left: 11, right: 11, top: 5, bottom: 5 })
              .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
              .backgroundColor(this.formCategoryId === root.id ? '#FBBF24' : this.tok().surface)
              .border({
                width: 2,
                color: this.formCategoryId === root.id ? this.tok().line2 : this.tok().line
              })
              .onClick(() => {
                this.formCategoryId = root.id;
              })
          }, (root: CategoryNode) => `plan-cat-${root.id}`)
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 6 }) {
        this.fieldLabel('支付方式')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.px(6), cross: LengthMetrics.px(6) } }) {
          ForEach(this.payments, (p: PaymentMethodItem) => {
            if (p.isEnabled) {
              Text(p.name)
                .fontSize(11.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.formPaymentId === p.id ? this.tok().ink : this.tok().ink2)
                .padding({ left: 11, right: 11, top: 5, bottom: 5 })
                .borderRadius(radiusOf(this.tok(), this.isCyber(), this.tok().rPill))
                .backgroundColor(this.formPaymentId === p.id ? '#FBBF24' : this.tok().surface)
                .border({
                  width: 2,
                  color: this.formPaymentId === p.id ? this.tok().line2 : this.tok().line
                })
                .onClick(() => {
                  this.formPaymentId = p.id;
                })
            }
          }, (p: PaymentMethodItem) => `plan-pay-${p.id}`)
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 6 }) {
        this.fieldLabel('每期金额')
        this.fieldInput(this.formAmount, '1000.00', false, (v: string) => {
          this.formAmount = v;
        })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 6 }) {
        this.fieldLabel('期数')
        this.fieldInput(this.formPeriods, '12', false, (v: string) => {
          this.formPeriods = v;
        })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 6 }) {
        this.fieldLabel('首期还款日')
        this.fieldInput(this.formFirstDue, todayKey(), false, (v: string) => {
          this.formFirstDue = v;
        })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text('到期自动入账')
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.tok().ink)
          Text('关闭则每期需要手动点「入账」')
            .fontSize(10.5)
            .fontColor(this.tok().ink3)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.formAutoPost })
          .width(42)
          .height(24)
          .selectedColor(this.tok().accent)
          .onChange((v: boolean) => {
            this.formAutoPost = v;
          })
      }
      .width('100%')
      .padding({ top: 11, bottom: 11 })
      .border({ width: { bottom: 1 }, color: this.tok().line })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
