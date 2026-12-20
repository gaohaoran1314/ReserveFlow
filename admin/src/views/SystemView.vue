<template>
  <div>
    <PageHeader title="系统运维" desc="依赖探针、手动维护任务、以及按预约单查看状态变更。">
      <template #actions>
        <el-switch
          v-model="autoRefresh"
          active-text="每 15 秒自动检测"
          style="margin-right: 8px"
        />
        <el-button :loading="healthLoading" @click="loadHealth">立即检测</el-button>
      </template>
    </PageHeader>

    <!-- ==================== 依赖探针 ==================== -->
    <el-row :gutter="12">
      <el-col v-for="dep in depCards" :key="dep.key" :span="12">
        <el-card shadow="never" v-loading="healthLoading">
          <div style="display: flex; align-items: center; justify-content: space-between">
            <div style="display: flex; align-items: center; gap: 10px">
              <el-icon :size="22"><component :is="dep.icon" /></el-icon>
              <div>
                <div style="font-size: 15px; font-weight: 600">{{ dep.label }}</div>
                <div class="rf-muted" style="font-size: 12px">{{ dep.addr }}</div>
              </div>
            </div>
            <div style="text-align: right">
              <el-tag :type="dep.up ? 'success' : 'danger'" effect="dark" size="large">
                {{ dep.up ? '正常' : '故障' }}
              </el-tag>
              <div class="rf-muted" style="font-size: 12px; margin-top: 4px">
                {{ dep.up ? `延迟 ${dep.latencyMs} ms` : '不可用' }}
              </div>
            </div>
          </div>
          <el-alert
            v-if="!dep.up && dep.error"
            type="error"
            :closable="false"
            show-icon
            :title="dep.error"
            style="margin-top: 10px"
          />
        </el-card>
      </el-col>
    </el-row>

    <el-alert
      type="info"
      :closable="false"
      show-icon
      style="margin-top: 12px"
      title="探针接口本身永远返回 code=0（HTTP 200），服务是否健康必须读 data.mysql.status / data.redis.status —— 页面正是这么判断的。"
    />

    <!-- ==================== 手动维护 ==================== -->
    <el-card shadow="never" style="margin-top: 12px">
      <template #header>
        <div style="display: flex; justify-content: space-between; align-items: center">
          <span>维护任务</span>
          <el-button type="primary" :loading="maintLoading" @click="runMaintenance">
            立即执行一轮维护
          </el-button>
        </div>
      </template>

      <div v-if="!maintStats" class="rf-muted" style="padding: 6px 0">
        尚未执行。维护任务会对待审核超时、爽约、逾期等单据产生**实际状态变更**，执行前会二次确认。
      </div>

      <template v-else>
        <div class="rf-muted" style="margin-bottom: 8px; font-size: 12px">
          本轮 tickId：<span class="rf-mono">{{ maintStats.tickId }}</span> ·
          耗时 {{ maintStats.durationMs }} ms
        </div>
        <el-table :data="statRows" border size="small">
          <el-table-column prop="label" label="统计项" width="200" />
          <el-table-column label="数量" width="120" align="right">
            <template #default="{ row }">
              <span :style="{ color: row.value > 0 ? '#409eff' : '#909399', fontWeight: 600 }">
                {{ row.value }}
              </span>
            </template>
          </el-table-column>
          <el-table-column prop="desc" label="说明" min-width="240" />
        </el-table>
      </template>
    </el-card>

    <!-- ==================== 最近状态变更 ==================== -->
    <el-card shadow="never" style="margin-top: 12px">
      <template #header>
        <div style="display: flex; align-items: center; gap: 12px">
          <span>状态变更查询</span>
          <span class="rf-muted" style="font-size: 12px">
            后端没有「全局 status_log 列表」接口，所以按预约单号查（避免在前端造假数据）
          </span>
        </div>
      </template>

      <div style="display: flex; gap: 8px; margin-bottom: 12px">
        <el-input
          v-model="timelineQuery"
          placeholder="输入预约 ID，如 239"
          clearable
          style="width: 220px"
          @keyup.enter="loadTimeline"
        />
        <el-button type="primary" :loading="timelineLoading" @click="loadTimeline">查询</el-button>
      </div>

      <EmptyState
        v-if="!timelineList.length && !timelineLoading"
        title="输入预约 ID 查看该单的状态变更"
        desc="返回的是 GET /reservations/{id}/timeline 的真实数据（时间倒序，含规则码与原因）。"
        icon="Clock"
      />

      <el-table v-else :data="timelineList" border size="small">
        <el-table-column label="时间" width="170">
          <template #default="{ row }">
            <span class="rf-mono" style="font-size: 12px">{{ formatTime(row.createdAt) }}</span>
          </template>
        </el-table-column>
        <el-table-column label="变更" width="220">
          <template #default="{ row }">
            <el-tag v-if="row.fromStatus" size="small" type="info" effect="plain">
              {{ reservationStatusLabel(row.fromStatus) }}
            </el-tag>
            <span v-else class="rf-muted">创建</span>
            <el-icon style="margin: 0 4px; vertical-align: middle"><Right /></el-icon>
            <el-tag size="small" :type="tagTypeOf(RESERVATION_STATUS, row.toStatus)">
              {{ reservationStatusLabel(row.toStatus) }}
            </el-tag>
          </template>
        </el-table-column>
        <el-table-column label="规则码" width="200">
          <template #default="{ row }">
            <el-tag v-if="row.ruleCode" size="small" type="warning" effect="plain">
              {{ row.ruleCode }}
            </el-tag>
            <span v-else class="rf-muted">—</span>
          </template>
        </el-table-column>
        <el-table-column label="操作人" width="100" align="center">
          <template #default="{ row }">
            <span v-if="row.operatorId" class="rf-mono">#{{ row.operatorId }}</span>
            <span v-else class="rf-muted">系统</span>
          </template>
        </el-table-column>
        <el-table-column prop="reason" label="原因" min-width="220" show-overflow-tooltip />
      </el-table>
    </el-card>
  </div>
