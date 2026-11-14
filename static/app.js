// Uber Miles client: GPS -> server, shift control, trip log, PDF export.
const $ = s => document.querySelector(s);
const TZ = -new Date().getTimezoneOffset(); // minutes east of UTC
let state = null, watchId = null, lastPos = null, lastSend = 0;
let geoError = null, wakeLock = null, geoMode = 'high';

// offline point queue: fixes are buffered in localStorage when the server is
// unreachable and replayed (with their original timestamps) once it is back
const QKEY = 'uber-miles-queue';
function qload() { try { return JSON.parse(localStorage.getItem(QKEY) || '[]'); } catch (e) { return []; } }
function qsave(q) { try { localStorage.setItem(QKEY, JSON.stringify(q.slice(-1000))); } catch (e) {} }
function enqueue(p) { const q = qload(); q.push(p); qsave(q); clog('queued', 'buffered point ts=' + p.ts.toFixed(0) + ' q=' + q.length); }
async function flushQueue() {
  const q = qload(); if (!q.length) return;
  const now = Date.now() / 1000;
  const fresh = q.filter(p => now - p.ts <= 4 * 3600 + 120); // older than server clamp: drop
  let i = 0;
  for (; i < fresh.length; i++) {
    try { await api('/api/point', {method: 'POST', body: JSON.stringify(fresh[i])}); }
    catch (e) { break; }
  }
  if (i > 0 || fresh.length !== q.length) clog('queue', 'flushed ' + i + '/' + fresh.length);
  qsave(fresh.slice(i));
}

const fmtMi = x => (x || 0).toFixed(2);
const fmtTime = ts => new Date(ts * 1000).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'});
const fmtDate = ts => new Date(ts * 1000).toLocaleDateString([], {month: 'short', day: 'numeric'});

async function api(path, opts = {}) {
  const r = await fetch(path, {headers: {'Content-Type': 'application/json'}, ...opts});
  let j = {};
  try { j = await r.json(); } catch (e) {}
  if (!r.ok || j.ok === false) throw new Error(j.error || ('HTTP ' + r.status));
  return j;
}

// ---------------- GPS ----------------
function clog(level, msg) {
  try { fetch('/api/clientlog', {method: 'POST', headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({level: level, msg: msg})}); } catch (e) {}
}
function startGeo() {
  if (watchId != null) return;
  if (!navigator.geolocation) { clog('error', 'navigator.geolocation missing; secure=' + window.isSecureContext); return; }
  clog('info', 'watchPosition start mode=' + geoMode + ' secure=' + window.isSecureContext + ' ua=' + navigator.userAgent.slice(0, 80));
  const opts = geoMode === 'high'
    ? {enableHighAccuracy: true, maximumAge: 0, timeout: 30000}
    : {enableHighAccuracy: false, maximumAge: 5000, timeout: 60000};
  watchId = navigator.geolocation.watchPosition(onPos, onErr, opts);
}
function onPos(p) {
  if (!lastPos) clog('info', 'first fix mode=' + geoMode + ' acc=' + p.coords.accuracy + 'm');
  lastPos = p; geoError = null;
  sendPoint();
  render();
}
function onErr(e) {
  geoError = 'GPS error ' + e.code + ': ' + e.message;
  clog('geo-error', 'mode=' + geoMode + ' code=' + e.code + ' ' + e.message);
  if (geoMode === 'high' && (e.code === 2 || e.code === 3)) {
    geoMode = 'low';
    if (watchId != null) { try { navigator.geolocation.clearWatch(watchId); } catch (x) {} watchId = null; }
    clog('geo-fallback', 'switching to network (low-accuracy) mode');
    startGeo();
  }
  render();
}
async function sendPoint(force = false) {
  if (!lastPos) return;
  const t = Date.now() / 1000;
  if (!force && t - lastSend < 1.5) return;
  lastSend = t;
  const c = lastPos.coords;
  const point = {ts: t, lat: c.latitude, lon: c.longitude, acc: c.accuracy,
    speed: (c.speed == null || isNaN(c.speed)) ? null : c.speed};
  try {
    await api('/api/point', {method: 'POST', body: JSON.stringify(point)});
  } catch (e) {
    enqueue(point); // offline/server down: buffer, resend later — never drop a fix
  }
}
setInterval(() => { sendPoint(true); flushQueue(); }, 30000); // heartbeat so idle auto-shifts close

// ---------------- wake lock while a shift is open ----------------
async function updateWake() {
  const active = state && state.active;
  if (active && !wakeLock && navigator.wakeLock) {
    try { wakeLock = await navigator.wakeLock.request('screen'); } catch (e) {}
  }
  if (!active && wakeLock) { try { await wakeLock.release(); } catch (e) {} wakeLock = null; }
}

