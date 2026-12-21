let lastStatus = null;
localStorage.removeItem('mysticks_pin');
let savedPin = '', archive = [], lastRev = null, pageSize = 20, sending = false, lastPreflight = null;

function detectLang(){
  const saved = localStorage.getItem('mysticks_lang');
  if(saved === 'en' || saved === 'zh') return saved;
  return (navigator.language || 'en').toLowerCase().startsWith('zh') ? 'zh' : 'en';
}
let lang = detectLang();

const I18N = {
  zh: {
    lang_toggle: 'EN',
    connecting: '正在连接设备…',
    confirm_keep: '确认保留',
    revert: '恢复原配置',
    reading_link: '正在读取链路状态…',
    status: '状态',
    refresh: '刷新',
    cellular: '蜂窝网络',
    traffic_tm: '流量（今日 / 本月）',
    system: '系统',
    quick_controls: '快捷控制',
    cell_data: '蜂窝数据',
    roaming: '数据漫游',
    hotspot: 'Wi-Fi 热点',
    night_led: '夜间熄灯',
    preflight: '出发前自检',
    pf_idle: '未检查',
    run_preflight: '开始自检',
    pf_readonly: '只读检查，不改变设备',
    sms: '短信',
    sync: '同步',
    search_sms: '搜索号码、正文',
    no_sms: '暂无短信',
    phone_num: '号码',
    sms_body: '短信内容',
    send: '发送',
    work_mode_sim: '工作方式与 SIM',
    wm_usb: '仅 USB',
    wm_wifi: '仅热点',
    wm_hybrid: 'USB + 热点',
    route_full: 'USB 全部流量（iPad / 无 Wi-Fi）',
    route_split: 'USB 仅内网分流',
    sim_ext: '外置卡槽',
    sim_esim: '板载贴片卡',
    scan_wifi: '扫描 Wi-Fi',
    wg_egress: 'WireGuard 出口',
    wg_off: '关闭',
    wg_home: '仅内网',
    wg_global: '全局出口',
    speed_test: '网络测速',
    speed_meta: '测试当前出口延迟与速率',
    st_cn: '国内测速',
    st_global: '国际测速',
    dropzone: '零流量快传',
    dropzone_desc: '局域网直传，不消耗 4G 流量（单文件上限 512 MB）。',
    upload: '上传',
    uploading: '上传中…',
    no_files: '暂无文件',
    diag_maint: '诊断与维护',
    reset_modem: '重置基带',
    reboot: '重启',
    d_modem: '基带',
    d_routes: '路由',
    diag_hint: '选择上方项目查看设备信息。',
    recent_events: '近期事件',
    access: '访问',
    lock: '锁定',
    lock_hint: '锁定后需重新输入 PIN。PIN 只保存在本页内存中。',
    tab_status: '状态',
    tab_sms: '短信',
    tab_net: '网络',
    tab_more: '更多',
    pin_title: '输入访问 PIN',
    pin_desc: '已在热点侧开启访问保护，请输入 PIN 继续。',
    continue: '继续',
    unlocked: '已解锁',
    pin_wait: s => `尝试过多，请 ${s} 秒后再试`,
    probe_untested: '尚未探测',
    probe_ok: '可达',
    probe_fail: '未响应',
    reach_line: (c, h) => `棒端探测 · 蜂窝 ${c} · 家庭 ${h}`,
    rollback_incomplete: '回退未完成，请重试',
    trial_left: s => `试用剩余约 ${s} 秒`,
    uptime: up => `已运行 ${up}`,
    pwr_bank: '独立供电',
    pwr_usb: 'USB 主机',
    online: '在线',
    roam_tag: ' · 漫游',
    wait_conn: '等待连接',
    data_off: '数据已关闭',
    hotspot_off: '热点关闭',
    wg_disabled: '未启用',
    data_btn: on => on ? '蜂窝数据：开' : '蜂窝数据：关',
    roam_btn: on => on ? '数据漫游：开' : '数据漫游：关',
    hot_btn: on => on ? '热点：开' : '热点：关',
    led_btn: muted => muted ? '指示灯：已熄灭' : '指示灯：正常',
    no_match_sms: '没有匹配的短信',
    copy_otp: '复制验证码',
    del_archive: '删归档',
    del_both: '同时删除设备短信',
    more_sms: '更多短信',
    copied: '已复制',
    copy_fail: '无法复制，请手动选择',
    trial_start: '请在 90 秒内确认，超时自动恢复',
    trial_adjust: '已加入本次试用，倒计时不变',
    done: '已处理',
    data_on_ok: '已开启蜂窝数据',
    data_off_ok: '已关闭蜂窝数据',
    roam_on_ok: '已允许数据漫游',
    roam_off_ok: '已关闭数据漫游',
    led_off_ok: '指示灯已熄灭',
    led_on_ok: '指示灯已恢复',
    st_running_gl: '正在测国际链路…',
    st_running_cn: '正在测国内链路…',
    st_tag_global: ' · 全局出口',
    st_tag_direct: ' · 4G 直出',
    st_fail: m => '测速失败: ' + m,
    pf_checking: '检查中…',
    pf_fails: n => `${n} 项需处理`,
    pf_warns: n => `可出发 · ${n} 项注意`,
    pf_ready: '可出发',
    pf_failed: '自检失败',
    pf_label: {ok:'通过',warn:'注意',fail:'需处理',unknown:'未验证'},
    switching_sim: '正在切换卡槽…',
    switched: '已切换',
    scanning_wifi: '正在扫描附近 Wi-Fi…',
    no_wifi: '未发现可用网络',
    scan_fail: m => '扫描失败: ' + m,
    manual_wifi: '手动输入 Wi-Fi 名称连接',
    prompt_ssid: '输入要连接的 2.4 GHz Wi-Fi 名称（SSID）：',
    prompt_pwd: s => `输入「${s}」密码（开放网络留空）：`,
    sms_required: '请填写号码和内容',
    sms_no_ack: '未收到发送确认',
    sms_sent: '已发送',
    sms_pending: '结果待确认，请检查设备记录，勿重复提交',
    confirm_del_both: '同时删除设备短信和归档？',
    confirm_del_arch: '仅删除归档？设备中的短信可能重新出现。',
    confirm_reset: '重置基带会短暂中断 4G 连接，是否继续？',
    resetting: '正在重置基带…',
    reset_done: '已重置',
    confirm_reboot: '确定重启设备？',
    rebooting: '设备即将重启',
    querying: '查询中…',
    no_output: '(无输出)',
    err_prefix: '错误: ',
    no_files_free: f => `暂无文件（剩余 ${f}）`,
    download: '下载',
    del_short: '删',
    read_fail: m => '读取失败: ' + m,
    pick_file: '请先选择文件',
    uploaded: n => '已上传 ' + n,
    upload_fail: m => '上传失败: ' + m,
    dl_fail: m => '下载失败: ' + m,
    confirm_del_file: n => `删除文件「${n}」？`,
    deleted: '已删除',
  },
  en: {
    lang_toggle: '中文',
    connecting: 'Connecting…',
    confirm_keep: 'Confirm & Keep',
    revert: 'Revert',
    reading_link: 'Reading link status…',
    status: 'Status',
    refresh: 'Refresh',
    cellular: 'Cellular',
    traffic_tm: 'Data (Today / Month)',
    system: 'System',
    quick_controls: 'Quick Controls',
    cell_data: 'Cellular Data',
    roaming: 'Data Roaming',
    hotspot: 'Wi-Fi Hotspot',
    night_led: 'Night LED',
    preflight: 'Pre-Trip Check',
    pf_idle: 'Not run',
    run_preflight: 'Run Check',
    pf_readonly: 'Read-only check; does not change settings',
    sms: 'SMS',
    sync: 'Sync',
    search_sms: 'Search sender or text',
    no_sms: 'No messages',
    phone_num: 'Number',
    sms_body: 'Message',
    send: 'Send',
    work_mode_sim: 'Work Mode & SIM',
    wm_usb: 'USB Only',
    wm_wifi: 'Hotspot Only',
    wm_hybrid: 'USB + Hotspot',
    route_full: 'USB Full 4G (iPad / No Wi-Fi)',
    route_split: 'USB Split (Home Only)',
    sim_ext: 'External SIM',
    sim_esim: 'Onboard eSIM',
    scan_wifi: 'Scan Wi-Fi',
    wg_egress: 'WireGuard Egress',
    wg_off: 'Off',
    wg_home: 'Home LAN',
    wg_global: 'Global Exit',
    speed_test: 'Speed Test',
    speed_meta: 'Test active egress latency & throughput',
    st_cn: 'CN Speed',
    st_global: 'Global Speed',
    dropzone: 'LAN Dropzone',
    dropzone_desc: 'Zero-cellular local transfer over hotspot/USB (up to 512 MB/file).',
    upload: 'Upload',
    uploading: 'Uploading…',
    no_files: 'No files',
    diag_maint: 'Diagnostics & Maintenance',
    reset_modem: 'Reset Modem',
    reboot: 'Reboot',
    d_modem: 'Modem',
    d_routes: 'Routes',
    diag_hint: 'Select an item above to inspect the stick.',
    recent_events: 'Recent Events',
    access: 'Access',
    lock: 'Lock',
    lock_hint: 'Locking requires re-entering the PIN. PIN is kept in page memory only.',
    tab_status: 'Status',
    tab_sms: 'SMS',
    tab_net: 'Network',
    tab_more: 'More',
    pin_title: 'Enter Access PIN',
    pin_desc: 'Hotspot access protection is enabled. Enter your PIN to continue.',
    continue: 'Continue',
    unlocked: 'Unlocked',
    pin_wait: s => `Too many attempts. Try again in ${s}s`,
    probe_untested: 'Untested',
    probe_ok: 'Reachable',
    probe_fail: 'Unreachable',
    reach_line: (c, h) => `Stick Probe · Cellular ${c} · Home ${h}`,
    rollback_incomplete: 'Rollback incomplete — retry',
    trial_left: s => `Trial expires in ~${s}s`,
    uptime: up => `Up ${up}`,
    pwr_bank: 'Standalone Power',
    pwr_usb: 'USB Host',
    online: 'Online',
    roam_tag: ' · Roaming',
    wait_conn: 'Connecting…',
    data_off: 'Data Off',
    hotspot_off: 'Hotspot Off',
    wg_disabled: 'Off',
    data_btn: on => on ? 'Cellular Data: On' : 'Cellular Data: Off',
    roam_btn: on => on ? 'Roaming: On' : 'Roaming: Off',
    hot_btn: on => on ? 'Hotspot: On' : 'Hotspot: Off',
    led_btn: muted => muted ? 'LEDs: Muted' : 'LEDs: Normal',
    no_match_sms: 'No matching messages',
    copy_otp: 'Copy Code',
    del_archive: 'Delete Archive',
    del_both: 'Delete from SIM + Archive',
    more_sms: 'Load More',
    copied: 'Copied',
    copy_fail: 'Copy failed; select manually',
    trial_start: 'Confirm within 90s or changes auto-revert',
    trial_adjust: 'Added to active trial (timer unchanged)',
    done: 'Applied',
    data_on_ok: 'Cellular data enabled',
    data_off_ok: 'Cellular data disabled',
    roam_on_ok: 'Data roaming enabled',
    roam_off_ok: 'Data roaming disabled',
    led_off_ok: 'LEDs muted',
    led_on_ok: 'LEDs restored',
    st_running_gl: 'Testing global route…',
    st_running_cn: 'Testing CN route…',
    st_tag_global: ' · Global Exit',
    st_tag_direct: ' · Direct 4G',
    st_fail: m => 'Speed test failed: ' + m,
    pf_checking: 'Checking…',
    pf_fails: n => `${n} issue(s)`,
    pf_warns: n => `Ready · ${n} note(s)`,
    pf_ready: 'Ready',
    pf_failed: 'Check failed',
    pf_label: {ok:'PASS',warn:'WARN',fail:'FAIL',unknown:'N/A'},
    switching_sim: 'Switching SIM slot…',
    switched: 'Switched',
    scanning_wifi: 'Scanning nearby Wi-Fi…',
    no_wifi: 'No networks found',
    scan_fail: m => 'Scan failed: ' + m,
    manual_wifi: 'Enter Wi-Fi SSID manually',
    prompt_ssid: 'Enter 2.4 GHz Wi-Fi name (SSID):',
    prompt_pwd: s => `Password for "${s}" (leave empty if open):`,
    sms_required: 'Enter number and message',
    sms_no_ack: 'No send confirmation received',
    sms_sent: 'Sent',
    sms_pending: 'Status pending; refresh before retrying',
    confirm_del_both: 'Delete SMS from both modem and archive?',
    confirm_del_arch: 'Delete from archive only? Modem SMS may reappear.',
    confirm_reset: 'Resetting the modem briefly drops 4G. Continue?',
    resetting: 'Resetting modem…',
    reset_done: 'Modem reset',
    confirm_reboot: 'Reboot the stick now?',
    rebooting: 'Rebooting stick…',
    querying: 'Running…',
    no_output: '(no output)',
    err_prefix: 'Error: ',
    no_files_free: f => `No files (${f} free)`,
    download: 'Download',
    del_short: 'Del',
    read_fail: m => 'Load failed: ' + m,
    pick_file: 'Select a file first',
    uploaded: n => 'Uploaded ' + n,
    upload_fail: m => 'Upload failed: ' + m,
    dl_fail: m => 'Download failed: ' + m,
    confirm_del_file: n => `Delete "${n}"?`,
    deleted: 'Deleted',
  }
};

