<template>
  <div>
    <PageHeader title="预约管理" desc="预约列表与详情。所有状态动作都在详情抽屉里执行（列表接口不返回 allowedActions）。">
      <template #actions>
        <el-button :loading="loading" @click="load">刷新</el-button>
      </template>
    </PageHeader>

    <el-card shadow="never">
      <FilterBar :loading="loading" @search="onSearch" @reset="onReset">
        <el-form-item label="状态">
          <el-select v-model="query.status" placeholder="全部" clearable style="width: 150px">
            <el-option
              v-for="s in RESERVATION_STATUS"
              :key="s.value"
              :label="s.label"
              :value="s.value"
            />
          </el-select>
        </el-form-item>
        <el-form-item label="资源 ID">
          <el-input v-model="query.resourceId" placeholder="如 4" clearable style="width: 110px" />
        </el-form-item>
        <el-form-item label="用户 ID">
          <el-input v-model="query.userId" placeholder="如 2" clearable style="width: 110px" />
        </el-form-item>
        <el-form-item>
          <span class="rf-muted" style="font-size: 12px">
            列表接口不支持时间范围筛选，可按状态 / 资源 / 用户精确筛选
          </span>
        </el-form-item>
      </FilterBar>

      <DataTable
        :columns="columns"
        :rows="list"
        :total="total"
        :page="query.page"
        :size="query.size"
        :loading="loading"
        empty-text="没有符合条件的预约"
        @change-page="onPage"
        @change-size="onSize"
      >
        <template #col-reservationNo="{ row }">
          <el-button link type="primary" class="rf-mono" @click="openDetail(row.id)">
            {{ row.reservationNo }}
          </el-button>
        </template>

        <template #col-resource="{ row }">
          <div>{{ row.resourceName }}</div>
          <div class="rf-muted rf-mono" style="font-size: 12px">{{ row.resourceCode }}</div>
        </template>

        <template #col-username="{ row }">
          <div>{{ row.username }}</div>
          <div class="rf-muted" style="font-size: 12px">#{{ row.userId }}</div>
        </template>

        <template #col-range="{ row }">
          <span class="rf-mono">{{ formatRange(row.startTime, row.endTime) }}</span>
        </template>

        <template #col-status="{ row }">
          <StatusTag type="reservation" :value="row.status" :label="row.statusLabel" />
        </template>

        <template #col-resourceStatus="{ row }">
          <StatusTag
            v-if="row.resourceStatus"
            type="resource"
            :value="row.resourceStatus"
            :label="resourceStatusLabel(row.resourceStatus)"
          />
          <span v-else class="rf-muted">—</span>
        </template>

        <template #col-deposit="{ row }">
          <template v-if="row.deposit">
            <StatusTag type="deposit" :value="row.deposit.state" />
            <span class="rf-mono" style="margin-left: 6px">¥{{ formatMoney(row.deposit.frozen) }}</span>
          </template>
          <span v-else class="rf-muted">—</span>
        </template>

        <template #col-createdAt="{ row }">
          <span class="rf-mono">{{ formatTime(row.createdAt) }}</span>
        </template>

        <!-- 列表只放「详情」：动作按钮全部在抽屉里按 allowedActions 渲染 -->
        <template #col-actions="{ row }">
          <el-button link type="primary" @click="openDetail(row.id)">详情</el-button>
        </template>
      </DataTable>
    </el-card>

    <!-- ==================== 详情抽屉 ==================== -->
    <el-drawer
      v-model="drawer.visible"
      size="760px"
      :title="detail?.reservationNo || '预约详情'"
      @closed="onDrawerClosed"
    >
      <div v-loading="detailLoading">
        <!-- 头部：单号 + 状态 -->
        <div style="display: flex; align-items: center; gap: 10px; margin-bottom: 12px">
          <span class="rf-mono" style="font-size: 16px">{{ detail?.reservationNo }}</span>
          <StatusTag type="reservation" :value="detail?.status" :label="detail?.statusLabel" />
          <el-tag v-if="detail?.needReview" size="small" type="warning" effect="plain">
            需审核资源
          </el-tag>
        </div>

        <!-- 动作结果的一次性字段（仅在动作响应里有，展示一次） -->
        <el-alert
          v-if="lastResult"
          :title="lastResult"
          type="success"
          :closable="true"
          show-icon
          style="margin-bottom: 12px"
          @close="lastResult = ''"
        />

        <el-descriptions :column="2" border size="small">
          <el-descriptions-item label="资源">
            {{ detail?.resourceName }}
            <span class="rf-muted rf-mono">（{{ detail?.resourceCode }}）</span>
          </el-descriptions-item>
          <el-descriptions-item label="资源类型">
            {{ resourceTypeLabel(detail?.resourceType) }}
          </el-descriptions-item>
          <el-descriptions-item label="预约人">
            {{ detail?.username }} <span class="rf-muted">#{{ detail?.userId }}</span>
          </el-descriptions-item>
          <el-descriptions-item label="资源当前状态">
            <StatusTag
              v-if="detail?.resourceStatus"
              type="resource"
              :value="detail.resourceStatus"
              :label="resourceStatusLabel(detail.resourceStatus)"
            />
            <span v-else class="rf-muted">—</span>
          </el-descriptions-item>
          <el-descriptions-item label="使用时段">
            <span class="rf-mono">{{ formatRange(detail?.startTime, detail?.endTime) }}</span>
          </el-descriptions-item>
          <el-descriptions-item label="押金金额">
            {{ formatDeposit(detail?.depositAmount) }}
          </el-descriptions-item>
          <el-descriptions-item label="占用槽位" :span="2">
            <template v-if="detail?.slotIndexes?.length">
              <el-tag
                v-for="(lbl, i) in slotLabels(detail.slotIndexes)"
                :key="i"
                size="small"
                effect="plain"
                style="margin-right: 6px"
              >
                {{ lbl }}
              </el-tag>
            </template>
            <span v-else class="rf-muted">已释放（无占用槽位）</span>
          </el-descriptions-item>
          <el-descriptions-item label="备注" :span="2">
            {{ detail?.remark || '—' }}
          </el-descriptions-item>
          <el-descriptions-item label="创建时间">
            <span class="rf-mono">{{ formatTime(detail?.createdAt) }}</span>
          </el-descriptions-item>
          <el-descriptions-item label="更新时间">
            <span class="rf-mono">{{ formatTime(detail?.updatedAt) }}</span>
          </el-descriptions-item>
        </el-descriptions>

        <!-- 押金流水 -->
        <h4 class="rf-section-title">押金流水</h4>
        <DepositTable :account="deposits.account" :list="deposits.list" />

        <!-- 状态时间线 -->
        <h4 class="rf-section-title">状态时间线</h4>
        <ReservationTimeline
          :timeline="timeline"
          :reservation="detail"
          :deposits="deposits.list"
        />
      </div>

      <template #footer>
        <div style="display: flex; justify-content: space-between; align-items: center">
          <span class="rf-muted" style="font-size: 12px">
            <template v-if="buttons.length">按钮由后端 allowedActions 决定</template>
            <template v-else>当前状态没有可执行的动作</template>
          </span>
          <div>
            <el-button @click="drawer.visible = false">关闭</el-button>
            <el-button
              v-for="b in buttons"
              :key="b.code"
              :type="b.type"
              :loading="acting === b.code"
              @click="onAction(b)"
            >
              {{ b.label }}
            </el-button>
          </div>
        </div>
      </template>
    </el-drawer>

    <!-- ==================== 动作填参对话框（驳回 / 损坏 / 其他带备注） ==================== -->
    <el-dialog v-model="actDlg.visible" :title="actDlg.title" width="460px">
      <el-form label-width="88px">
        <el-form-item v-if="actDlg.code === 'MARK_DAMAGE'" label="扣减金额">
          <el-input-number
            v-model="actDlg.deductAmount"
            :min="0"
            :max="100000"
            :precision="2"
            :step="10"
            placeholder="留空按比例"
            style="width: 100%"
          />
          <div class="rf-muted" style="font-size: 12px; margin-top: 4px">
            留空 = 按后端配置比例自动计算；
            当前冻结 ¥{{ formatMoney(detail?.deposit?.frozen) }}
          </div>
        </el-form-item>
        <el-form-item :label="actDlg.code === 'MARK_DAMAGE' ? '说明' : '原因'">
          <el-input
            v-model="actDlg.reason"
            type="textarea"
            :rows="3"
            maxlength="200"
            show-word-limit
            :placeholder="actDlg.needReason ? '必填，请说明原因' : '选填'"
          />
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="actDlg.visible = false">取消</el-button>
        <el-button type="primary" :loading="!!acting" @click="submitAction">确认</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<script setup>
