<template>
  <div>
    <PageHeader
      title="用户与信用"
      desc="账号列表与信用体系。信用分 < 60 自动进黑名单，恢复到 80 自动解除（60~79 为迟滞区，保持原状态）。"
    >
      <template #actions>
        <el-button :loading="loading" @click="load">刷新</el-button>
      </template>
    </PageHeader>

    <!-- P6：待审核人数提示条（点一下直接筛出待审核账号） -->
    <el-alert
      v-if="pendingCount > 0"
      type="warning"
      show-icon
      :closable="false"
      style="margin-bottom: 10px"
    >
      <template #title>
        <span>有 <b>{{ pendingCount }}</b> 个账号待审核（注册后需管理员通过才能登录）</span>
        <el-button link type="primary" style="margin-left: 10px" @click="filterPending">
          立即处理
        </el-button>
      </template>
    </el-alert>

    <el-card shadow="never">
      <FilterBar :loading="loading" @search="onSearch" @reset="onReset">
        <el-form-item label="状态">
          <el-select v-model="query.status" placeholder="全部" clearable style="width: 140px">
            <el-option v-for="s in USER_STATUS" :key="s.value" :label="s.label" :value="s.value" />
          </el-select>
        </el-form-item>
        <el-form-item label="关键词">
          <el-input
            v-model="query.keyword"
            placeholder="用户名或姓名"
            clearable
            style="width: 180px"
            @keyup.enter="onSearch"
          />
        </el-form-item>
      </FilterBar>

      <DataTable
        :columns="columns"
        :rows="list"
        :total="total"
        :page="query.page"
        :size="query.size"
        :loading="loading"
        empty-text="没有符合条件的账号"
        @change-page="onPage"
        @change-size="onSize"
      >
        <template #col-username="{ row }">
          <span class="rf-mono" style="font-weight: 500">{{ row.username }}</span>
        </template>

        <template #col-role="{ row }">
          <el-tag size="small" :type="tagTypeOf(USER_ROLE, row.role)">
            {{ labelOf(USER_ROLE, row.role) }}
          </el-tag>
        </template>

        <template #col-creditScore="{ row }">
          <div style="display: flex; align-items: center; gap: 8px">
            <el-progress
              :percentage="row.creditScore"
              :color="creditColor(row.creditScore)"
              :stroke-width="8"
              :show-text="false"
              style="width: 90px"
            />
            <span :style="{ color: creditColor(row.creditScore), fontWeight: 600 }">
              {{ row.creditScore }}
            </span>
          </div>
        </template>

        <template #col-status="{ row }">
          <StatusTag type="user" :value="row.status" />
        </template>

        <template #col-createdAt="{ row }">
          <span class="rf-mono" style="font-size: 12px">{{ formatTime(row.createdAt) }}</span>
        </template>

        <template #col-actions="{ row }">
          <!-- P6：只有待审核账号才有「通过 / 拒绝」；其余状态后端会返 2007，所以干脆不给按钮 -->
          <template v-if="row.status === 'PENDING'">
            <el-button link type="success" :loading="reviewing === row.id" @click="onApprove(row)">
              通过
            </el-button>
            <el-button link type="danger" :loading="reviewing === row.id" @click="onReject(row)">
              拒绝
            </el-button>
          </template>
          <el-button link type="primary" @click="openCredit(row)">信用详情</el-button>
          <el-button link type="warning" @click="openAdjust(row)">调整分数</el-button>
        </template>
      </DataTable>
    </el-card>

    <!-- ==================== 信用详情抽屉 ==================== -->
    <el-drawer v-model="drawer.visible" size="720px" :title="`信用详情 · ${credit.username || ''}`">
      <div v-loading="drawer.loading">
        <el-row :gutter="12" style="margin-bottom: 12px">
          <el-col :span="8">
            <el-card shadow="never" class="rf-stat-card">
              <div class="rf-stat-value" :style="{ color: creditColor(credit.score) }">
                {{ credit.score ?? '—' }}
              </div>
              <div class="rf-stat-label">当前信用分</div>
            </el-card>
          </el-col>
          <el-col :span="8">
            <el-card shadow="never" class="rf-stat-card">
              <div class="rf-stat-value">{{ credit.statusLabel || '—' }}</div>
              <div class="rf-stat-label">账号状态</div>
            </el-card>
          </el-col>
          <el-col :span="8">
            <el-card shadow="never" class="rf-stat-card">
              <div class="rf-stat-value">
                {{ credit.distanceToRecover ?? 0 }}
              </div>
              <div class="rf-stat-label">距解除黑名单（分）</div>
            </el-card>
          </el-col>
        </el-row>

        <el-descriptions :column="3" border size="small">
          <el-descriptions-item label="账号">{{ credit.username || '—' }}</el-descriptions-item>
          <el-descriptions-item label="进黑名单阈值">
            &lt; {{ credit.enterScore ?? 60 }} 分
          </el-descriptions-item>
          <el-descriptions-item label="解除阈值">
            ≥ {{ credit.exitScore ?? 80 }} 分
          </el-descriptions-item>
          <el-descriptions-item label="距黑名单" :span="3">
            {{ credit.distanceToBlacklist ?? 0 }} 分后进入黑名单
            <span class="rf-muted">（{{ credit.hint || '' }}）</span>
          </el-descriptions-item>
        </el-descriptions>

        <h4 class="rf-section-title">最近信用变动</h4>
        <el-alert
          type="info"
          :closable="false"
          show-icon
          :title="`管理员查分接口不分页，仅显示最近 ${credit.recentLogs?.length || 0} 条（共 ${credit.logTotal ?? 0} 条）`"
          style="margin-bottom: 8px"
        />
        <el-table :data="credit.recentLogs || []" border size="small" empty-text="暂无信用变动记录">
          <el-table-column label="时间" width="170">
            <template #default="{ row }">
              <span class="rf-mono" style="font-size: 12px">{{ formatTime(row.createdAt) }}</span>
            </template>
          </el-table-column>
          <el-table-column label="变动" width="80" align="right">
            <template #default="{ row }">
              <span :style="{ color: row.changeScore < 0 ? '#f56c6c' : '#67c23a', fontWeight: 600 }">
                {{ signText(row.changeScore) }}
              </span>
            </template>
          </el-table-column>
          <el-table-column label="分数" width="110" align="center">
            <template #default="{ row }">
              <span class="rf-mono">{{ row.scoreBefore }} → {{ row.scoreAfter }}</span>
            </template>
          </el-table-column>
          <el-table-column label="状态" width="150">
            <template #default="{ row }">
              <template v-if="row.statusBefore !== row.statusAfter">
                <StatusTag type="user" :value="row.statusBefore" />
                <el-icon style="margin: 0 2px; vertical-align: middle"><Right /></el-icon>
                <StatusTag type="user" :value="row.statusAfter" />
              </template>
              <span v-else class="rf-muted">未变</span>
            </template>
          </el-table-column>
          <el-table-column label="原因" min-width="130">
            <template #default="{ row }">
              <!-- 展示用后端 reasonLabel；reasonType 只用于筛选 -->
              {{ row.reasonLabel || row.reasonType }}
              <el-tag v-if="row.ruleCode" size="small" type="warning" effect="plain" style="margin-left: 4px">
                {{ row.ruleCode }}
              </el-tag>
            </template>
          </el-table-column>
          <el-table-column label="关联单" width="90" align="center">
            <template #default="{ row }">
              <el-button
                v-if="row.reservationId"
                link
                type="primary"
                @click="goReservation(row.reservationId)"
              >
                #{{ row.reservationId }}
              </el-button>
              <span v-else class="rf-muted">—</span>
            </template>
          </el-table-column>
          <el-table-column label="备注" min-width="140" show-overflow-tooltip>
            <template #default="{ row }">{{ row.remark || '—' }}</template>
          </el-table-column>
        </el-table>
      </div>

      <template #footer>
        <el-button @click="drawer.visible = false">关闭</el-button>
        <el-button type="warning" @click="openAdjust(credit)">调整分数</el-button>
      </template>
    </el-drawer>

    <!-- ==================== 调整分数 ==================== -->
    <el-dialog v-model="adjustDlg.visible" title="调整信用分" width="460px">
      <el-form label-width="92px">
        <el-form-item label="账号">
          <span class="rf-mono">{{ adjustDlg.row?.username }}</span>
          <span class="rf-muted" style="margin-left: 8px">当前 {{ adjustDlg.row?.creditScore }} 分</span>
        </el-form-item>
        <el-form-item label="变动值">
          <el-input-number v-model="adjustDlg.delta" :min="-100" :max="100" :step="5" style="width: 100%" />
          <div class="rf-muted" style="font-size: 12px; margin-top: 4px">
            正数加分、负数扣分，不能为 0（后端会返回 3026）
          </div>
        </el-form-item>
        <el-form-item label="调整预览">
          <span>{{ adjustDlg.row?.creditScore }}</span>
          <el-icon style="margin: 0 6px; vertical-align: middle"><Right /></el-icon>
          <span
            :style="{ color: creditColor(clampScore((adjustDlg.row?.creditScore ?? 0) + (adjustDlg.delta ?? 0))), fontWeight: 600 }"
          >
            {{ clampScore((adjustDlg.row?.creditScore ?? 0) + (adjustDlg.delta ?? 0)) }}
          </span>
          <span class="rf-muted" style="margin-left: 8px; font-size: 12px">
            （跌破 60 会自动进黑名单，回到 80 自动解除）
          </span>
        </el-form-item>
        <el-form-item label="原因">
          <el-input
            v-model="adjustDlg.reason"
            type="textarea"
            :rows="3"
            maxlength="200"
            show-word-limit
            placeholder="必填，会写入信用明细（MANUAL）"
          />
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="adjustDlg.visible = false">取消</el-button>
        <el-button type="primary" :loading="adjustDlg.saving" @click="submitAdjust">确认调整</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<script setup>
