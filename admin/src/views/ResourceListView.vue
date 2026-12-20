<template>
  <div>
    <PageHeader title="资源管理" desc="资源的新增、编辑、状态标记、占用查询与删除。">
      <template #actions>
        <el-button type="primary" @click="openCreate">
          <el-icon><Plus /></el-icon>新增资源
        </el-button>
        <el-button :loading="loading" @click="load">刷新</el-button>
      </template>
    </PageHeader>

    <el-card shadow="never">
      <FilterBar :loading="loading" @search="onSearch" @reset="onReset">
        <el-form-item label="类型">
          <el-select v-model="query.type" placeholder="全部" clearable style="width: 150px">
            <el-option v-for="t in dict.types" :key="t.value" :label="t.label" :value="t.value" />
          </el-select>
        </el-form-item>
        <el-form-item label="状态">
          <el-select v-model="query.status" placeholder="全部" clearable style="width: 150px">
            <el-option v-for="s in dict.statuses" :key="s.value" :label="s.label" :value="s.value" />
          </el-select>
        </el-form-item>
        <el-form-item label="地点">
          <el-select
            v-model="query.location"
            placeholder="全部"
            clearable
            filterable
            style="width: 160px"
          >
            <el-option v-for="l in dict.locations" :key="l" :label="l" :value="l" />
          </el-select>
        </el-form-item>
        <el-form-item label="关键词">
          <el-input
            v-model="query.keyword"
            placeholder="编号或名称"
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
        empty-text="没有符合条件的资源"
        @change-page="onPage"
        @change-size="onSize"
      >
        <template #col-name="{ row }">
          <div style="font-weight: 500">{{ row.name }}</div>
          <div v-if="row.description" class="rf-muted" style="font-size: 12px">
            {{ row.description }}
          </div>
        </template>

        <template #col-type="{ row }">
          <el-tag size="small" effect="plain">
            {{ row.typeLabel || labelOf(dict.types, row.type) }}
          </el-tag>
        </template>

        <template #col-depositAmount="{ row }">
          <span :class="{ 'rf-muted': !row.depositAmount }">
            {{ formatDeposit(row.depositAmount) }}
          </span>
        </template>

        <template #col-status="{ row }">
          <!-- 双轨：优先用后端 statusLabel，本地枚举只决定颜色 -->
          <StatusTag type="resource" :value="row.status" :label="row.statusLabel" />
        </template>

        <template #col-updatedAt="{ row }">
          <span class="rf-mono">{{ formatTime(row.updatedAt) }}</span>
        </template>

        <template #col-actions="{ row }">
          <el-button link type="primary" @click="openEdit(row)">编辑</el-button>
          <el-button link type="warning" @click="openStatus(row)">状态标记</el-button>
          <el-button link type="primary" @click="openSlots(row)">查占用</el-button>
          <el-button link type="danger" @click="remove(row)">删除</el-button>
        </template>
      </DataTable>
    </el-card>

    <!-- ==================== 新增 / 编辑抽屉 ==================== -->
    <el-drawer
      v-model="drawer.visible"
      :title="drawer.isEdit ? '编辑资源' : '新增资源'"
      size="520px"
      :close-on-click-modal="false"
    >
      <el-form ref="formRef" :model="form" :rules="rules" label-width="96px">
        <el-form-item label="资源编号" prop="code">
          <el-input
            v-model="form.code"
            :disabled="drawer.isEdit"
            placeholder="如 MR-202（创建后不可修改）"
            maxlength="64"
            show-word-limit
          />
        </el-form-item>
        <el-form-item label="名称" prop="name">
          <el-input
            v-model="form.name"
            placeholder="如 图书馆五楼研讨室"
            maxlength="128"
            show-word-limit
          />
        </el-form-item>
        <el-form-item label="类型" prop="type">
          <el-select v-model="form.type" placeholder="请选择" style="width: 100%">
            <el-option v-for="t in dict.types" :key="t.value" :label="t.label" :value="t.value" />
          </el-select>
        </el-form-item>
        <el-form-item label="地点" prop="location">
          <el-autocomplete
            v-model="form.location"
            :fetch-suggestions="suggestLocations"
            placeholder="如 图书馆5层"
            clearable
            style="width: 100%"
          />
        </el-form-item>
        <el-form-item label="容量" prop="capacity">
          <el-input-number v-model="form.capacity" :min="1" :max="100000" :step="1" />
        </el-form-item>
        <el-form-item label="押金(元)" prop="depositAmount">
          <el-input-number
            v-model="form.depositAmount"
            :min="0"
            :max="100000"
            :precision="2"
            :step="50"
          />
          <span class="rf-muted" style="margin-left: 8px; font-size: 12px">0 表示免费</span>
        </el-form-item>
        <el-form-item label="描述" prop="description">
          <el-input
            v-model="form.description"
            type="textarea"
            :rows="3"
            maxlength="512"
            show-word-limit
            placeholder="选填，用于列表第二行展示"
          />
        </el-form-item>
      </el-form>

      <template #footer>
        <el-button @click="drawer.visible = false">取消</el-button>
        <el-button type="primary" :loading="saving" @click="submitForm">
          {{ drawer.isEdit ? '保存修改' : '创建' }}
        </el-button>
      </template>
    </el-drawer>

    <!-- ==================== 状态标记 ==================== -->
    <el-dialog v-model="statusDlg.visible" title="状态标记" width="440px">
      <el-alert
        type="info"
        :closable="false"
        show-icon
        title="后台允许手工设置的状态只有「可用」与「维护中」，其余状态由预约流程自动流转。"
        style="margin-bottom: 12px"
      />
      <el-form label-width="72px">
        <el-form-item label="资源">
          <span class="rf-mono">{{ statusDlg.row?.code }}</span>
          <span class="rf-muted" style="margin-left: 8px">{{ statusDlg.row?.name }}</span>
        </el-form-item>
        <el-form-item label="当前">
          <StatusTag
            type="resource"
            :value="statusDlg.row?.status"
            :label="statusDlg.row?.statusLabel"
          />
        </el-form-item>
        <el-form-item label="设为">
          <el-select v-model="statusDlg.next" style="width: 100%">
            <!-- 只列 selectable=true 的项（实测只有 FREE / MAINTENANCE）；
                 让用户点不到非法状态，就不会触发后端 3002 -->
            <el-option
              v-for="s in dict.selectableStatuses"
              :key="s.value"
              :label="s.label"
              :value="s.value"
              :disabled="s.value === statusDlg.row?.status"
            />
          </el-select>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="statusDlg.visible = false">取消</el-button>
        <el-button type="primary" :loading="saving" @click="submitStatus">确定</el-button>
      </template>
    </el-dialog>

    <!-- ==================== 查占用（48 格时间轴） ==================== -->
    <el-dialog v-model="slotDlg.visible" title="占用情况" width="780px">
      <div style="display: flex; align-items: center; gap: 12px; margin-bottom: 12px">
        <span class="rf-mono">{{ slotDlg.row?.code }}</span>
        <span class="rf-muted">{{ slotDlg.row?.name }}</span>
        <el-date-picker
          v-model="slotDlg.date"
          type="date"
          value-format="YYYY-MM-DD"
          placeholder="选择日期"
          :clearable="false"
          style="margin-left: auto; width: 170px"
          @change="loadSlots"
        />
      </div>
      <SlotGrid
        :occupied="slotDlg.occupied"
        :occupied-labels="slotDlg.occupiedLabels"
        :available="slotDlg.available"
        :loading="slotDlg.loading"
        :total-slot-count="slotDlg.totalSlotCount"
        :slot-size-minutes="slotDlg.slotSizeMinutes"
      />
      <div class="rf-muted" style="margin-top: 10px; font-size: 12px">
        已占用 {{ slotDlg.occupied.length }} 格 · 可约 {{ slotDlg.available?.length ?? 0 }} 格
      </div>
      <template #footer>
        <el-button @click="slotDlg.visible = false">关闭</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<script setup>
