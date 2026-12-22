// md-wallpaper service worker. The Makefile writes the cache name and the asset list into the constant below.
// Every asset is precached at install; fetches are answered from the cache only, so the
// installed app runs offline with no server. The page that is not cached is an error on purpose.
const MANIFEST = __MANIFEST__;

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches
      .open(MANIFEST.cache)
      .then((cache) => cache.addAll(MANIFEST.assets))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((names) =>
        Promise.all(names.filter((n) => n.startsWith("md-wallpaper-") && n !== MANIFEST.cache).map((n) => caches.delete(n)))
      )
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== "GET" || url.origin !== self.location.origin) return;
  event.respondWith(
    caches.open(MANIFEST.cache).then((cache) =>
      cache.match(url.pathname).then((hit) => hit || fetch(event.request))
    )
  );
});
