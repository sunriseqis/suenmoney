<script setup lang="ts">
/**
 * 设置（原型 `views/Settings.jsx` 的四区：账目 / 计划 / 数据 / 家庭）。
 *
 * 分区原则按「用户要干什么」而不是按技术域：
 *   账目 = 日常维护的字典（分类、支付方式）
 *   计划 = 还款计划与待办
 *   数据 = 主题、导入导出、危险操作
 *   家庭 = 成员与我
 *
 * 所有写操作完成后都 `dict.load(true)` 或 `plans.refresh()` 重新拉一次，
 * 不做「本地拼一个假对象塞进列表」—— 那样一旦服务端归一化过字段（比如
 * 二级分类继承父色），前端显示的就和真实数据不一致。
 *
 * TODO(audit): 本文件 1558 行，账目/计划/数据/家庭四区职责过重，待拆分。
 *   建议：按 tab 拆 SettingsLedger / SettingsPlans / SettingsData / SettingsHousehold，
 *   或抽 useSettingsDict / useSettingsMembers / useSettingsData 三个 composable。
 *   拆分属重构，本次审计暂不落地，避免引入回归。
 */
import { CalendarDays, Check, CreditCard, Database, Pencil, Plus, Tag, Trash2, Users, Wallet } from '@lucide/vue';
import { computed, onMounted, ref } from 'vue';

import {
  ApiError,
  categories as categoriesApi,
  auth as authApi,
  data as dataApi,
  paymentMethods as paymentsApi,
  plans as plansApi,
  planTodos as planTodosApi,
  users as usersApi,
  webdavBackup,
  updateApi,
  type Category,
  type PaymentMethod,
  type Plan,
  type PlanSource,
  type User,
} from '@/api';
import { saveDownload } from '@/api/client';
import type { ServerUpdateResult } from '@/api/update';
import { prefOf, setPref } from '@/utils/category-prefs';
import BillImportModal from '@/components/BillImportModal.vue';
import BrandMark from '@/components/BrandMark.vue';
import ColorPicker from '@/components/ColorPicker.vue';
import PayIconPicker from '@/components/PayIconPicker.vue';
import PCatIcon from '@/components/PCatIcon.vue';
import PPayIcon from '@/components/PPayIcon.vue';
import IconPicker from '@/components/IconPicker.vue';
import { useToast } from '@/composables/useToast';
import { useTheme } from '@/composables/useTheme';
import { useDictionariesStore } from '@/stores/dictionaries';
import { usePlansStore } from '@/stores/plans';
import { PBtn, PCard, PEmpty, PField, PIconBtn, PInput, PSheet, PSwitch, PTag } from '@/ui';
import { formatMonthDay, todayLocal } from '@/utils/dates';
import { formatYuan, parseYuanToCents } from '@/utils/money';

const dict = useDictionariesStore();
const plansStore = usePlansStore();
const toast = useToast();
const theme = useTheme();

const today = todayLocal();
const buildStamp = __BUILD_STAMP__;

const TABS = [
  { value: 'ledger', label: '账目' },
  { value: 'plans', label: '计划与还款' },
  { value: 'data', label: '数据' },
  { value: 'household', label: '家庭' },
] as const;

const tab = ref<'ledger' | 'plans' | 'data' | 'household'>('ledger');
const busy = ref(false);

function errText(error: unknown, fallback: string): string {
  return error instanceof ApiError ? error.message : fallback;
}

// ── 分类 ────────────────────────────────────────────────────────────────────
const catSheet = ref(false);
const catEditing = ref<Category | null>(null);
const catName = ref('');
const catParent = ref<string>('');
const catEnabled = ref(true);
const catIcon = ref('');
const catColor = ref('');

function openCatCreate(): void {
  catEditing.value = null;
  catName.value = '';
  catParent.value = dict.rootCategories[0]?.id ?? '';
  catEnabled.value = true;
  catIcon.value = '';
  catColor.value = '';
  catSheet.value = true;
}

function openCatEdit(cat: Category): void {
  catEditing.value = cat;
  catName.value = cat.name;
  catParent.value = cat.parentId ?? '';
  catEnabled.value = cat.isEnabled;
  // 本地偏好优先（用户在本机选过的颜色/图标），没有才回落到服务端存量值
  const pref = prefOf(cat.id);
  catIcon.value = pref.icon ?? cat.icon;
  catColor.value = pref.color ?? cat.color;
  catSheet.value = true;
}


/** 分类卡左侧当前选中的一级分类 */
const catRail = ref<string>('');
const currentRoot = computed(() => dict.rootCategories.find((r) => r.id === catRail.value) ?? null);

/** 正在编辑的是否一级类别（决定是否显示颜色选择器） */
const isRootCategory = computed(() => {
  const editing = catEditing.value;
  if (editing === null) return catParent.value === '';
  return editing.parentId === null;
});
const railChildren = computed(() => {
  const root = dict.rootCategories.find((r) => r.id === catRail.value);
  return root ? root.children : [];
});

/** 新增二级：父级用当前 rail 选中的一级 */
function openCatCreateChild(): void {
  catEditing.value = null;
  catName.value = '';
  catParent.value = catRail.value;
  catEnabled.value = true;
  catIcon.value = '';
  catColor.value = '';
  catSheet.value = true;
}

async function saveCat(): Promise<void> {
  const name = catName.value.trim();
  if (name === '') {
    toast.show('请填写分类名称');
    return;
  }
  busy.value = true;
  try {
    if (catEditing.value === null) {
      await categoriesApi.create({
        name,
        parentId: catParent.value === '' ? null : catParent.value,
        // color/icon 不再发送：服务端只存名称，两端各自渲染（2026-11-03 裁定）
      });
      toast.show('分类已新增');
    } else {
      // 颜色 / 图标属于**本地个性化**：写浏览器本地，不发请求
      setPref(catEditing.value.id, { color: catColor.value, icon: catIcon.value });
      const editing = catEditing.value;
      await categoriesApi.update(editing.id, {
        name,
        // 二级分类支持移动到别的类别下
        ...(!isRootCategory.value && catParent.value !== (editing.parentId ?? '')
          ? { parentId: catParent.value }
          : {}),
      } as never);
      // 停用/启用单独走 isEnabled，避免一次提交里混两种语义
      if (editing.isEnabled !== catEnabled.value) {
        await categoriesApi.update(editing.id, { isEnabled: catEnabled.value } as never);
      }
      toast.show('分类已更新');
    }
    catSheet.value = false;
    await dict.load(true);
  } catch (error) {
    toast.show(errText(error, '保存失败'));
  } finally {
    busy.value = false;
  }
}

/** 停用/启用（当前模板用软删除 + 编辑代替，函数保留给后续接开关用） */
async function toggleCat(cat: Category, next: boolean): Promise<void> {
  try {
    await categoriesApi.update(cat.id, { isEnabled: next } as never);
    await dict.load(true);
  } catch (error) {
    toast.show(errText(error, '操作失败'));
  }
}

async function removeCat(cat: Category): Promise<void> {
  try {
    await categoriesApi.remove(cat.id);
    toast.show('分类已删除');
    await dict.load(true);
  } catch (error) {
    toast.show(errText(error, '该分类已有流水引用，请改为停用'));
  }
}

// ── 支付方式 ────────────────────────────────────────────────────────────────
const mergeSheet = ref(false);
const mergeFrom = ref<PaymentMethod | null>(null);
const mergeTo = ref('');
const paySheet = ref(false);
const payEditing = ref<PaymentMethod | null>(null);
const payName = ref('');
const payType = ref<'credit' | 'cash'>('credit');
const payBilling = ref('1');
const payRepay = ref('20');
const payIcon = ref('');

function openPayCreate(): void {
  payEditing.value = null;
  payName.value = '';
  payType.value = 'credit';
  payBilling.value = '1';
  payRepay.value = '20';
  payIcon.value = '';
  paySheet.value = true;
}