import { onMounted, reactive, ref } from 'vue'
import { ElMessage } from 'element-plus'

import PageHeader from '../components/PageHeader.vue'
import FilterBar from '../components/FilterBar.vue'
import DataTable from '../components/DataTable.vue'
import StatusTag from '../components/StatusTag.vue'
import SlotGrid from '../components/SlotGrid.vue'
import { confirm as confirmDialog } from '../components/ConfirmDialog'

import { useDictStore } from '../stores/dict'
import {
  createResource,
  getSlots,
  listResources,
  patchStatus,
  removeResource,
  updateResource,
} from '../api/resource'
import { labelOf } from '../constants/enums'
import { dayAfter, formatDeposit, formatTime } from '../utils/format'

const dict = useDictStore()

// ---------------------------------------------------------------- 列表
const loading = ref(false)
const list = ref([])
const total = ref(0)

const query = reactive({
  page: 1,
  size: 10,
  type: '',
  status: '',
  location: '',
  keyword: '',
})

const columns = [
  { prop: 'code', label: '编号', width: 130 },
  { prop: 'name', label: '名称', minWidth: 200 },
  { prop: 'type', label: '类型', width: 120 },
  { prop: 'location', label: '地点', width: 140 },
  { prop: 'capacity', label: '容量', width: 80, align: 'center' },
  { prop: 'depositAmount', label: '押金', width: 100, align: 'right' },
  { prop: 'status', label: '状态', width: 110 },
  { prop: 'updatedAt', label: '更新时间', width: 170 },
  { prop: 'actions', label: '操作', width: 250, align: 'right', overflow: false },
]

