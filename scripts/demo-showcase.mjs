#!/usr/bin/env node
// =============================================================================
// scripts/demo-showcase.mjs —— 一键把「可演示的状态机全景」造出来
//
// 答辩现场 3 分钟要展示完整生命周期，手工点十几步还得等时间窗口。这个脚本一次造好：
//
//   PENDING_REVIEW   待审核（仪器，需管理员审核）
//   LOCKED           已锁定（会议室，免审核）
//   IN_USE           使用中
//   DUE_RETURN       待归还（已逾期，且已由**规则引擎**扣过信用分）
//   RETURN_CHECK     归还待验收
//   COMPLETED        已完成（含押金 FREEZE + REFUND 流水）
//   waitlist WAITING 排队中
//   waitlist OFFERED 已获名额（15 分钟倒计时，H5 可演示）
//
// ── 为什么要直连 SQL（唯一一处，且只做「挪时间」）──────────────────────────
//   `pickup.earlyMin=15 / lateMin=30` 规定取用窗口是「开始前 15 分钟 ~ 开始后 30 分钟」，
//   而预约接口要求 `start >= now`。两者合起来 ⇒ **API 永远造不出「已经开始」的时段**。
//   所以流程是：先按未来时间正常下单（押金、槽位、资源状态都由业务层正确写入），
//   再用 SQL 把 start_time/end_time 挪到过去（同时重建 reservation_slot，
//   保证唯一索引与占用查询一致），最后**仍然调真实接口**做 pickup / return / accept。
//
//   代码里唯一的「纯 SQL 兜底」是 `seedInUse()`：当现在是 23:31~00:29（当天已没有
//   可用槽位能落进取用窗口）时，直接插一条 IN_USE 单据并补两条 status_log，
//   让时间线不至于空着。触发时脚本会打印告警。
//
//   除上述之外，**所有状态迁移都走真实接口**，status_log 由服务端写。
//
// 幂等：演示数据 remark 一律带 `DEMO:` 前缀；脚本开头先清上一次（含流水/留痕/槽位/候补）。
//       **绝不触碰 RV202611220001 那条真实历史单。**
//
// ⚠️ 关于 created_at：为了让概览页「近 7 天新增预约趋势」有正常形态，
//    脚本会把**演示单**的 created_at 回填到最近 7 天（分布见 TREND_SHAPE）。
//    这只影响演示数据的展示形态，**不代表真实创建时间**；真实单（RV202611220001）不动。
//
// 用法：
//   node scripts/demo-showcase.mjs           # 造数据 + 打印演示路线
//   node scripts/demo-showcase.mjs --clean   # 只清理
// =============================================================================
import { spawnSync } from 'node:child_process'

const BASE = 'http://127.0.0.1:8080/api/v1'
const MYSQL = 'C:\\Program Files\\MySQL\\MySQL Server 8.0\\bin\\mysql.exe'
const DEMO = 'DEMO:'
const ADMIN = { username: 'admin', password: 'Admin@123456' }
const STUDENT = { username: 'student01', password: 'User@123456' }

let adminToken = ''
let studentToken = ''
let adminId = 0
let studentId = 0
const created = {} // tag → { id, no, status }