function openPayEdit(p: PaymentMethod): void {
  payEditing.value = p;
  payName.value = p.name;
  payType.value = p.type;
  payBilling.value = String(p.billingDay ?? 1);
  payRepay.value = String(p.repaymentDay ?? 20);
  payIcon.value = prefOf(p.id).icon ?? p.icon;
  paySheet.value = true;
}

async function savePay(): Promise<void> {
  const name = payName.value.trim();
  if (name === '') {
    toast.show('请填写支付方式名称');
    return;
  }
  busy.value = true;
  try {
    const isCredit = payType.value === 'credit';
    if (payEditing.value === null) {
      await paymentsApi.create({
        name,
        type: payType.value,
        // icon 不再发送：各端渲染细节，存本地不回推
        ...(isCredit
          ? { billingDay: Number(payBilling.value), repaymentDay: Number(payRepay.value) }
          : {}),
      });
      toast.show('支付方式已新增');
    } else {
      // 图标属于本地个性化（与分类共用同一份偏好存储）
      setPref(payEditing.value.id, { icon: payIcon.value });
      await paymentsApi.update(payEditing.value.id, {
        name,
        ...(isCredit
          ? { billingDay: Number(payBilling.value), repaymentDay: Number(payRepay.value) }
          : {}),
      } as never);
      toast.show('支付方式已更新');
    }
    paySheet.value = false;
    await dict.load(true);
  } catch (error) {
    toast.show(errText(error, '保存失败'));
  } finally {
    busy.value = false;
  }
}

function openMerge(p: PaymentMethod): void {
  mergeFrom.value = p;
  mergeTo.value = dict.paymentMethods.find((x) => x.id !== p.id)?.id ?? '';
  mergeSheet.value = true;
}

/** 合并：把 A 的全部流水转到 B，然后停用 A（服务端一个事务做完） */
async function runMerge(): Promise<void> {
  const from = mergeFrom.value;
  if (from === null || mergeTo.value === '') return;
  busy.value = true;
  try {
    await paymentsApi.merge(from.id, { targetId: mergeTo.value });
    toast.show('已合并');
    mergeSheet.value = false;
    await dict.load(true);
  } catch (error) {
    toast.show(errText(error, '合并失败'));
  } finally {
    busy.value = false;
  }
}

async function removePay(p: PaymentMethod): Promise<void> {
  try {
    await paymentsApi.remove(p.id);
    toast.show('支付方式已删除');
    await dict.load(true);
  } catch (error) {
    toast.show(errText(error, '该支付方式已有流水引用，请改为停用'));
  }
}

// ── 计划 ────────────────────────────────────────────────────────────────────
const planSheet = ref(false);
const planName = ref('');
const planCategory = ref('');
const planPayment = ref('');
const planAmount = ref('');
const planPeriods = ref('12');
const planFirstDue = ref(today);
const planSource = ref<PlanSource>('manual');
const planAutoPost = ref(false);

function openPlanCreate(): void {
  planName.value = '';
  planCategory.value = dict.rootCategories[0] ? (dict.selectableChildren(dict.rootCategories[0])[0]?.id ?? '') : '';
  planPayment.value = dict.usablePaymentMethods[0]?.id ?? '';
  planAmount.value = '';
  planPeriods.value = '12';
  planFirstDue.value = today;
  planSource.value = 'manual';
  planAutoPost.value = false;
  planSheet.value = true;
}

async function savePlan(): Promise<void> {
  const name = planName.value.trim();
  const cents = parseYuanToCents(planAmount.value);
  if (name === '' || cents <= 0) {
    toast.show('请填写名称与每期金额');
    return;
  }
  busy.value = true;
  try {
    await plansApi.create({
      name,
      categoryId: planCategory.value,
      paymentMethodId: planPayment.value,
      source: planSource.value,
      amountCents: cents,
      periods: Number(planPeriods.value),
      firstDueDate: planFirstDue.value,
      remindDaysBefore: 3,
      autoPost: planAutoPost.value,
    });
    toast.show('计划已创建');
    planSheet.value = false;
    await plansStore.refresh();
  } catch (error) {
    toast.show(errText(error, '创建失败'));
  } finally {
    busy.value = false;
  }
}

/** 期次文案：已还 / 总期（总数 = 已确认 + 未执行，服务端不存冗余计数） */
function planTotal(p: Plan): number {
  return p.progress.paidCount + p.progress.pendingCount;
}
function planSeq(p: Plan): string {
  const total = planTotal(p);
  return total > 0 ? `${p.progress.paidCount}/${total} 期` : '—';
}

/** 待办紧急度（与概况页同一口径） */
function urgencyTone(date: string): 'late' | 'soon' | 'done' {
  const today = new Date();
  const a = Date.UTC(today.getFullYear(), today.getMonth(), today.getDate());
  const t = new Date(`${date}T00:00:00`);
  const b = Date.UTC(t.getFullYear(), t.getMonth(), t.getDate());
  const days = Math.round((b - a) / 86_400_000);
  if (days < 0) return 'late';
  if (days <= 1) return 'soon';
  return 'done';
}

async function actTodo(t: { id: string; willAutoPost: boolean }): Promise<void> {
  try {
    if (t.willAutoPost) await plansStore.ackTodo(t.id);
    else await plansStore.confirmTodo(t.id);
    toast.show(t.willAutoPost ? '已确认并自动入账' : '已手动入账');
    await plansStore.refresh();
  } catch (error) {
    toast.show(errText(error, '操作失败'));
  }
}

async function skipTodo(t: { id: string }): Promise<void> {
  try {
    await plansStore.skipTodo(t.id);
    toast.show('已忽略本期');
    await Promise.all([plansStore.refresh(), loadDoneTodos()]);
  } catch (error) {
    toast.show(errText(error, '操作失败'));
  }
}

async function endPlan(plan: Plan): Promise<void> {
  try {
    await plansApi.end(plan.id);
    toast.show('计划已终止');
    await plansStore.refresh();
  } catch (error) {
    toast.show(errText(error, '操作失败'));
  }
}

async function removePlan(plan: Plan): Promise<void> {
  try {
    await plansApi.delete(plan.id);
    toast.show('计划已删除');
    await plansStore.refresh();
  } catch (error) {
    toast.show(errText(error, '删除失败'));
  }
}

// ── 数据 ────────────────────────────────────────────────────────────────────
const THEME_OPTIONS = [
  { value: 'light', label: '水果硬糖', desc: '浅色 · 贴纸硬阴影' },
  { value: 'dark', label: '赛博朋克', desc: '深色 · 切角霓虹' },
  { value: 'system', label: '跟随系统', desc: '浅色 / 深色自动' },
] as const;

/** 三档：dark / light / system（system 时按系统明暗落到 cyber / candy） */
const themeChoice = computed({
  get: () => theme.choice.value as string,
  set: (v: string) => theme.set(v === 'dark' ? 'dark' : v === 'light' ? 'light' : 'system'),
});

const restoreBusy = ref(false);
/**
 * 恢复后「补发了随机口令」的账号。
 *
 * 1.0 时代的备份不含 `password_hash`，恢复时服务端会现场生成口令 ——
 * 这一块必须显示出来，否则用户恢复完就再也登不进去了。
 */
async function copyText(text: string): Promise<void> {
  try {
    await navigator.clipboard.writeText(text);
    toast.show('已复制');
  } catch {
    toast.show('复制失败，请手动选中');
  }
}

const restoredAccounts = ref<Array<{ username: string; displayName: string; role: string; password: string }>>([]);
const csvImportBusy = ref(false);
const csvImportReport = ref<{ created: number; skipped: number; problems: Array<{ line: number; reason: string }> } | null>(null);

