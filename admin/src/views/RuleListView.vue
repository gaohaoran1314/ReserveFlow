<template>
  <div>
    <PageHeader
      title="规则管理"
      desc="规则引擎的 10 条规则。改完立即生效（后端写成功后主动重载缓存，无需重启、无需等 TTL）。"
    >
      <template #actions>
        <el-button type="primary" @click="openCreate">
          <el-icon><Plus /></el-icon>新增规则
        </el-button>
        <el-button :loading="loading" @click="load">刷新</el-button>
      </template>
    </PageHeader>

    <el-card shadow="never">
      <FilterBar :loading="loading" @search="load" @reset="onReset">
        <el-form-item label="阶段">
          <el-select v-model="query.phase" placeholder="全部" clearable style="width: 140px">
            <el-option v-for="p in EVAL_PHASE" :key="p.value" :label="p.label" :value="p.value" />
          </el-select>
        </el-form-item>
        <el-form-item label="启用">
          <el-select v-model="query.enabled" placeholder="全部" clearable style="width: 120px">
            <el-option label="已启用" value="1" />
            <el-option label="已停用" value="0" />
          </el-select>
        </el-form-item>
        <el-form-item label="规则码">
          <el-input v-model="query.ruleCode" placeholder="如 RESERVE_NO_SHOW" clearable style="width: 200px" />
        </el-form-item>
      </FilterBar>

      <el-alert
        type="info"
        :closable="false"
        show-icon
        title="列表接口不分页，一次返回全部规则（当前共 10 条）；求值顺序按优先级升序，数字越小越先判。"
        style="margin-bottom: 10px"
      />

      <DataTable
        :columns="columns"
        :rows="list"
        :loading="loading"
        :show-pager="false"
        empty-text="没有符合条件的规则"
      >
        <template #col-ruleCode="{ row }">
          <span class="rf-mono" style="font-weight: 500">{{ row.ruleCode }}</span>
        </template>

        <template #col-ruleName="{ row }">
          <el-tooltip :content="row.remark || '（无备注）'" placement="top" :show-after="200">
            <span>{{ row.ruleName }}</span>
          </el-tooltip>
        </template>

        <template #col-ruleType="{ row }">
          <el-tag size="small" effect="plain">{{ labelOf(RULE_TYPE, row.ruleType) }}</el-tag>
        </template>

        <template #col-evalPhase="{ row }">
          <el-tag size="small" :type="tagTypeOf(EVAL_PHASE, row.evalPhase)">
            {{ labelOf(EVAL_PHASE, row.evalPhase) }}
          </el-tag>
        </template>

        <template #col-priority="{ row }">
          <el-input-number
            :model-value="row.priority"
            :min="0"
            :max="9999"
            :step="5"
            size="small"
            controls-position="right"
            style="width: 110px"
            @change="(v) => onPriorityChange(row, v)"
          />
        </template>

        <template #col-enabled="{ row }">
          <el-switch
            :model-value="row.enabled"
            :loading="switching === row.id"
            @change="(v) => onToggleEnabled(row, v)"
          />
        </template>

        <template #col-params="{ row }">
          <el-tooltip :content="JSON.stringify(row.params)" placement="top" :show-after="200">
            <span class="rf-mono" style="font-size: 12px">{{ paramsBrief(row.params) }}</span>
          </el-tooltip>
        </template>

        <template #col-updatedAt="{ row }">
          <span class="rf-mono" style="font-size: 12px">{{ formatTime(row.updatedAt) }}</span>
        </template>

        <template #col-actions="{ row }">
          <el-button link type="primary" @click="openEdit(row)">编辑</el-button>
          <el-button link type="danger" @click="remove(row)">删除</el-button>
        </template>
      </DataTable>
    </el-card>

    <!-- ==================== 编辑抽屉 ==================== -->
    <el-drawer
      v-model="drawer.visible"
      :title="drawer.isEdit ? `编辑规则 · ${form.ruleCode}` : '新增规则'"
      size="680px"
      :close-on-click-modal="false"
    >
      <el-form ref="formRef" :model="form" :rules="rules" label-width="92px">
        <el-row :gutter="12">
          <el-col :span="12">
            <el-form-item label="规则编码" prop="ruleCode">
              <el-input
                v-model="form.ruleCode"
                :disabled="drawer.isEdit"
                placeholder="如 RESERVE_NO_SHOW"
                class="rf-mono"
              />
            </el-form-item>
          </el-col>
          <el-col :span="12">
            <el-form-item label="规则名称" prop="ruleName">
              <el-input v-model="form.ruleName" placeholder="如 超时未取用判定爽约" />
            </el-form-item>
          </el-col>
          <el-col :span="8">
            <el-form-item label="业务类型" prop="ruleType">
              <el-select v-model="form.ruleType" style="width: 100%">
                <el-option v-for="t in RULE_TYPE" :key="t.value" :label="t.label" :value="t.value" />
              </el-select>
            </el-form-item>
          </el-col>
          <el-col :span="8">
            <el-form-item label="求值阶段" prop="evalPhase">
              <el-select v-model="form.evalPhase" style="width: 100%">
                <el-option v-for="p in EVAL_PHASE" :key="p.value" :label="p.label" :value="p.value" />
              </el-select>
            </el-form-item>
          </el-col>
          <el-col :span="8">
            <el-form-item label="优先级" prop="priority">
              <el-input-number v-model="form.priority" :min="0" :max="9999" :step="5" style="width: 100%" />
            </el-form-item>
          </el-col>
        </el-row>

        <el-form-item label="启用">
          <el-switch v-model="form.enabled" />
          <span class="rf-muted" style="margin-left: 8px; font-size: 12px">
            停用后该规则不参与求值（可随时再启用）
          </span>
        </el-form-item>

        <el-form-item label="备注">
          <el-input v-model="form.remark" type="textarea" :rows="2" maxlength="255" show-word-limit />
        </el-form-item>
      </el-form>

      <div class="rf-json-section">
        <JsonEditor v-model="form.conditionJson" label="条件 condition" :rows="7" />
        <JsonEditor
          v-model="form.actionJson"
          label="动作 action"
          :rows="6"
          action-hint
        />
        <JsonEditor v-model="form.paramsJson" label="参数 params" :rows="5" />
      </div>

      <el-alert
        v-if="validateErrors.length"
        type="error"
        :closable="false"
        show-icon
        style="margin-top: 10px"
      >
        <template #title>后端校验未通过（未落库）</template>
        <ul style="margin: 6px 0 0 16px; padding: 0">
          <li v-for="(e, i) in validateErrors" :key="i">{{ e }}</li>
        </ul>
      </el-alert>

      <template #footer>
        <div style="display: flex; justify-content: space-between; align-items: center">
          <el-button v-if="drawer.isEdit" :loading="validating" @click="runValidate">
            仅校验（不保存）
          </el-button>
          <span v-else />
          <div>
            <el-button @click="drawer.visible = false">取消</el-button>
            <el-button type="primary" :loading="saving" @click="submit">保存</el-button>
          </div>
        </div>
      </template>
    </el-drawer>
  </div>