const DYN_EN = {
  '热点加密':'Hotspot WPA2','热点密码':'Hotspot Password','蜂窝网络':'Cellular Link','蜂窝直连':'Cellular Reachability',
  '回家隧道':'Home WireGuard','回家探测':'Home Reachability','时钟同步':'RTC Clock','时钟':'Clock',
  '闪存保护':'Flash Guard','内存日志':'RAM Journal','存储空间':'Storage','系统内存':'Memory',
  '管理 PIN':'Web PIN','SSH 安全':'SSH Security','短信归档':'SMS Archive','数据漫游':'Data Roaming',
  '独立供电':'Standalone Mode','USB 协议':'USB Protocol','分流配置':'Split Routing','TCP MSS':'TCP MSS',
  '硬件看门狗':'HW Watchdog','机身温度':'SoC Temp','仅 ADB 调试':'ADB Only',
  '蜂窝直连恢复':'Cellular connectivity restored','已恢复回家隧道':'Home WireGuard tunnel restored',
  '蜂窝正常，家庭探测未响应':'Cellular OK; home probe timed out',
  '蜂窝直连未通过，等待复查':'Cellular probe failed; rechecking',
  '网络试用中，90 秒内需确认':'Network trial active (confirm within 90s)',
  '已确认网络配置':'Network config confirmed','试用已超时并自动回退':'Network trial timed out & reverted',
  '请使用已连接的 Mac 操作':'Requires paired Mac over USB ADB'
};

