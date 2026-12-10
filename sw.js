// صالون أبو يوسف - Service Worker (الشبكة أولًا عشان التحديثات تظهر فورًا)
const V = "salon-v283";
const SHELL = ["/", "/catalog", "/staff", "/admin", "/config.js", "/src/ui/base.css", "/src/ui/theme.css", "/src/ui/wow.css", "/src/ui/customer-mint.css", "/src/core/state.js", "/src/core/offline.js", "/src/core/views.js", "/src/core/nav.js", "/src/ui/icons.js", "/src/ui/theme.js", "/src/ui/util.js", "/src/ui/datefilter.js", "/src/ui/details.js", "/src/ui/dialogs.js", "/src/ui/search.js", "/src/ui/whatsapp.js", "/src/ui/global.js", "/src/core/shell.js", "/src/core/pwa.js", "/src/core/push.js", "/src/features/auth/auth.js", "/src/ui/bundles-ui.js", "/src/features/customer/customer.js", "/src/features/customer/premium.js", "/src/features/customer/mascot.js", "/src/features/customer/wow.js", "/src/features/customer/details.js", "/src/features/floor/pos.js", "/src/features/floor/discounts.js", "/src/features/floor/appts.js", "/src/features/home/home.js", "/src/features/customers/customers.js", "/src/features/customers/merge.js", "/src/features/customers/reminders.js", "/src/features/customers/loyalty.js", "/src/features/customers/redeem_requests.js", "/src/features/team/staff.js", "/src/features/team/notices.js", "/src/features/team/looks.js", "/src/features/customer/stylepick.js", "/src/features/team/attendance.js", "/src/features/team/announcements.js", "/src/features/team/leaderboard.js", "/src/features/team/settlement.js", "/src/features/team/payroll.js", "/src/features/team/targets.js", "/src/features/money/cash.js", "/src/features/money/closewiz.js", "/src/features/money/finance.js", "/src/features/money/export.js", "/src/features/money/export_template.js", "/src/features/money/kpi.js", "/src/features/money/invoices.js", "/src/features/money/backfill.js", "/src/features/money/reports.js", "/src/features/catalog/services.js", "/src/features/catalog/stock.js", "/src/features/catalog/materials.js", "/src/features/catalog/items.js", "/src/features/catalog/companies.js", "/src/features/customers/fixed.js", "/src/features/cafe/cafe.js", "/src/features/control/permissions.js", "/src/features/control/settings.js", "/src/features/control/rules.js", "/src/features/control/audit.js", "/src/features/control/approvals.js", "/src/features/customer/nextvisit.js", "/src/features/customers/retention.js", "/src/features/control/autopilot.js", "/src/features/team/hr.js", "/src/features/money/dayreport.js", "/src/features/money/svcprofit.js", "/src/features/money/appkpi.js", "/src/features/money/debts.js", "/src/features/customer/wheel.js", "/src/features/customer/editsv.js", "/src/features/team/challenge-run.js", "/src/features/team/challenge.js", "/src/features/team/staff-wheel.js", "/src/features/team/tasks-admin.js", "/src/features/money/setaside.js", "/src/features/floor/pos-member.js", "/src/features/money/members.js", "/src/features/money/gift.js", "/src/features/money/store-staff.js", "/src/features/customer/member.js", "/src/features/customer/gift.js", "/src/features/customer/store.js", "/src/features/customer/offbook.js", "/src/main.js", "/icon-192.png", "/manifest.webmanifest", "/manifest-staff.webmanifest", "/manifest-admin.webmanifest"];
self.addEventListener("install", e => {
  e.waitUntil(caches.open(V).then(c => Promise.all(SHELL.map(u => c.add(u).catch(() => {})))).then(() => self.skipWaiting()));
});
self.addEventListener("activate", e => {
  e.waitUntil(caches.keys().then(k => Promise.all(k.filter(x => x !== V).map(x => caches.delete(x)))).then(() => clients.claim()));
});
self.addEventListener("fetch", e => {
  const r = e.request, u = new URL(r.url);
  if (r.method !== "GET") return;
  const cdn = u.hostname === "cdn.jsdelivr.net" || u.hostname === "fonts.googleapis.com" || u.hostname === "fonts.gstatic.com";
  if (u.origin !== location.origin && !cdn) return; // طلبات سوبابيز تروح للشبكة مباشرة ومبتتخزنش
  if (cdn) { // مكتبات وخطوط: الكاش أولًا
    e.respondWith(caches.match(r).then(m => m || fetch(r).then(res => { const cp = res.clone(); caches.open(V).then(c => c.put(r, cp)); return res; })));
    return;
  }
  e.respondWith(fetch(r).then(res => {
    if (res.ok && !res.redirected) { const cp = res.clone(); caches.open(V).then(c => c.put(r, cp)); }
    return res;
  }).catch(() => caches.match(r).then(m => m || caches.match(r.mode === "navigate" ? (u.pathname.startsWith("/admin") ? "/admin" : u.pathname.startsWith("/staff") ? "/staff" : "/") : r))));
});

// ===== الإشعارات (Web Push): بتظهر وتصدّر صوت حتى لو التطبيق مقفول =====
self.addEventListener("push", e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { title: "صالون أبو يوسف", body: e.data ? e.data.text() : "" }; }
  const ios = /iphone|ipad|ipod/i.test(self.navigator.userAgent);
  e.waitUntil((async () => {
    const cs = await clients.matchAll({ type: "window", includeUncontrolled: true });
    const live = cs.find(c => c.focused && c.visibilityState === "visible");
    if (live) live.postMessage({ type: "push", title: d.title, body: d.body, tab: d.tab, urgent: !!d.urgent }); // التطبيق مفتوح قدامه: الصوت والتنبيه جوه التطبيق
    if (live && !ios) return; // آيفون لازم يظهر إشعار مع كل push وإلا بيسحب الإذن
    await self.registration.showNotification(d.title || "صالون أبو يوسف", {
      body: d.body || "", icon: "/icon-192.png", badge: "/icon-192.png", tag: d.tag || undefined, renotify: !!d.tag,
      dir: "rtl", lang: "ar", silent: false, requireInteraction: !!d.urgent,
      vibrate: d.urgent ? [250, 120, 250, 120, 400] : [200, 100, 200],
      data: { url: d.url || "/", tab: d.tab || "" }
    });
    try { const n = await self.registration.getNotifications(); if (self.navigator.setAppBadge) await self.navigator.setAppBadge(n.length); } catch (_) {}
  })());
});
self.addEventListener("notificationclick", e => {
  e.notification.close();
  const { url = "/", tab = "" } = e.notification.data || {};
  e.waitUntil((async () => {
    const target = new URL(url, self.location.origin);
    const root = p => p.startsWith("/admin") ? "/admin" : p.startsWith("/staff") ? "/staff" : "/";
    const cs = await clients.matchAll({ type: "window", includeUncontrolled: true });
    const same = cs.find(c => { const u = new URL(c.url); return !/^\/(book|qr)/.test(u.pathname) && root(u.pathname) === root(target.pathname); });
    try { const n = await self.registration.getNotifications(); if (self.navigator.setAppBadge) { n.length ? await self.navigator.setAppBadge(n.length) : await self.navigator.clearAppBadge(); } } catch (_) {}
    if (same) { await same.focus(); same.postMessage({ type: "goto", tab }); return; }
    await clients.openWindow(target.href);
  })());
});