</template>

<script setup>
import { onMounted, reactive, ref } from 'vue'
import { ElMessage } from 'element-plus'

import PageHeader from '../components/PageHeader.vue'
import FilterBar from '../components/FilterBar.vue'
import DataTable from '../components/DataTable.vue'
import JsonEditor from '../components/JsonEditor.vue'
import { confirm as confirmDialog } from '../components/ConfirmDialog'

import {
  createRule,
  listRules,
  removeRule,
  setRuleEnabled,
  setRulePriority,
  updateRule,
  validateRule,
} from '../api/rule'
import { EVAL_PHASE, RULE_TYPE, labelOf, tagTypeOf } from '../constants/enums'
import { formatTime } from '../utils/format'

// ---------------------------------------------------------------- 列表
const loading = ref(false)
const switching = ref(0)
const list = ref([])

const query = reactive({ phase: '', enabled: '', ruleCode: '' })

const columns = [
  { prop: 'ruleCode', label: '规则码', width: 210 },
  { prop: 'ruleName', label: '名称', minWidth: 190 },
  { prop: 'ruleType', label: '类型', width: 90 },
  { prop: 'evalPhase', label: '阶段', width: 100 },
  { prop: 'priority', label: '优先级', width: 140 },
  { prop: 'enabled', label: '启用', width: 80, align: 'center' },
  { prop: 'params', label: '参数摘要', minWidth: 180 },
  { prop: 'updatedAt', label: '更新时间', width: 170 },
  { prop: 'actions', label: '操作', width: 130, align: 'right', overflow: false },
]

