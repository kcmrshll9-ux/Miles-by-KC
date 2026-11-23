/* Miles by KC: foreground browser GPS, durable fixes, explicit trip review. */
'use strict';
const $ = selector => document.querySelector(selector);
const Core = window.MileageCore;
const detectedZone = Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
const LABELS = {Uber:'Uber business', Business:'Other business', Personal:'Personal', Commute:'Commute', Unclassified:'Unclassified'};
const el = (tag, className, text) => { const node = document.createElement(tag); if (className) node.className = className; if (text !== undefined) node.textContent = text; return node; };
const miles = n => Number.isFinite(Number(n)) ? Number(n).toFixed(2) : '—';
const uid = () => crypto.randomUUID ? crypto.randomUUID() : `fix-${Date.now()}-${Math.random().toString(36).slice(2)}`;
let state = null, connected = false, connectionChecked = false, activePanel = 'track', refreshing = false, settingsDirty = false;
let watchId = null, lastPosition = null, lastCaptureKey = '', geoError = '', storageError = '', sessionConsent = false;
let recorderRelease = null, recorderOwned = false, recorderPending = null, wakeLock = null, wakePending = false;
let queue = null, queueFlight = null, shiftBusy = false, tripLoading = false, tripOffset = 0, tripRows = [];
let manualRequestId = uid(), noticeTimer = null, lastDeletedId = null;
const emergencyPoints = [], tripCards = new Map();
const zone = () => state?.timezone || detectedZone;
const timeData = () => ({timezone:zone(), tz:-new Date().getTimezoneOffset()});
const timeQuery = () => new URLSearchParams(timeData());
const today = () => Core.dateInZone(new Date(), zone());
const timeText = (ts, savedZone) => new Intl.DateTimeFormat([], {timeZone:savedZone || zone(), hour:'numeric', minute:'2-digit'}).format(new Date(ts * 1000));
const dateText = (ts, savedZone) => new Intl.DateTimeFormat([], {timeZone:savedZone || zone(), month:'short', day:'numeric', year:'numeric'}).format(new Date(ts * 1000));

function notify(text, error = false) {
  clearTimeout(noticeTimer); const box = $('#notice'); box.textContent = text; box.className = 'notice' + (error ? ' error' : ''); box.hidden = false;
  noticeTimer = setTimeout(() => { box.hidden = true; }, error ? 14000 : 6000);
}
function inlineError(selector, error) { const box = $(selector); box.textContent = error || ''; box.hidden = !error; }
async function api(path, body, timeout = 15000) {
  const controller = new AbortController(); const timer = setTimeout(() => controller.abort(), timeout);
  try {
    const response = await fetch(path, {method:body === undefined ? 'GET' : 'POST', headers:body === undefined ? {} : {'Content-Type':'application/json'}, body:body === undefined ? undefined : JSON.stringify(body), signal:controller.signal, cache:'no-store'});
    let data; try { data = await response.json(); } catch (_) { throw new Error('The local server returned an unreadable response.'); }
    if (!response.ok || data.ok === false) { const error = new Error(data.error || `Request failed (${response.status}).`); error.status = response.status; throw error; }
    return data;
  } catch (error) {
    if (error.name === 'AbortError') throw new Error('The local server took too long to respond. Your saved fixes are kept.');
    throw error;
  } finally { clearTimeout(timer); }
}
function showPanel(name, updateHash = true) {
  if (!['track','trips','reports','settings'].includes(name)) name = 'track';
  activePanel = name;
  document.querySelectorAll('.panel').forEach(panel => { panel.hidden = panel.id !== 'panel-' + name; });
  document.querySelectorAll('[data-panel]').forEach(button => {
    if (button.dataset.panel === name) button.setAttribute('aria-current', 'page'); else button.removeAttribute('aria-current');
  });
  if (updateHash) history.replaceState(null, '', '#' + name);
  window.scrollTo(0, 0);
  if (name === 'trips') { loadTrips(); loadGaps(); }
  if (name === 'settings') { fillSettings(); renderQueue(); }
}
document.querySelectorAll('[data-panel]').forEach(button => button.addEventListener('click', () => showPanel(button.dataset.panel)));
window.addEventListener('hashchange', () => showPanel(location.hash.slice(1), false));
$('#reviewLink').onclick = () => { $('#tripFilter').value = 'review'; tripOffset = 0; showPanel('trips'); };