function t(k){ return (I18N[lang]||I18N.en)[k] ?? k; }
function trDyn(s){
  if(lang !== 'en' || !s) return s || '';
  if(DYN_EN[s]) return DYN_EN[s];
  return String(s)
    .replace(/^蜂窝状态 · /,'Cellular · ')
    .replace(/^回家出口 · /,'Home tunnel · ')
    .replace(/^零流量快传：已存入 /,'Dropzone: saved ')
    .replace(/^白名单短信指令：执行 /,'SMS cmd: ')
    .replace(/仅 ADB 调试/g,'ADB Only');
}

function applyLang(){
  document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
  const lb = document.getElementById('langBtn');
  if(lb) lb.textContent = t('lang_toggle');
  document.querySelectorAll('[data-i18n]').forEach(el => {
    const k = el.getAttribute('data-i18n');
    if(typeof t(k) === 'string') el.textContent = t(k);
  });
  document.querySelectorAll('[data-i18n-ph]').forEach(el => {
    const k = el.getAttribute('data-i18n-ph');
    if(typeof t(k) === 'string') el.placeholder = t(k);
  });
  if(lastStatus) renderStatus(lastStatus);
  renderSMS();
  if(lastPreflight) renderPreflight(lastPreflight);
}

function toggleLang(){
  lang = lang === 'zh' ? 'en' : 'zh';
  localStorage.setItem('mysticks_lang', lang);
  applyLang();
  if(!document.getElementById('tab-more').hidden) loadFiles();
}

