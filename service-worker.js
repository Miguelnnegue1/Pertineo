"use strict";

const GROUP_ID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

self.addEventListener("push", event => {
  let payload = {};
  if (event.data) {
    try {
      payload = event.data.json();
    } catch {
      payload = {};
    }
  }
  const groupId = payload && GROUP_ID_PATTERN.test(payload.groupId) ? payload.groupId : "";
  event.waitUntil(self.registration.showNotification("Pertineo", {
    body: "Tienes un mensaje nuevo en uno de tus grupos.",
    icon: "/pertineo-logo.png",
    badge: "/pertineo-logo.png",
    tag: groupId ? `group-${groupId}` : "pertineo-message",
    data: { groupId }
  }));
});

self.addEventListener("notificationclick", event => {
  event.notification.close();
  const groupId = event.notification.data && GROUP_ID_PATTERN.test(event.notification.data.groupId)
    ? event.notification.data.groupId
    : "";
  const target = new URL(groupId ? `/?group=${encodeURIComponent(groupId)}` : "/", self.location.origin);
  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
    for (const client of windows) {
      if (new URL(client.url).origin !== self.location.origin) continue;
      if (client.url !== target.href) await client.navigate(target.href);
      return client.focus();
    }
    return self.clients.openWindow(target.href);
  })());
});