import { computed, onMounted, reactive, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage, ElNotification } from 'element-plus'

import PageHeader from '../components/PageHeader.vue'
import FilterBar from '../components/FilterBar.vue'
import DataTable from '../components/DataTable.vue'
import StatusTag from '../components/StatusTag.vue'
import DepositTable from '../components/DepositTable.vue'
import ReservationTimeline from '../components/ReservationTimeline.vue'
import { confirm as confirmDialog } from '../components/ConfirmDialog'

import * as reservationApi from '../api/reservation'
import {
  ACTION_META,
  RESERVATION_STATUS,
  RULE_TYPE,
  labelOf,
} from '../constants/enums'
import {
  formatDeposit,
  formatMoney,
  formatRange,
  formatTime,
  slotLabels,
} from '../utils/format'

const route = useRoute()
const router = useRouter()

// ---------------------------------------------------------------- 列表
const loading = ref(false)
const list = ref([])
const total = ref(0)

const query = reactive({
  page: 1,
  size: 10,
  status: '',
  resourceId: '',
  userId: '',
})

const columns = [
  { prop: 'reservationNo', label: '单号', width: 170 },
  { prop: 'resource', label: '资源', minWidth: 160 },
  { prop: 'username', label: '预约人', width: 110 },
  { prop: 'range', label: '使用时段', width: 170 },
  { prop: 'status', label: '状态', width: 110 },
  { prop: 'resourceStatus', label: '资源态', width: 110 },
  { prop: 'deposit', label: '押金', width: 150 },
  { prop: 'createdAt', label: '创建时间', width: 170 },
  { prop: 'actions', label: '操作', width: 80, align: 'right', overflow: false },
]

