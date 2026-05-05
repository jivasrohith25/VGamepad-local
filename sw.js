self.addEventListener("install", (event) => {
  self.skipWaiting();
});

self.addEventListener("activate", (event) => {
  event.waitUntil(self.clients.claim());
});

self.addEventListener("fetch", (event) => {
  // Let the browser do its default thing
  // In a robust PWA, we would cache controller.html here for full offline P2P capability.
  return;
});
