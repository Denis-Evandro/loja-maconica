// Service Worker do Mestre Virtual
// Estratégia: network-first para navegação — o site continua atualizando
// automaticamente a cada publicação; o cache só entra como fallback offline.
const CACHE = 'mv-shell-v1';

self.addEventListener('install', () => { self.skipWaiting(); });

self.addEventListener('activate', (e) => {
  e.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k)));
    await self.clients.claim();
  })());
});

self.addEventListener('fetch', (e) => {
  if (e.request.mode !== 'navigate') return;
  e.respondWith((async () => {
    try {
      const resp = await fetch(e.request);
      const cache = await caches.open(CACHE);
      cache.put(e.request, resp.clone());
      return resp;
    } catch (_) {
      const cached = await caches.match(e.request);
      return cached || Response.error();
    }
  })());
});