async function load() {
  loading.value = true
  try {
    const params = { page: query.page, size: query.size }
    if (query.status) params.status = query.status
    if (String(query.resourceId).trim()) params.resourceId = Number(query.resourceId)
    if (String(query.userId).trim()) params.userId = Number(query.userId)

    const data = await reservationApi.listReservations(params)
    list.value = data?.list || []
    total.value = data?.total || 0
  } catch {
    list.value = []
    total.value = 0
  } finally {
    loading.value = false
  }
}

function onSearch() {
  query.page = 1
  load()
}

function onReset() {
  query.status = ''
  query.resourceId = ''
  query.userId = ''
  query.page = 1
  load()
}

function onPage(p) {
  query.page = p
  load()
}

function onSize(s) {
  query.size = s
  query.page = 1
  load()
}

function resourceStatusLabel(status) {
  const hit = Object.values(RESOURCE_STATUS_LIKE).find((x) => x.value === status)
  return hit?.label || status
}

/** 资源态的本地中文（后端列表只给资源 statusLabel，不给预约行里的 resourceStatus 文案） */
const RESOURCE_STATUS_LIKE = {
  FREE: { value: 'FREE', label: '可用' },
  PENDING_REVIEW: { value: 'PENDING_REVIEW', label: '待审核' },
  LOCKED: { value: 'LOCKED', label: '已锁定' },
  IN_USE: { value: 'IN_USE', label: '使用中' },
  DUE_RETURN: { value: 'DUE_RETURN', label: '待归还' },
  RETURN_CHECK: { value: 'RETURN_CHECK', label: '验收中' },
  MAINTENANCE: { value: 'MAINTENANCE', label: '维护中' },
  DISABLED: { value: 'DISABLED', label: '已停用' },
  DELETED: { value: 'DELETED', label: '已删除' },
  DAMAGE_CLAIM: { value: 'DAMAGE_CLAIM', label: '理赔中' },
}