function toast(msg){const el=document.getElementById('toast');el.textContent=trDyn(msg);el.style.display='block';clearTimeout(window._tt);window._tt=setTimeout(()=>el.style.display='none',2200);}
function fmtBytes(b){if(!b||b<=0)return '0 B';const u=['B','KB','MB','GB'];let i=0,v=b;while(v>=1024&&i<u.length-1){v/=1024;i++;}return (i>=2?v.toFixed(1):Math.round(v))+' '+u[i];}
function esc(s){return String(s||'').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');}
async function api(path, body){
  const headers = {};
  if(lastStatus) headers['X-MySticks-Device'] = lastStatus.device_id;
  if(path.endsWith('/sms/send')) headers['Idempotency-Key'] = crypto.getRandomValues(new Uint32Array(4)).join('-');
  if(savedPin) headers['X-MySticks-PIN'] = savedPin;
  if(body) headers['Content-Type'] = 'application/json';
  const opt = body ? {method:'POST',headers,body:JSON.stringify(body)} : {headers};
  if(path.endsWith('/sms/send') && globalThis.AbortSignal?.timeout) opt.signal=AbortSignal.timeout(90000);
  const r = await fetch(path, opt);
  let d;
  try { d = await r.json(); }
  catch(e) { if(r.ok) throw e; }
  if(!r.ok){
    if(r.status === 401 && d?.pin_required){
      savedPin = '';
      document.getElementById('pinModal').style.display='flex';
    }
    const retry = r.status === 429 ? parseInt(r.headers?.get?.('Retry-After') || '', 10) : NaN;
    throw Object.assign(new Error(d?.error || ('HTTP '+r.status)), {status:r.status, retryAfter: retry > 0 ? retry : 0});
  }
  return d;
}
let pinWaitUntil = 0;
function pinCountdown(){
  const left = Math.ceil((pinWaitUntil - Date.now())/1000);
  const btn = document.getElementById('pinBtn'), hint = document.getElementById('pinHint');
  if(left > 0){
    btn.disabled = true;
    hint.textContent = t('pin_wait')(left);
    setTimeout(pinCountdown, 1000);
  }else{
    btn.disabled = false;
    hint.textContent = '';
  }
  return left;
}
async function submitPin(){
  const p = document.getElementById('pinInput').value.trim();
  if(!p || Date.now() < pinWaitUntil) return;
  try{
    await api('/api/v1/auth/verify',{pin:p});
    savedPin = p;
    document.getElementById('pinInput').value='';
    document.getElementById('pinModal').style.display='none';
    toast(t('unlocked'));
    refresh();
  }catch(e){
    if(e.retryAfter){ pinWaitUntil = Date.now() + e.retryAfter*1000; pinCountdown(); }
    else toast(e.message);
  }
}
function renderStatus(s){
  const state = value => value==null?t('probe_untested'):value?t('probe_ok'):t('probe_fail');
  document.getElementById('reach').textContent = t('reach_line')(state(s.cellular_reachable), state(s.home_reachable));
  document.getElementById('timeline').textContent = (s.events||[]).slice(-8).reverse().map(e=>new Date(e.at*1000).toLocaleTimeString()+'  '+trDyn(e.message)).join('\n');
  document.getElementById('trial').hidden = !s.trial_until;
  document.getElementById('deadline').textContent = s.trial_until===1?t('rollback_incomplete'):t('trial_left')(Math.max(0,s.trial_until-s.system_time_unix));
  document.getElementById('confirmTrial').disabled = s.trial_until<=s.system_time_unix;
  document.getElementById('archiveError').textContent = trDyn(s.archive_error || '');
  document.getElementById('title').textContent = 'MySticks · ' + s.label;
  const mins = Math.floor((s.uptime_seconds||0)/60);
  const up = mins >= 60 ? `${Math.floor(mins/60)}h ${mins%60}m` : `${mins}m`;
  document.getElementById('subtitle').textContent = `${s.hostname} · ${t('uptime')(up)}`;
  document.getElementById('agentVer').textContent = `v${s.agent_version}`;

  const pb = document.getElementById('powerBadge');
  if(s.power_source === 'power_bank'){pb.textContent=t('pwr_bank');pb.className='badge ok';}
  else if(s.power_source === 'usb_host'){pb.textContent=t('pwr_usb');pb.className='badge';}
  else {pb.textContent=s.udc_state||t('online');pb.className='badge warn';}

  const roamTag = s.registration_state === 'roaming' ? t('roam_tag') : '';
  document.getElementById('kModem').textContent = s.modem_failed_reason ? s.modem_failed_reason : `${s.operator_name||s.modem_state}${roamTag} · ${s.signal_percent}%`;
  const rfParts = [];
  if(s.active_band) rfParts.push(s.active_band);
  if(s.rsrp) rfParts.push(`${s.rsrp} dBm`);
  if(s.sinr) rfParts.push(`SINR ${s.sinr}`);
  document.getElementById('kRF').textContent = rfParts.join(' · ') || s.access_tech || '—';

  const today = (s.today_rx_bytes||0)+(s.today_tx_bytes||0);
  const month = (s.monthly_rx_bytes||0)+(s.monthly_tx_bytes||0);
  document.getElementById('kTraffic').textContent = `${fmtBytes(today)} / ${fmtBytes(month)}`;
  document.getElementById('kWWAN').textContent = s.wwan_ip && s.wwan_ip !== '—' ? `IP ${s.wwan_ip}` : (s.data_allowed ? t('wait_conn') : t('data_off'));

  document.getElementById('kWifi').textContent = s.wifi_enabled ? s.wifi_ssid : (s.wifi_role==='sta' ? 'STA · '+s.connected_sta_ssid : t('hotspot_off'));
  document.getElementById('kUsb').textContent = `${trDyn(s.detected_usb_protocol)} · ${s.usb_ip}`;
  document.getElementById('kMem').textContent = `${s.mem_used_mb} / ${s.mem_total_mb} MB`;
  document.getElementById('kDisk').textContent = s.disk_summary || '—';

  const wgMode = s.wg_active ? (s.wg_egress_mode || 'home') : 'off';
  const wb = document.getElementById('wgBadge');
  wb.textContent = wgMode==='global' ? t('wg_global') : (wgMode==='home' ? t('wg_home') : t('wg_disabled'));
  wb.className = 'badge ' + (wgMode==='off' ? 'muted' : 'ok');
  document.getElementById('wgOff').className = wgMode==='off' ? 'active' : '';
  document.getElementById('wgHome').className = wgMode==='home' ? 'active' : '';
  document.getElementById('wgGlobal').className = wgMode==='global' ? 'active' : '';

  const bData = document.getElementById('btnData');
  bData.textContent = t('data_btn')(s.data_allowed);
  bData.className = s.data_allowed ? 'sm primary' : 'sm';
  const bRoam = document.getElementById('btnRoam');
  bRoam.textContent = t('roam_btn')(s.data_roaming);
  bRoam.className = s.data_roaming ? 'sm primary' : 'sm';
  const bHot = document.getElementById('btnHotspot');
  bHot.textContent = t('hot_btn')(s.wifi_enabled);
  bHot.className = s.wifi_enabled ? 'sm ok' : 'sm';
  const bLed = document.getElementById('btnLED');
  bLed.textContent = t('led_btn')(s.leds_muted);
  bLed.className = s.leds_muted ? 'sm primary' : 'sm';

  const usbActive = (s.usb_ip && s.usb_ip !== '—' && s.detected_usb_protocol !== '仅 ADB 调试');
  const curWM = (s.wifi_enabled && !usbActive) ? 'wifi_hotspot' : (s.wifi_enabled ? 'hybrid' : 'usb_direct');
  document.getElementById('wmUsb').className = curWM==='usb_direct' ? 'active' : '';
  document.getElementById('wmWifi').className = curWM==='wifi_hotspot' ? 'active' : '';
  document.getElementById('wmHybrid').className = curWM==='hybrid' ? 'active' : '';
  document.getElementById('btnRouteFull').className = s.home_routing_mode !== 'split' ? 'sm primary' : 'sm';
  document.getElementById('btnRouteSplit').className = s.home_routing_mode === 'split' ? 'sm primary' : 'sm';

  document.getElementById('simBadge').textContent = s.active_sim_slot === 2 ? t('sim_esim') : t('sim_ext');
  document.getElementById('btnSim1').className = s.active_sim_slot === 1 ? 'sm primary' : 'sm';
  document.getElementById('btnSim2').className = s.active_sim_slot === 2 ? 'sm primary' : 'sm';
}
async function refresh(){
  try{
    const s = await api('/api/v1/status');
    lastStatus = s;
    if (lastRev !== s.archive_revision) await loadSmsArchive();
    renderStatus(s);
  }catch(e){toast(e.message);}
}
async function loadSmsArchive(){
  try{
    const d = await api('/api/v1/sms/archive');
    archive = d.items || [];
    lastRev = d.revision;
    renderSMS();
  }catch(e){toast(e.message);}
}
function renderSMS(){
  const box=document.getElementById('smsList');
  box.replaceChildren();
  const q=document.getElementById('query').value.toLowerCase();
  const matches=archive.filter(m=>(m.number+' '+m.text).toLowerCase().includes(q));
  if(!matches.length) box.textContent=archive.length?t('no_match_sms'):t('no_sms');
  function button(el,label,action){
    const b=document.createElement('button');
    b.className='sm'; b.textContent=label; b.onclick=action; el.append(b);
  }
  for(const m of matches.slice(0,pageSize)){
    const row=document.createElement('div');
    row.className='sms-item';
    const meta=document.createElement('div');
    meta.className='sms-meta';
    meta.textContent=[m.number,m.timestamp||m.saved_at,m.state,m.delivery].filter(Boolean).join(' · ');
    row.append(meta);
    const body=document.createElement('div');
    body.textContent=m.text; row.append(body);
    const age=Date.now()-Date.parse(m.timestamp||m.saved_at);
    if(m.otp&&age>=0&&age<300000)button(row,t('copy_otp'),()=>copyText(m.otp));
    button(row,t('del_archive'),()=>delSms(m.key,''));
    if(m.id&&m.state==='received')button(row,t('del_both'),()=>delSms(m.key,m.id));
    box.append(row);
  }
  if(matches.length>pageSize)button(box,t('more_sms'),()=>{pageSize+=20;renderSMS();});
}
function copyText(txt){navigator.clipboard?.writeText(txt).then(()=>toast(t('copied'))).catch(()=>toast(t('copy_fail')));}
const editToken = crypto.getRandomValues(new Uint32Array(4)).join('-');
async function plan(fields,action='start'){
  const editable = action==='start' && (fields.work || fields.wg);
  if(editable && lastStatus?.trial_until) action='adjust';
  try{
    await api('/api/v1/network/trial',{action,...fields,edit_token:editable ? editToken : undefined});
    toast(action==='start'?t('trial_start'):action==='adjust'?t('trial_adjust'):t('done'));
    await refresh();
  }catch(e){toast(e.message);}
}
function setWG(wg){return plan({wg});}
async function toggleData(){if(!lastStatus)return;const next=!lastStatus.data_allowed;try{await api('/api/v1/modem/data',{enabled:next});toast(next?t('data_on_ok'):t('data_off_ok'));setTimeout(refresh,1200);}catch(e){toast(e.message);}}
async function toggleRoaming(){if(!lastStatus)return;const next=!lastStatus.data_roaming;try{await api('/api/v1/modem/roaming',{enabled:next});toast(next?t('roam_on_ok'):t('roam_off_ok'));setTimeout(refresh,800);}catch(e){toast(e.message);}}
function toggleHotspot(){ if(lastStatus)return plan({work:lastStatus.wifi_enabled?'usb_direct':'hybrid'}); }
async function toggleLED(){if(!lastStatus)return;const next=!lastStatus.leds_muted;try{await api('/api/v1/system/leds',{muted:next});toast(next?t('led_off_ok'):t('led_on_ok'));setTimeout(refresh,400);}catch(e){toast(e.message);}}
function setWorkMode(work){return plan({work});}
function setRouteMode(route){return plan({route});}
async function runSpeed(region){
  const out=document.getElementById('stResult');
  out.textContent = region==='global' ? t('st_running_gl') : t('st_running_cn');
  try{
    const d=await api('/api/v1/network/speedtest',{region});
    const tag = d.egress_mode==='global' ? t('st_tag_global') : (d.egress_mode==='home' ? t('st_tag_direct') : '');
    out.textContent = `${d.target} · ${d.latency_ms} ms · ${d.download_mbps} Mbps${tag}`;
  }catch(e){out.textContent=t('st_fail')(trDyn(e.message));}
}
function renderPreflight(d){
  const badge=document.getElementById('pfBadge'), box=document.getElementById('pfList');
  const items=d.items||[];
  const fails=items.filter(i=>i.status==='fail').length, warns=items.filter(i=>i.status==='warn').length;
  badge.textContent = fails ? t('pf_fails')(fails) : (warns ? t('pf_warns')(warns) : t('pf_ready'));
  badge.className = 'badge ' + (fails ? 'warn' : 'ok');
  box.textContent='';
  const labels = t('pf_label');
  for(const it of items){
    const row=document.createElement('div'); row.className='sub'; row.style.margin='4px 0';
    const sep = lang === 'zh' ? '：' : ': ';
    row.textContent=`${labels[it.status]||it.status} · ${trDyn(it.title)}${sep}${trDyn(it.detail)}`;
    if(it.status==='fail') row.style.color='var(--orange)';
    box.append(row);
  }
}
async function runPreflight(){
  const badge=document.getElementById('pfBadge'), box=document.getElementById('pfList');
  badge.textContent=t('pf_checking'); badge.className='badge muted';
  try{
    const d=await api('/api/v1/preflight');
    lastPreflight = d;
    renderPreflight(d);
    return d;
  }catch(e){badge.textContent=t('pf_failed'); badge.className='badge warn'; box.textContent=trDyn(e.message);}
}
async function switchSim(slot){try{toast(t('switching_sim'));await api('/api/v1/sim/switch',{slot});toast(t('switched'));setTimeout(refresh,1800);}catch(e){toast(e.message);}}
async function scanWifi(){
  const box=document.getElementById('wifiList');
  box.innerHTML='<div class="sub">'+esc(t('scanning_wifi'))+'</div>';
  try{
    const d=await api('/api/v1/wifi/scan',{});
    const nets=d.networks||[];
    if(!nets.length){box.innerHTML='<div class="sub">'+esc(t('no_wifi'))+'</div>';return;}
    box.replaceChildren();
    for (const n of nets) {
      const row=document.createElement('button');
      row.textContent=n.ssid+' · '+n.signal+'% · '+n.security;
      row.onclick=()=>connectWifi(n.ssid); box.append(row);
    }
  }catch(e){
    box.replaceChildren();
    const note=document.createElement('div');
    note.className='sub';
    note.textContent=e.status===409 ? trDyn(e.message) : t('scan_fail')(trDyn(e.message));
    box.append(note);
    if(e.status===409){
      const btn=document.createElement('button');
      btn.className='sm';
      btn.textContent=t('manual_wifi');
      btn.onclick=connectManualWifi;
      box.append(btn);
    }
  }
}
async function connectManualWifi(){
  const ssid=prompt(t('prompt_ssid'),'');
  if(!ssid||!ssid.trim())return;
  await connectWifi(ssid.trim());
}
async function connectWifi(ssid){
  const pwd=prompt(t('prompt_pwd')(ssid),'');
  if(pwd===null)return;
  await plan({ssid,password:pwd,standalone:'sta'});
}
async function sendSms(){
  const number=document.getElementById('smsNum').value.trim();
  const text=document.getElementById('smsTxt').value.trim();
  if(!number||!text){toast(t('sms_required'));return;}
  if(sending)return;
  sending=true;
  try{
    const result = await api('/api/v1/sms/send',{number,text});
    if(result?.ok !== true) throw new Error(t('sms_no_ack'));
    document.getElementById('smsTxt').value='';
    toast(t('sms_sent'));
    setTimeout(loadSmsArchive,1000);
  }catch(e){
    const rejected = e.status>=400 && e.status<500 && e.status!==408;
    toast(rejected ? e.message : t('sms_pending'));
  }finally{sending=false;}
}
async function delSms(key,id){if(!confirm(id?t('confirm_del_both'):t('confirm_del_arch')))return;try{await api('/api/v1/sms/delete',{key,id});loadSmsArchive();}catch(e){toast(e.message);}}
async function softReset(){if(!confirm(t('confirm_reset')))return;try{toast(t('resetting'));await api('/api/v1/modem/reset',{});toast(t('reset_done'));setTimeout(refresh,3000);}catch(e){toast(e.message);}}
async function rebootStick(){if(!confirm(t('confirm_reboot')))return;try{await api('/api/v1/system/reboot',{});toast(t('rebooting'));}catch(e){toast(e.message);}}
async function runDiag(preset){
  document.getElementById('diagOut').textContent=t('querying');
  try{const d=await api('/api/v1/diagnostics?preset='+encodeURIComponent(preset));document.getElementById('diagOut').textContent=d.output||t('no_output');}
  catch(e){document.getElementById('diagOut').textContent=t('err_prefix')+trDyn(e.message);}
}
async function loadFiles(){
  const box=document.getElementById('dropList');
  if(!box)return;
  try{
    const d=await api('/api/v1/files');
    const files=d.files||[];
    if(!files.length){box.textContent=t('no_files_free')(fmtBytes(d.free_bytes));return;}
    box.replaceChildren();
    for(const f of files){
      const row=document.createElement('div');
      row.className='row';
      row.style.marginTop='6px';
      const label=document.createElement('span');
      label.style.flex='1';
      label.textContent=f.name+' ('+fmtBytes(f.size)+')';
      const dl=document.createElement('button');
      dl.className='sm';
      dl.textContent=t('download');
      dl.onclick=()=>downloadDropFile(f.name);
      const del=document.createElement('button');
      del.className='sm danger';
      del.textContent=t('del_short');
      del.onclick=()=>deleteDropFile(f.name);
      row.append(label,dl,del);
      box.append(row);
    }
  }catch(e){box.textContent=t('read_fail')(trDyn(e.message));}
}
async function uploadDropFile(){
  const inp=document.getElementById('dropFile');
  const file=inp?.files?.[0];
  if(!file){toast(t('pick_file'));return;}
  const btn=document.getElementById('btnUpload');
  btn.disabled=true; btn.textContent=t('uploading');
  try{
    const headers={'Content-Type':'application/octet-stream'};
    if(lastStatus) headers['X-MySticks-Device']=lastStatus.device_id;
    if(savedPin) headers['X-MySticks-PIN']=savedPin;
    const r=await fetch('/api/v1/files/upload?name='+encodeURIComponent(file.name),{method:'POST',headers,body:file});
    const d=await r.json().catch(()=>({}));
    if(!r.ok) throw new Error(d.error||('HTTP '+r.status));
    inp.value='';
    toast(t('uploaded')(file.name));
    loadFiles();
  }catch(e){toast(t('upload_fail')(trDyn(e.message)));}
  finally{btn.disabled=false; btn.textContent=t('upload');}
}
async function downloadDropFile(name){
  try{
    const headers={};
    if(savedPin) headers['X-MySticks-PIN']=savedPin;
    const r=await fetch('/api/v1/files/download?name='+encodeURIComponent(name),{headers});
    if(!r.ok) throw new Error('HTTP '+r.status);
    const blob=await r.blob();
    const u=URL.createObjectURL(blob);
    const a=document.createElement('a');
    a.href=u; a.download=name; document.body.append(a); a.click(); a.remove();
    setTimeout(()=>URL.revokeObjectURL(u),2000);
  }catch(e){toast(t('dl_fail')(trDyn(e.message)));}
}
async function deleteDropFile(name){
  if(!confirm(t('confirm_del_file')(name)))return;
  try{await api('/api/v1/files/delete',{name});toast(t('deleted'));loadFiles();}catch(e){toast(e.message);}
}
const TABS=['status','sms','net','more'];
function showTab(name){
  if(!TABS.includes(name)) name='status';
  for(const tname of TABS){
    document.getElementById('tab-'+tname).hidden = tname!==name;
    document.getElementById('tb-'+tname).className = tname===name ? 'active' : '';
  }
  if(name==='more') loadFiles();
  if(globalThis.location && location.hash!=='#'+name) history.replaceState(null,'','#'+name);
  return name;
}
function lockConsole(){savedPin='';document.getElementById('pinModal').style.display='flex';}
applyLang();
showTab((globalThis.location?.hash||'').slice(1));
refresh();
setInterval(refresh, 5000);
