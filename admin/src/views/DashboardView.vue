<template>
  <div>
    <PageHeader title="概览" desc="系统关键指标一览。指标来自实时接口，进入页面即拉取。">
      <template #actions>
        <el-button :loading="loading" @click="refreshAll">刷新</el-button>
      </template>
    </PageHeader>

    <!-- 当前登录账号 -->
    <el-card shadow="never" style="margin-bottom: 12px">
      <div style="display: flex; align-items: center; gap: 16px; flex-wrap: wrap">
        <el-avatar :size="44">{{ (auth.displayName || 'A').slice(0, 1).toUpperCase() }}</el-avatar>
        <div>
          <div style="font-size: 16px; font-weight: 600">
            {{ auth.displayName || '—' }}
            <el-tag size="small" type="danger" style="margin-left: 6px">
              {{ auth.isAdmin ? '管理员' : '普通用户' }}
            </el-tag>
          </div>
          <div class="rf-muted" style="font-size: 13px; margin-top: 2px">
            信用分 {{ auth.creditScore ?? '—' }} · 账号 ID {{ auth.user?.id ?? '—' }}
          </div>
        </div>
      </div>
    </el-card>

    <!-- 5 张统计卡（全部走现有接口，零后端改动） -->
    <div class="rf-stat-row">
      <el-card v-for="c in cards" :key="c.key" shadow="never" class="rf-stat-card" v-loading="loading">
        <div class="rf-stat-value" :style="{ color: c.color }">{{ c.value }}</div>
        <div class="rf-stat-label">{{ c.label }}</div>
      </el-card>
    </div>

    <!-- 近 7 天新增预约趋势（纯 CSS 柱状图，不引图表库） -->
    <el-card shadow="never" style="margin-top: 12px">
      <template #header>
        <div style="display: flex; justify-content: space-between; align-items: center">
          <span>近 7 天新增预约</span>
          <el-tag size="small" type="info" effect="plain">按创建时间统计</el-tag>
        </div>
      </template>

      <div v-if="trendLoading" class="rf-chart-hint">加载中…</div>

      <div v-else-if="trendError" class="rf-chart-hint is-error">
        趋势数据加载失败
        <el-button link type="primary" style="margin-left: 6px" @click="loadTrend">重试</el-button>
      </div>

      <div v-else-if="trendMax === 0" class="rf-chart-hint">
        近 7 天暂无新增预约
      </div>

      <div v-else class="rf-chart">
        <div
          v-for="d in trend"
          :key="d.date"
          class="rf-bar-col"
          :class="{ 'is-today': d.isToday }"
          :title="`${d.date} 新增 ${d.count} 单`"
        >
          <div class="rf-bar-value">{{ d.count }}</div>
          <div class="rf-bar-track">
            <div class="rf-bar" :style="{ height: barHeight(d.count) }"></div>
          </div>
          <div class="rf-bar-label">{{ d.label }}</div>
        </div>
      </div>
    </el-card>
  </div>
</template>

<script setup>
import { computed, onMounted, reactive, ref } from 'vue'

import PageHeader from '../components/PageHeader.vue'
import { useAuthStore } from '../stores/auth'
import { listResources } from '../api/resource'
import { listReservations } from '../api/reservation'
import { getDailyStats, listUsers } from '../api/system'

const auth = useAuthStore()
const loading = ref(false)

const stats = reactive({
  resources: 0,
  active: 0,
  pendingReview: 0,
  dueReturn: 0,
  blacklist: 0,
})

const cards = computed(() => [
  { key: 'resources', label: '资源总数', value: stats.resources, color: '#409eff' },
  { key: 'active', label: '有效预约', value: stats.active, color: '#67c23a' },
  { key: 'pending', label: '待审核', value: stats.pendingReview, color: '#e6a23c' },
  { key: 'due', label: '逾期未还', value: stats.dueReturn, color: '#f56c6c' },
  { key: 'blacklist', label: '黑名单人数', value: stats.blacklist, color: '#909399' },
])

const ACTIVE_STATUSES = ['PENDING_REVIEW', 'LOCKED', 'IN_USE', 'DUE_RETURN', 'RETURN_CHECK']

// ---------------------------------------------------------------- 近 7 天趋势
const trend = ref([])
const trendLoading = ref(false)
const trendError = ref(false)
/** 7 根柱子的最大值（全 0 时单独走空状态，不画 7 根零高柱子） */
const trendMax = computed(() => trend.value.reduce((m, d) => Math.max(m, d.count), 0))

const pad2 = (n) => String(n).padStart(2, '0')