function queueRecords() { try { return queue?.records() || []; } catch (error) { storageError = 'Cannot read buffered GPS fixes: ' + error.message; return []; } }
function renderQueue() {
  const records = queueRecords(); const pending = records.filter(r => !r.review_error).length; const review = records.length - pending;
  $('#queueStatus').textContent = `${pending} pending` + (review ? ` · ${review} need review` : '');
  $('#queueStatus').className = records.length ? 'warn' : '';
  $('#queueDetail').textContent = records.length ? `${pending} fixes waiting to sync${review ? `, ${review} rejected or unreadable fixes kept for review` : ''}.` : 'No fixes waiting to sync.';
  if (emergencyPoints.length) $('#queueDetail').textContent += ` ${emergencyPoints.length} fixes are in memory only; download them before closing this page.`;
}
async function flushQueue() {
  if (!queue) return;
  if (queueFlight) return queueFlight;
  const send = async point => {
    try {
      const response = await api('/api/point', point);
      if (['out_of_order','before_shift_boundary'].includes(response.result?.ignored)) notify('A delayed fix was preserved in the database but could not be added to mileage. Review the affected trip.', true);
      return response;
    } catch (error) {
      if ([400, 409, 422].includes(error.status)) error.permanent = true;
      throw error;
    }
  };
  const drain = () => queue.flush(send);
  queueFlight = (navigator.locks ? navigator.locks.request('uber-miles-queue', {mode:'exclusive'}, drain) : drain()).finally(() => { queueFlight = null; renderQueue(); });
  return queueFlight;
}
function flushInBackground() { flushQueue().catch(() => { renderQueue(); }); }
function downloadBlob(blob, filename) {
  const url = URL.createObjectURL(blob), link = el('a'); link.href = url; link.download = filename; document.body.append(link); link.click(); link.remove(); setTimeout(() => URL.revokeObjectURL(url), 30000);
}
$('#exportQueue').onclick = () => {
  try {
    const snapshot = queue ? queue.snapshot() : {fixes:[]}; snapshot.in_memory_only = emergencyPoints;
    downloadBlob(new Blob([JSON.stringify(snapshot, null, 2)], {type:'application/json'}), 'Miles-by-KC-buffered-fixes-' + today() + '.json');
    notify('Download requested. Check your browser’s Downloads; the original fixes remain saved.');
  } catch (error) { notify('Could not read the buffered fixes: ' + error.message, true); }
};

// A held Web Lock makes this page the sole recorder. Unsupported browsers do
// not start tracking: an unlocked multi-tab fallback can double-record routes.
function acquireRecorder() {
  if (recorderOwned) return Promise.resolve(true);
  if (recorderPending) return recorderPending;
  if (!window.isSecureContext) { geoError = 'Open http://localhost:8531 on this phone. GPS requires localhost or HTTPS.'; render(); return Promise.resolve(false); }
  if (!navigator.locks) { geoError = 'This browser cannot coordinate safe recording. Open the app in current Chrome on this phone.'; render(); return Promise.resolve(false); }
  recorderPending = new Promise(resolve => {
    navigator.locks.request('uber-miles-recorder', {ifAvailable:true}, async lock => {
      if (!lock) { geoError = 'GPS is recording in another tab. Use that tab, or stop it there first.'; resolve(false); return; }
      recorderOwned = true;
      await new Promise(release => { recorderRelease = release; resolve(true); });
      recorderOwned = false; recorderRelease = null;
    }).catch(error => { geoError = error.message; resolve(false); });
  }).finally(() => { recorderPending = null; });
  return recorderPending;
}
function pauseWatch(release = false) {
  if (watchId !== null) { navigator.geolocation.clearWatch(watchId); watchId = null; }
  if (release && recorderRelease) { recorderOwned = false; const finish = recorderRelease; recorderRelease = null; finish(); }
  updateWake();
}
function startWatch() {
  if (watchId !== null || !recorderOwned || storageError) return;
  if (!window.isSecureContext) { geoError = 'Open http://localhost:8531 on this phone. GPS requires localhost or HTTPS.'; render(); return; }
  if (!navigator.geolocation) { geoError = 'Location is unavailable in this browser.'; render(); return; }
  geoError = ''; lastPosition = null;
  watchId = navigator.geolocation.watchPosition(onPosition, error => {
    geoError = error.code === 1 ? 'Location permission was denied. Allow location for this site in your browser, then retry.' : error.code === 2 ? 'GPS location is unavailable. Check location settings or move to an open area.' : 'Waiting too long for GPS. Keep the app visible and retry.';
    if (error.code === 1) pauseWatch(true);
    render();
  }, {enableHighAccuracy:true, maximumAge:0, timeout:25000});
  render(); updateWake();
}
function onPosition(position) {
  if (watchId === null || !recorderOwned) return;
  lastPosition = position; geoError = '';
  const captureKey = [position.timestamp, position.coords.latitude, position.coords.longitude].join(':');
  if (captureKey === lastCaptureKey) { render(); return; }
  let point;
  try {
    point = Core.pointFromPosition(position, uid());
    if (!queue) throw new Error('Browser storage is unavailable.');
    queue.add(point); // durable before network, never a fabricated heartbeat
    lastCaptureKey = captureKey;
    flushInBackground();
  } catch (error) {
    if (point) emergencyPoints.push(point);
    storageError = 'GPS paused because this fix could not be saved: ' + error.message + ' Download buffered fixes before closing this page.';
    pauseWatch(true);
  }
  render(); renderQueue();
}
function consent() {
  if (sessionConsent) return Promise.resolve(true);
  const dialog = $('#locationDialog');
  return new Promise(resolve => {
    const finish = allowed => { sessionConsent = allowed; dialog.close(); $('#allowLocation').onclick = null; $('#cancelLocation').onclick = null; dialog.oncancel = null; resolve(allowed); };
    $('#allowLocation').onclick = () => finish(true); $('#cancelLocation').onclick = () => finish(false); dialog.oncancel = event => { event.preventDefault(); finish(false); }; dialog.showModal();
  });
}
async function enableGps() {
  if (!await consent() || !await acquireRecorder()) { render(); return false; }
  startWatch(); return watchId !== null;
}
$('#resumeGps').onclick = async () => { await enableGps(); render(); };
$('#retryGps').onclick = async () => { pauseWatch(); await enableGps(); };
async function updateWake() {
  const wanted = watchId !== null && !!(state?.active || state?.auto_detect) && document.visibilityState === 'visible';
  if (!wanted && wakeLock) { const lock = wakeLock; wakeLock = null; try { await lock.release(); } catch (_) {} }
  if (wanted && !wakeLock && !wakePending && navigator.wakeLock) {
    wakePending = true;
    try {
      wakeLock = await navigator.wakeLock.request('screen');
      wakeLock.addEventListener('release', () => { wakeLock = null; $('#wakeStatus').textContent = 'Screen wake lock released. Keep this page visible to track.'; });
    } catch (_) {} finally { wakePending = false; }
  }
  $('#wakeStatus').textContent = wakeLock ? 'Keeping the screen awake while this page is visible.' : 'Screen wake lock is not active. Locking the phone can interrupt GPS.';
}

