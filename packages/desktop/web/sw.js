// The web app's service worker. Two jobs:
//
// - It answers the browser's player for what the app has to fetch for it
//   (lib/web/stream_host.dart): a request for /stream/<n>/… goes to the page
//   that serves it, which sends the answer's head and then a chunk each time
//   the player has room for one.
// - It keeps the app for when there's no network. A deployed build's files
//   have addresses named after what is in them (BUILD below, written in by
//   the deploy, tool/web.ts): fetched once at install, unless a build before
//   had them, and served from here after; index.html comes from the network
//   when there is one, so a new build shows on the next visit, and from here
//   when there isn't.
'use strict';

// {id, folder: '/b/<hash>/', entrypoints: ['/main.dart.<hash>.wasm', …],
// files: ['/main.dart.<hash>.wasm', '/b/<hash>/canvaskit/skwasm.wasm', …]}:
// the build, its folder, Flutter's entrypoints beside index.html, and what of
// them to fetch ahead. Null for a build straight out of `flutter build web`,
// which keeps nothing.
const BUILD = /*BUILD*/null/*BUILD*/;
const CACHE = BUILD && 'listenjar/' + BUILD.id;

self.addEventListener('install', event => {
  self.skipWaiting();
  if (BUILD) event.waitUntil((async () => {
    const cache = await caches.open(CACHE);
    await cache.add('/');
    // Past the browser's own cache, which may hold the fallback page (real()).
    // One missing fails the install, and the next visit tries again.
    await Promise.all(BUILD.files.map(async file => {
      // The same address is the same file: one a build before kept moves over.
      const had = await caches.match(file);
      if (had) return cache.put(file, had);
      const response = await fetch(file, {cache: 'reload'});
      if (!real(response)) throw new Error(`${file} isn't here yet`);
      await cache.put(file, response);
    }));
  })());
});

self.addEventListener('activate', event => event.waitUntil((async () => {
  for (const name of await caches.keys()) {
    if (name.startsWith('listenjar/') && name !== CACHE) await caches.delete(name);
  }
  await self.clients.claim();
})()));

self.addEventListener('fetch', event => {
  const url = new URL(event.request.url);
  if (url.origin !== self.location.origin) return;
  if (url.pathname.startsWith('/stream/')) return event.respondWith(stream(event, url));
  if (!BUILD || event.request.method !== 'GET') return;
  if (event.request.mode === 'navigate') {
    event.respondWith(fetch(event.request).catch(() => caches.match('/', {cacheName: CACHE})));
  } else if (url.pathname.startsWith(BUILD.folder) || BUILD.entrypoints.includes(url.pathname)) {
    event.respondWith(kept(event.request));
  }
});

// A file of the build: from here, or fetched once and kept. Its address never
// means anything else.
async function kept(request) {
  const cache = await caches.open(CACHE);
  const have = await cache.match(request);
  if (have) return have;
  let response = await fetch(request);
  if (!real(response)) response = await fetch(request, {cache: 'reload'});
  if (real(response)) await cache.put(request, response.clone());
  return response;
}

// The build's files hold no page: a page for one is the site's fallback, from
// an edge that doesn't have the file yet while a deploy spreads, kept by a
// browser that asked then.
function real(response) {
  return response.ok && !(response.headers.get('content-type') || '').startsWith('text/html');
}

async function stream(event, url) {
  const page = (event.clientId && await self.clients.get(event.clientId)) || (await self.clients.matchAll({type: 'window'}))[0];
  if (!page) return new Response(null, {status: 503});
  const {port1: port, port2} = new MessageChannel();
  let body;
  let pulling;
  let closed = false;
  function settle() {
    const done = pulling;
    pulling = null;
    done?.();
  }
  const chunks = new ReadableStream({
    start(controller) { body = controller; },
    pull() {
      port.postMessage({type: 'pull'});
      return new Promise(resolve => { pulling = resolve; });
    },
    cancel() {
      closed = true;
      settle();
      port.postMessage({type: 'cancel'});
      port.close();
    },
  }, {highWaterMark: 1});
  const head = new Promise(resolve => {
    port.onmessage = ({data}) => {
      switch (data.type) {
        case 'head':
          resolve(new Response(data.body ? chunks : null, {status: data.status, headers: data.headers}));
          if (!data.body) port.close();
          break;
        case 'chunk':
          if (closed) return;
          body.enqueue(new Uint8Array(data.bytes));
          settle();
          break;
        case 'done':
          if (closed) return;
          closed = true;
          settle();
          body.close();
          port.close();
          break;
        case 'error':
          if (closed) return;
          closed = true;
          settle();
          body.error(new Error(data.message));
          port.close();
          break;
      }
    };
  });
  page.postMessage({type: 'stream', path: url.pathname, method: event.request.method, range: event.request.headers.get('range')}, [port2]);
  return head;
}