// ---------------- render ----------------
function render() {
  const dot = $('#gpsdot'), msg = $('#gpsmsg');
  if (geoError) { dot.className = 'dot red'; msg.textContent = geoError; }
  else if (!state) { dot.className = 'dot grey'; msg.textContent = ''; }
  else if (state.gps_stale) { dot.className = 'dot yellow'; msg.textContent = 'GPS stale (' + Math.round(state.gps_age_s) + 's) — keep this app open while driving.'; }
  else { dot.className = 'dot green'; msg.textContent = ''; }

  if (!window.isSecureContext) {
    msg.textContent = 'Open via http://localhost:8531 (not an IP address) so the browser allows GPS.';
  }

  if (!state) return;
  $('#stToday').textContent = fmtMi(state.today_mi);
  $('#stMonth').textContent = fmtMi(state.month_mi);
  $('#stOdo').textContent = fmtMi(state.odometer_mi);
  $('#autoDetect').checked = state.auto_detect;

  const btn = $('#shiftbtn'), info = $('#shiftinfo');
  if (state.active) {
    btn.textContent = 'End Uber shift';
    btn.className = 'bigbtn stop';
    const dur = (Date.now() / 1000 - state.active.start_ts);
    info.classList.remove('hidden');
    info.innerHTML = '<b>' + fmtMi(state.active.miles) + ' mi</b> · ' +
      Math.floor(dur / 60) + ' min · started ' + fmtTime(state.active.start_ts) +
      (state.active.auto ? ' · auto-detected' : '');
  } else {
    btn.textContent = 'Start Uber shift';
    btn.className = 'bigbtn start';
    info.classList.add('hidden');
  }
}