function render() {
  $('#connectionBadge').className = 'status-pill ' + (connected ? 'connected' : 'offline');
  $('#connectionText').textContent = connected ? 'Local server on' : connectionChecked ? 'Server offline' : 'Connecting';
  $('#shiftbtn').disabled = !connected || shiftBusy;
  $('#autoDetect').disabled = !connected || shiftBusy;
  const active = state?.active;
  $('#trackTitle').textContent = active ? 'Your shift is open.' : 'Ready when you are.';
  $('#driveStatus').textContent = active ? (active.auto ? 'DETECTED DRIVE · REVIEW LATER' : 'SHIFT OPEN') : 'NO ACTIVE SHIFT';
  $('#driveTimer').textContent = active ? Math.max(0, Math.floor((Date.now() / 1000 - active.start_ts) / 60)) + ' min elapsed' : 'Start before you drive';
  $('#activeMiles').textContent = miles(active?.miles || 0);
  $('#shiftLabel').textContent = shiftBusy ? 'Saving…' : active ? 'End shift & review' : 'Start shift';
  $('#shiftIcon').textContent = active ? '■' : '▶';
  $('#shiftbtn').className = 'button drive-button ' + (active ? 'stop' : 'primary');
  $('#shiftCaption').textContent = active ? 'Distance is provisional until you review the trip.' : 'Tap before you drive. Review after you park.';
  $('#resumeGps').hidden = !(active || state?.auto_detect) || watchId !== null;
  $('#retryGps').hidden = !geoError;
  if (state) {
    $('#stToday').textContent = miles(state.today_mi); $('#stMonth').textContent = miles(state.month_mi); $('#autoDetect').checked = state.auto_detect;
    const reviews = Number(state.review_count || 0), gaps = Number(state.gaps_open || 0), count = reviews + gaps;
    $('#reviewLink').hidden = !count; $('#reviewCount').textContent = `${reviews} trip${reviews === 1 ? '' : 's'} to review` + (gaps ? ` · ${gaps} gap${gaps === 1 ? '' : 's'}` : '');
    $('#navReview').hidden = !count; $('#navReview').textContent = count > 99 ? '99+' : count;
  }
  const age = lastPosition ? Math.max(0, (Date.now() - lastPosition.timestamp) / 1000) : null;
  const accuracy = lastPosition?.coords.accuracy;
  $('#gpsAccuracy').textContent = Number.isFinite(accuracy) ? '± ' + Math.round(accuracy) + ' m' : '—';
  $('#gpsAccuracy').className = accuracy > 40 ? 'warn' : '';
  $('#gpsStatus').textContent = storageError ? 'Storage problem' : geoError ? 'Needs attention' : watchId === null ? 'Paused' : !lastPosition ? 'Finding location…' : age > 30 ? 'No recent fix' : accuracy > 40 ? 'Low accuracy' : 'Receiving fixes';
  $('#gpsStatus').className = geoError || storageError || age > 30 || accuracy > 40 ? 'warn' : watchId !== null && lastPosition ? 'good' : '';
  $('#gpsDetail').textContent = watchId === null ? 'Location starts when you start a shift or enable drive detection.' : lastPosition ? `Last capture ${Math.floor(age)}s ago. Fixes worse than 40 m are not added to mileage.` : 'Waiting for a precise GPS fix. Distance is not being measured yet.';
  let alert = storageError || geoError;
  if (!alert && !connected && connectionChecked) alert = 'Local server disconnected. New fixes stay buffered in this browser when GPS is active. Reopen Hermes and check that the mileage server is running.';
  if (!alert && active && watchId === null) alert = 'This shift is open, but GPS is paused on this page. Resume GPS to record distance.';
  if (!alert && age > 30 && watchId !== null) alert = 'No fresh GPS fix. Mileage may be missing; keep this app visible and review any gaps afterward.';
  $('#trackingAlert').textContent = alert; $('#trackingAlert').hidden = !alert;
  renderQueue();
}
async function refresh() {
  if (refreshing) return; refreshing = true;
  try {
    state = await api('/api/state?' + timeQuery()); connected = true;
    fillSettings(); renderSupport();
    if (!state.active && !state.auto_detect && watchId !== null && !shiftBusy) pauseWatch(true);
  } catch (_) { connected = false; }
  finally { refreshing = false; connectionChecked = true; render(); updateWake(); }
}
$('#shiftbtn').onclick = async () => {
  if (shiftBusy || !connected) return;
  shiftBusy = true; const ending = !!state?.active, wasWatching = watchId !== null;
  try {
    if (!ending && (!await consent() || !await acquireRecorder())) return;
    if (ending && !recorderOwned && !await acquireRecorder()) return;
    // Freeze the capture boundary before draining. No old point can be replayed
    // into a new shift, and no newly captured point can race the stop request.
    pauseWatch(); render(); await flushQueue();
    if (queueRecords().some(r => !r.review_error) || emergencyPoints.length) throw new Error('Some GPS fixes have not synced. Keep this page open and retry after the local server reconnects.');
    await api(ending ? '/api/shift/stop' : '/api/shift/start', {...timeData(), label:'Uber'});
    await refresh();
    if (!ending || (state?.auto_detect && sessionConsent)) startWatch(); else pauseWatch(true);
    if (ending) { $('#tripFilter').value = ''; tripOffset = 0; showPanel('trips'); notify('Shift saved. Review the purpose, places, and mileage.'); }
  } catch (error) { notify(error.message, true); if (sessionConsent && (wasWatching || state?.active)) startWatch(); else pauseWatch(true); }
  finally { shiftBusy = false; render(); }
};
$('#autoDetect').onchange = async event => {
  const enabled = event.target.checked; event.target.disabled = true;
  try {
    if (enabled && !await enableGps()) { event.target.checked = false; return; }
    if (!enabled && !recorderOwned && !await acquireRecorder()) return;
    if (!enabled) { pauseWatch(); await flushQueue(); }
    await api('/api/settings', {auto_detect:enabled, ...timeData()}); await refresh();
    if (!enabled && state?.active && sessionConsent) startWatch(); else if (!enabled) pauseWatch(true);
  } catch (error) { notify(error.message, true); if (sessionConsent && (state?.auto_detect || state?.active)) startWatch(); else pauseWatch(true); }
  finally { event.target.disabled = false; render(); }
};