async function load() {
  loading.value = true
  try {
    const params = {}
    if (query.phase) params.phase = query.phase
    if (query.enabled !== '') params.enabled = query.enabled
    if (query.ruleCode.trim()) params.ruleCode = query.ruleCode.trim()
    const data = await listRules(params)
    list.value = data?.list || []
  } catch {
    list.value = []
  } finally {
    loading.value = false
  }
}

function onReset() {
  query.phase = ''
  query.enabled = ''
  query.ruleCode = ''
  load()
}

/** 参数摘要：一行展示，过长由 tooltip 兜底 */
function paramsBrief(params) {
  if (!params || Object.keys(params).length === 0) return '—'
  const s = Object.entries(params)
    .map(([k, v]) => `${k}=${v}`)
    .join(', ')
  return s.length > 30 ? `${s.slice(0, 30)}…` : s
}

// ---------------------------------------------------------------- 启停 / 优先级
/** 危险规则：停用前必须说清后果（黑名单拦截一停，黑名单用户就能下单） */
const DANGER_RULES = {
  BLACKLIST_REJECT: '停用后**黑名单用户将可以直接下单**（3010 拦截失效），仅在演示规则热更新时使用。',
}

async function onToggleEnabled(row, next) {
  if (!next && DANGER_RULES[row.ruleCode]) {
    const ok = await confirmDialog({
      title: `停用「${row.ruleName}」`,
      message: `确认停用 ${row.ruleCode}？\n\n${DANGER_RULES[row.ruleCode].replace(/\*\*/g, '')}`,
      confirmText: '仍然停用',
      danger: true,
    })
    if (!ok) return
  }

  switching.value = row.id
  try {
    await setRuleEnabled(row.id, next)
    if (next) {
      ElMessage.success('已启用，规则立即生效（后端写成功后主动重载缓存）')
    } else {
      ElMessage.warning('已停用，规则立即生效（缓存 5 秒内也会自动同步）')
    }
    await load()
  } catch {
    // 失败时拦截器已提示；重新拉一次让开关回到服务端真值
    await load()
  } finally {
    switching.value = 0
  }
}

async function onPriorityChange(row, next) {
  const p = Number(next)
  if (!Number.isFinite(p) || p === row.priority) return
  try {
    await setRulePriority(row.id, p)
    ElMessage.success(`优先级已改为 ${p}，立即生效`)
    await load()
  } catch {
    await load()
  }
}

// ---------------------------------------------------------------- 编辑 / 新增
const formRef = ref(null)
const saving = ref(false)
const validating = ref(false)
const validateErrors = ref([])
const drawer = reactive({ visible: false, isEdit: false, id: 0 })

const form = reactive({
  ruleCode: '',
  ruleName: '',
  ruleType: 'CREDIT',
  evalPhase: 'CREATE',
  priority: 100,
  enabled: true,
  remark: '',
  conditionJson: '{\n  "all": []\n}',
  actionJson: '{\n  "type": "reject",\n  "reasonCode": "BLACKLISTED"\n}',
  paramsJson: '{}',
})

const rules = {
  ruleCode: [
    { required: true, message: '请输入规则编码', trigger: 'blur' },
    {
      pattern: /^[A-Z][A-Z0-9_]{2,63}$/,
      message: '必须匹配 ^[A-Z][A-Z0-9_]{2,63}$（大写字母开头，可含数字与下划线）',
      trigger: 'blur',
    },
  ],
  ruleName: [{ required: true, message: '请输入规则名称', trigger: 'blur' }],
  ruleType: [{ required: true, message: '请选择业务类型', trigger: 'change' }],
  evalPhase: [{ required: true, message: '请选择求值阶段', trigger: 'change' }],
}