function resourceTypeLabel(type) {
  const map = {
    LAB_EQUIPMENT: '实验室仪器',
    MEETING_ROOM: '共享会议室',
    LOCKER: '闲置储物柜',
  }
  return map[type] || type || '—'
}

// ---------------------------------------------------------------- 详情
const drawer = reactive({ visible: false })
const detailLoading = ref(false)
const detail = ref(null)
const timeline = ref([])
const deposits = reactive({ account: null, list: [] })
const lastResult = ref('')
const acting = ref('')

/** 动作按钮：完全由 allowedActions 驱动（D-P4-6） */
const buttons = computed(() => {
  const actions = detail.value?.allowedActions
  if (!Array.isArray(actions)) return [] // 字段缺失时不猜（后端一定会给）
  return actions
    .filter((a) => ACTION_META[a])
    .map((a) => ({ code: a, ...ACTION_META[a] }))
})

async function openDetail(id) {
  const rid = Number(id)
  if (!Number.isFinite(rid) || rid <= 0) return

  drawer.visible = true
  detailLoading.value = true
  lastResult.value = ''
  timeline.value = []
  deposits.account = null
  deposits.list = []

  try {
    // 详情 + 押金流水 + 时间线并发拉取
    const [d, dep, tl] = await Promise.all([
      reservationApi.getReservation(rid),
      reservationApi.getDeposits(rid).catch(() => null),
      reservationApi.getTimeline(rid).catch(() => null),
    ])
    detail.value = d || null
    if (dep) {
      deposits.account = dep.account || null
      deposits.list = dep.list || []
    }
    timeline.value = tl?.list || []
  } catch {
    detail.value = null
  } finally {
    detailLoading.value = false
  }

  // 便于分享/刷新回跳（#/reservations?id=239）
  if (String(route.query.id) !== String(rid)) {
    router.replace({ name: 'reservations', query: { ...route.query, id: String(rid) } })
  }
}

/** 只刷新详情（动作失败 3007/3008 时用：状态已变，按钮要重算） */
async function reloadDetail() {
  const rid = detail.value?.id
  if (!rid) return
  try {
    const [d, dep, tl] = await Promise.all([
      reservationApi.getReservation(rid),
      reservationApi.getDeposits(rid).catch(() => null),
      reservationApi.getTimeline(rid).catch(() => null),
    ])
    detail.value = d || detail.value
    if (dep) {
      deposits.account = dep.account || null
      deposits.list = dep.list || []
    }
    timeline.value = tl?.list || []
  } catch {
    /* 由拦截器提示 */
  }
}

/** 抽屉关闭后把地址栏的 ?id= 去掉（保持 URL 与界面一致） */
function onDrawerClosed() {
  if (route.query.id) {
    const q = { ...route.query }
    delete q.id
    router.replace({ name: 'reservations', query: q })
  }
}

// ---------------------------------------------------------------- 动作（T09）
const actDlg = reactive({
  visible: false,
  code: '',
  title: '',
  needReason: false,
  reason: '',
  deductAmount: undefined,
})

const API_OF = {
  CANCEL: (id, b) => reservationApi.cancel(id, b),
  APPROVE: (id, b) => reservationApi.approve(id, b),
  REJECT: (id, b) => reservationApi.reject(id, b),
  START_USE: (id, b) => reservationApi.pickup(id, b),
  SUBMIT_RETURN: (id, b) => reservationApi.returnBack(id, b),
  PASS_CHECK: (id, b) => reservationApi.accept(id, b),
  MARK_DAMAGE: (id, b) => reservationApi.damage(id, b),
}