function field(labelText, input) { const label = el('label', '', labelText); label.append(input); return label; }
function input(type, value, attributes = {}) { const node = el('input'); node.type = type; node.value = value ?? ''; Object.entries(attributes).forEach(([k,v]) => node.setAttribute(k, v)); return node; }
function classification(value) { const node = el('select'); Object.entries(LABELS).forEach(([key,name]) => { const option = el('option', '', name); option.value = key; node.append(option); }); node.value = LABELS[value] ? value : 'Unclassified'; return node; }
function createTripCard(trip) {
  const card = el('article', 'trip-card'); card.dataset.id = trip.id;
  const header = el('div', 'trip-head'), info = el('div');
  const heading = el('h3', '', trip.recorded_date || dateText(trip.start_ts,trip.timezone)); info.append(heading, el('p', 'hint', trip.measurement_type === 'vehicle_odometer' ? 'Manual vehicle odometer entry' : timeText(trip.start_ts,trip.timezone) + ' – ' + (trip.open ? 'in progress' : timeText(trip.end_ts,trip.timezone))));
  const distance = el('span', 'miles', miles(trip.miles) + ' '); distance.append(el('small', '', 'mi')); header.append(info, distance); card.append(header);
  const tags = el('div', 'trip-meta'); tags.append(el('span', 'tag ' + (['Uber','Business'].includes(trip.label) && !trip.review_required ? 'business' : ''), LABELS[trip.label] || 'Unclassified'));
  if (trip.open) tags.append(el('span', 'tag review', 'IN PROGRESS')); else if (trip.review_required || !trip.reviewed) tags.append(el('span', 'tag review', 'REVIEW REQUIRED'));
  tags.append(el('span','tag',trip.measurement_type === 'vehicle_odometer' ? 'VEHICLE ODOMETER' : trip.measurement_type === 'legacy_unknown' ? 'LEGACY RECORD' : 'GPS DISTANCE'));
  if (trip.correction_miles !== null && trip.correction_miles !== undefined) tags.append(el('span', 'tag', 'CORRECTED'));
  card.append(tags, el('p', 'trip-route', (trip.start_place || 'Add starting place') + ' → ' + (trip.end_place || 'Add destination')), el('p', 'trip-purpose', trip.notes || 'Add the purpose of this drive.'));
  if (trip.timezone && trip.timezone !== zone()) card.append(el('p','hint','Recorded in '+trip.timezone.replaceAll('_',' ')+'.'));
  if (trip.tax_boundary_review) card.append(el('p','callout warning','This trip crosses a tax year or mileage-rate boundary. Split it into verified, dated records before including it in business totals.'));
  if (trip.open) { card.append(el('p','hint','End the shift before reviewing or correcting this trip.')); return card; }
  const details = el('details'), summary = el('summary', '', 'Review or edit trip'), form = el('form'); details.append(summary, form); card.append(details);
  const label = classification(trip.label), from = input('text',trip.start_place,{maxlength:'240'}), to = input('text',trip.end_place,{maxlength:'240'}), notes = el('textarea'); notes.value = trip.notes || ''; notes.rows = 3; notes.maxLength = 2000;
  const tripDate = trip.measurement_type === 'vehicle_odometer' ? input('date',trip.recorded_date) : null;
  if (tripDate) form.append(field('Trip date',tripDate));
  form.append(field('Classification', label), field('From', from), field('To / route', to), field('Business purpose / notes', notes));
  const correction = el('details', 'correction-form'); correction.append(el('summary','','Correct the total miles'));
  const corrected = input('number', trip.correction_miles, {min:'0',step:'0.01',inputmode:'decimal'}), reason = input('text',trip.correction_reason,{maxlength:'500'});
  correction.append(el('p','hint','Enter the verified total for this trip, not additional miles. The original reading is kept. Clear an existing correction and provide a reason to restore the original miles.'),field('Corrected trip total (mi)',corrected),field('Reason / supporting record',reason)); form.append(correction);
  const reviewed = input('checkbox', ''); reviewed.checked = !!trip.reviewed && !trip.review_required;
  reviewed.disabled = !!trip.tax_boundary_review;
  const reviewLabel = field('I checked the classification, places, purpose, and mileage.',reviewed); reviewLabel.className = 'review-check'; reviewLabel.prepend(reviewed); form.append(reviewLabel);
  const errorBox = el('p','field-error'); errorBox.hidden = true; errorBox.setAttribute('role','alert'); form.append(errorBox);
  const dirtyText = el('p','pending-save','Unsaved changes'); dirtyText.hidden = true; form.append(dirtyText);
  const actions = el('div','trip-actions'), save = el('button','button primary','Save review'), remove = el('button','button danger','Delete'); save.type='submit'; remove.type='button'; actions.append(save,remove); form.append(actions);
  form.addEventListener('input', () => { card.dataset.dirty = 'true'; dirtyText.hidden = false; });
  form.onsubmit = async event => {
    event.preventDefault(); errorBox.hidden = true;
    const body = {label:label.value,start_place:from.value.trim(),end_place:to.value.trim(),notes:notes.value.trim(),reviewed:reviewed.checked};
    if (tripDate && tripDate.value !== trip.recorded_date) body.date = tripDate.value;
    if (body.reviewed && ['Uber','Business'].includes(body.label) && (!body.start_place || !body.end_place || !body.notes)) { errorBox.textContent='Add both places and a business purpose before marking this business trip reviewed.'; errorBox.hidden=false; return; }
    try { Object.assign(body,Core.correctionFields(corrected.value,reason.value,trip.correction_miles,trip.correction_reason)); }
    catch(error){errorBox.textContent=error.message;errorBox.hidden=false;return;}
    save.disabled=true;
    try { await api('/api/trips/'+trip.id,body); delete card.dataset.dirty; details.open=false; tripCards.delete(trip.id); await loadTrips(); await refresh(); notify('Trip review saved.'); }
    catch(error){errorBox.textContent=error.message;errorBox.hidden=false;}
    finally{save.disabled=false;}
  };
  remove.onclick = async () => {
    if (!confirm(`Delete this ${miles(trip.miles)} mile trip from the log? Its deletion will be recorded in the audit history.`)) return;
    remove.disabled = true;
    try { await api('/api/trips/'+trip.id,{delete:true}); lastDeletedId=trip.id; try{localStorage.setItem('uber-miles-last-deleted',String(trip.id));}catch(_){} $('#undoDelete').hidden=false; tripCards.delete(trip.id); await loadTrips(); await refresh(); notify('Trip deleted. Use “Undo last trip deletion” to restore it.'); }
    catch(error){errorBox.textContent=error.message;errorBox.hidden=false;remove.disabled=false;}
  };
  return card;
}
async function loadTrips(append = false) {
  if (tripLoading) return; tripLoading=true;
  try {
    const query=timeQuery(); query.set('limit',String(append ? 30 : Math.max(30,Math.min(tripOffset,500)))); query.set('offset',append ? String(tripOffset) : '0');
    const filter=$('#tripFilter').value; if(filter==='review') query.set('review','1'); else if(filter) query.set('label',filter);
    const data=await api('/api/trips?'+query);
    tripRows=append ? tripRows.concat(data.trips) : data.trips; tripOffset=tripRows.length;
    const box=$('#trips'), next=[];
    for(const trip of tripRows){
      const old=tripCards.get(trip.id); const editing=old && (old.dataset.dirty || old.querySelector('details[open]'));
      const card=editing ? old : createTripCard(trip); tripCards.set(trip.id,card); next.push(card);
    }
    if(!next.length) next.push(el('p','empty-state',filter==='review'?'No trips need review in this view.':'No trips here yet. Start a shift or add an odometer entry.'));
    // Moving existing nodes retains open editors, values, and event handlers.
    box.replaceChildren(...next); $('#moreTrips').hidden=!data.has_more;
  } catch(error){notify('Could not load trips: '+error.message,true);}
  finally{tripLoading=false;}
}
$('#tripFilter').onchange=()=>{tripOffset=0;loadTrips();}; $('#refreshTrips').onclick=()=>{loadTrips();loadGaps();}; $('#moreTrips').onclick=()=>loadTrips(true);
$('#undoDelete').onclick=async()=>{
  if(!lastDeletedId)return;$('#undoDelete').disabled=true;
  try{await api('/api/trips/'+lastDeletedId,{restore:true});lastDeletedId=null;try{localStorage.removeItem('uber-miles-last-deleted');}catch(_){}$('#undoDelete').hidden=true;await loadTrips();await refresh();notify('Trip restored.');}
  catch(error){notify('Could not restore the trip: '+error.message,true);}finally{$('#undoDelete').disabled=false;}
};
async function loadGaps(){
  try{
    const data=await api('/api/gaps'),box=$('#gapbox'),list=$('#gaplist'); box.hidden=!data.gaps.length; list.replaceChildren();
    for(const gap of data.gaps){const row=el('div','gap-item');row.append(el('p','',dateText(gap.ts_start)+' · '+timeText(gap.ts_start)+' – '+timeText(gap.ts_end)),el('p','hint','Distance unknown. Do not add a guessed speed × time estimate.'));
      const dismiss=el('button','button secondary','Dismiss after review');dismiss.type='button';dismiss.onclick=async()=>{dismiss.disabled=true;try{await api('/api/gaps/'+gap.id,{action:'dismiss'});await loadGaps();await refresh();}catch(error){notify(error.message,true);dismiss.disabled=false;}};row.append(dismiss);list.append(row);}
  }catch(error){notify('Could not load tracking gaps: '+error.message,true);}
}