function openCreate() {
  drawer.isEdit = false
  drawer.id = 0
  validateErrors.value = []
  Object.assign(form, {
    ruleCode: '',
    ruleName: '',
    ruleType: 'CREDIT',
    evalPhase: 'CREATE',
    priority: 100,
    enabled: true,
    remark: '',
    conditionJson: '{\n  "all": []\n}',
    actionJson: '{\n  "type": "reject",\n  "reasonCode": "BLACKLISTED"\n}',
    paramsJson: '{}',
  })
  formRef.value?.clearValidate()
  drawer.visible = true
}

function openEdit(row) {
  drawer.isEdit = true
  drawer.id = row.id
  validateErrors.value = []
  Object.assign(form, {
    ruleCode: row.ruleCode,
    ruleName: row.ruleName,
    ruleType: row.ruleType || 'CREDIT',
    evalPhase: row.evalPhase || 'CREATE',
    priority: row.priority ?? 100,
    enabled: !!row.enabled,
    remark: row.remark || '',
    conditionJson: JSON.stringify(row.condition ?? { all: [] }, null, 2),
    actionJson: JSON.stringify(row.action ?? {}, null, 2),
    paramsJson: JSON.stringify(row.params ?? {}, null, 2),
  })
  formRef.value?.clearValidate()
  drawer.visible = true
}

/** 把表单拼成后端要的 body；JSON 语法错时返回 null 并提示 */
function buildBody() {
  let condition, action, params
  try {
    condition = JSON.parse(form.conditionJson || '{}')
  } catch (e) {
    ElMessage.error(`条件 JSON 语法错误：${e.message}`)
    return null
  }
  try {
    action = JSON.parse(form.actionJson || '{}')
  } catch (e) {
    ElMessage.error(`动作 JSON 语法错误：${e.message}`)
    return null
  }
  try {
    params = JSON.parse(form.paramsJson || '{}')
  } catch (e) {
    ElMessage.error(`参数 JSON 语法错误：${e.message}`)
    return null
  }
  return {
    ruleCode: form.ruleCode.trim(),
    ruleName: form.ruleName.trim(),
    ruleType: form.ruleType,
    evalPhase: form.evalPhase,
    priority: form.priority,
    enabled: form.enabled,
    remark: form.remark,
    condition,
    action,
    params,
  }
}

/** 第 3 层校验：调后端 validate，返回是否通过 */
async function runValidate(silent = false) {
  const body = buildBody()
  if (!body) return false

  validating.value = true
  validateErrors.value = []
  try {
    const res = await validateRule(body)
    if (res?.valid) {
      if (!silent) ElMessage.success('后端校验通过')
      return true
    }
    validateErrors.value = res?.errors || ['规则定义非法（后端未给出具体原因）']
    return false
  } catch {
    return false
  } finally {
    validating.value = false
  }
}

async function submit() {
  if (!formRef.value) return
  try {
    await formRef.value.validate()
  } catch {
    return
  }

  const body = buildBody()
  if (!body) return

  // 保存前必须先过后端校验（对齐 3024 的唯一可靠方式）
  saving.value = true
  try {
    const ok = await runValidate(true)
    if (!ok) {
      ElMessage.error('规则未通过后端校验，请按下方错误逐条修正')
      return
    }

    if (drawer.isEdit) {
      await updateRule(drawer.id, body)
      ElMessage.success('规则已更新，立即生效')
    } else {
      await createRule(body)
      ElMessage.success('规则已创建，立即生效')
    }
    drawer.visible = false
    await load()
  } catch {
    // 3025 重复编码 / 3024 非法：拦截器已提示
  } finally {
    saving.value = false
  }
}

// ---------------------------------------------------------------- 删除
async function remove(row) {
  const ok = await confirmDialog({
    title: '删除规则',
    message: `确认删除规则「${row.ruleCode}」？删除后该规则立即从求值链中消失，且不可恢复。\n\n（内置的安全关键规则后端会拒绝删除，可改为停用）`,
    confirmText: '删除',
    danger: true,
  })
  if (!ok) return

  try {
    await removeRule(row.id)
    ElMessage.success('规则已删除')
    await load()
  } catch {
    // 3028 内置规则不允许删除 → 拦截器弹后端原话
  }
}

onMounted(load)
</script>

<style scoped>
.rf-json-section {
  display: flex;
  flex-direction: column;
  gap: 14px;
  border-top: 1px dashed var(--rf-border);
  padding-top: 14px;
}
</style>
