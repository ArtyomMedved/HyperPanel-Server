'use strict'

const offlinePage = `<!doctype html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="dark"><title>HyperPanel · Нет связи</title></head>
<body><main><h1>Нет связи с сервером</h1>
<p>Проверь подключение Tailscale и обнови страницу.</p><a href="/">Открыть HyperPanel</a></main></body></html>`

self.addEventListener('install', event => event.waitUntil(self.skipWaiting()))
self.addEventListener('activate', event => event.waitUntil(self.clients.claim()))
self.addEventListener('fetch', event => {
  const {request} = event
  if (request.method !== 'GET' || request.mode !== 'navigate' || new URL(request.url).origin !== self.location.origin) return
  event.respondWith(fetch(request).catch(() => new Response(offlinePage, {
    status:503,
    headers:{'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store','Content-Security-Policy':"default-src 'none'; base-uri 'none'"}
  })))
})