$('#showManual').onclick=()=>{$('#manualCard').hidden=false;$('#mDate').focus();};
$('#closeManual').onclick=()=>{$('#manualCard').hidden=true;};
for(const id of ['mStart','mEnd']) $('#'+id).addEventListener('input',()=>{const error=Core.validateOdometer($('#mStart').value,$('#mEnd').value);$('#manualDistance').textContent=error||miles(Number($('#mEnd').value)-Number($('#mStart').value))+' miles from vehicle odometer readings.';});
$('#manualForm').addEventListener('input',()=>{manualRequestId=uid();});
$('#manualForm').onsubmit=async event=>{
  event.preventDefault();const error=Core.validateOdometer($('#mStart').value,$('#mEnd').value);inlineError('#manualError',error);if(error)return;
  const body={request_id:manualRequestId,date:$('#mDate').value,start_mi:Number($('#mStart').value),end_mi:Number($('#mEnd').value),label:$('#mLabel').value,start_place:$('#mFrom').value.trim(),end_place:$('#mTo').value.trim(),notes:$('#mNotes').value.trim(),...timeData()};
  $('#mAdd').disabled=true;
  try{await api('/api/trips',body);$('#manualForm').reset();$('#mDate').value=today();manualRequestId=uid();$('#manualCard').hidden=true;$('#tripFilter').value='';await loadTrips();await refresh();notify('Trip saved. Review the record before including it in business totals.');}
  catch(err){inlineError('#manualError',err.message);}finally{$('#mAdd').disabled=false;}
};

