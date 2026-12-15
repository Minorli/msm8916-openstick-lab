// Run with node --test Scripts/test-web.cjs. Exercise the JS embedded in stickd.
const { test } = require('node:test')
const assert = require('node:assert/strict')
const vm = require('node:vm')
const { readFileSync } = require('node:fs')
const { webcrypto } = require('node:crypto')
const source = readFileSync(__dirname + '/../internal/agent/web/app.js', 'utf8')
const boot = /\nshowTab\(\(globalThis\.location\?\.hash\|\|''\)\.slice\(1\)\);\s*refresh\(\);\s*setInterval\(refresh, 5000\);/
if (!boot.test(source)) throw new Error('app.js boot lines moved; update the test harness')
const script = new vm.Script(source.replace(boot, ''))
function page(fetch) {
  const elements = {}
  const field = id => elements[id] ??= { style: {}, value: '' }
  const context = vm.createContext({
    window: {}, localStorage: { removeItem() {} }, document: { getElementById: field },
    setTimeout() {}, clearTimeout() {}, crypto: webcrypto, fetch
  })
  script.runInContext(context)
  field('smsNum').value = '123'
  field('smsTxt').value = 'draft'
  return { field, context }
}

for (const [status, message, expected] of [
  [400, '号码格式无效', '号码格式无效'], [401, '需要 PIN', '需要 PIN'],
  [409, '请重新连接并验证设备', '请重新连接并验证设备'], [403, null, 'HTTP 403'],
  [408, 'timeout'], [500, 'failed'], [0], [200, null], [200, 'ok', '已发送']
]) {
  test('SMS ' + status + ' ' + message, async () => {
    let sent = 0
    const { field, context } = page(async () => {
      sent++
      if (!status) throw new TypeError('network error')
      return { status, ok: status === 200, async json() {
        if (message === null) throw new SyntaxError()
        return { error: message, pin_required: status === 401, ok: status === 200 }
      } }
    })
    await Promise.all([context.sendSms(), context.sendSms()])
    assert.equal(sent, 1)
    assert.equal(field('toast').textContent, expected || '结果待确认，请检查设备记录，勿重复提交')
    assert.equal(field('smsTxt').value, expected === '已发送' ? '' : 'draft')
    if (status === 401) assert.equal(field('pinModal').style.display, 'flex')
  })
}

test('work and WG changes share the same client token, route presets remain separate', async () => {
  const requests = []
  const { context } = page(async (url, opt) => {
    requests.push(JSON.parse(opt.body))
    return { ok: true, async json() { return { ok: true } } }
  })
  context.refresh = async () => {}
  await context.setWorkMode('hybrid')
  vm.runInContext('lastStatus = {trial_until: 123}', context)
  await context.setWG('global')
  await context.setRouteMode('split')
  assert.equal(requests[0].action, 'start')
  assert.ok(requests[0].edit_token.length >= 16)
  assert.equal(requests[1].action, 'adjust')
  assert.equal(requests[1].edit_token, requests[0].edit_token)
  assert.equal(requests[2].action, 'start')
  assert.equal(requests[2].edit_token, undefined)
})

test('preflight renders verdict with text only', async () => {
  const { field, context } = page(async () => ({ status: 200, ok: true, async json() {
    return { ready: false, items: [
      { id: 'hotspot', title: '热点加密', status: 'fail', detail: '<img src=x onerror=alert(1)>' },
      { id: 'clock', title: '时钟', status: 'warn', detail: '未同步' },
      { id: 'sim', title: 'SIM', status: 'ok', detail: '已注册' }
    ] }
  } }))
  const appended = []
  context.document.createElement = () => ({ style: {}, set textContent(v) { this.text = v } })
  field('pfList').append = row => appended.push(row)
  await context.runPreflight()
  assert.equal(field('pfBadge').textContent, '1 项需处理')
  assert.equal(appended.length, 3)
  assert.equal(appended[0].text, '需处理 · 热点加密：<img src=x onerror=alert(1)>')
})

test('tabs show one pane and fall back to status', () => {
  const { field, context } = page(async () => { throw new Error('offline') })
  assert.equal(context.showTab('sms'), 'sms')
  assert.equal(field('tab-sms').hidden, false)
  for (const t of ['status', 'net', 'more']) assert.equal(field('tab-' + t).hidden, true)
  assert.equal(field('tb-sms').className, 'active')
  assert.equal(context.showTab('<script>'), 'status')
  assert.equal(field('tab-status').hidden, false)
  assert.equal(field('tab-sms').hidden, true)
})

test('lock clears the PIN and asks again', () => {
  const { field, context } = page(async () => { throw new Error('offline') })
  context.lockConsole()
  assert.equal(field('pinModal').style.display, 'flex')
})

test('PIN lockout shows a countdown and blocks retries', async () => {
  let calls = 0
  const { field, context } = page(async () => {
    calls++
    return { status: 429, ok: false, headers: { get: h => h === 'Retry-After' ? '31' : null },
      async json() { return { error: 'PIN 尝试过多，请 31 秒后重试' } } }
  })
  field('pinInput').value = '1234'
  await context.submitPin()
  assert.equal(field('pinBtn').disabled, true)
  assert.match(field('pinHint').textContent, /^尝试过多，请 3[01] 秒后再试$/)
  await context.submitPin()
  assert.equal(calls, 1)
})

test('hotspot Wi-Fi scan 409 offers manual SSID connection', async () => {
  const { field, context } = page(async () => ({
    status: 409, ok: false,
    async json() { return { error: '热点连接中扫描会中断当前 Wi-Fi，请改用 USB 扫描或手动输入网络名连接' } }
  }))
  const nodes = []
  field('wifiList').replaceChildren = () => { nodes.length = 0 }
  field('wifiList').append = n => nodes.push(n)
  context.document.createElement = tag => ({ tag, style: {} })
  await context.scanWifi()
  assert.equal(nodes.length, 2)
  assert.match(nodes[0].textContent, /热点连接中/)
  assert.equal(nodes[1].tag, 'button')
  assert.equal(nodes[1].textContent, '手动输入 Wi-Fi 名称连接')
})