import { onMounted, reactive, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ElMessage, ElMessageBox, ElNotification } from 'element-plus'

import PageHeader from '../components/PageHeader.vue'
import FilterBar from '../components/FilterBar.vue'
import DataTable from '../components/DataTable.vue'
import StatusTag from '../components/StatusTag.vue'
import { confirm as confirmDialog } from '../components/ConfirmDialog'

import { approveUser, listUsers, rejectUser } from '../api/system'
import { adjustCredit, getUserCredit } from '../api/credit'
import { USER_ROLE, USER_STATUS, labelOf, tagTypeOf } from '../constants/enums'
import { creditColor, formatTime, signText } from '../utils/format'

const router = useRouter()

// ---------------------------------------------------------------- 列表
const loading = ref(false)
const list = ref([])
const total = ref(0)

/** P6：正在审核的账号 id（按钮 loading） */
const reviewing = ref(0)
/** P6：待审核人数（顶部提示条；单独查一次 total，不受当前筛选影响） */
const pendingCount = ref(0)

const query = reactive({ page: 1, size: 10, status: '', keyword: '' })

const columns = [
  { prop: 'id', label: 'ID', width: 70, align: 'center' },
  { prop: 'username', label: '用户名', width: 140 },
  { prop: 'realName', label: '姓名', width: 130 },
  { prop: 'role', label: '角色', width: 110 },
  { prop: 'creditScore', label: '信用分', width: 180 },
  { prop: 'status', label: '状态', width: 110 },
  { prop: 'createdAt', label: '注册时间', width: 170 },
  { prop: 'actions', label: '操作', width: 300, align: 'right', overflow: false },
]