function applyPeriod(){if($('#reportPeriod').value==='custom')return;const range=Core.reportRange($('#reportPeriod').value,today());$('#reportFrom').value=range.from;$('#reportTo').value=range.to;}
$('#reportPeriod').onchange=applyPeriod;for(const id of ['reportFrom','reportTo'])$('#'+id).onchange=()=>{$('#reportPeriod').value='custom';};
function reportQuery(){const from=$('#reportFrom').value,to=$('#reportTo').value;if(!from||!to||from>to)throw new Error('Choose a valid date range with the start before the end.');const query=timeQuery();query.set('from',from);query.set('to',to);return query;}
$('#pdfBtn').onclick=async()=>{
  const output=$('#reportOutput');$('#pdfBtn').disabled=true;output.textContent='Creating your report…';
  try{const data=await api('/api/export/pdf?'+reportQuery(),undefined,120000);output.replaceChildren();const link=el('a','button secondary full','Open PDF report');const url=new URL(data.url,location.origin);if(url.origin!==location.origin||!url.pathname.startsWith('/pdfs/'))throw new Error('The report link was not local.');link.href=url.href;link.target='_blank';link.rel='noopener';output.append(link,el('p','',`${data.trips} trips · ${miles(data.total_business_mi)} business miles`));
    const amount=data.estimated_deduction_usd;output.append(el('p','hint',amount===null||amount===undefined?'Deduction estimate unavailable for one or more trip dates.':`Estimated deduction: $${Number(amount).toFixed(2)}. This is a deduction estimate, not tax savings.`));
    if(data.downloads)output.append(el('p','hint','A copy was also saved to the phone’s Downloads.'));
    if(data.unresolved_gap_count)output.append(el('p','callout warning',`${data.unresolved_gap_count} tracking gap(s) still need review. Affected trips are excluded from business totals.`));
  }catch(error){output.textContent='Report failed: '+error.message;}finally{$('#pdfBtn').disabled=false;}
};
$('#csvBtn').onclick=async()=>{
  const output=$('#reportOutput');$('#csvBtn').disabled=true;
  try{const query=reportQuery();const response=await fetch('/api/export/csv?'+query,{cache:'no-store'});if(!response.ok){let data={};try{data=await response.json();}catch(_){}throw new Error(data.error||'CSV download failed.');}downloadBlob(await response.blob(),`Miles-by-KC-Mileage-${$('#reportFrom').value}-to-${$('#reportTo').value}.csv`);output.textContent='CSV download requested. Check your browser’s Downloads.';}
  catch(error){output.textContent=error.message;}finally{$('#csvBtn').disabled=false;}
};
$('#backupBtn').onclick=async event=>{
  event.preventDefault();const button=$('#backupBtn');button.setAttribute('aria-disabled','true');
  try{const response=await fetch('/api/backup',{cache:'no-store'});if(!response.ok)throw new Error('The local server could not create a backup.');downloadBlob(await response.blob(),'Miles-by-KC-backup-'+today()+'.db');$('#backupStatus').textContent='Backup download requested. Check the saved file in Downloads.';}
  catch(error){$('#backupStatus').textContent=error.message;}finally{button.removeAttribute('aria-disabled');}
};