/**
 * 把后端「只含有数据的日期」补成**连续 N 天**（缺的填 0），最后一天是今天。
 * 补齐放在前端做：SQL 里不建日历表，C++ 里不做日期运算，分工更简单。
 */
function buildSeries(items, days) {
  const map = new Map((items || []).map((i) => [i.date, Number(i.count) || 0]))
  const base = new Date()
  const out = []
  for (let i = days - 1; i >= 0; i -= 1) {
    const d = new Date(base.getFullYear(), base.getMonth(), base.getDate() - i)
    const key = `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`
    out.push({ date: key, label: key.slice(5), count: map.get(key) || 0, isToday: i === 0 })
  }
  return out
}

/** 按最大值等比；非零但很小时给 4% 的可见高度，避免"看不见的柱子" */
function barHeight(n) {
  if (!trendMax.value) return '0%'
  if (n <= 0) return '2%'
  return `${Math.max(6, Math.round((n / trendMax.value) * 100))}%`
}

async function loadTrend() {
  trendLoading.value = true
  trendError.value = false
  try {
    const data = await getDailyStats(7)
    trend.value = buildSeries(data?.items, data?.days || 7)
  } catch {
    // 拦截器已经弹过提示，这里只把区域切成"加载失败"并给重试
    trendError.value = true
    trend.value = []
  } finally {
    trendLoading.value = false
  }
}

async function loadAll() {
  loading.value = true
  try {
    // 后端不支持多状态一次查，5 个状态并发（单实例下总计 <100ms）
    const activeReqs = ACTIVE_STATUSES.map((s) => listReservations({ status: s, page: 1, size: 1 }))

    const [resources, ...rest] = await Promise.all([
      listResources({ page: 1, size: 1 }),
      ...activeReqs,
      listReservations({ status: 'PENDING_REVIEW', page: 1, size: 1 }),
      listReservations({ status: 'DUE_RETURN', page: 1, size: 1 }),
      listUsers({ status: 'BLACKLIST', page: 1, size: 1 }),
    ])

    const activePages = rest.slice(0, ACTIVE_STATUSES.length)
    const pendingPage = rest[ACTIVE_STATUSES.length]
    const duePage = rest[ACTIVE_STATUSES.length + 1]
    const blackPage = rest[ACTIVE_STATUSES.length + 2]

    stats.resources = resources?.total ?? 0
    stats.active = activePages.reduce((sum, p) => sum + (p?.total ?? 0), 0)
    stats.pendingReview = pendingPage?.total ?? 0
    stats.dueReturn = duePage?.total ?? 0
    stats.blacklist = blackPage?.total ?? 0
  } catch {
    // 具体错误提示已由 http 拦截器统一给出
  } finally {
    loading.value = false
  }
}

function refreshAll() {
  loadAll()
  loadTrend()
}

onMounted(() => {
  loadAll()
  loadTrend()
})
</script>

<style scoped>
/* 5 等分用 flex 而不是 el-col 的 span（24 不能被 5 整除） */
.rf-stat-row {
  display: flex;
  gap: 12px;
}

.rf-stat-row .rf-stat-card {
  flex: 1 1 0;
  min-width: 0;
}

/* ---- 近 7 天趋势：纯 CSS 柱状图 ---- */
.rf-chart {
  display: flex;
  align-items: flex-end;
  gap: 10px;
  height: 190px;
  padding: 4px 4px 0;
}

.rf-bar-col {
  flex: 1 1 0;
  min-width: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  height: 100%;
  cursor: default;
}

.rf-bar-value {
  font-size: 12px;
  color: #909399;
  line-height: 18px;
  font-variant-numeric: tabular-nums;
}

.rf-bar-track {
  flex: 1;
  width: 100%;
  display: flex;
  align-items: flex-end;
  justify-content: center;
}

.rf-bar {
  width: 60%;
  max-width: 56px;
  border-radius: 4px 4px 0 0;
  background: linear-gradient(180deg, #79bbff 0%, #409eff 100%);
  transition: height 0.3s ease;
}

.rf-bar-col.is-today .rf-bar {
  background: linear-gradient(180deg, #ffd04b 0%, #e6a23c 100%);
}

.rf-bar-col.is-today .rf-bar-value {
  color: #e6a23c;
  font-weight: 600;
}

.rf-bar-label {
  margin-top: 6px;
  font-size: 12px;
  color: #909399;
  font-variant-numeric: tabular-nums;
}

.rf-bar-col.is-today .rf-bar-label {
  color: #e6a23c;
  font-weight: 600;
}

.rf-chart-hint {
  height: 190px;
  display: flex;
  align-items: center;
  justify-content: center;
  color: #909399;
  font-size: 13px;
}

.rf-chart-hint.is-error {
  color: #f56c6c;
}
</style>
