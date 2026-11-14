// Uber Miles service worker: network-first for the UI shell (always fresh),
// never caches API/PDF traffic. Enables Chrome "Install app".
const SHELL = ['/', '/static/app.js', '/static/style.css', '/static/icon.svg',
  '/manifest.json', '/static/icons/icon-192.png', '/static/icons/icon-512.png',
  '/static/icons/icon-maskable-512.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open('uber-miles-v1').then(c => c.addAll(SHELL)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (url.pathname.startsWith('/api/') || url.pathname.startsWith('/pdfs/')) return;
  e.respondWith(
    fetch(e.request).then(res => {
      const copy = res.clone();
      caches.open('uber-miles-v1').then(c => c.put(e.request, copy));
      return res;
    }).catch(() => caches.match(e.request))
  );
});
