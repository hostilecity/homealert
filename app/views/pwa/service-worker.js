// HomeAlert Service Worker
// Handles Web Push delivery and notification click-through.

self.addEventListener("install", (event) => {
  self.skipWaiting()
})

self.addEventListener("activate", (event) => {
  event.waitUntil(self.clients.claim())
})

self.addEventListener("push", (event) => {
  let title = "HomeAlert"
  let body  = "New event received"
  let path  = "/"
  let image = null

  try {
    const data = event.data ? event.data.json() : {}
    title = data.title || title
    body  = data.body  || body
    path  = data.path  || path
    image = data.image || null
  } catch (e) {
    // fall through with defaults
  }

  const options = {
    body:  body,
    icon:  "/logo.png",
    badge: "/logo.png",
    data:  { path: path }
  }

  // Not all platforms render the `image` option (notably iOS Safari as of
  // writing), but it degrades gracefully to a text-only notification.
  if (image) options.image = image

  event.waitUntil(
    self.registration.showNotification(title, options)
  )
})

self.addEventListener("notificationclick", (event) => {
  event.notification.close()

  const path = event.notification.data?.path || "/"

  // Reuse an open HomeAlert window, sending it to the event's page; open one
  // only when the app isn't running. iOS Home Screen apps don't always deliver
  // notificationclick (WebKit bugs 268797, 263687), so there the tap may just
  // bring the app forward.
  event.waitUntil((async () => {
    const clientList = await clients.matchAll({ type: "window", includeUncontrolled: true })
    const target     = new URL(path, self.location.origin).href

    for (const client of clientList) {
      if (!("focus" in client)) continue
      if (client.url === target) return client.focus()
      if ("navigate" in client) {
        try {
          // Focus first: permission to focus a window can lapse after an await.
          await client.focus()
          return await client.navigate(target)
        } catch {
          // Not navigable (e.g. not controlled yet) — fall through to openWindow.
        }
      }
    }
    if (clients.openWindow) return clients.openWindow(target)
  })())
})