/** 导出流水 CSV（服务端按角色决定范围：管理员全部，成员只有自己的） */
async function exportCsv(): Promise<void> {
  try {
    const file = await dataApi.exportExpensesCsv();
    saveDownload(file);
    toast.show('流水 CSV 已导出');
  } catch (error) {
    toast.show(errText(error, '导出失败'));
  }
}

/** 导入流水 CSV —— 不看归属，谁导入归谁 */
async function onCsvImportFile(event: Event): Promise<void> {
  const input = event.target as HTMLInputElement;
  const file = input.files?.[0];
  if (!file) return;
  csvImportBusy.value = true;
  csvImportReport.value = null;
  try {
    const text = await file.text();
    const report = await dataApi.importExpensesCsv(text);
    csvImportReport.value = report;
    toast.show(`已导入 ${report.created} 笔，跳过 ${report.skipped} 笔`);
    await dict.load(true);
    await plansStore.refresh();
  } catch (error) {
    toast.show(errText(error, '导入失败：请用「导出流水（CSV）」得到的表头'));
  } finally {
    csvImportBusy.value = false;
    input.value = '';
  }
}

/**
 * 恢复数据库备份 —— **整库覆盖，含账号与口令**。
 *
 * 二次确认写的不是「确定吗」，而是把后果逐条列出来：管理员账号会被换掉、
 * 多出来的本机账号会被停用。用户点下去之前应该知道这些。
 */
async function onRestoreFile(event: Event): Promise<void> {
  const input = event.target as HTMLInputElement;
  const file = input.files?.[0];
  if (!file) return;
  restoreBusy.value = true;
  try {
    const text = await file.text();
    const pkg = JSON.parse(text) as { format?: string };
    if (pkg.format !== 'suenmoney-backup') {
      toast.show('这不是数据库备份文件（format 应为 suenmoney-backup）');
      return;
    }
    const ok = window.confirm(
      '导入数据库备份会**覆盖整台机器的数据**：\n\n'
      + '· 账号与登录口令以备份为准（当前口令可能失效）\n'
      + '· 本机有、备份里没有的账号会被停用\n'
      + '· 全部账目、分类、支付方式、计划都会被覆盖\n\n'
      + '继续？',
    );
    if (!ok) return;

    const result = await dataApi.restore(pkg);
    const missing = (result.report?.needsPassword ?? []) as typeof restoredAccounts.value;
    restoredAccounts.value = missing;
    const removed = (result.report?.membersRemoved ?? []) as Array<{ username: string }>;
    toast.show(
      missing.length > 0
        ? `已恢复。备份不含口令，已为 ${missing.length} 个账号生成新口令（见上方，请立刻记下）`
        : removed.length > 0
          ? `已恢复；${removed.map((m) => m.username).join('、')} 因备份里没有已被停用`
          : '数据库已恢复',
    );
    await dict.load(true);
    await plansStore.refresh();
  } catch (error) {
    toast.show(errText(error, '恢复失败'));
  } finally {
    restoreBusy.value = false;
    input.value = '';
  }
}

async function wipeAll(): Promise<void> {
  if (!window.confirm('确定清空全部数据？此操作不可撤销。')) return;
  try {
    await dataApi.wipe();
    toast.show('数据已清空');
    await dict.load(true);
    await plansStore.refresh();
  } catch (error) {
    toast.show(errText(error, '清空失败'));
  }
}

async function resetDemo(): Promise<void> {
  if (!window.confirm('重置为演示数据？当前数据将被覆盖。')) return;
  try {
    await dataApi.resetDemo(today);
    toast.show('已重置为演示数据');
    await dict.load(true);
    await plansStore.refresh();
  } catch (error) {
    toast.show(errText(error, '重置失败'));
  }
}

// ── 家庭 ────────────────────────────────────────────────────────────────────
const members = ref<User[]>([]);
const memberSheet = ref(false);
const memberName = ref('');
const memberUsername = ref('');
const memberPassword = ref('');

async function loadMembers(): Promise<void> {
  try {
    members.value = (await usersApi.list()).users;
  } catch {
    members.value = [];
  }
}

function openMemberCreate(): void {
  memberName.value = '';
  memberUsername.value = '';
  memberPassword.value = '';
  memberSheet.value = true;
}

async function saveMember(): Promise<void> {
  if (memberUsername.value.trim() === '' || memberPassword.value.length < 8) {
    toast.show('登录名必填，口令至少 8 位');
    return;
  }
  busy.value = true;
  try {
    await usersApi.create({
      username: memberUsername.value.trim(),
      displayName: memberName.value.trim() || memberUsername.value.trim(),
      password: memberPassword.value,
    });
    toast.show('成员已添加');
    memberSheet.value = false;
    await loadMembers();
  } catch (error) {
    toast.show(errText(error, '添加失败'));
  } finally {
    busy.value = false;
  }
}

/** 成员停用：当前 /api/users 的 PATCH 不接受 isActive，等接口补上再接出来 */





// ── 已处理期次（撤销 / 恢复）────────────────────────────────────────────────
const doneTodos = ref<Array<{ id: string; planName: string; periodSeq: number; amountCents: number; repaymentDate: string; status: string }>>([]);

async function loadDoneTodos(): Promise<void> {
  try {
    const [skipped, done] = await Promise.all([
      planTodosApi.list({ status: 'skipped' }).catch(() => ({ settled: 0, todos: [] })),
      planTodosApi.list({ status: 'confirmed' }).catch(() => ({ settled: 0, todos: [] })),
    ]);
    doneTodos.value = [...skipped.todos, ...done.todos].map((t) => ({
      id: t.id,
      planName: t.planName,
      periodSeq: t.periodSeq,
      amountCents: t.amountCents,
      repaymentDate: t.repaymentDate,
      status: t.status,
    }));
  } catch {
    doneTodos.value = [];
  }
}

/** 已忽略的期次可以「恢复」成待处理；已入账的可以「撤销」（会把那笔支出一起撤掉） */
async function restoreTodo(id: string, status: string): Promise<void> {
  try {
    if (status === 'skipped') await plansStore.restoreTodo(id);
    else await plansStore.revertTodo(id);
    toast.show(status === 'skipped' ? '已恢复为待处理' : '已撤销入账');
    await Promise.all([loadDoneTodos(), plansStore.refresh()]);
  } catch (error) {
    toast.show(errText(error, '操作失败'));
  }
}

// ── 登录设备 ────────────────────────────────────────────────────────────────
const sessions = ref<Array<{ id: string; deviceLabel: string; createdAt: string; lastSeenAt: string; current: boolean }>>([]);

async function loadSessions(): Promise<void> {
  try {
    sessions.value = (await authApi.sessions()).sessions;
  } catch {
    sessions.value = [];
  }
}

async function revokeOthers(): Promise<void> {
  if (!window.confirm('让其他设备全部退出登录？')) return;
  try {
    const res = await authApi.revokeOthers();
    toast.show(`已退出 ${res.revoked} 个设备`);
    await loadSessions();
  } catch (error) {
    toast.show(errText(error, '操作失败'));
  }
}

// ── 账单导入 ────────────────────────────────────────────────────────────────
const billOpen = ref(false);

// ── 数据总览 ────────────────────────────────────────────────────────────────
const overview = ref<{ counts?: Record<string, number>; dbPath?: string; dbSizeBytes?: number } | null>(null);

async function loadOverview(): Promise<void> {
  try {
    overview.value = (await dataApi.overview()).overview as never;
  } catch {
    overview.value = null;
  }
}

// ── 备份与快照 ──────────────────────────────────────────────────────────────
const webdav = ref<{
  url: string;
  username: string;
  path: string;
  isEnabled: boolean;
  hasPassword?: boolean;
  /** 备份口令是否已在服务端设置过（口令本身永远不回传） */
  hasPassphrase?: boolean;
} | null>(null);
const webdavUrl = ref('');
const webdavUser = ref('');
const webdavPass = ref('');
/**
 * 备份口令最短长度。与 `server/src/db/repo/webdav.ts` 的 `MIN_PASSPHRASE_LENGTH` 一致
 * （6 位，2026-11-19 产品裁决）；前端只做即时提示，服务端才是最终判定。
 */
