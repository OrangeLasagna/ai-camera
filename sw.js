// Offline cache: app shell, vendored MediaPipe and the two models.
const VERSION = 'alpha-v1';
const SHELL = [
  './', './index.html', './styles.css', './manifest.webmanifest',
  './js/app.js', './js/gl.js', './js/filters.js', './js/vision.js', './js/coach.js', './js/gallery.js',
  './vendor/mediapipe/vision_bundle.mjs',
  './icons/icon-180.png', './icons/icon-192.png', './icons/icon-512.png',
];

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(VERSION).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (e) => {
  e.waitUntil(caches.keys().then((ks) => Promise.all(ks.filter((k) => k !== VERSION).map((k) => caches.delete(k)))).then(() => self.clients.claim()));
});

self.addEventListener('fetch', (e) => {
  const url = new URL(e.request.url);
  if (url.hostname === 'odml.pa.googleapis.com') { e.respondWith(new Response(null, { status: 204 })); return; } // no telemetry
  if (e.request.method !== 'GET') return;
  if (url.hostname === 'api.anthropic.com') return; // never cache API calls
  const isModel = url.hostname === 'storage.googleapis.com' || url.pathname.includes('/vendor/');
  const isShell = url.origin === location.origin && !isModel;
  if (isModel) {
    // cache-first: big, versioned files
    e.respondWith(caches.open(VERSION).then(async (c) => {
      const hit = await c.match(e.request);
      if (hit) return hit;
      const res = await fetch(e.request);
      if (res.ok) c.put(e.request, res.clone());
      return res;
    }));
  } else if (isShell) {
    // network-first so updates arrive; fall back to cache offline
    e.respondWith(fetch(e.request).then((res) => {
      if (res.ok) caches.open(VERSION).then((c) => c.put(e.request, res.clone()));
      return res;
    }).catch(() => caches.match(e.request).then((r) => r || caches.match('./index.html'))));
  }
});