// ---------------- trips ----------------
const LABELS = ['Uber', 'Personal', 'Other'];
async function loadTrips() {
  let j;
  try { j = await api('/api/trips?limit=60'); } catch (e) { return; }
  const box = $('#trips');
  box.innerHTML = '';
  if (!j.trips.length) { box.innerHTML = '<div class="hint">No trips yet.</div>'; return; }
  for (const t of j.trips) {
    const row = document.createElement('div');
    row.className = 'trip';
    const dur = Math.max(0, Math.round((t.end_ts - t.start_ts) / 60));
    row.innerHTML =
      '<div class="tinfo"><b>' + fmtDate(t.start_ts) + '</b> ' +
      '<span class="times">' + fmtTime(t.start_ts) + '–' + (t.open ? 'now' : fmtTime(t.end_ts)) + ' (' + dur + ' min)</span>' +
      '<span class="odo">' + t.start_mi + ' → ' + t.end_mi + ' mi</span></div>' +
      '<div class="tacts">' +
      '<button class="chip chip-' + t.label.toLowerCase() + '">' + t.label + '</button>' +
      '<span class="mi">' + fmtMi(t.miles) + ' mi</span>' +
      '<button class="del" title="delete">✕</button></div>' +
      '<input class="notes" placeholder="purpose / notes" value="' +
        (t.notes || '').replace(/"/g, '&quot;') + '">';
    const chip = row.querySelector('.chip');
    chip.onclick = async () => {
      const next = LABELS[(LABELS.indexOf(t.label) + 1) % LABELS.length];
      try { await api('/api/trips/' + t.id, {method: 'POST', body: JSON.stringify({label: next})}); loadTrips(); } catch (e) {}
    };
    row.querySelector('.del').onclick = async () => {
      if (!confirm('Delete this trip?')) return;
      try { await api('/api/trips/' + t.id, {method: 'POST', body: JSON.stringify({delete: true})}); loadTrips(); refresh(); } catch (e) {}
    };
    const notes = row.querySelector('.notes');
    notes.onchange = async () => {
      try { await api('/api/trips/' + t.id, {method: 'POST', body: JSON.stringify({notes: notes.value})}); } catch (e) {}
    };
    box.appendChild(row);
  }
}

// ---------------- gap review ----------------
async function loadGaps() {
  const box = $('#gapbox');
  if (!state || !state.gaps_open) { box.classList.add('hidden'); return; }
  box.classList.remove('hidden');
  let j; try { j = await api('/api/gaps'); } catch (e) { return; }
  const list = $('#gaplist'); list.innerHTML = '';
  for (const g of j.gaps) {
    const row = document.createElement('div');
    row.className = 'trip';
    row.innerHTML =
      '<div class="tinfo"><b>' + fmtDate(g.ts_start) + '</b> ' +
      '<span class="times">' + fmtTime(g.ts_start) + '–' + fmtTime(g.ts_end) +
      ' (' + Math.round((g.ts_end - g.ts_start) / 60) + ' min)</span></div>' +
      '<div class="tacts"><span class="mi">~' + fmtMi(g.est_mi) + ' mi</span>' +
      '<button class="smallbtn gaprec">Record</button>' +
      '<button class="del gapdis" title="dismiss">✕</button></div>';
    row.querySelector('.gaprec').onclick = async () => {
      try { await api('/api/gaps/' + g.id, {method: 'POST', body: JSON.stringify({action: 'record'})});
        refresh(); loadTrips(); loadGaps(); } catch (e) { alert(e.message); }
    };
    row.querySelector('.gapdis').onclick = async () => {
      try { await api('/api/gaps/' + g.id, {method: 'POST', body: JSON.stringify({action: 'dismiss'})});
        refresh(); loadGaps(); } catch (e) {}
    };
    list.appendChild(row);
  }
}

// ---------------- shift button ----------------
$('#shiftbtn').onclick = async () => {
  try {
    if (state && state.active) await api('/api/shift/stop', {method: 'POST', body: '{}'});
    else await api('/api/shift/start', {method: 'POST', body: JSON.stringify({label: 'Uber'})});
    await refresh(); updateWake(); loadTrips();
  } catch (e) { alert(e.message); }
};

$('#autoDetect').onchange = async e => {
  try { await api('/api/settings', {method: 'POST', body: JSON.stringify({auto_detect: e.target.checked})}); refresh(); } catch (err) {}
};

// ---------------- manual trip ----------------
$('#mAdd').onclick = async () => {
  const body = {
    date: $('#mDate').value, start_mi: parseFloat($('#mStart').value),
    end_mi: parseFloat($('#mEnd').value), label: $('#mLabel').value,
    notes: $('#mNotes').value, tz: TZ};
  try {
    await api('/api/trips', {method: 'POST', body: JSON.stringify(body)});
    $('#mStart').value = $('#mEnd').value = $('#mNotes').value = '';
    loadTrips(); refresh();
  } catch (e) { alert(e.message); }
};

// ---------------- export ----------------
function buildMonths() {
  const sel = $('#monthSel');
  sel.innerHTML = '';
  const now = new Date();
  for (let i = 0; i < 14; i++) {
    const d = new Date(now.getFullYear(), now.getMonth() - i, 1);
    const o = document.createElement('option');
    o.value = o.textContent = d.toISOString().slice(0, 7);
    sel.appendChild(o);
  }
  const all = document.createElement('option');
  all.value = 'all'; all.textContent = 'All time';
  sel.appendChild(all);
}
$('#pdfBtn').onclick = async () => {
  const v = $('#monthSel').value;
  let from, to;
  if (v === 'all') { from = '2000-01-01'; to = new Date().toISOString().slice(0, 10); }
  else {
    const [y, m] = v.split('-').map(Number);
    from = v + '-01';
    to = new Date(Date.UTC(y, m, 0)).toISOString().slice(0, 10);
  }
  const out = $('#pdfout');
  out.textContent = 'Generating…';
  try {
    const j = await api('/api/export/pdf?from=' + from + '&to=' + to + '&tz=' + TZ);
    out.innerHTML = '<a class="pdflink" href="' + j.url + '">📄 Open PDF</a> · ' +
      j.trips + ' trips · ' + fmtMi(j.total_business_mi) + ' business mi · ' +
      'est. deduction $' + j.estimated_deduction_usd.toFixed(2) +
      '<div class="hint">' + (j.downloads ? 'saved to Downloads ✓' : 'saved: ' + j.file) + '</div>';
  } catch (e) { out.textContent = 'Export failed: ' + e.message; }
};

// ---------------- settings ----------------
function fillSettings() {
  if (!state) return;
  if (document.activeElement !== $('#setDriver')) $('#setDriver').value = state.driver || '';
  if (document.activeElement !== $('#setVehicle')) $('#setVehicle').value = state.vehicle || '';
  if (document.activeElement !== $('#setRate')) $('#setRate').value = state.tax_rate;
}
for (const [sel, key] of [['#setDriver', 'driver'], ['#setVehicle', 'vehicle'], ['#setRate', 'tax_rate']]) {
  $(sel).onchange = async e => {
    const body = {}; body[key] = e.target.value;
    try { await api('/api/settings', {method: 'POST', body: JSON.stringify(body)}); refresh(); } catch (err) {}
  };
}

// ---------------- refresh loop ----------------
async function refresh() {
  try { state = await api('/api/state?tz=' + TZ); } catch (e) { return; }
  render(); fillSettings(); updateWake(); loadGaps();
}
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'visible') { startGeo(); flushQueue(); sendPoint(true); refresh(); loadTrips(); }
});
window.addEventListener('online', () => { clog('net', 'online — flushing queue'); flushQueue(); });

$('#mDate').value = new Date().toISOString().slice(0, 10);
if ('serviceWorker' in navigator) { try { navigator.serviceWorker.register('/sw.js'); } catch (e) {} }
startGeo();
buildMonths();
refresh();
loadTrips();
setInterval(refresh, 10000);
setInterval(loadTrips, 60000);
