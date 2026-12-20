let lastStatus = null;
localStorage.removeItem('mysticks_pin');
let savedPin = '', archive = [], lastRev = null, pageSize = 20, sending = false;
function toast(msg){const t=document.getElementById('toast');t.textContent=msg;t.style.display='block';clearTimeout(window._tt);window._tt=setTimeout(()=>t.style.display='none',2200);}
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
    hint.textContent = `尝试过多，请 ${left} 秒后再试`;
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
    toast('已解锁');
    refresh();
  }catch(e){
    if(e.retryAfter){ pinWaitUntil = Date.now() + e.retryAfter*1000; pinCountdown(); }
    else toast(e.message);
  }
}
async function refresh(){
  try{
    const s = await api('/api/v1/status');
    lastStatus = s;
    if (lastRev !== s.archive_revision) await loadSmsArchive();
    const state = value => value==null?'尚未探测':value?'可达':'未响应';
    document.getElementById('reach').textContent = '棒端探测 · 蜂窝 '+state(s.cellular_reachable)+' · 家庭 '+state(s.home_reachable);
    document.getElementById('timeline').textContent = (s.events||[]).slice(-8).reverse().map(e=>new Date(e.at*1000).toLocaleTimeString()+'  '+e.message).join('\n');
    document.getElementById('trial').hidden = !s.trial_until;
    document.getElementById('deadline').textContent = s.trial_until===1?'回退未完成，请重试':('试用剩余约 '+Math.max(0,s.trial_until-s.system_time_unix)+' 秒');
    document.getElementById('confirmTrial').disabled = s.trial_until<=s.system_time_unix;
    document.getElementById('archiveError').textContent = s.archive_error || '';
    document.getElementById('title').textContent = 'MySticks · ' + s.label;
    const mins = Math.floor((s.uptime_seconds||0)/60);
    const up = mins >= 60 ? `${Math.floor(mins/60)}h ${mins%60}m` : `${mins}m`;
    document.getElementById('subtitle').textContent = `${s.hostname} · 已运行 ${up}`;
    document.getElementById('agentVer').textContent = `v${s.agent_version}`;

    const pb = document.getElementById('powerBadge');
    if(s.power_source === 'power_bank'){pb.textContent='独立供电';pb.className='badge ok';}
    else if(s.power_source === 'usb_host'){pb.textContent='USB 主机';pb.className='badge';}
    else {pb.textContent=s.udc_state||'在线';pb.className='badge warn';}

    const roamTag = s.registration_state === 'roaming' ? ' · 漫游' : '';
    document.getElementById('kModem').textContent = s.modem_failed_reason ? s.modem_failed_reason : `${s.operator_name||s.modem_state}${roamTag} · ${s.signal_percent}%`;
    const rfParts = [];
    if(s.active_band) rfParts.push(s.active_band);
    if(s.rsrp) rfParts.push(`${s.rsrp} dBm`);
    if(s.sinr) rfParts.push(`SINR ${s.sinr}`);
    document.getElementById('kRF').textContent = rfParts.join(' · ') || s.access_tech || '—';

    const today = (s.today_rx_bytes||0)+(s.today_tx_bytes||0);
    const month = (s.monthly_rx_bytes||0)+(s.monthly_tx_bytes||0);
    document.getElementById('kTraffic').textContent = `${fmtBytes(today)} / ${fmtBytes(month)}`;
    document.getElementById('kWWAN').textContent = s.wwan_ip && s.wwan_ip !== '—' ? `IP ${s.wwan_ip}` : (s.data_allowed ? '等待连接' : '数据已关闭');

    document.getElementById('kWifi').textContent = s.wifi_enabled ? s.wifi_ssid : (s.wifi_role==='sta' ? 'STA · '+s.connected_sta_ssid : '热点关闭');
    document.getElementById('kUsb').textContent = `${s.detected_usb_protocol} · ${s.usb_ip}`;
    document.getElementById('kMem').textContent = `${s.mem_used_mb} / ${s.mem_total_mb} MB`;
    document.getElementById('kDisk').textContent = s.disk_summary || '—';

    const wgMode = s.wg_active ? (s.wg_egress_mode || 'home') : 'off';
    const wb = document.getElementById('wgBadge');
    wb.textContent = wgMode==='global' ? '全局出口' : (wgMode==='home' ? '仅内网' : '未启用');
    wb.className = 'badge ' + (wgMode==='off' ? 'muted' : 'ok');
    document.getElementById('wgOff').className = wgMode==='off' ? 'active' : '';
    document.getElementById('wgHome').className = wgMode==='home' ? 'active' : '';
    document.getElementById('wgGlobal').className = wgMode==='global' ? 'active' : '';

    const bData = document.getElementById('btnData');
    bData.textContent = s.data_allowed ? '蜂窝数据：开' : '蜂窝数据：关';
    bData.className = s.data_allowed ? 'sm primary' : 'sm';
    const bRoam = document.getElementById('btnRoam');
    bRoam.textContent = s.data_roaming ? '数据漫游：开' : '数据漫游：关';
    bRoam.className = s.data_roaming ? 'sm primary' : 'sm';
    const bHot = document.getElementById('btnHotspot');
    bHot.textContent = s.wifi_enabled ? '热点：开' : '热点：关';
    bHot.className = s.wifi_enabled ? 'sm ok' : 'sm';
    const bLed = document.getElementById('btnLED');
    bLed.textContent = s.leds_muted ? '指示灯：已熄灭' : '指示灯：正常';
    bLed.className = s.leds_muted ? 'sm primary' : 'sm';

    const usbActive = (s.usb_ip && s.usb_ip !== '—' && s.detected_usb_protocol !== '仅 ADB 调试');
    const curWM = (s.wifi_enabled && !usbActive) ? 'wifi_hotspot' : (s.wifi_enabled ? 'hybrid' : 'usb_direct');
    document.getElementById('wmUsb').className = curWM==='usb_direct' ? 'active' : '';
    document.getElementById('wmWifi').className = curWM==='wifi_hotspot' ? 'active' : '';
    document.getElementById('wmHybrid').className = curWM==='hybrid' ? 'active' : '';
    document.getElementById('btnRouteFull').className = s.home_routing_mode !== 'split' ? 'sm primary' : 'sm';
    document.getElementById('btnRouteSplit').className = s.home_routing_mode === 'split' ? 'sm primary' : 'sm';

    document.getElementById('simBadge').textContent = s.active_sim_slot === 2 ? '板载贴片卡' : '外置卡槽';
    document.getElementById('btnSim1').className = s.active_sim_slot === 1 ? 'sm primary' : 'sm';
    document.getElementById('btnSim2').className = s.active_sim_slot === 2 ? 'sm primary' : 'sm';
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
  if(!matches.length) box.textContent='没有匹配的短信';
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
    if(m.otp&&age>=0&&age<300000)button(row,'复制验证码',()=>copyText(m.otp));
    button(row,'删归档',()=>delSms(m.key,''));
    if(m.id&&m.state==='received')button(row,'同时删除设备短信',()=>delSms(m.key,m.id));
    box.append(row);
  }
  if(matches.length>pageSize)button(box,'更多短信',()=>{pageSize+=20;renderSMS();});
}
function copyText(txt){navigator.clipboard?.writeText(txt).then(()=>toast('已复制')).catch(()=>toast('无法复制，请手动选择'));}
const editToken = crypto.getRandomValues(new Uint32Array(4)).join('-');
async function plan(fields,action='start'){
  const editable = action==='start' && (fields.work || fields.wg);
  if(editable && lastStatus?.trial_until) action='adjust';
  try{
    await api('/api/v1/network/trial',{action,...fields,edit_token:editable ? editToken : undefined});
    toast(action==='start'?'请在 90 秒内确认，超时自动恢复':action==='adjust'?'已加入本次试用，倒计时不变':'已处理');
    await refresh();
  }catch(e){toast(e.message);}
}
function setWG(wg){return plan({wg});}
async function toggleData(){if(!lastStatus)return;const next=!lastStatus.data_allowed;try{await api('/api/v1/modem/data',{enabled:next});toast(next?'已开启蜂窝数据':'已关闭蜂窝数据');setTimeout(refresh,1200);}catch(e){toast(e.message);}}
async function toggleRoaming(){if(!lastStatus)return;const next=!lastStatus.data_roaming;try{await api('/api/v1/modem/roaming',{enabled:next});toast(next?'已允许数据漫游':'已关闭数据漫游');setTimeout(refresh,800);}catch(e){toast(e.message);}}
function toggleHotspot(){ if(lastStatus)return plan({work:lastStatus.wifi_enabled?'usb_direct':'hybrid'}); }
async function toggleLED(){if(!lastStatus)return;const next=!lastStatus.leds_muted;try{await api('/api/v1/system/leds',{muted:next});toast(next?'指示灯已熄灭':'指示灯已恢复');setTimeout(refresh,400);}catch(e){toast(e.message);}}
function setWorkMode(work){return plan({work});}
function setRouteMode(route){return plan({route});}
async function runSpeed(region){
  const out=document.getElementById('stResult');
  out.textContent = region==='global' ? '正在测国际链路…' : '正在测国内链路…';
  try{
    const d=await api('/api/v1/network/speedtest',{region});
    const tag = d.egress_mode==='global' ? ' · 全局出口' : (d.egress_mode==='home' ? ' · 4G 直出' : '');
    out.textContent = `${d.target} · ${d.latency_ms} ms · ${d.download_mbps} Mbps${tag}`;
  }catch(e){out.textContent='测速失败: '+e.message;}
}
const PF_LABEL={ok:'通过',warn:'注意',fail:'需处理',unknown:'未验证'};
async function runPreflight(){
  const badge=document.getElementById('pfBadge'), box=document.getElementById('pfList');
  badge.textContent='检查中…'; badge.className='badge muted';
  try{
    const d=await api('/api/v1/preflight');
    const items=d.items||[];
    const fails=items.filter(i=>i.status==='fail').length, warns=items.filter(i=>i.status==='warn').length;
    badge.textContent = fails ? `${fails} 项需处理` : (warns ? `可出发 · ${warns} 项注意` : '可出发');
    badge.className = 'badge ' + (fails ? 'warn' : 'ok');
    box.textContent='';
    for(const it of items){
      const row=document.createElement('div'); row.className='sub'; row.style.margin='4px 0';
      row.textContent=`${PF_LABEL[it.status]||it.status} · ${it.title}：${it.detail}`;
      if(it.status==='fail') row.style.color='var(--orange)';
      box.append(row);
    }
    return d;
  }catch(e){badge.textContent='自检失败'; badge.className='badge warn'; box.textContent=e.message;}
}
async function switchSim(slot){try{toast('正在切换卡槽…');await api('/api/v1/sim/switch',{slot});toast('已切换');setTimeout(refresh,1800);}catch(e){toast(e.message);}}
async function scanWifi(){
  const box=document.getElementById('wifiList');
  box.innerHTML='<div class="sub">正在扫描附近 Wi-Fi…</div>';
  try{
    const d=await api('/api/v1/wifi/scan',{});
    const nets=d.networks||[];
    if(!nets.length){box.innerHTML='<div class="sub">未发现可用网络</div>';return;}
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
    note.textContent=e.status===409 ? e.message : ('扫描失败: '+e.message);
    box.append(note);
    if(e.status===409){
      const btn=document.createElement('button');
      btn.className='sm';
      btn.textContent='手动输入 Wi-Fi 名称连接';
      btn.onclick=connectManualWifi;
      box.append(btn);
    }
  }
}
async function connectManualWifi(){
  const ssid=prompt('输入要连接的 2.4 GHz Wi-Fi 名称（SSID）：','');
  if(!ssid||!ssid.trim())return;
  await connectWifi(ssid.trim());
}
async function connectWifi(ssid){
  const pwd=prompt('输入「'+ssid+'」密码（开放网络留空）：','');
  if(pwd===null)return;
  await plan({ssid,password:pwd,standalone:'sta'});
}
async function sendSms(){
  const number=document.getElementById('smsNum').value.trim();
  const text=document.getElementById('smsTxt').value.trim();
  if(!number||!text){toast('请填写号码和内容');return;}
  if(sending)return;
  sending=true;
  try{
    const result = await api('/api/v1/sms/send',{number,text});
    if(result?.ok !== true) throw new Error('未收到发送确认');
    document.getElementById('smsTxt').value='';
    toast('已发送');
    setTimeout(loadSmsArchive,1000);
  }catch(e){
    const rejected = e.status>=400 && e.status<500 && e.status!==408;
    toast(rejected ? e.message : '结果待确认，请检查设备记录，勿重复提交');
  }finally{sending=false;}
}
async function delSms(key,id){if(!confirm(id?'同时删除设备短信和归档？':'仅删除归档？设备中的短信可能重新出现。'))return;try{await api('/api/v1/sms/delete',{key,id});loadSmsArchive();}catch(e){toast(e.message);}}
async function softReset(){if(!confirm('重置基带会短暂中断 4G 连接，是否继续？'))return;try{toast('正在重置基带…');await api('/api/v1/modem/reset',{});toast('已重置');setTimeout(refresh,3000);}catch(e){toast(e.message);}}
async function rebootStick(){if(!confirm('确定重启设备？'))return;try{await api('/api/v1/system/reboot',{});toast('设备即将重启');}catch(e){toast(e.message);}}
async function runDiag(preset){
  document.getElementById('diagOut').textContent='查询中…';
  try{const d=await api('/api/v1/diagnostics?preset='+encodeURIComponent(preset));document.getElementById('diagOut').textContent=d.output||'(无输出)';}
  catch(e){document.getElementById('diagOut').textContent='错误: '+e.message;}
}
async function loadFiles(){
  const box=document.getElementById('dropList');
  if(!box)return;
  try{
    const d=await api('/api/v1/files');
    const files=d.files||[];
    if(!files.length){box.textContent='暂无文件（剩余 '+fmtBytes(d.free_bytes)+'）';return;}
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
      dl.textContent='下载';
      dl.onclick=()=>downloadDropFile(f.name);
      const del=document.createElement('button');
      del.className='sm danger';
      del.textContent='删';
      del.onclick=()=>deleteDropFile(f.name);
      row.append(label,dl,del);
      box.append(row);
    }
  }catch(e){box.textContent='读取失败: '+e.message;}
}
async function uploadDropFile(){
  const inp=document.getElementById('dropFile');
  const file=inp?.files?.[0];
  if(!file){toast('请先选择文件');return;}
  const btn=document.getElementById('btnUpload');
  btn.disabled=true; btn.textContent='上传中…';
  try{
    const headers={'Content-Type':'application/octet-stream'};
    if(lastStatus) headers['X-MySticks-Device']=lastStatus.device_id;
    if(savedPin) headers['X-MySticks-PIN']=savedPin;
    const r=await fetch('/api/v1/files/upload?name='+encodeURIComponent(file.name),{method:'POST',headers,body:file});
    const d=await r.json().catch(()=>({}));
    if(!r.ok) throw new Error(d.error||('HTTP '+r.status));
    inp.value='';
    toast('已上传 '+file.name);
    loadFiles();
  }catch(e){toast('上传失败: '+e.message);}
  finally{btn.disabled=false; btn.textContent='上传';}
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
  }catch(e){toast('下载失败: '+e.message);}
}
async function deleteDropFile(name){
  if(!confirm('删除文件「'+name+'」？'))return;
  try{await api('/api/v1/files/delete',{name});toast('已删除');loadFiles();}catch(e){toast(e.message);}
}
const TABS=['status','sms','net','more'];
function showTab(name){
  if(!TABS.includes(name)) name='status';
  for(const t of TABS){
    document.getElementById('tab-'+t).hidden = t!==name;
    document.getElementById('tb-'+t).className = t===name ? 'active' : '';
  }
  if(name==='more') loadFiles();
  if(globalThis.location && location.hash!=='#'+name) history.replaceState(null,'','#'+name);
  return name;
}
function lockConsole(){savedPin='';document.getElementById('pinModal').style.display='flex';}
showTab((globalThis.location?.hash||'').slice(1));
refresh();
setInterval(refresh, 5000);