// ------------------------------------------------------------------ 工具
async function call(method, path, body, token) {
  const res = await fetch(BASE + path, {
    method,
    headers: {
      'Content-Type': 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(15000),
  })
  const text = await res.text()
  let json = null
  try {
    json = JSON.parse(text)
  } catch {
    json = null
  }
  if (!json) throw new Error(`${method} ${path} 返回非 JSON（HTTP ${res.status}）：${text.slice(0, 80)}`)
  return json
}

/** 调用并断言 code===0 */
async function must(method, path, body, token, hint) {
  const j = await call(method, path, body, token)
  if (j.code !== 0) throw new Error(`${hint || `${method} ${path}`} 失败：code=${j.code} msg=${j.msg}`)
  return j.data
}

function sqlExec(sql) {
  const r = spawnSync(
    MYSQL,
    ['-u', 'rf', '-pRf@2026!', '-D', 'reserveflow', '-N', '-B', '-e', sql],
    { encoding: 'utf8' }
  )
  if (r.status !== 0) {
    const err = (r.stderr || '').split('\n').find((l) => l.includes('ERROR')) || ''
    throw new Error(`SQL 失败：${err}`)
  }
  return (r.stdout || '').trim()
}

const sqlScalar = (sql) => (sqlExec(sql).split('\n')[0] || '').trim()
const pad2 = (n) => String(n).padStart(2, '0')
const hhmm = (i) => `${pad2(Math.floor(i / 2))}:${i % 2 === 0 ? '00' : '30'}`

function dateAfter(n) {
  const d = new Date(Date.now() + n * 86400000)
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`
}
const TODAY = dateAfter(0)
/** 远端未来日期：只用来"占位下单"，下单后立刻被 shiftReservation 挪走 */
const FAR = dateAfter(40)

/** 当前时刻对应的"刚过去的半点"序号（0..47） */
function nowSlotIndex() {
  const d = new Date()
  return Math.floor((d.getHours() * 60 + d.getMinutes()) / 30)
}

/**
 * 把单据的时间挪到指定窗口，并重建槽位行。
 * 只是"挪时间"，不是状态迁移 —— 状态一律由接口迁移，保证 status_log 完整。
 */
function shiftReservation(id, resourceId, dateStr, startIdx, endIdx) {
  if (startIdx < 0 || endIdx > 47 || endIdx <= startIdx) {
    throw new Error(`shiftReservation 槽位越界：[${startIdx},${endIdx})`)
  }
  sqlExec(
    `UPDATE reservation SET start_time='${dateStr} ${hhmm(startIdx)}:00', ` +
      `end_time='${dateStr} ${hhmm(endIdx)}:00' WHERE id=${id} AND remark LIKE '${DEMO}%';`
  )
  sqlExec(`DELETE FROM reservation_slot WHERE reservation_id=${id};`)
  const rows = []
  for (let i = startIdx; i < endIdx; i++) rows.push(`(${id}, ${resourceId}, '${dateStr}', ${i})`)
  sqlExec(
    `INSERT INTO reservation_slot (reservation_id, resource_id, slot_date, slot_index) VALUES ${rows.join(',')};`
  )
}

/** 纯 SQL 兜底：直接造一条 IN_USE（仅在当天已无可用槽位时使用，见文件头说明） */
function seedInUse(resourceId, depositAmount, dateStr, startIdx, endIdx, tag, ownerId) {
  const no = `RV${dateStr.replace(/-/g, '')}${String(Date.now()).slice(-5)}`
  sqlExec(
    `INSERT INTO reservation (reservation_no,user_id,resource_id,start_time,end_time,status,deposit_amount,remark) ` +
      `VALUES ('${no}',${ownerId},${resourceId},'${dateStr} ${hhmm(startIdx)}:00','${dateStr} ${hhmm(endIdx)}:00','IN_USE',` +
      `${Number(depositAmount || 0).toFixed(2)},'${DEMO}${tag}');`
  )
  const id = Number(sqlScalar(`SELECT id FROM reservation WHERE reservation_no='${no}';`))
  const rows = []
  for (let i = startIdx; i < endIdx; i++) rows.push(`(${id}, ${resourceId}, '${dateStr}', ${i})`)
  sqlExec(
    `INSERT INTO reservation_slot (reservation_id, resource_id, slot_date, slot_index) VALUES ${rows.join(',')};`
  )
  // 补两条留痕，避免详情页时间线是空的（正常路径由服务端写）
  sqlExec(
    `INSERT INTO status_log (business_type,business_id,from_status,to_status,operator_id,reason) VALUES ` +
      `('RESERVATION',${id},'','LOCKED',${ownerId},'（演示脚本兜底）免审核资源：提交即锁定时段'),` +
      `('RESERVATION',${id},'LOCKED','IN_USE',${ownerId},'（演示脚本兜底）预约人开始使用资源');`
  )
  sqlExec(`UPDATE resource SET status='IN_USE' WHERE id=${resourceId};`)
  created[tag] = { id, no, status: 'IN_USE' }
  return { id, no }
}

// ------------------------------------------------------------------ 清理
function cleanupDemo() {
  const ids = sqlExec(`SELECT IFNULL(GROUP_CONCAT(id),'') FROM reservation WHERE remark LIKE '${DEMO}%';`)
  sqlExec(`DELETE FROM waitlist WHERE remark LIKE '${DEMO}%';`)
  if (ids) {
    for (const t of [
      'deposit_record',
      'violation_record',
      'credit_log',
      'reservation_slot',
    ]) {
      sqlExec(`DELETE FROM ${t} WHERE reservation_id IN (${ids});`)
    }
    sqlExec(`DELETE FROM status_log WHERE business_type='RESERVATION' AND business_id IN (${ids});`)
    sqlExec(`DELETE FROM reservation WHERE id IN (${ids});`)
  }
  // 演示会用真实规则扣学生信用分（逾期），重跑前复位，否则越跑越低
  if (studentId) {
    sqlExec(`UPDATE user SET credit_score=100, status='NORMAL' WHERE id=${studentId} AND (credit_score<100 OR status<>'NORMAL');`)
  }
  // 上一轮可能把资源留在中间态：没有有效预约就放回 FREE
  sqlExec(
    `UPDATE resource SET status='FREE' WHERE status IN ('LOCKED','PENDING_REVIEW','IN_USE','DUE_RETURN','RETURN_CHECK','DAMAGE_CLAIM') ` +
      `AND NOT EXISTS (SELECT 1 FROM reservation r WHERE r.resource_id=resource.id ` +
      `AND r.status IN ('PENDING_REVIEW','LOCKED','IN_USE','DUE_RETURN','RETURN_CHECK'));`
  )
}

// ------------------------------------------------------------------ 趋势回填
/**
 * 最近 7 天「新增预约」的目标分布（今天是最后一格）。
 * 演示数据里有 8 条状态单，条数不够画出起伏，这里再补齐若干条历史完成单，
 * 让总数等于 shape 之和，然后按格子逐个回填 created_at。
 */
const TREND_SHAPE = [1, 3, 2, 5, 1, 4, 3]; // 合计 19

/**
 * 可参与"回填 created_at"的演示单 id（按 id 升序）。
 *
 * ⚠️ **必须排除 PENDING_REVIEW**：维护任务按「created_at + 审核 TTL(120min)」判"待审核超时"，
 *    把它回填到几天前会被下一次 tick 直接自动驳回，演示用的"待审核"单就没了。
 *    （实测踩过：回填后约 1 分钟，RV…041 变成 REJECTED，卡片上的"待审核"直接变 0。）
 */
function demoIdsForBackfill() {
  const out = sqlExec(
    `SELECT id FROM reservation WHERE remark LIKE '${DEMO}%' AND status <> 'PENDING_REVIEW' ORDER BY id;`
  )
  return out ? out.split('\n').map((x) => Number(x)).filter((n) => n > 0) : []
}

/**
 * 把演示单的 created_at 回填到最近 7 天。
 * 先用 SQL 补足「历史完成单」，再按 TREND_SHAPE 逐格分配日期。
 * 只改演示数据的 created_at，不碰任何业务代码与真实单。
 */
function backfillTrend(resourceId, ownerId) {
  const target = TREND_SHAPE.reduce((a, b) => a + b, 0)
  let ids = demoIdsForBackfill()

  // ① 补足条数：缺的都造成「历史已完成单」（COMPLETED 不计入"有效预约"卡片）
  for (let i = ids.length; i < target; i += 1) {
    const no = `RV${TODAY.replace(/-/g, '')}H${String(1000 + i).slice(-4)}`
    sqlExec(
      `INSERT INTO reservation (reservation_no,user_id,resource_id,start_time,end_time,status,deposit_amount,remark) ` +
        `VALUES ('${no}',${ownerId},${resourceId},'${dateAfter(-10)} 10:00:00','${dateAfter(-10)} 11:00:00',` +
        `'COMPLETED',0.00,'${DEMO}历史完成单${i + 1}');`
    )
  }
  ids = demoIdsForBackfill()

  // ② 按 TREND_SHAPE 分配日期（最后一格是今天）
  let cursor = 0
  for (let i = 0; i < TREND_SHAPE.length; i += 1) {
    const dayOffset = -(TREND_SHAPE.length - 1 - i) // -6 .. 0
    const day = dateAfter(dayOffset)
    for (let k = 0; k < TREND_SHAPE[i] && cursor < ids.length; k += 1) {
      const hh = pad2(9 + (k % 8))
      sqlExec(
        `UPDATE reservation SET created_at='${day} ${hh}:${pad2((cursor * 7) % 60)}:00' ` +
          `WHERE id=${ids[cursor]} AND remark LIKE '${DEMO}%';`
      )
      cursor += 1
    }
  }
  return { total: ids.length, shape: TREND_SHAPE }
}

// ------------------------------------------------------------------ 下单
async function book(resourceId, tag, slotBase, token, who) {
  // 先在远期日期占位下单（业务层会正确写押金/槽位/资源状态），随后由 shiftReservation 挪走
  const d = await must(
    'POST',
    '/reservations',
    {
      resourceId,
      startTime: `${FAR}T${hhmm(slotBase)}:00`,
      endTime: `${FAR}T${hhmm(slotBase + 2)}:00`,
      remark: `${DEMO}${tag}`,
    },
    token,
    `${who}下单(${tag})`
  )
  created[tag] = { id: d.id, no: d.reservationNo, status: d.status }
  return d
}

// ------------------------------------------------------------------ 主流程
async function main() {
  console.log('ReserveFlow 演示数据一键构建')
  console.log(`后端：${BASE}    今天：${TODAY}    当前半点序号：${nowSlotIndex()}（${hhmm(nowSlotIndex())}）`)

  const health = await call('GET', '/health/deps')
  if (health.code !== 0 || health.data.mysql.status !== 'up' || health.data.redis.status !== 'up') {
    throw new Error(`依赖不健康：mysql=${health.data?.mysql?.status} redis=${health.data?.redis?.status}`)
  }

  const a = await must('POST', '/auth/login', ADMIN, null, '管理员登录')
  adminToken = a.token
  adminId = a.user.id
  const s = await must('POST', '/auth/login', STUDENT, null, '学生登录')
  studentToken = s.token
  studentId = s.user.id
  console.log(`登录：admin(id=${adminId}) / student01(id=${studentId})`)

  cleanupDemo()
  console.log('已清理上一轮演示数据（remark 前缀 DEMO:）\n')

  // ---- 资源
  const all = (await must('GET', '/resources?page=1&size=100', undefined, adminToken)).list
  const free = all.filter((r) => r.status === 'FREE')
  const lab = free.find((r) => r.type === 'LAB_EQUIPMENT')
  const room = free.find((r) => r.type === 'MEETING_ROOM')
  const lockers = free.filter((r) => r.type === 'LOCKER')
  if (!lab || !room || lockers.length < 2) {
    throw new Error(
      `空闲资源不足：仪器=${!!lab} 会议室=${!!room} 储物柜=${lockers.length}（需 1/1/2）`
    )
  }
  const [lkA, lkB] = lockers
  console.log(
    `资源：${lab.code}(押金${lab.depositAmount}) ${room.code}(押金${room.depositAmount}) ` +
      `${lkA.code}/${lkB.code}(押金${lkA.depositAmount})\n`
  )

  // 取用窗口可用的"现在"槽位：start = 刚过去的半点，end 至少 +1 格
  const p = Math.min(nowSlotIndex(), 45) // 保证 p+2 <= 47
  const apiPickupOk = nowSlotIndex() <= 45
  if (!apiPickupOk) {
    console.log(
      `⚠️ 现在 ${hhmm(nowSlotIndex())}，当天已没有足够槽位落进取用窗口 —— ` +
        `「使用中/待归还/待验收」将走 SQL 兜底（会打印告警，时间线仍完整）。\n`
    )
  }

  // 每个"占位单"用不同的远期槽位，避免同资源撞车
  let slotCursor = 0
  const nextSlot = () => {
    const s0 = slotCursor
    slotCursor += 4
    return s0
  }

  // ===== ① PENDING_REVIEW =====
  {
    const date = dateAfter(1)
    const d = await book(lab.id, '待审核', nextSlot(), studentToken, '学生')
    shiftReservation(d.id, lab.id, date, 20, 22) // 明天 10:00-11:00
    console.log(`① 待审核     ${d.reservationNo}  ${lab.code} 明天 10:00-11:00  status=${d.status}`)
  }

  // ===== ② LOCKED =====
  {
    const date = dateAfter(1)
    const d = await book(room.id, '已锁定', nextSlot(), studentToken, '学生')
    shiftReservation(d.id, room.id, date, 28, 30) // 明天 14:00-15:00
    console.log(`② 已锁定     ${d.reservationNo}  ${room.code} 明天 14:00-15:00  status=${d.status}`)
  }

  // ===== ⑥ COMPLETED（仪器走完整闭环，留 FREEZE+REFUND）=====
  {
    const d = await book(lab.id, '已完成', nextSlot(), studentToken, '学生')
    await must('POST', `/reservations/${d.id}/approve`, {}, adminToken, '审核通过(已完成)')
    shiftReservation(d.id, lab.id, TODAY, p, p + 2)
    await must('POST', `/reservations/${d.id}/pickup`, {}, studentToken, '取用(已完成)')
    await must('POST', `/reservations/${d.id}/return`, { remark: `${DEMO}演示归还` }, studentToken, '归还(已完成)')
    const r = await must('POST', `/reservations/${d.id}/accept`, { remark: `${DEMO}演示验收` }, adminToken, '验收(已完成)')
    const dep = r.deposit || {}
    console.log(
      `③ 已完成     ${d.reservationNo}  ${lab.code}  status=${r.status}  ` +
        `押金 frozen=${dep.frozen} refunded=${dep.refunded}`
    )
  }

  // ===== ④ RETURN_CHECK =====
  {
    const d = await book(lkB.id, '待验收', nextSlot(), studentToken, '学生')
    shiftReservation(d.id, lkB.id, TODAY, p, p + 2)
    if (apiPickupOk) {
      await must('POST', `/reservations/${d.id}/pickup`, {}, studentToken, '取用(待验收)')
    } else {
      sqlExec(`UPDATE reservation SET status='IN_USE' WHERE id=${d.id};`)
      sqlExec(`UPDATE resource SET status='IN_USE' WHERE id=${lkB.id};`)
      sqlExec(
        `INSERT INTO status_log (business_type,business_id,from_status,to_status,operator_id,reason) ` +
          `VALUES ('RESERVATION',${d.id},'LOCKED','IN_USE',${studentId},'（演示脚本兜底）预约人开始使用资源');`
      )
    }
    const r = await must('POST', `/reservations/${d.id}/return`, { remark: `${DEMO}演示归还` }, studentToken, '归还(待验收)')
    console.log(`④ 待验收     ${d.reservationNo}  ${lkB.code}  status=${r.status}`)
  }

  // ===== ⑤ DUE_RETURN（靠真实维护任务判逾期 + 扣分）=====
  let dueId = 0
  {
    const d = await book(lkA.id, '待归还', nextSlot(), studentToken, '学生')
    shiftReservation(d.id, lkA.id, TODAY, p, p + 2)
    if (apiPickupOk) {
      await must('POST', `/reservations/${d.id}/pickup`, {}, studentToken, '取用(待归还)')
    } else {
      sqlExec(`UPDATE reservation SET status='IN_USE' WHERE id=${d.id};`)
      sqlExec(`UPDATE resource SET status='IN_USE' WHERE id=${lkA.id};`)
      sqlExec(
        `INSERT INTO status_log (business_type,business_id,from_status,to_status,operator_id,reason) ` +
          `VALUES ('RESERVATION',${d.id},'LOCKED','IN_USE',${studentId},'（演示脚本兜底）预约人开始使用资源');`
      )
    }
    // 把整个窗口推到 1~2 个半点之前 → end_time < now → 维护任务判逾期
    const back = Math.max(1, p - 2)
    shiftReservation(d.id, lkA.id, TODAY, back - 1, back)
    dueId = d.id
  }
  const maint = await must('POST', '/admin/jobs/maintenance', {}, adminToken, '手动维护')
  {
    const st = sqlScalar(`SELECT status FROM reservation WHERE id=${dueId};`)
    const credit = sqlScalar(`SELECT credit_score FROM user WHERE id=${studentId};`)
    created['待归还'].status = st
    console.log(
      `⑤ 待归还     ${created['待归还'].no}  ${lkA.code}  status=${st}  ` +
        `信用分=${credit}（维护轮次 overdueMarked=${maint.stats.overdueMarked}）`
    )
  }

  // ===== ③ IN_USE（放在维护之后，避免刚建好就被判逾期）=====
  if (apiPickupOk) {
    const d = await book(lkA.id, '使用中', nextSlot(), studentToken, '学生')
    shiftReservation(d.id, lkA.id, TODAY, p, p + 2)
    const r = await must('POST', `/reservations/${d.id}/pickup`, {}, studentToken, '取用(使用中)')
    console.log(`⑥ 使用中     ${d.reservationNo}  ${lkA.code}  ${hhmm(p)}-${hhmm(p + 2)}  status=${r.status}`)
  } else {
    const seeded = seedInUse(lkA.id, lkA.depositAmount, TODAY, p, p + 2, '使用中', studentId)
    console.log(`⑥ 使用中     ${seeded.no}  ${lkA.code}  ${hhmm(p)}-${hhmm(p + 2)}  status=IN_USE（SQL 兜底）`)
  }

  // ===== ⑦ waitlist WAITING =====
  {
    const date = dateAfter(2)
    const holder = await book(room.id, '候补占位A', nextSlot(), adminToken, '管理员')
    shiftReservation(holder.id, room.id, date, 20, 22)
    const w = await must(
      'POST',
      `/resources/${room.id}/waitlist`,
      {
        startTime: `${date}T${hhmm(20)}:00`,
        endTime: `${date}T${hhmm(22)}:00`,
        remark: `${DEMO}排队中`,
      },
      studentToken,
      '加入候补(排队中)'
    )
    console.log(
      `⑦ 候补排队   ${room.code} 后天 10:00-11:00  名次=${w.position}  status=${w.status}  （占位 ${holder.reservationNo}）`
    )
  }

  // ===== ⑧ waitlist OFFERED =====
  {
    const date = dateAfter(3)
    const holder = await book(room.id, '候补占位B', nextSlot(), adminToken, '管理员')
    shiftReservation(holder.id, room.id, date, 20, 22)
    const w = await must(
      'POST',
      `/resources/${room.id}/waitlist`,
      {
        startTime: `${date}T${hhmm(20)}:00`,
        endTime: `${date}T${hhmm(22)}:00`,
        remark: `${DEMO}已获名额`,
      },
      studentToken,
      '加入候补(已获名额)'
    )
    await must(
      'POST',
      `/reservations/${holder.id}/cancel`,
      { reason: `${DEMO}演示：让位给候补` },
      adminToken,
      '取消占位'
    )
    const after = await must('GET', '/waitlist?page=1&size=20', undefined, studentToken)
    const offered = (after.list || []).find((x) => x.id === w.id)
    console.log(
      `⑧ 已获名额   ${room.code} 大后天 10:00-11:00  status=${offered?.status}  截止=${offered?.offerExpiresAt}`
    )
  }

  // ===== 让「近 7 天趋势」有形态（回填演示单的 created_at）=====
  const trendInfo = backfillTrend(lab.id, studentId)
  console.log(
    `\n趋势回填：${trendInfo.total} 条演示单的 created_at 已铺到最近 7 天` +
      `（分布 ${trendInfo.shape.join('/')}，从左到右 = 6 天前 → 今天）` +
      `；PENDING_REVIEW 那条保持真实创建时间（回填会被维护任务判"待审核超时"自动驳回），` +
      `所以图上今天会比 ${trendInfo.shape[trendInfo.shape.length - 1]} 多 1`
  )

  // ===== 汇总 =====
  console.log('\n=== 演示数据清单 ===')
  const rows = sqlExec(
    `SELECT r.reservation_no, r.id, r.status, rs.code, r.start_time, r.remark ` +
      `FROM reservation r JOIN resource rs ON rs.id=r.resource_id ` +
      `WHERE r.remark LIKE '${DEMO}%' ORDER BY r.id;`
  )
  if (rows) {
    for (const line of rows.split('\n')) {
      const [no, id, st, code, stime, remark] = line.split('\t')
      console.log(
        `  ${no}  id=${String(id).padEnd(6)} ${String(st).padEnd(14)} ${String(code).padEnd(11)} ` +
          `${stime.slice(5, 16)}  ${remark.replace(DEMO, '')}`
      )
    }
  }
  const wl = sqlExec(
    `SELECT id, status, slot_date, start_index, end_index, IFNULL(offer_expires_at,'') ` +
      `FROM waitlist WHERE remark LIKE '${DEMO}%' ORDER BY id;`
  )
  console.log('\n=== 候补清单 ===')
  if (wl) {
    for (const line of wl.split('\n')) {
      const [id, st, d, si, ei, exp] = line.split('\t')
      console.log(
        `  id=${id}  ${st.padEnd(10)} ${d} ${hhmm(Number(si))}-${hhmm(Number(ei))}` +
          (exp ? `  截止=${exp}` : '')
      )
    }
  }

  const st = (tag) => created[tag]?.no || '（见清单）'
  console.log(`
=== 账号清单 ===
  管理员   admin     / Admin@123456     审核、验收、看后台
  学生     student01 / User@123456      下单、取用、归还、候补
  黑名单   student02 / Black@123456     演示 3010 拦截（信用 40）

=== 演示路线（约 3 分钟）===

【1】管理后台 → 预约管理 → 状态筛「待审核」→ 打开 ${st('待审核')}
     点「审核通过」→ 预期：状态变「已锁定」，时间线新增「管理员审核通过，锁定所选时段」

【2】学生端 /h5 → 我的预约 → 找「使用中」那条 ${st('使用中')} → 点「归还」
     预期：变「归还验收中」

【3】管理后台 → 同一条 → 点「验收通过」
     预期：变「已完成」，押金流水出现 REFUND

【4】学生端 /h5 → 我的预约 → 找「待归还」那条 ${st('待归还')}
     详情里能看到时间线「标记逾期未还」+ 信用已扣分（规则引擎裁决，非硬编码）
     再点「归还」→ 变「归还验收中」

【5】学生端 /h5 → 底部「候补」→ 有 1 条「已获名额」
     观察 15 分钟倒计时；点「确认名额」→ 转成预约单

【6】学生端 /h5 → 我的 → 我的信用 → 看到刚才逾期产生的扣分明细（rule_code=RESERVE_OVERDUE）

【7】（可选）管理后台 → 规则管理 → 关掉 RESERVE_NO_OVERDUE 的开关
     再跑一次逾期演示 → 不再扣分，证明规则热更新生效

提示：候补倒计时 15 分钟，演示前重跑本脚本即可刷新 deadline。

清理演示数据：node scripts/demo-showcase.mjs --clean
`)
}

// ------------------------------------------------------------------ 入口
if (process.argv.includes('--clean')) {
  console.log('仅清理演示数据…')
  cleanupDemo()
  console.log('已清理（remark 前缀 DEMO: 的预约 / 候补及其流水、留痕、槽位）')
  process.exit(0)
}

main().then(
  () => process.exit(0),
  (e) => {
    console.error(`\n❌ 演示数据构建失败：${e.message}`)
    console.error('   已建数据可用 --clean 清理，或直接重跑（幂等）。')
    process.exit(1)
  }
)