function buildTimezones(){let zones;try{zones=Intl.supportedValuesOf('timeZone');}catch(_){zones=['America/Los_Angeles','America/Denver','America/Chicago','America/New_York'];}const select=$('#setTimezone');for(const name of [...new Set([detectedZone,'UTC',...zones])]){const option=el('option','',name.replaceAll('_',' '));option.value=name;select.append(option);}select.value=detectedZone;}
function fillSettings(){
  if(!state)return;
  if(!settingsDirty){$('#setDriver').value=state.driver||'';$('#setVehicle').value=state.vehicle||'';$('#setRateMode').value=state.auto_rate===false?'manual':'auto';$('#setRate').value=state.tax_rate??'';$('#setGeocode').checked=!!state.geocode_enabled;
    if(!Array.from($('#setTimezone').options).some(o=>o.value===zone())){const option=el('option','',zone());option.value=zone();$('#setTimezone').append(option);}$('#setTimezone').value=zone();}
  updateRate();$('#reportZone').textContent='Dates use '+zone().replaceAll('_',' ')+'.';
}
function updateRate(){const automatic=$('#setRateMode').value==='auto';$('#manualRateLabel').hidden=automatic;$('#setRate').required=!automatic;$('#rateHelp').textContent=automatic?(state?.current_rate==null?'Uses each trip’s date. An unknown rate is left unavailable until verified.':'Today’s official rate: $'+Number(state.current_rate).toFixed(3)+'/mi. Each trip uses the rate for its own date.'):'This custom rate overrides the date-based rate for every trip in the report.';}
$('#settingsForm').addEventListener('input',()=>{settingsDirty=true;});$('#setRateMode').onchange=updateRate;
$('#settingsForm').onsubmit=async event=>{
  event.preventDefault();inlineError('#settingsError','');const automatic=$('#setRateMode').value==='auto';const body={driver:$('#setDriver').value.trim(),vehicle:$('#setVehicle').value.trim(),timezone:$('#setTimezone').value,auto_rate:automatic,geocode_enabled:$('#setGeocode').checked};
  if(!automatic){const rate=Number($('#setRate').value);if($('#setRate').value===''||!Number.isFinite(rate)||rate<0||rate>10){inlineError('#settingsError','Enter a custom rate between $0 and $10 per mile.');return;}body.tax_rate=rate;}
  $('#saveSettings').disabled=true;
  try{await api('/api/settings',body);settingsDirty=false;await refresh();applyPeriod();notify('Settings saved.');}catch(error){inlineError('#settingsError',error.message);}finally{$('#saveSettings').disabled=false;}
};
function renderSupport(){
  let url=null;try{const candidate=new URL(state?.support_url||'');if(candidate.protocol==='https:'&&['buymeacoffee.com','www.buymeacoffee.com'].includes(candidate.hostname)&&candidate.pathname!=='/')url=candidate.href;}catch(_){}
  $('#supportCard').hidden=!url;if(url)$('#supportButton').href=url;else $('#supportButton').removeAttribute('href');
}