</template>

<script setup>
import { computed, onBeforeUnmount, onMounted, reactive, ref, watch } from 'vue'
import { ElMessage } from 'element-plus'

import PageHeader from '../components/PageHeader.vue'
import EmptyState from '../components/EmptyState.vue'
import { confirm as confirmDialog } from '../components/ConfirmDialog'

import { getHealth, runMaintenance as runMaintenanceApi } from '../api/system'
import { getTimeline } from '../api/reservation'
import { RESERVATION_STATUS, labelOf, tagTypeOf } from '../constants/enums'
import { formatTime } from '../utils/format'

// ---------------------------------------------------------------- 探针
const healthLoading = ref(false)
const autoRefresh = ref(false)
const health = reactive({
  mysql: { status: 'unknown', latencyMs: -1, error: '' },
  redis: { status: 'unknown', latencyMs: -1, error: '' },
})

const depCards = computed(() => [
  {
    key: 'mysql',
    label: 'MySQL',
    addr: '127.0.0.1:3306 / reserveflow',
    icon: 'Coin',
    up: health.mysql.status === 'up',
    latencyMs: health.mysql.latencyMs,
    error: health.mysql.error,
  },
  {
    key: 'redis',
    label: 'Redis (Memurai)',
    addr: '127.0.0.1:6379',
    icon: 'Cpu',
    up: health.redis.status === 'up',
    latencyMs: health.redis.latencyMs,
    error: health.redis.error,
  },
])

/**
 * 注意（D-P4-4 的例外）：探针接口**永远 HTTP 200 + code=0**，
 * 所以拦截器不会报错，必须读 data.*.status 判断服务是否健康。
 */
async function loadHealth() {
  healthLoading.value = true
  try {
    const data = await getHealth()
    health.mysql = data?.mysql || { status: 'unknown', latencyMs: -1 }
    health.redis = data?.redis || { status: 'unknown', latencyMs: -1 }
  } catch {
    health.mysql = { status: 'down', latencyMs: -1, error: '探针请求失败' }
    health.redis = { status: 'down', latencyMs: -1, error: '探针请求失败' }
  } finally {
    healthLoading.value = false
  }
}

let timer = null
watch(autoRefresh, (on) => {
  if (timer) {
    clearInterval(timer)
    timer = null
  }
  if (on) {
    timer = setInterval(loadHealth, 15000)
  }
})

onBeforeUnmount(() => {
  if (timer) clearInterval(timer)
})

// ---------------------------------------------------------------- 手动维护
const maintLoading = ref(false)
const maintStats = ref(null)

const STAT_META = [
  { key: 'pendingRejected', label: '待审超时驳回', desc: '超过待审 TTL 未审核的单自动驳回并释放槽位' },
  { key: 'noShowCancelled', label: '爽约取消', desc: '超过取用窗口仍未取用，取消并扣信用分' },
  { key: 'overdueMarked', label: '标记逾期未还', desc: 'IN_USE → DUE_RETURN，并扣本周期信用分' },
  { key: 'overdueDeducted', label: '逾期周期扣分', desc: 'DUE_RETURN 每隔一个周期再扣一次（有上限）' },
  { key: 'offersExpired', label: '候补名额过期', desc: '15 分钟未确认的 offer 自动作废' },
  { key: 'offersDispatched', label: '候补名额派发', desc: '释放出的时段派给队首候补' },
  { key: 'skippedBusy', label: '抢锁跳过', desc: '资源正被别人操作，本轮跳过（正常现象）' },
  { key: 'errors', label: '处理异常', desc: '单条处理失败（不中断整轮）' },
  { key: 'returnCheckWarned', label: '超时未验收提醒', desc: 'RETURN_CHECK 停留过久，只告警不改状态' },
]

const statRows = computed(() => {
  const s = maintStats.value?.stats || {}
  return STAT_META.map((m) => ({ label: m.label, desc: m.desc, value: s[m.key] ?? 0 }))
})

async function runMaintenance() {
  const ok = await confirmDialog({
    title: '执行维护任务',
    message:
      '将对到期的预约产生**实际状态变更**（自动驳回 / 爽约取消 / 标记逾期 / 扣信用分 / 派发候补），并写入状态留痕。确认执行一轮？',
    confirmText: '执行一轮',
    danger: true,
  })
  if (!ok) return

  maintLoading.value = true
  try {
    const data = await runMaintenanceApi()
    maintStats.value = data
    ElMessage.success(`维护完成，耗时 ${data?.durationMs ?? 0} ms`)
  } catch {
    // 3022 维护任务正在执行 → 拦截器提示
  } finally {
    maintLoading.value = false
  }
}

// ---------------------------------------------------------------- 时间线查询
const timelineQuery = ref('')
const timelineLoading = ref(false)
const timelineList = ref([])

function reservationStatusLabel(v) {
  return labelOf(RESERVATION_STATUS, v)
}

async function loadTimeline() {
  const id = Number(String(timelineQuery.value).replace(/\D/g, ''))
  if (!Number.isFinite(id) || id <= 0) {
    ElMessage.warning('请输入有效的预约 ID')
    return
  }
  timelineLoading.value = true
  try {
    const data = await getTimeline(id)
    timelineList.value = data?.list || []
    if (!timelineList.value.length) {
      ElMessage.info(`预约 ${id} 还没有状态变更记录`)
    }
  } catch {
    timelineList.value = []
  } finally {
    timelineLoading.value = false
  }
}

onMounted(loadHealth)
</script>
