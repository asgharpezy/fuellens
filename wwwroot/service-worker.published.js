self.importScripts('./service-worker-assets.js');
const base = new URL(self.registration.scope);
const prefix = 'fuellens-' + base.pathname + '-';
const cacheName = prefix + self.assetsManifest.version;
const lazyOcr = /\/js\/vendor\/(eng[.]traineddata[.]gz|tesseract[.]min[.]js|tesseract-core-lstm[.]wasm[.]js|worker[.]min[.]js)$/;
const shell = new URL('index.html', base);
const assets = new Map(self.assetsManifest.assets
    .filter(asset => !/^(service-worker\.js|404\.html|appsettings\.Development\.json)$/.test(asset.url))
    .map(asset => [new URL(asset.url, base).href, asset.hash]));

self.addEventListener('install', event => event.waitUntil((async () => {
    const cache = await caches.open(cacheName);
    await cache.addAll([...assets].filter(([url]) => !lazyOcr.test(url)).map(([url, integrity]) => new Request(url, { integrity, cache: 'reload' })));
})()));
self.addEventListener('activate', event => event.waitUntil((async () => {
    await Promise.all((await caches.keys()).filter(key => key.startsWith(prefix) && key !== cacheName).map(key => caches.delete(key)));
    await self.clients.claim();
})()));
self.addEventListener('message', event => {
    if (event.data === 'activate') self.skipWaiting();
});
self.addEventListener('fetch', event => {
    const url = new URL(event.request.url);
    if (event.request.method !== 'GET' || url.origin !== base.origin || !url.pathname.startsWith(base.pathname)) return;
    if (event.request.mode === 'navigate') {
        event.respondWith(caches.open(cacheName).then(cache => cache.match(shell)).then(response => response || fetch(event.request)));
    } else if (assets.has(url.href)) {
        event.respondWith((async () => {
            const cache = await caches.open(cacheName);
            const cached = await cache.match(event.request);
            if (cached) return cached;
            const response = await fetch(new Request(event.request, { integrity: assets.get(url.href) }));
            if (response.ok && lazyOcr.test(url.href)) await cache.put(event.request, response.clone());
            return response;
        })());
    }
});