const MIN_PASSPHRASE_LENGTH = 6;
const webdavPath = ref('suenmoney');
const webdavEnabled = ref(false);
/** 备份口令：推 WebDAV 的 .mn 靠它加密，必填 */
const webdavPassphrase = ref('');
/**
 * 服务端**已经存了口令**。口令本身不回传（加密密钥不该在接口里出现），
 * 所以这里只拿布尔值判断：已设置过就不必逼用户每次改配置都重输。
 */
const webdavPassphraseSet = computed(() => webdav.value?.hasPassphrase === true);
const webdavTesting = ref(false);
const webdavMessage = ref<string | null>(null);
/**
 * 上次备份状态（服务端 `webdav_backup_status`）。
 *
 * ⚠ 以前这张卡只有一个 toast，备份到底成没成、什么时候成的、失败原因是什么
 * 全都看不到 —— 服务端轮转把刚上传的文件删掉时，界面上仍然只有一句「已上传 xxx」。
 * 所以状态必须常驻显示，而不是只靠一次性的提示。
 */
const webdavStatus = ref<{
  lastBackupAt: string | null;
  lastBackupStatus: 'success' | 'error' | null;
  lastBackupMessage: string | null;
  lastBackupFilename: string | null;
} | null>(null);

/** 上次备份时间 → 本地可读文案（UTC ISO → 本地时区） */
const webdavLastAtText = computed(() => {
  const at = webdavStatus.value?.lastBackupAt;
  if (!at) return '';
  const d = new Date(at);
  if (Number.isNaN(d.getTime())) return at;
  return d.toLocaleString('zh-CN', { hour12: false });
});


async function loadWebdav(): Promise<void> {
  try {
    const res = await webdavBackup.get();
    webdav.value = res.config;
    webdavStatus.value = res.status ?? null;
    if (res.config) {
      webdavUrl.value = res.config.url;
      webdavUser.value = res.config.username;
      webdavPath.value = res.config.path;
      webdavEnabled.value = res.config.isEnabled;
    }
  } catch {
    webdav.value = null;
    webdavStatus.value = null;
  }
}

async function saveWebdav(): Promise<void> {
  if (webdavUrl.value.trim() === '' || webdavUser.value.trim() === '') {
    toast.show('请填写 WebDAV 地址与用户名');
    return;
  }
  try {
    /*
     * 门禁：启用 WebDAV 就必须有备份口令 —— 推到远端的是整库 JSON，
     * 没有口令等于把账号与口令哈希明文放进第三方存储。
     *
     * ⚠ 判据是「**输入框里有值 或 服务端已存过**」，不能只看输入框：
     * 口令不回传，用户刷新页面后输入框必然是空的。只看输入框的话，
     * 已经设过口令的人哪怕只改一下路径，都会被自己拦在门外（前端门禁误报）。
     */
    const typed = webdavPassphrase.value.trim();
    if (typed !== '' && typed.length < MIN_PASSPHRASE_LENGTH) {
      toast.show(`备份口令至少 ${MIN_PASSPHRASE_LENGTH} 位`);
      return;
    }
    if (webdavEnabled.value && typed === '' && !webdavPassphraseSet.value) {
      toast.show(`启用 WebDAV 前请设置至少 ${MIN_PASSPHRASE_LENGTH} 位的备份口令`);
      return;
    }
    await webdavBackup.save({
      url: webdavUrl.value.trim(),
      username: webdavUser.value.trim(),
      ...(webdavPass.value !== '' ? { password: webdavPass.value } : {}),
      path: webdavPath.value.trim() || 'suenmoney',
      isEnabled: webdavEnabled.value,
      // 只在真的输入了新口令时才发；不发 = 服务端保留原口令
      ...(typed !== '' ? { passphrase: typed } : {}),
    });
    // 已提交的密钥不留在输入框里：密码与备份口令都是「写一次、之后不回显」
    webdavPass.value = '';
    webdavPassphrase.value = '';
    toast.show('WebDAV 配置已保存');
    await loadWebdav();
  } catch (error) {
    toast.show(errText(error, '保存失败'));
  }
}

async function testWebdav(): Promise<void> {
  webdavTesting.value = true;
  webdavMessage.value = null;
  try {
    const res = await webdavBackup.test({
      url: webdavUrl.value.trim(),
      username: webdavUser.value.trim(),
      ...(webdavPass.value !== '' ? { password: webdavPass.value } : {}),
      path: webdavPath.value.trim(),
    });
    webdavMessage.value = res.message;
  } catch (error) {
    webdavMessage.value = errText(error, '测试失败');
  } finally {
    webdavTesting.value = false;
  }
}

async function runWebdavBackup(): Promise<void> {
  try {
    const res = await webdavBackup.run();
    toast.show(`已上传 ${res.filename}`);
  } catch (error) {
    toast.show(errText(error, '备份失败'));
  } finally {
    // 无论成败都要刷新状态：服务端刚写了 lastBackupStatus（含失败原因）
    await loadWebdav();
  }
}

async function downloadBackup(): Promise<void> {
  try {
    const file = await dataApi.backup();
    saveDownload(file);
    toast.show('备份文件已开始下载');
  } catch (error) {
    toast.show(errText(error, '下载失败'));
  }
}

// ── 我的账号 ────────────────────────────────────────────────────────────────
const me = ref<User | null>(null);
const myDisplayName = ref('');

/** 数据库备份 / WebDAV 只对管理员开放 */
const isAdmin = computed(() => me.value?.role === 'admin');
const currentPassword = ref('');
const newPassword = ref('');

async function loadMe(): Promise<void> {
  try {
    const res = await authApi.me();
    me.value = res.user;
    myDisplayName.value = res.user.displayName;
  } catch {
    me.value = null;
  }
}

async function saveMyName(): Promise<void> {
  const name = myDisplayName.value.trim();
  if (name === '') {
    toast.show('显示名不能为空');
    return;
  }
  try {
    await authApi.updateMe(name);
    toast.show('显示名已更新');
    await loadMembers();
  } catch (error) {
    toast.show(errText(error, '保存失败'));
  }
}

async function changePassword(): Promise<void> {
  if (newPassword.value.length < 8) {
    toast.show('新口令至少 8 位');
    return;
  }
  try {
    const res = await authApi.changePassword(currentPassword.value, newPassword.value);
    currentPassword.value = '';
    newPassword.value = '';
    toast.show(res.message || '口令已修改');
  } catch (error) {
    toast.show(errText(error, '修改失败：当前口令不对？'));
  }
}

// ── 检查更新（服务端 / 套件）───────────────────────────────────────────────
// Web 端只跑在 Docker 或 fnOS 里，没有「App 更新」这回事：
//   Docker → 提示去拉新镜像（容器里没有覆盖安装）；
//   fnOS   → 服务端把 .fpk 拉到本地缓存，这里给下载链接让用户手动覆盖安装。
const serverUpdate = ref<ServerUpdateResult | null>(null);
const updateBusy = ref(false);

async function checkUpdate(): Promise<void> {
  updateBusy.value = true;
  try {
    const r = await updateApi.checkServerUpdate(true);
    serverUpdate.value = r;
    if (!r.available) {
      toast.show(`已是最新版本（v${r.currentVersion}）`);
      return;
    }
    if (r.deployMode === 'docker') {
      toast.show(`发现新版本 v${r.latestVersion}：请拉取最新镜像后重启容器`);
    } else if (r.artifact) {
      toast.show(`发现新版本 v${r.latestVersion}：点「下载套件」手动覆盖安装`);
    } else {
      toast.show(`发现新版本 v${r.latestVersion}：产物正在后台拉取，稍后再点一次`);
    }
  } catch (error) {
    toast.show(errText(error, '检查更新失败'));
  } finally {
    updateBusy.value = false;
  }
}