async function load() {
  loading.value = true
  try {
    const params = { page: query.page, size: query.size }
    if (query.status) params.status = query.status
    if (query.keyword.trim()) params.keyword = query.keyword.trim()
    const data = await listUsers(params)
    list.value = data?.list || []
    total.value = data?.total || 0
  } catch {
    list.value = []
    total.value = 0
  } finally {
    loading.value = false
  }
  refreshPendingCount()
}

/** 待审核人数（一次 size=1 的查询，只取 total） */
async function refreshPendingCount() {
  try {
    const d = await listUsers({ status: 'PENDING', page: 1, size: 1 })
    pendingCount.value = d?.total || 0
  } catch {
    pendingCount.value = 0
  }
}

/** 顶部提示条的「立即处理」：切到待审核筛选 */
function filterPending() {
  query.status = 'PENDING'
  query.page = 1
  load()
}

// ---------------------------------------------------------------- P6：账号审核
async function onApprove(row) {
  const ok = await confirmDialog({
    title: '通过注册申请',
    message: `确认通过账号「${row.username}」（${row.realName || '未填姓名'}）的注册申请？通过后该学号即可登录。`,
    confirmText: '通过',
  })
  if (!ok) return

  reviewing.value = row.id
  try {
    await approveUser(row.id)
    ElMessage.success(`已通过「${row.username}」的注册申请`)
    await load()
  } catch (e) {
    // 2007：状态已变（别人抢先审过 / 已不是 PENDING）→ 刷新让界面跟上
    if (e?.code === 2007) {
      ElMessage.warning('该账号状态已变化，已为你刷新列表')
      await load()
    }
    // 其余码拦截器已提示
  } finally {
    reviewing.value = 0
  }
}

