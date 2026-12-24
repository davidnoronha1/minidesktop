// The service worker of the installed web apps. The build writes {cache, assets} into the constant
// below; the cache name is "<app>-<hash of the contents>".
// Every asset is precached at install; fetches are answered from the cache only, so the
// installed app runs offline with no server. The page that is not cached is an error on purpose.
const MANIFEST = __MANIFEST__;
const PREFIX = MANIFEST.cache.slice(0, MANIFEST.cache.lastIndexOf("-") + 1);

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
        Promise.all(names.filter((n) => n.startsWith(PREFIX) && n !== MANIFEST.cache).map((n) => caches.delete(n)))
      )
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== "GET" || url.origin !== self.location.origin) return;
  // Both viewer URLs and the installed app use the same cached entry page.
  const path = event.request.mode === "navigate" && url.pathname === "/" + PREFIX.slice(0, -1)
    ? "/" : url.pathname;
  event.respondWith(
    caches.open(MANIFEST.cache).then((cache) =>
      cache.match(path).then((hit) => hit || fetch(event.request))
    )
  );
});
