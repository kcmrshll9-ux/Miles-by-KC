/* Pure client helpers. Also loaded by the dependency-free Node regression tests. */
(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.MileageCore = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';
  const PREFIX = 'uber-miles-fix-v2:';
  const LEGACY_KEY = 'uber-miles-queue';
  function localDate(date = new Date()) {
    return [date.getFullYear(), String(date.getMonth() + 1).padStart(2, '0'), String(date.getDate()).padStart(2, '0')].join('-');
  }
  function dateInZone(date, zone) {
    const parts = new Intl.DateTimeFormat('en-CA', {timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit'}).formatToParts(date);
    const read = type => parts.find(p => p.type === type).value;
    return `${read('year')}-${read('month')}-${read('day')}`;
  }
  function reportRange(period, today) {
    const [year, month] = today.split('-').map(Number);
    const date = (y, m, d) => localDate(new Date(y, m - 1, d, 12));
    if (period === 'year') return {from: `${year}-01-01`, to: today};
    if (period === 'lastyear') return {from: `${year - 1}-01-01`, to: `${year - 1}-12-31`};
    if (period === 'lastmonth') return {from: date(year, month - 1, 1), to: date(year, month, 0)};
    return {from: date(year, month, 1), to: today};
  }
  function validateOdometer(start, end) {
    if (start === '' || end === '' || !Number.isFinite(Number(start)) || !Number.isFinite(Number(end))) return 'Enter both vehicle odometer readings.';
    if (Number(start) < 0 || Number(end) < 0) return 'Odometer readings cannot be negative.';
    if (Number(end) < Number(start)) return 'The ending odometer must be at least the starting reading.';
    return '';
  }
  function pointFromPosition(position, id) {
    const c = position.coords;
    const ts = Number(position.timestamp) / 1000;
    if (!Number.isFinite(ts) || ts <= 0) throw new Error('GPS returned an invalid capture time. Retry GPS.');
    if (!Number.isFinite(c.latitude) || c.latitude < -90 || c.latitude > 90 || !Number.isFinite(c.longitude) || c.longitude < -180 || c.longitude > 180) throw new Error('GPS returned an invalid position. Retry GPS.');
    return {point_id: id, ts, lat: c.latitude, lon: c.longitude, acc: Number.isFinite(c.accuracy) ? c.accuracy : null,
      speed: Number.isFinite(c.speed) && c.speed >= 0 ? c.speed : null};
  }
  function correctionFields(value, reason, originalMiles, originalReason) {
    const hadCorrection = originalMiles !== null && originalMiles !== undefined;
    const text = String(reason || '').trim();
    if (value === '' && !hadCorrection) return {};
    const changed = value === '' || !hadCorrection || Number(value) !== Number(originalMiles) || text !== (originalReason || '');
    if (!changed) return {};
    if (value !== '' && (!Number.isFinite(Number(value)) || Number(value) < 0 || Number(value) > 5000)) throw new Error('Enter a corrected total between 0 and 5,000 miles.');
    if (text.length < 3) throw new Error('Explain the source or reason for changing this trip’s mileage.');
    return {correction_miles:value === '' ? null : Number(value), correction_reason:text};
  }
  class PointQueue {
    constructor(storage) { this.storage = storage; this.flushing = null; }
    // Each fix has its own key: acknowledging an old fix cannot overwrite a new one.
    add(point) {
      if (!point.point_id) throw new Error('A buffered GPS fix needs an ID.');
      const key = PREFIX + point.point_id;
      if (this.storage.getItem(key) === null) this.storage.setItem(key, JSON.stringify({point, queued_at: Date.now()}));
    }
    migrate() {
      const raw = this.storage.getItem(LEGACY_KEY);
      if (raw === null) return;
      let old;
      try { old = JSON.parse(raw); } catch (_) { throw new Error('An older GPS queue could not be read. It has been kept for recovery.'); }
      if (!Array.isArray(old)) throw new Error('An older GPS queue could not be read. It has been kept for recovery.');
      old.forEach((p, i) => this.add({...p, point_id: p.point_id || `legacy-${p.ts}-${i}`}));
      // Remove only after every write succeeded; interrupted migration is idempotent.
      this.storage.removeItem(LEGACY_KEY);
    }
    records() {
      const keys = [];
      for (let i = 0; i < this.storage.length; i++) {
        const key = this.storage.key(i);
        if (key && key.startsWith(PREFIX)) keys.push(key);
      }
      return keys.map(key => {
        const raw = this.storage.getItem(key);
        try {
          const record = JSON.parse(raw);
          if (!record || !record.point || !Number.isFinite(record.point.ts)) throw new Error();
          return {...record, key};
        } catch (_) { return {key, raw, review_error: 'Unreadable buffered fix; preserved for recovery.'}; }
      }).sort((a, b) => (a.point?.ts || 0) - (b.point?.ts || 0) || a.key.localeCompare(b.key));
    }
    markReview(record, error) {
      const stored = JSON.parse(this.storage.getItem(record.key));
      stored.review_error = String(error);
      this.storage.setItem(record.key, JSON.stringify(stored));
    }
    flush(send) {
      if (this.flushing) return this.flushing;
      this.flushing = (async () => {
        let sent = 0;
        for (;;) {
          const next = this.records().find(r => !r.review_error);
          if (!next) return sent;
          try {
            const result = await send(next.point);
            if (result?.review_error) this.markReview(next, result.review_error);
            else this.storage.removeItem(next.key);
            sent++;
          } catch (error) {
            if (error.permanent) { this.markReview(next, error.message); continue; }
            throw error;
          }
        }
      })().finally(() => { this.flushing = null; });
      return this.flushing;
    }
    snapshot() {
      return {format: 'uber-miles-buffered-fixes-v2', exported_at: new Date().toISOString(), fixes: this.records(),
        legacy_queue: this.storage.getItem(LEGACY_KEY)};
    }
  }
  return {PointQueue, localDate, dateInZone, reportRange, validateOdometer, pointFromPosition, correctionFields};
});