async function onReject(row) {
  // 理由可选（后端只进日志不落库），所以用 prompt 而不是 confirm
  let reason = ''
  try {
    const r = await ElMessageBox.prompt(
      `确认拒绝账号「${row.username}」（${row.realName || '未填姓名'}）的注册申请？
拒绝后学生可修正信息后重新注册。`,
      '拒绝注册申请',
      {
        confirmButtonText: '拒绝',
        cancelButtonText: '取消',
        inputPlaceholder: '拒绝理由（可选，仅记录到服务端日志）',
        inputValidator: (v) => !v || v.length <= 255 || '理由不超过 255 个字符',
        confirmButtonClass: 'el-button--danger',
      }
    )
    reason = (r?.value || '').trim()
  } catch {
    return // 取消
  }

  reviewing.value = row.id
  try {
    await rejectUser(row.id, reason)
    ElMessage.success(`已拒绝「${row.username}」的注册申请`)
    await load()
  } catch (e) {
    if (e?.code === 2007) {
      ElMessage.warning('该账号状态已变化，已为你刷新列表')
      await load()
    }
  } finally {
    reviewing.value = 0
  }
}

function onSearch() {
  query.page = 1
  load()
}

function onReset() {
  query.status = ''
  query.keyword = ''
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

// ---------------------------------------------------------------- 信用详情
const drawer = reactive({ visible: false, loading: false })
const credit = reactive({
  userId: 0,
  username: '',
  score: 0,
  status: '',
  statusLabel: '',
  enterScore: 60,
  exitScore: 80,
  distanceToBlacklist: 0,
  distanceToRecover: 0,
  hint: '',
  logTotal: 0,
  recentLogs: [],
})

async function openCredit(row) {
  drawer.visible = true
  drawer.loading = true
  try {
    const d = await getUserCredit(row.id)
    Object.assign(credit, d || {})
  } catch {
    /* 拦截器提示 */
  } finally {
    drawer.loading = false
  }
}

function goReservation(id) {
  drawer.visible = false
  router.push({ name: 'reservations', query: { id: String(id) } })
}

// ---------------------------------------------------------------- 调整分数
const adjustDlg = reactive({ visible: false, row: null, delta: 10, reason: '', saving: false })

function clampScore(v) {
  const n = Number(v)
  if (!Number.isFinite(n)) return 0
  return Math.max(0, Math.min(100, Math.round(n)))
}

function openAdjust(row) {
  if (!row) return
  adjustDlg.row = {
    id: row.id ?? row.userId,
    username: row.username,
    creditScore: row.creditScore ?? row.score,
  }
  adjustDlg.delta = 10
  adjustDlg.reason = ''
  adjustDlg.visible = true
}

async function submitAdjust() {
  const delta = Number(adjustDlg.delta)
  if (!Number.isFinite(delta) || delta === 0) {
    ElMessage.warning('变动值不能为 0')
    return
  }
  if (!adjustDlg.reason.trim()) {
    ElMessage.warning('请填写调整原因')
    return
  }

  const before = adjustDlg.row.creditScore
  const after = clampScore(before + delta)
  const ok = await confirmDialog({
    title: '确认调整信用分',
    message: `账号「${adjustDlg.row.username}」：${before} 分 → ${after} 分（${signText(delta)}）。\n\n调整会写入信用明细（MANUAL），且可能触发黑名单状态变化。`,
    confirmText: '确认调整',
    danger: delta < 0,
  })
  if (!ok) return

  adjustDlg.saving = true
  try {
    const res = await adjustCredit(adjustDlg.row.id, {
      changeScore: delta,
      reason: adjustDlg.reason.trim(),
    })
    const bits = [`${res.scoreBefore} → ${res.scoreAfter}`]
    if (res.statusChanged) bits.push(`账号状态变更为 ${res.status}`)
    ElNotification({
      title: '信用分已调整',
      message: bits.join('；'),
      type: 'success',
      duration: 5000,
    })
    adjustDlg.visible = false
    await load()
    if (drawer.visible && credit.userId === adjustDlg.row.id) {
      await openCredit({ id: credit.userId })
    }
  } catch {
    // 3026 参数不合法 / 1004 越权：拦截器已提示
  } finally {
    adjustDlg.saving = false
  }
}

onMounted(load)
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