/** fnOS 部署：下载套件包（Docker 部署没有这一步） */
async function downloadSuite(): Promise<void> {
  const r = serverUpdate.value;
  if (!r?.artifact) return;
  const url = updateApi.serverDownloadUrl(r);
  if (url === '') {
    toast.show('下载地址不可用，请稍后重试');
    return;
  }
  window.open(url, '_blank');
}

void [toggleCat];

onMounted(() => {
  void dict.load().catch(() => undefined);
  void plansStore.refresh().catch(() => undefined);
  void loadMembers();
  void loadMe();
  void loadWebdav();
  void loadDoneTodos();
  void loadSessions();
  void loadOverview();
  if (catRail.value === '') catRail.value = dict.rootCategories[0]?.id ?? '';
});
</script>

<template>
  <div class="stack">
    <!-- 分区切换（原型 .settings-tabs / .stab：下划线式页签） -->
    <div class="settings-tabs" role="tablist" aria-label="设置分区">
      <button
        v-for="t in TABS"
        :key="t.value"
        type="button"
        role="tab"
        class="stab"
        :class="{ 'is-on': tab === t.value }"
        :aria-selected="tab === t.value"
        @click="tab = t.value as 'ledger' | 'plans' | 'data' | 'household'"
      >
        {{ t.label }}
      </button>
    </div>

    <!-- ════════ 账目：分类 + 支付方式 ════════ -->
    <template v-if="tab === 'ledger'">
      <!-- 分类管理：**仅管理员**。移动端只读，增删改一律在服务端做（2026-11-03 裁定） -->
      <PCard v-if="isAdmin">
        <div class="card-h">
          <POrb :icon="Tag" tone="var(--accent)" ink="var(--accent-ink)" />
          <span class="card-t">分类管理</span>
          <PBtn size="sm" :icon="Plus" style="margin-left: auto" @click="openCatCreate">新增类别</PBtn>
        </div>

        <div class="cat-admin">
          <!-- 左：一级分类导航（带二级数量） -->
          <div class="cat-rail">
            <button
              v-for="root in dict.rootCategories"
              :key="root.id"
              type="button"
              class="cat-rail-btn"
              :class="{ 'is-on': catRail === root.id }"
              @click="catRail = root.id"
            >
              <PCatIcon :category-id="root.id" :size="18" />
              <span style="flex: 1 1 auto">{{ root.name }}</span>
              <span class="tiny muted mono">{{ root.children.length }}</span>
            </button>
          </div>

          <!-- 右：当前一级下的二级分类 -->
          <div>
            <div class="split" style="margin-bottom: 8px">
              <span class="tiny muted mono">{{ currentRoot?.name ?? '' }} · 分类</span>
              <span style="margin-left: auto" />
              <PBtn size="sm" variant="ghost" :icon="Plus" @click="openCatCreateChild">新增分类</PBtn>
              <PBtn v-if="currentRoot" size="sm" variant="ghost" :icon="Pencil" @click="openCatEdit(currentRoot)">
                编辑类别
              </PBtn>
              <PBtn v-if="currentRoot" size="sm" variant="ghost" :icon="Trash2" @click="removeCat(currentRoot)">
                删除
              </PBtn>
            </div>
            <div class="cat-kid-list">
              <div v-for="child in railChildren" :key="child.id" class="cat-kid">
                <PCatIcon :category-id="child.id" :size="26" />
                <span style="flex: 1 1 auto; min-width: 0">
                  <span style="font-size: 12px; font-weight: 600; display: block">
                    {{ child.name }}
                    <PTag v-if="!child.isEnabled" tone="warn">已停用</PTag>
                  </span>
                  <span class="tiny muted" style="display: block">{{ child.expenseCount }} 笔引用</span>
                </span>
                <PIconBtn :icon="Pencil" label="编辑分类" @click="openCatEdit(child)" />
                <PIconBtn :icon="Trash2" label="删除分类" @click="removeCat(child)" />
              </div>
              <PEmpty v-if="railChildren.length === 0" :icon="Tag">这个一级分类下还没有二级分类</PEmpty>
            </div>
            <div class="hint" style="margin-top: 10px">
              分类与支付方式均为软删除：已有流水引用时拒绝删除，只能停用。
            </div>
          </div>
        </div>
      </PCard>

      <!-- 支付方式：**仅管理员**（同分类管理） -->
      <PCard v-if="isAdmin">
        <div class="card-h">
          <POrb :icon="CreditCard" tone="var(--sky)" ink="#1E293B" />
          <span class="card-t">支付方式</span>
          <PBtn size="sm" :icon="Plus" style="margin-left: auto" @click="openPayCreate">新增</PBtn>
        </div>
        <PEmpty v-if="dict.paymentMethods.length === 0" :icon="Wallet">还没有支付方式</PEmpty>
        <div v-for="p in dict.paymentMethods" :key="p.id" class="set-row">
          <span class="set-ic"><PPayIcon :name="p.name" :icon="p.icon" :size="18" /></span>
          <span class="set-body">
            <span class="set-t">{{ p.name }}</span>
            <span v-if="p.type === 'credit'" class="set-s">
              {{ p.billingDay }} 日账单 · {{ p.repaymentDay }} 日还款
            </span>
          </span>
          <PBtn size="sm" variant="ghost" @click="openMerge(p)">合并</PBtn>
          <PIconBtn :icon="Pencil" label="编辑" @click="openPayEdit(p)" />
          <PIconBtn :icon="Trash2" label="删除" @click="removePay(p)" />
        </div>
      </PCard>
    </template>

    <!-- ════════ 计划 ════════ -->
    <template v-else-if="tab === 'plans'">
      <PCard>
        <div class="card-h">
          <span class="card-t">还款计划</span>
          <span class="card-cap">进行中 {{ plansStore.activePlans.length }} · 已结束
            {{ plansStore.endedPlans.length }}</span>
          <PBtn size="sm" :icon="Plus" style="margin-left: auto" @click="openPlanCreate">新建计划</PBtn>
        </div>
        <PEmpty v-if="plansStore.plans.length === 0" :icon="CalendarDays">还没有计划</PEmpty>
        <div v-for="p in plansStore.plans" :key="p.id" class="set-row plan-row">
          <PCatIcon :category-id="p.categoryId" :size="26" />
          <span class="set-body">
            <span class="set-t">
              {{ p.name }}
              <PTag v-if="p.state === 'ended'" tone="dash">已结束</PTag>
              <PTag v-else-if="p.autoPost" tone="accent">自动</PTag>
            </span>
            <span class="set-s">
              {{ planSeq(p) }} · 每期 {{ formatYuan(p.amountCents) }}
              <template v-if="p.progress.nextDueDate"> · 下次 {{ formatMonthDay(p.progress.nextDueDate) }}</template>
            </span>
            <!-- 进度刻度：最多 12 段（360 期房贷逐期画只会变一片灰点） -->
            <span class="plan-ticks" :aria-label="`已还 ${p.progress.paidCount} / ${planTotal(p)} 期`">
              <i
                v-for="seg in 12"
                :key="seg"
                :class="{ 'is-done': seg <= Math.round((p.progress.paidCount / Math.max(1, planTotal(p))) * 12) }"
              />
            </span>
          </span>
          <details class="more-menu">
            <summary>更多</summary>
            <div class="more-menu-pop">
              <button v-if="p.state === 'active'" type="button" @click="endPlan(p)">终止计划</button>
              <button type="button" class="is-danger" @click="removePlan(p)">删除计划</button>
            </div>
          </details>
        </div>
      </PCard>

      <PCard v-if="doneTodos.length > 0">
        <div class="card-h">
          <span class="card-t">已处理 / 已忽略</span>
          <span class="card-cap">{{ doneTodos.length }} 条</span>
        </div>
        <div v-for="t in doneTodos" :key="t.id" class="set-row">
          <span class="set-body">
            <span class="set-t">
              {{ t.planName }} · {{ t.periodSeq }} 期
              <PTag :tone="t.status === 'skipped' ? 'dash' : 'accent'">
                {{ t.status === 'skipped' ? '已忽略' : '已入账' }}
              </PTag>
            </span>
            <span class="set-s">{{ t.repaymentDate }} · {{ formatYuan(t.amountCents) }}</span>
          </span>
          <PBtn size="sm" variant="ghost" @click="restoreTodo(t.id, t.status)">
            {{ t.status === 'skipped' ? '恢复' : '撤销' }}
          </PBtn>
        </div>
      </PCard>

      <PCard>
        <div class="card-h">
          <span class="card-t">待处理期次</span>
          <span class="card-cap">{{ plansStore.dueTodos.length }} 笔</span>
        </div>
        <PEmpty v-if="plansStore.dueTodos.length === 0" :icon="Check">没有待处理的期次</PEmpty>
        <div v-for="t in plansStore.dueTodos" :key="t.id" class="set-row">
          <i class="todo-mark" :class="`is-${urgencyTone(t.repaymentDate)}`" style="height: 24px" />
          <span class="set-body">
            <span class="set-t">{{ t.periodSeq }}期 · {{ t.planName }}</span>
            <span class="set-s">{{ formatMonthDay(t.repaymentDate) }} · {{ formatYuan(t.amountCents) }}</span>
          </span>
          <PBtn size="sm" variant="primary" @click="actTodo(t)">
            {{ t.willAutoPost ? '确认' : '入账' }}
          </PBtn>
          <details class="more-menu">
            <summary>更多</summary>
            <div class="more-menu-pop">
              <button type="button" class="is-danger" @click="skipTodo(t)">忽略本期</button>
            </div>
          </details>
        </div>
      </PCard>
    </template>

    <!-- ════════ 数据 ════════ -->
    <template v-else-if="tab === 'data'">
      <PCard>
        <div class="card-h">
          <span class="card-t">主题</span>
        </div>
        <div class="theme-cards theme-cards--3">
          <button
            v-for="opt in THEME_OPTIONS"
            :key="opt.value"
            type="button"
            class="theme-card"
            :class="{ 'is-on': themeChoice === opt.value }"
            @click="themeChoice = opt.value"
          >
            <span class="theme-prev">
              <i :class="opt.value === 'light' ? 'tp-candy' : opt.value === 'dark' ? 'tp-cyber' : 'tp-system'" />
            </span>
            <span style="font-size: 12px; font-weight: 700">{{ opt.label }}</span>
            <span class="tiny muted">{{ opt.desc }}</span>
          </button>
        </div>
      </PCard>

      <!-- ① 数据库备份（仅管理员）：JSON = 整个数据库，导入即覆盖 -->
      <PCard v-if="isAdmin">
        <div class="card-h">
          <span class="card-t">数据库备份</span>
          <span class="card-cap">JSON · 仅管理员</span>
        </div>
        <p class="hint" style="margin: 0 0 10px">
          包含<strong>整个数据库</strong>：全部账目、分类、支付方式、计划，以及<strong>账号与登录口令</strong>。
          导入是<strong>覆盖</strong>式的 —— 恢复出来的机器用原来的口令就能直接登录。
          文件等同于「整库 + 登录凭据」，请妥善保管。
        </p>
        <div class="split">
          <PBtn :icon="Database" @click="downloadBackup">导出数据库备份</PBtn>
          <label class="btn btn--ghost" style="cursor: pointer">
            {{ restoreBusy ? '恢复中…' : '导入数据库备份' }}
            <input type="file" accept="application/json,.json" style="display: none" @change="onRestoreFile" />
          </label>
        </div>

        <div v-if="restoredAccounts.length" class="restored-box">
          <p class="restored-title">⚠️ 备份里没有口令，已为下列账号生成新口令</p>
          <p class="hint" style="margin: 0 0 8px">
            这些账号原本的口令不在备份里，现在用下面的口令登录，登进去后<strong>请立即修改</strong>。
            关掉这张卡就找不回来了。
          </p>
          <div v-for="acc in restoredAccounts" :key="acc.username" class="restored-row">
            <span class="restored-user">{{ acc.username }}<span class="tiny muted">（{{ acc.displayName }} · {{ acc.role === 'admin' ? '管理员' : '成员' }}）</span></span>
            <code class="restored-pwd" @click="copyText(acc.password)">{{ acc.password }}</code>
          </div>
          <PBtn size="sm" variant="ghost" @click="restoredAccounts = []">我已记下，关闭</PBtn>
        </div>
      </PCard>

      <!-- ② 流水（所有用户）：CSV，导出只给自己的，导入归自己 -->
      <PCard>
        <div class="card-h">
          <span class="card-t">流水</span>
          <span class="card-cap">CSV · 谁导入归谁</span>
        </div>
        <p class="hint" style="margin: 0 0 10px">
          只含流水本身。{{ isAdmin ? '你是管理员，导出的包含所有人记的。' : '导出的只有你自己记的。' }}
          导入时<strong>不看原归属，一律记到导入者名下</strong>；分类与支付方式按名称匹配，对不上的行会跳过并提示原因。
        </p>
        <div class="split">
          <PBtn @click="exportCsv">导出流水（CSV）</PBtn>
          <label class="btn btn--ghost" style="cursor: pointer">
            {{ csvImportBusy ? '导入中…' : '导入流水（CSV）' }}
            <input type="file" accept="text/csv,.csv" style="display: none" @change="onCsvImportFile" />
          </label>
        </div>
        <p v-if="csvImportReport" class="hint" style="margin-top: 8px">
          已导入 <b>{{ csvImportReport.created }}</b> 笔，跳过 <b>{{ csvImportReport.skipped }}</b> 笔。
          <template v-if="csvImportReport.problems.length">
            <br />{{ csvImportReport.problems.map((p) => `第 ${p.line} 行：${p.reason}`).join('；') }}
          </template>
        </p>
      </PCard>

      <!-- ③ 账单导入（微信 / 支付宝）—— 额外的第三方格式解析，与上面的通用 CSV 互不影响 -->
      <PCard>
        <div class="card-h">
          <span class="card-t">账单导入（微信 / 支付宝）</span>
        </div>
        <p class="hint" style="margin: 0 0 10px">识别第三方账单导出的原始格式，逐条确认后再入库。</p>
        <div class="split">
          <PBtn variant="primary" @click="billOpen = true">选择账单文件</PBtn>
        </div>
      </PCard>

      <!-- ④ WebDAV：数据库备份推到远端，必须先用口令加密成 .mn -->
      <PCard v-if="isAdmin">
        <div class="card-h">
          <span class="card-t">WebDAV 备份</span>
          <span class="card-cap">.mn 口令加密</span>
        </div>
        <p class="hint" style="margin: 0 0 10px">
          推到远端的备份是<strong>口令加密</strong>的 <code>.mn</code> 文件（先压缩再加密）。
          没有口令无法解开 —— 这是明文 JSON 不进第三方存储的唯一办法。
        </p>
        <div class="split">
          <PBtn v-if="webdav?.isEnabled" variant="primary" @click="runWebdavBackup">
            立即上传到 WebDAV
          </PBtn>
        </div>
        <!-- 上次备份结果常驻显示：toast 会消失，状态不会 -->
        <p v-if="webdavStatus?.lastBackupAt" class="set-s" style="display: block; margin-top: 8px">
          <template v-if="webdavStatus.lastBackupStatus === 'success'">
            ✅ 上次备份成功：{{ webdavLastAtText }}
            <template v-if="webdavStatus.lastBackupFilename">
              · <code>{{ webdavStatus.lastBackupFilename }}</code>
            </template>
          </template>
          <template v-else>
            ❌ 上次备份失败：{{ webdavLastAtText }}
            <template v-if="webdavStatus.lastBackupMessage">
              · {{ webdavStatus.lastBackupMessage }}
            </template>
          </template>
        </p>
        <p v-else class="set-s" style="display: block; margin-top: 8px">
          还没有备份记录。
        </p>
        <div class="stack--sm" style="margin-top: 12px">
          <PField label="WebDAV 地址" id="wd-url">
            <PInput id="wd-url" v-model="webdavUrl" placeholder="https://dav.example.com/suenmoney" />
          </PField>
          <div class="g2" style="gap: 8px">
            <PField label="用户名" id="wd-user">
              <PInput id="wd-user" v-model="webdavUser" placeholder="user" />
            </PField>
            <PField label="口令（留空表示不改）" id="wd-pass">
              <PInput id="wd-pass" v-model="webdavPass" type="password" placeholder="••••••" />
            </PField>
          </div>
          <PField label="远端目录" id="wd-path">
            <PInput id="wd-path" v-model="webdavPath" placeholder="suenmoney" />
          </PField>
          <PField label="备份口令（必填，用于加密 .mn）" id="wd-mn">
            <PInput
              id="wd-mn"
              v-model="webdavPassphrase"
              type="password"
              :placeholder="webdavPassphraseSet ? '已设置，留空表示不改' : `至少 ${MIN_PASSPHRASE_LENGTH} 位，务必记住`"
            />
            <span class="set-s" style="display: block; margin-top: 4px">
              {{ webdavPassphraseSet ? '✅ 已设置备份口令（服务端不保存明文回显；忘记口令将无法解密备份）' : '⚠️ 尚未设置备份口令 —— 推送到 WebDAV 前必须设置' }}
            </span>
          </PField>
          <div class="set-row" style="padding: 4px 0">
            <span class="set-body">
              <span class="set-t">启用 WebDAV 备份</span>
              <span class="set-s">启用后可一键把加密备份推到你的私有云</span>
            </span>
            <PSwitch :checked="webdavEnabled" label="启用" @change="(v) => (webdavEnabled = v)" />
          </div>
          <div class="split">
            <PBtn :disabled="webdavTesting" @click="testWebdav">{{ webdavTesting ? '测试中…' : '测试连接' }}</PBtn>
            <PBtn variant="primary" @click="saveWebdav">保存配置</PBtn>
            <PTag v-if="webdavMessage" tone="dash">{{ webdavMessage }}</PTag>
          </div>
        </div>
      </PCard>

      <!-- 服务端 / 套件更新（仅管理员）：Docker 只提示拉镜像，fnOS 给套件下载 -->
      <PCard v-if="isAdmin">
        <div class="card-h">
          <span class="card-t">检查更新</span>
          <span class="card-cap">{{ serverUpdate?.deployMode === 'fnos' ? 'fnOS 套件' : 'Docker 镜像' }}</span>
        </div>
        <p class="hint" style="margin: 0 0 10px">
          {{ serverUpdate?.deployMode === 'docker'
            ? 'Docker 部署：有新版本时拉取最新镜像并重启容器即可。'
            : 'fnOS 套件：有新版本时可下载 .fpk 后在应用中心手动覆盖安装，数据不动。' }}
        </p>
        <div class="split">
          <PBtn :disabled="updateBusy" @click="checkUpdate">
            {{ updateBusy ? '检查中…' : '检查更新' }}
          </PBtn>
          <PBtn
            v-if="serverUpdate?.available && serverUpdate?.artifact"
            variant="primary"
            @click="downloadSuite"
          >
            下载套件（{{ Math.round((serverUpdate.artifact.size ?? 0) / 1024 / 1024) }} MB）
          </PBtn>
          <span v-if="serverUpdate" class="tiny muted">
            当前 v{{ serverUpdate.currentVersion }}
            <template v-if="serverUpdate.available"> → 最新 v{{ serverUpdate.latestVersion }}</template>
            <template v-else>（已是最新）</template>
          </span>
        </div>
      </PCard>

      <PCard v-if="overview">
        <div class="card-h">
          <span class="card-t">数据总览</span>
        </div>
        <div class="set-row" v-for="(v, k) in overview.counts ?? {}" :key="k">
          <span class="set-body"><span class="set-t">{{ k }}</span></span>
          <b class="mono">{{ v }}</b>
        </div>
        <p v-if="overview.dbSizeBytes" class="hint" style="margin-top: 8px">
          数据库 {{ Math.round(overview.dbSizeBytes / 1024) }} KB
        </p>
      </PCard>

      <PCard>
        <div class="card-h">
          <span class="card-t">关于</span>
          <span class="card-cap">{{ buildStamp }}</span>
        </div>
        <div class="about-card">
          <BrandMark :size="68" />
          <div>
            <div class="about-name">SuenMoney</div>
            <div class="about-slogan">一笔一笔，把家记清楚</div>
          </div>
          <div class="about-meta">
            <span>{{ buildStamp.split(' · ')[0] }}</span>
            <span>单账本</span>
            <span>整数分</span>
            <span>只记支出</span>
          </div>
          <div class="tiny muted">卡片配色取账本色 16 槽（存色号不存色值），换主题时整体重排。</div>
        </div>
      </PCard>

      <PCard>
        <div class="card-h">
          <span class="card-t">危险操作</span>
          <span class="card-cap">不可撤销</span>
        </div>
        <div class="danger-zone">
          <div class="split">
            <span style="flex: 1 1 auto">
              <b style="font-size: 12.5px">清空全部数据</b>
              <div class="tiny muted">删除所有流水、计划与待办，不可恢复</div>
            </span>
            <PBtn size="sm" variant="danger" @click="wipeAll">清空</PBtn>
          </div>
          <div class="split">
            <span style="flex: 1 1 auto">
              <b style="font-size: 12.5px">重置为演示数据</b>
              <div class="tiny muted">恢复初始演示账本</div>
            </span>
            <PBtn size="sm" variant="ghost" @click="resetDemo">重置</PBtn>
          </div>
        </div>
      </PCard>
    </template>

    <!-- ════════ 家庭 ════════ -->
    <template v-else>
      <PCard>
        <div class="card-h">
          <span class="card-t">成员</span>
          <span class="card-cap">{{ members.length }} 人</span>
          <PBtn size="sm" :icon="Plus" style="margin-left: auto" @click="openMemberCreate">添加成员</PBtn>
        </div>
        <PEmpty v-if="members.length === 0" :icon="Users">还没有成员</PEmpty>
        <div v-for="m in members" :key="m.id" class="set-row">
          <span class="set-body">
            <span class="set-t">{{ m.displayName }}</span>
            <span class="set-s">@{{ m.username }}</span>
          </span>
          <PTag v-if="m.role === 'admin'" tone="accent">管理员</PTag>
        </div>
      </PCard>
      <PCard>
        <div class="card-h">
          <span class="card-t">登录设备</span>
          <span class="card-cap">{{ sessions.length }} 个会话</span>
          <PBtn size="sm" variant="ghost" style="margin-left: auto" @click="revokeOthers">其他设备退出</PBtn>
        </div>
        <PEmpty v-if="sessions.length === 0" :icon="Users">没有会话记录</PEmpty>
        <div v-for="sn in sessions" :key="sn.id" class="set-row">
          <span class="set-body">
            <span class="set-t">
              {{ sn.deviceLabel }}
              <PTag v-if="sn.current" tone="accent">当前</PTag>
            </span>
            <span class="set-s">最近活跃 {{ sn.lastSeenAt }}</span>
          </span>
        </div>
      </PCard>

      <PCard v-if="me">
        <div class="card-h">
          <span class="card-t">我的账号</span>
          <span class="card-cap">@{{ me.username }}</span>
        </div>
        <div class="split" style="align-items: flex-end">
          <PField label="显示名" id="me-name" style="flex: 1 1 200px">
            <PInput id="me-name" v-model="myDisplayName" />
          </PField>
          <PBtn @click="saveMyName">保存</PBtn>
        </div>
        <div class="g2" style="gap: 8px; margin-top: 12px">
          <PField label="当前口令" id="me-cur">
            <PInput id="me-cur" v-model="currentPassword" type="password" />
          </PField>
          <PField label="新口令（≥8 位）" id="me-new">
            <PInput id="me-new" v-model="newPassword" type="password" />
          </PField>
        </div>
        <p class="hint" style="margin-top: 6px">改口令后其他设备会被退出登录。</p>
        <PBtn variant="primary" style="margin-top: 8px" @click="changePassword">修改口令</PBtn>
      </PCard>
    </template>

    <BillImportModal :open="billOpen" @close="billOpen = false" @imported="() => { void dict.load(true); }" />

    <!-- ════════ 分类表单 ════════ -->
    <PSheet :open="catSheet" :title="catEditing ? '编辑分类' : '新增分类'" @close="catSheet = false">
      <PField label="名称" id="cat-name">
        <PInput id="cat-name" v-model="catName" placeholder="如：外卖" />
      </PField>
      <PField label="图标" id="cat-icon">
        <IconPicker v-model="catIcon" />
      </PField>
      <!-- 只有一级类别能选颜色；二级分类的颜色跟随一级，不单独设 -->
      <PField v-if="isRootCategory" label="颜色" id="cat-color">
        <ColorPicker v-model="catColor" />
      </PField>
      <!-- 二级分类可以移动到别的类别下（同深度平移） -->
      <PField v-if="!isRootCategory" label="归属类别" id="cat-parent">
        <select id="cat-parent" v-model="catParent" class="input">
          <option v-for="r in dict.rootCategories" :key="r.id" :value="r.id">{{ r.name }}</option>
        </select>
      </PField>
      <template #foot>
        <PBtn variant="primary" :disabled="busy" @click="saveCat">保存</PBtn>
        <PBtn variant="ghost" @click="catSheet = false">取消</PBtn>
      </template>
    </PSheet>

    <!-- ════════ 支付方式表单 ════════ -->
    <PSheet :open="paySheet" :title="payEditing ? '编辑支付方式' : '新增支付方式'" @close="paySheet = false">
      <PField label="名称" id="pay-name">
        <PInput id="pay-name" v-model="payName" placeholder="如：招商信用卡" />
      </PField>
      <PField label="图标">
        <PayIconPicker v-model="payIcon" />
      </PField>
      <PField label="类型" id="pay-type">
        <select id="pay-type" v-model="payType" class="input">
          <option value="credit">信用卡（有账单/还款日）</option>
          <option value="cash">即时结算（储蓄卡 / 电子钱包 / 现金）</option>
        </select>
      </PField>
      <template v-if="payType === 'credit'">
        <PField label="账单日" id="pay-billing">
          <PInput id="pay-billing" v-model="payBilling" type="number" placeholder="1-31" />
        </PField>
        <PField label="还款日" id="pay-repay">
          <PInput id="pay-repay" v-model="payRepay" type="number" placeholder="1-31" />
        </PField>
      </template>
      <template #foot>
        <PBtn variant="primary" :disabled="busy" @click="savePay">保存</PBtn>
        <PBtn variant="ghost" @click="paySheet = false">取消</PBtn>
      </template>
    </PSheet>

    <!-- ════════ 支付方式合并 ════════ -->
    <PSheet :open="mergeSheet" title="合并支付方式" @close="mergeSheet = false">
      <p class="hint">
        把「{{ mergeFrom?.name }}」下的全部流水转到另一个支付方式，然后停用「{{ mergeFrom?.name }}」。
        这一步在服务端一个事务里完成，不会出现「转了一半」。
      </p>
      <PField label="转到" id="merge-to">
        <select id="merge-to" v-model="mergeTo" class="input">
          <option v-for="p in dict.paymentMethods.filter((x) => x.id !== mergeFrom?.id)" :key="p.id" :value="p.id">
            {{ p.name }}
          </option>
        </select>
      </PField>
      <template #foot>
        <PBtn variant="primary" :disabled="busy" @click="runMerge">合并</PBtn>
        <PBtn variant="ghost" @click="mergeSheet = false">取消</PBtn>
      </template>
    </PSheet>

    <!-- ════════ 计划表单 ════════ -->
    <PSheet :open="planSheet" title="新建计划" @close="planSheet = false">
      <PField label="名称" id="plan-name">
        <PInput id="plan-name" v-model="planName" placeholder="如：房贷" />
      </PField>
      <PField label="分类" id="plan-cat">
        <select id="plan-cat" v-model="planCategory" class="input">
          <option v-for="r in dict.rootCategories" :key="r.id" :value="r.id">{{ r.name }}</option>
        </select>
      </PField>
      <PField label="支付方式" id="plan-pay">
        <select id="plan-pay" v-model="planPayment" class="input">
          <option v-for="p in dict.usablePaymentMethods" :key="p.id" :value="p.id">{{ p.name }}</option>
        </select>
      </PField>
      <PField label="每期金额" id="plan-amount">
        <PInput id="plan-amount" v-model="planAmount" placeholder="1000.00" />
      </PField>
      <PField label="期数" id="plan-periods">
        <PInput id="plan-periods" v-model="planPeriods" type="number" />
      </PField>
      <PField label="首期还款日" id="plan-due">
        <input id="plan-due" v-model="planFirstDue" type="date" class="input" />
      </PField>
      <div class="set-row">
        <span class="set-body">
          <span class="set-t">到期自动入账</span>
          <span class="set-s">关闭则每期需要手动点「入账」</span>
        </span>
        <PSwitch :checked="planAutoPost" label="自动入账" @change="(v) => (planAutoPost = v)" />
      </div>
      <template #foot>
        <PBtn variant="primary" :disabled="busy" @click="savePlan">创建</PBtn>
        <PBtn variant="ghost" @click="planSheet = false">取消</PBtn>
      </template>
    </PSheet>

    <!-- ════════ 成员表单 ════════ -->
    <PSheet :open="memberSheet" title="添加成员" @close="memberSheet = false">
      <PField label="登录名" id="member-username">
        <PInput id="member-username" v-model="memberUsername" placeholder="小写字母" />
      </PField>
      <PField label="显示名" id="member-name">
        <PInput id="member-name" v-model="memberName" placeholder="界面上显示的名字" />
      </PField>
      <PField label="初始口令（至少 8 位）" id="member-password">
        <PInput id="member-password" v-model="memberPassword" type="password" />
      </PField>
      <template #foot>
        <PBtn variant="primary" :disabled="busy" @click="saveMember">添加</PBtn>
        <PBtn variant="ghost" @click="memberSheet = false">取消</PBtn>
      </template>
    </PSheet>
  </div>
</template>

<style scoped>
.set-group + .set-group {
  margin-top: 10px;
  padding-top: 10px;
  border-top: 1px dashed var(--line);
}

/* 恢复后补发的口令：必须一眼看到、能一键复制 */
.restored-box {
  margin-top: 12px;
  padding: 12px;
  border-radius: var(--r-md);
  background: var(--surface2);
  border: 2px solid var(--danger);
}
.restored-title {
  margin: 0 0 6px;
  font-size: 12px;
  font-weight: 700;
  color: var(--danger);
}
.restored-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 6px 0;
  border-bottom: 1px dashed var(--line);
}
.restored-row:last-of-type { border-bottom: 0; }
.restored-user { font-size: 12px; font-weight: 600; }
.restored-pwd {
  font-family: var(--font-mono);
  font-size: 13px;
  padding: 4px 10px;
  border-radius: 6px;
  background: var(--surface);
  border: 1px solid var(--line);
  cursor: pointer;
  user-select: all;
}
</style>