async function load() {
  loading.value = true
  try {
    const params = { page: query.page, size: query.size }
    if (query.type) params.type = query.type
    if (query.status) params.status = query.status
    if (query.location) params.location = query.location
    if (query.keyword.trim()) params.keyword = query.keyword.trim()

    const data = await listResources(params)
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
  query.type = ''
  query.status = ''
  query.location = ''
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

// ---------------------------------------------------------------- 新增 / 编辑
const formRef = ref(null)
const saving = ref(false)

const drawer = reactive({ visible: false, isEdit: false, id: 0 })

const form = reactive({
  code: '',
  name: '',
  type: '',
  location: '',
  capacity: 1,
  depositAmount: 0,
  description: '',
})

/** 编辑时的原始快照：提交前 diff，只发改动字段（后端 PUT 是半更新语义） */
let snapshot = null

const rules = {
  code: [
    { required: true, message: '请输入资源编号', trigger: 'blur' },
    { min: 1, max: 64, message: '长度 1–64 个字符', trigger: 'blur' },
  ],
  name: [
    { required: true, message: '请输入名称', trigger: 'blur' },
    { max: 128, message: '长度不超过 128 个字符', trigger: 'blur' },
  ],
  type: [{ required: true, message: '请选择类型', trigger: 'change' }],
  capacity: [{ required: true, message: '请输入容量', trigger: 'blur' }],
  depositAmount: [{ required: true, message: '请输入押金（0 表示免费）', trigger: 'blur' }],
}

function resetForm() {
  Object.assign(form, {
    code: '',
    name: '',
    type: '',
    location: '',
    capacity: 1,
    depositAmount: 0,
    description: '',
  })
  snapshot = null
  formRef.value?.clearValidate()
}

function openCreate() {
  drawer.isEdit = false
  drawer.id = 0
  resetForm()
  drawer.visible = true
}

function openEdit(row) {
  drawer.isEdit = true
  drawer.id = row.id
  Object.assign(form, {
    code: row.code,
    name: row.name,
    type: row.type,
    location: row.location || '',
    capacity: row.capacity ?? 1,
    depositAmount: Number(row.depositAmount ?? 0),
    description: row.description || '',
  })
  snapshot = { ...form }
  formRef.value?.clearValidate()
  drawer.visible = true
}

/** 地点联想：meta.locations → el-autocomplete 需要的 { value } 结构 */
function suggestLocations(keyword, cb) {
  const k = String(keyword || '').trim()
  const all = dict.locations.map((l) => ({ value: l }))
  cb(k ? all.filter((x) => x.value.includes(k)) : all)
}

async function submitForm() {
  if (!formRef.value) return
  try {
    await formRef.value.validate()
  } catch {
    return
  }

  saving.value = true
  try {
    if (drawer.isEdit) {
      // 只提交实际改动的字段（code 不可改，跳过）
      const changed = {}
      for (const k of Object.keys(form)) {
        if (k === 'code') continue
        if (form[k] !== snapshot?.[k]) changed[k] = form[k]
      }
      if (Object.keys(changed).length === 0) {
        ElMessage.info('未修改任何字段')
        drawer.visible = false
        return
      }
      await updateResource(drawer.id, changed)
      ElMessage.success('已保存修改')
    } else {
      await createResource({ ...form })
      ElMessage.success('资源创建成功')
    }
    drawer.visible = false
    await dict.refresh()
    await load()
  } catch {
    // 3001 编号重复 / 1000 参数错误等：拦截器已弹中文提示
  } finally {
    saving.value = false
  }
}

// ---------------------------------------------------------------- 状态标记
const statusDlg = reactive({ visible: false, row: null, next: '' })

function openStatus(row) {
  statusDlg.row = row
  statusDlg.next = ''
  statusDlg.visible = true
}

async function submitStatus() {
  if (!statusDlg.next) {
    ElMessage.warning('请选择要设置的状态')
    return
  }
  saving.value = true
  try {
    await patchStatus(statusDlg.row.id, statusDlg.next)
    ElMessage.success(`已标记为「${labelOf(dict.statuses, statusDlg.next)}」`)
    statusDlg.visible = false
    await load()
  } catch {
    // 3002 该状态不允许手工设置 → 拦截器弹提示
  } finally {
    saving.value = false
  }
}

// ---------------------------------------------------------------- 删除
async function remove(row) {
  const ok = await confirmDialog({
    title: '删除资源',
    message: `删除后资源编号「${row.code}」将永久保留、不可再次使用，确认删除？`,
    confirmText: '删除',
    danger: true,
  })
  if (!ok) return

  try {
    await removeResource(row.id)
    ElMessage.success('删除成功')
    await dict.refresh()
    // 删掉当前页最后一条时回退一页，避免停在空页
    if (list.value.length === 1 && query.page > 1) query.page -= 1
    await load()
  } catch {
    // 3003 存在有效预约 → 拦截器已弹「该资源存在有效预约，暂不能删除」
  }
}

// ---------------------------------------------------------------- 查占用
const slotDlg = reactive({
  visible: false,
  row: null,
  date: dayAfter(1),
  occupied: [],
  occupiedLabels: [],
  available: [],
  totalSlotCount: 48,
  slotSizeMinutes: 30,
  loading: false,
})

function openSlots(row) {
  slotDlg.row = row
  slotDlg.occupied = []
  slotDlg.occupiedLabels = []
  slotDlg.available = []
  slotDlg.visible = true
  loadSlots()
}

async function loadSlots() {
  if (!slotDlg.row) return
  slotDlg.loading = true
  try {
    const data = await getSlots(slotDlg.row.id, slotDlg.date)
    slotDlg.occupied = data?.occupied || []
    slotDlg.occupiedLabels = data?.occupiedLabels || []
    slotDlg.available = data?.available || []
    slotDlg.totalSlotCount = data?.totalSlotCount || 48
    slotDlg.slotSizeMinutes = data?.slotSizeMinutes || 30
  } catch {
    slotDlg.occupied = []
    slotDlg.available = []
  } finally {
    slotDlg.loading = false
  }
}

onMounted(async () => {
  await dict.ensureLoaded()
  await load()
})
</script>