document.addEventListener('visibilitychange',()=>{if(document.visibilityState==='visible'){refresh();flushInBackground();updateWake();}else updateWake();});
window.addEventListener('online',()=>{refresh();flushInBackground();});
window.addEventListener('storage',event=>{if(event.key?.startsWith('uber-miles-'))renderQueue();});
window.addEventListener('beforeunload',event=>{if(emergencyPoints.length||document.querySelector('[data-dirty]')||settingsDirty){event.preventDefault();event.returnValue='';}});
try{queue=new Core.PointQueue(localStorage);queue.migrate();}catch(error){storageError=error.message;}
try{const saved=Number(localStorage.getItem('uber-miles-last-deleted'));if(Number.isSafeInteger(saved)&&saved>0){lastDeletedId=saved;$('#undoDelete').hidden=false;}}catch(_){}
buildTimezones();$('#mDate').value=Core.localDate();applyPeriod();
$('#todayLabel').textContent=new Intl.DateTimeFormat([],{weekday:'long',month:'short',day:'numeric'}).format(new Date()).toUpperCase();
showPanel(location.hash.slice(1)||'track',false);refresh().then(()=>{applyPeriod();$('#mDate').value=today();flushInBackground();});
if('serviceWorker'in navigator)navigator.serviceWorker.register('/sw.js').catch(()=>notify('Offline page caching is unavailable. Keep the local server running.',true));
setInterval(()=>{refresh();flushInBackground();},10000);
setInterval(render,5000);