/** 需要填参的动作走对话框，其余走二次确认 */
async function onAction(btn) {
  if (!detail.value) return

  if (btn.needReason || btn.code === 'MARK_DAMAGE') {
    actDlg.code = btn.code
    actDlg.title = btn.label
    actDlg.needReason = !!btn.needReason
    actDlg.reason = ''
    actDlg.deductAmount = undefined
    actDlg.visible = true
    return
  }

  const ok = await confirmDialog({
    title: btn.label,
    message: `确认对预约 ${detail.value.reservationNo} 执行「${btn.label}」？`,
    confirmText: btn.label,
    danger: btn.type === 'danger',
  })
  if (!ok) return

  await doAction(btn.code, {})
}

async function submitAction() {
  if (actDlg.needReason && !actDlg.reason.trim()) {
    ElMessage.warning('请填写原因')
    return
  }
  const body = {}
  if (actDlg.reason.trim()) body.reason = actDlg.reason.trim()
  if (actDlg.code === 'MARK_DAMAGE' && Number(actDlg.deductAmount) > 0) {
    body.deductAmount = Number(actDlg.deductAmount)
  }
  const ok = await doAction(actDlg.code, body)
  if (ok) actDlg.visible = false
}

/**
 * 执行动作 + 成功提示 + 刷新
 * @returns {Promise<boolean>} 是否成功
 */
async function doAction(code, body) {
  const api = API_OF[code]
  if (!api || !detail.value) return false

  acting.value = code
  try {
    const data = await api(detail.value.id, body)

    // 一次性字段（仅动作响应里有）：押金、派发候补数、违约、扣分后信用分
    const bits = []
    if (data?.deposit) {
      bits.push(`押金：已退 ¥${formatMoney(data.deposit.refunded)} / 已扣 ¥${formatMoney(data.deposit.deducted)}`)
    }
    if (typeof data?.offersDispatched === 'number') {
      bits.push(`派发候补 ${data.offersDispatched} 个`)
    }
    if (data?.violation) {
      bits.push(`违约 ${data.violation.type} 扣 ${data.violation.deductScore} 分`)
    }
    if (typeof data?.creditScoreAfter === 'number') {
      bits.push(`信用分变为 ${data.creditScoreAfter}`)
    }

    ElNotification({
      title: '操作成功',
      message: bits.length ? bits.join('；') : `已完成「${ACTION_META[code]?.label || code}」`,
      type: 'success',
      duration: 5000,
    })
    lastResult.value = bits.length ? bits.join('；') : ''

    // 详情与列表都刷新（状态、按钮、押金、时间线一起变）
    await reloadDetail()
    await load()
    return true
  } catch (e) {
    // 3007 状态已变 / 3008 无权 / 3005 时段被占：以服务端裁决为准，重拉详情重算按钮
    const codeNum = e?.code
    if (codeNum === 3007 || codeNum === 3008 || codeNum === 3005) {
      await reloadDetail()
    }
    return false
  } finally {
    acting.value = ''
  }
}

// ---------------------------------------------------------------- 生命周期
onMounted(async () => {
  await load()
  const qid = route.query.id
  if (qid) openDetail(qid)
})

// 地址栏 id 变化时跟着开详情（支持手动改 URL / 浏览器前进后退）
watch(
  () => route.query.id,
  (val) => {
    if (val && (!detail.value || String(detail.value.id) !== String(val))) {
      openDetail(val)
    }
    if (!val && drawer.visible) drawer.visible = false
  }
)
</script>

<style scoped>
.rf-section-title {
  margin: 18px 0 8px;
  font-size: 14px;
  font-weight: 600;
  padding-left: 8px;
  border-left: 3px solid var(--rf-sidebar-active);
}
</style>
