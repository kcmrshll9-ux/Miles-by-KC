// Cache only this app's public static shell. Private records, backups, reports,
// all POST requests, and external support pages never enter this cache.
// Keep the compatibility namespace while advancing the public-brand shell.
const CACHE = 'uber-miles-shell-v3';
const SHELL = ['/', '/index.html', '/static/app.js', '/static/mileage-core.js',
  '/static/style.css', '/static/icon.svg', '/manifest.json', '/privacy.html',
  '/static/icons/icon-192.png', '/static/icons/icon-512.png', '/static/icons/icon-maskable-512.png'];
self.addEventListener('install', event => {
  event.waitUntil(caches.open(CACHE).then(cache => cache.addAll(SHELL)));
  // No skipWaiting: do not replace the page's worker in the middle of a shift.
});
self.addEventListener('activate', event => {
  event.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(key =>
    key.startsWith('uber-miles-') && key !== CACHE).map(key => caches.delete(key)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', event => {
  const url = new URL(event.request.url);
  if (event.request.method !== 'GET' || url.origin !== self.location.origin ||
      url.search || !SHELL.includes(url.pathname)) return;
  event.respondWith(fetch(event.request).then(response => {
    if (response.ok && response.type === 'basic') {
      const copy = response.clone();
      event.waitUntil(caches.open(CACHE).then(cache => cache.put(event.request, copy)));
    }
    return response;
  }).catch(async () => (await caches.match(event.request)) || new Response('The local server is offline. Reopen Hermes to restart it.', {status:503, headers:{'Content-Type':'text/plain'}})));
});
