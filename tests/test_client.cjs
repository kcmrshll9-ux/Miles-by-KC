const test = require('node:test');
const assert = require('node:assert/strict');
const {PointQueue, localDate, dateInZone, reportRange, validateOdometer, pointFromPosition, correctionFields} = require('../static/mileage-core.js');
class Storage {
  constructor() { this.data = new Map(); }
  get length() { return this.data.size; }
  key(i) { return [...this.data.keys()][i] ?? null; }
  getItem(k) { return this.data.get(k) ?? null; }
  setItem(k, v) { this.data.set(k, v); }
  removeItem(k) { this.data.delete(k); }
}
const point = (id, ts) => ({point_id: id, ts, lat: 36, lon: -119, acc: 4, speed: 10});
test('GPS capture time is kept instead of the send time', () => {
  const fix = pointFromPosition({timestamp: 1735660800123, coords: {latitude: 36, longitude: -119, accuracy: 5, speed: null}}, 'fix');
  assert.equal(fix.ts, 1735660800.123);
  assert.equal(fix.speed, null);
});
test('invalid GPS capture time is not invented', () => {
  assert.throws(() => pointFromPosition({timestamp: NaN, coords: {}}, 'fix'), /capture time/);
});
test('queue drains oldest first and includes arrivals during an in-flight send', async () => {
  const q = new PointQueue(new Storage()); q.add(point('b', 200)); q.add(point('a', 100));
  const sent = [];
  await q.flush(async p => { sent.push(p.point_id); if (p.point_id === 'a') q.add(point('c', 300)); });
  assert.deepEqual(sent, ['a', 'b', 'c']); assert.equal(q.records().length, 0);
});
test('concurrent flushes share one flight, no duplicate sending', async () => {
  const q = new PointQueue(new Storage()); q.add(point('a', 100));
  let release; const wait = new Promise(r => { release = r; }); let count = 0;
  const send = async () => { count++; await wait; };
  const first = q.flush(send); const second = q.flush(send); assert.equal(first, second);
  release(); await first; assert.equal(count, 1);
});
test('network failure preserves the original ID and timestamp for retry', async () => {
  const q = new PointQueue(new Storage()); q.add(point('a', 100));
  await assert.rejects(q.flush(async () => { throw new Error('offline'); }), /offline/);
  assert.equal(q.records()[0].point.ts, 100); assert.equal(q.records()[0].point.point_id, 'a');
  await q.flush(async () => {}); assert.equal(q.records().length, 0);
});
test('rejected fixes are retained for review without blocking valid later fixes', async () => {
  const q = new PointQueue(new Storage()); q.add(point('old', 100)); q.add(point('new', 200));
  await q.flush(async p => { if (p.point_id === 'old') { const e = new Error('Old capture time'); e.permanent = true; throw e; } });
  assert.equal(q.records().length, 1); assert.equal(q.records()[0].point.point_id, 'old');
  assert.match(q.records()[0].review_error, /Old/);
});
test('storage quota errors are visible and do not delete existing fixes', () => {
  const s = new Storage(); const q = new PointQueue(s); q.add(point('a', 100));
  s.setItem = () => { throw new Error('quota'); };
  assert.throws(() => q.add(point('b', 200)), /quota/); assert.equal(q.records().length, 1);
});
test('old array queue migration retains >4 hour old fixes and stable IDs', () => {
  const s = new Storage(); s.setItem('uber-miles-queue', JSON.stringify([point('old', 1)]));
  const q = new PointQueue(s); q.migrate(); q.migrate();
  assert.equal(q.records().length, 1); assert.equal(q.records()[0].point.ts, 1); assert.equal(s.getItem('uber-miles-queue'), null);
});
test('unreadable old queue is preserved instead of erased', () => {
  const s = new Storage(); s.setItem('uber-miles-queue', '{broken');
  assert.throws(() => new PointQueue(s).migrate(), /kept/); assert.equal(s.getItem('uber-miles-queue'), '{broken');
});
test('local date does not use UTC and timezone date crosses midnight correctly', () => {
  assert.equal(localDate(new Date(2026, 10, 14, 23, 30)), '2026-11-14');
  assert.equal(dateInZone(new Date('2026-11-15T06:30:00Z'), 'America/Los_Angeles'), '2026-11-14');
});
test('report month/year ranges handle January rollover and leap February', () => {
  assert.deepEqual(reportRange('lastmonth', '2026-01-14'), {from:'2025-12-01', to:'2025-12-31'});
  assert.deepEqual(reportRange('lastmonth', '2024-03-05'), {from:'2024-02-01', to:'2024-02-29'});
  assert.deepEqual(reportRange('lastyear', '2026-11-14'), {from:'2025-01-01', to:'2025-12-31'});
});
test('manual readings reject blank, negative, nonfinite, and reversed values', () => {
  for (const readings of [['', '10'], [-1, 10], [0, Infinity], [10, 9]]) assert.ok(validateOdometer(...readings));
  assert.equal(validateOdometer('100.1', '120.3'), '');
});
test('zero-mile corrections are sent when no previous correction exists', () => {
  assert.deepEqual(correctionFields('0','GPS drift while parked',null,''), {correction_miles:0,correction_reason:'GPS drift while parked'});
});
test('correction reason-only changes are preserved and clearing explicitly resets', () => {
  assert.deepEqual(correctionFields('12','Dashboard readings verified',12,'Old reason'), {correction_miles:12,correction_reason:'Dashboard readings verified'});
  assert.deepEqual(correctionFields('','Original GPS distance verified',12,'Old reason'), {correction_miles:null,correction_reason:'Original GPS distance verified'});
  assert.deepEqual(correctionFields('','',null,''), {});
  assert.throws(()=>correctionFields('','',12,'Old reason'), /reason/);
});
