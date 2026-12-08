// بوت حجز الواتساب — منطق المحادثة (من غير ذكاء اصطناعي، من غير تخزين حالة على السيرفر).
// حالة المحادثة كلها جوه ids الأزرار والقوايم (S=خدمات, d=يوم, p=فترة, b=حلاق, t=تذكرة)، فمفيش DB للجلسات.
// الحجز بيتم بنفس الدالة اللي صفحة /book بتناديها (public_book_v2) بالمفتاح العام.
"use strict";

const PERIODS = [["m", "morning", "الصبح", "6ص–12ظ", 12], ["a", "afternoon", "العصر", "12–5م", 17], ["e", "evening", "المساء", "5م–12", 24], ["n", "night", "بعد منتصف الليل", "12–6ص", 6]];
const PCODE = Object.fromEntries(PERIODS.map(p => [p[0], p]));
const PBYNAME = Object.fromEntries(PERIODS.map(p => [p[1], p]));
const SEC_ORDER = ["الشعر", "الدقن", "الصبغات", "التصفيف", "العناية", "إضافات"];
const SEC_ICON = { "الشعر": "✂️", "الدقن": "🧔", "الصبغات": "🎨", "التصفيف": "💇", "العناية": "🧖", "إضافات": "➕" };
const PAGE = 8; // صفوف الخدمات في الصفحة (+ صف «المزيد» + صف «رجوع» ≤ 10 حد واتساب)

const cut = (s, n) => { s = String(s ?? ""); return [...s].length > n ? [...s].slice(0, n - 1).join("") + "…" : s; };
const dig = s => String(s || "").replace(/[٠-٩]/g, d => "٠١٢٣٤٥٦٧٨٩".indexOf(d)).replace(/\D/g, "");

// wa_id مصري (2010xxxxxxxx) → 010xxxxxxxx؛ غير كده null
function localPhone(waId) {
  const d = dig(waId);
  if (/^20(1[0-9]{9})$/.test(d)) return "0" + d.slice(2);
  if (/^01[0-9]{9}$/.test(d)) return d;
  return null;
}
function profName(n) {
  let s = String(n || "").replace(/[\u0000-\u001f<>]/g, "").trim();
  if ([...s].length > 60) s = [...s].slice(0, 60).join("");
  return [...s].length >= 2 ? s : "عميل واتساب";
}
const enc = o => Object.entries(o).filter(([k, v]) => k !== "a" && v !== undefined && v !== null && v !== "").map(([k, v]) => k + "=" + v).join("|");
function parseId(id) {
  const parts = String(id || "").split("|"), o = { a: parts[0] };
  parts.slice(1).forEach(p => { const i = p.indexOf("="); if (i > 0) o[p.slice(0, i)] = p.slice(i + 1); });
  return o;
}
const mk = (a, o = {}) => [a, enc(o)].filter(Boolean).join("|");
const sids = o => (o.S ? String(o.S).split(".").filter(Boolean).map(Number) : []);

// ===== وقت القاهرة / الأيام =====
function cairoNow(now = new Date()) {
  const f = new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Cairo", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", hourCycle: "h23" });
  const p = Object.fromEntries(f.formatToParts(now).map(x => [x.type, x.value]));
  return { iso: `${p.year}-${p.month}-${p.day}`, hour: +p.hour };
}
// نفس bkDays في صفحة الحجز: اليوم الأول هو يوم العمل المفتوح لو فيه، وإلا النهارده
function bookingDays(cfg, biz, now) {
  const base = biz && biz.open && biz.day ? biz.day : cairoNow(now).iso;
  const n = Math.max(+cfg.days_ahead || 5, 1), off = cfg.weekly_off === undefined ? 5 : +cfg.weekly_off;
  return [...Array(n)].map((_, i) => {
    const d = new Date(base + "T12:00:00Z"); d.setUTCDate(d.getUTCDate() + i);
    const iso = d.toISOString().slice(0, 10);
    const l = i === 0 ? "اليوم" : i === 1 ? "بكرة" : d.toLocaleDateString("ar-EG", { weekday: "long", day: "numeric", month: "numeric", timeZone: "UTC" });
    return { i, iso, off: d.getUTCDay() === off, l };
  });
}
const periodsFor = (dayIdx, now) => PERIODS.filter(p => !(dayIdx === 0 && cairoNow(now).hour >= p[4]));

// ===== رسايل واتساب =====
const text = body => ({ type: "text", text: { body, preview_url: false } });
const buttons = (body, btns) => ({ type: "interactive", interactive: { type: "button", body: { text: cut(body, 1000) }, action: { buttons: btns.slice(0, 3).map(([id, title]) => ({ type: "reply", reply: { id, title: cut(title, 20) } })) } } });
const list = (body, btn, rows, header) => ({ type: "interactive", interactive: { type: "list", ...(header ? { header: { type: "text", text: cut(header, 60) } } : {}), body: { text: cut(body, 1000) }, action: { button: cut(btn, 20), sections: [{ title: "اختار", rows: rows.slice(0, 10).map(r => ({ id: r[0], title: cut(r[1], 24), ...(r[2] ? { description: cut(r[2], 72) } : {}) })) }] } } });

function friendlyErr(e) {
  const m = String((e && e.message) || e || "");
  if (/متوقف|مش متاح|خلصت|إجازة|اكتب|مينفعش|غير صحيح|اختار|حد حجز|ماتحجزش|مفيش/.test(m)) return m;
  return "حصلت مشكلة مؤقتة، جرّب تاني بعد شوية أو كلّمنا على الصالون.";
}

// ===== المحرك =====
// env: { rpc(name,args), rest(path), send(msg), now?:Date }
// in: { phone, name, kind:'text'|'id'|'other', text, id }
async function handle(env, inp) {
  const S = { env, inp, cfg: null, biz: null, svc: null };
  try { return await route(S); }
  catch (e) { try { await env.send(text(friendlyErr(e))); } catch (_) { } }
}

async function load(S) {
  if (S.cfg) return;
  const [rows, biz] = await Promise.all([S.env.rest("app_settings?select=key,value"), S.env.rpc("business_day_state", {}).catch(() => null)]);
  S.cfg = { salon_name: "صالون أبو يوسف", phone: "", address: "", currency: "ج.م", days_ahead: 5, weekly_off: 5, booking_open: true };
  (rows || []).forEach(r => { S.cfg[r.key] = r.value; });
  S.biz = biz;
}
async function services(S) {
  if (S.svc) return S.svc;
  S.svc = (await S.env.rest("services?select=id,name,price,category,group_name,option_label,duration_min&active=eq.true&order=id")) || [];
  return S.svc;
}
async function bundles(S) {
  if (S.bnd) return S.bnd;
  try { const r = await S.env.rpc("bundles_list", {}); S.bnd = Array.isArray(r) ? r : []; } catch (_) { S.bnd = []; }
  return S.bnd;
}
// فك الباقة لخدمات: الثابتة + اختيار كل slot. السعر الإجمالي = مجموع الخدمات − خصم الباقة (زي صفحة الحجز).
function bundleExpand(B, u, q) {
  const b = (B || []).find(x => x.id === +u); if (!b) return null;
  const slots = b.slots || [], ch = q ? String(q).split(".").filter(Boolean).map(Number) : [];
  if (ch.length !== slots.length) return null;
  const items = (b.services || []).map(x => ({ id: x.id, name: x.name, price: +x.price || 0 }));
  for (let i = 0; i < slots.length; i++) { const op = (slots[i].options || []).find(x => x.id === ch[i]); if (!op) return null; items.push({ id: op.id, name: op.name, price: +op.price || 0 }); }
  const seen = new Set(), uniq = items.filter(i => !seen.has(i.id) && seen.add(i.id));
  const full = uniq.reduce((a, i) => a + i.price, 0), saving = +b.saving || 0;
  return { b, items: uniq, ids: uniq.map(i => i.id), full, saving, total: Math.max(full - saving, 0) };
}
const fm = (S, n) => Math.round(+n || 0) + " " + (S.cfg.currency || "ج.م");
const bookingOpen = S => !(S.cfg.booking_open === false || S.cfg.booking_open === "false");
const contactLine = S => [S.cfg.phone ? "📞 " + S.cfg.phone : "", S.cfg.address ? "📍 " + String(S.cfg.address).trim() : ""].filter(Boolean).join("\n");

async function route(S) {
  const { inp, env } = S;
  await load(S);
  if (inp.kind === "id") {
    const o = parseId(inp.id);
    const fn = ACTIONS[o.a];
    if (fn) return fn(S, o);
    return menu(S);
  }
  const t = String(inp.text || "").replace(/[ً-ٟـ]/g, "").replace(/[أإآ]/g, "ا").replace(/ى/g, "ي").replace(/ة/g, "ه").toLowerCase();
  if (/(الغ|كنسل|cancel)/.test(t)) return ACTIONS.mine(S, { cancel: "1" });
  if (/(حجزي|دوري|تذكرتي|رقمي|وصل دوري|فاضل كام|status)/.test(t)) return ACTIONS.mine(S, {});
  if (/(احجز|حجز|عايز|عاوز|ابغي|دور|book|reserve|ميعاد|موعد)/.test(t)) return ACTIONS.book(S, {});
  if (/(عنوان|فين|موقع|تليفون|رقم الصالون|تواصل|مواعيد|address|location)/.test(t)) return ACTIONS.info(S, {});
  return menu(S);
}

async function menu(S) {
  await S.env.send(buttons(`أهلاً بيك في ${S.cfg.salon_name} 👋\nتحب نعمل إيه؟`, [[mk("book"), "📅 احجز دور"], [mk("mine"), "🎫 حجزي"], [mk("info"), "📍 العنوان والتواصل"]]));
}

async function activeTicket(S) {
  const r = await S.env.rpc("bot_active_ticket", { p_key: S.env.botKey, p_phone: S.inp.phone });
  return r && r.id ? r : null;
}
async function ticketInfo(S, id) {
  const { data } = { data: await S.env.rpc("public_ticket", { p_id: id, p_phone: S.inp.phone }) };
  const t = Array.isArray(data) ? data[0] : data;
  if (!t) return null;
  try { const q = await S.env.rpc("public_queue_status_v2", { p_id: id, p_phone: S.inp.phone }); if (q) { t.ahead = q.ahead; t.est = q.est_wait_min; t.current_no = q.current_no; t.near = q.near_turn; t.arrived = q.barber_arrived; } } catch (_) { }
  return t;
}
const dayLabel = (S, iso) => { const d = bookingDays(S.cfg, S.biz, S.env.now).find(x => x.iso === iso); return d ? d.l : iso; };

function ticketText(S, t, bd) {
  const L = [`🎫 رقم دورك: *${t.ticket_no == null ? "—" : t.ticket_no}*`, `✂️ ${t.barber_name || "أي حلاق"} · ${dayLabel(S, t.day)} · ${(PBYNAME[t.period] || [])[2] || ""}`];
  if (bd) { L.push(`🎁 ${bd.name}\n${t.services}\nالإجمالي بعد الباقة: ${fm(S, Math.max((+t.total || 0) - (+bd.saving || 0), 0))}`); }
  else if (t.services) L.push(`${t.services} — ${fm(S, t.total)}`);
  if (t.status === "in_service") L.push("🪑 دورك شغّال دلوقتي على الكرسي");
  else if (t.status === "checked_in") L.push("✅ وصلت — مستني دورك");
  else {
    if (t.ahead != null) L.push(`قدامك: ${t.ahead} زبون${t.est != null ? " · حوالي " + t.est + " دقيقة" : ""}`);
    if (t.current_no) L.push(`بيحلق دلوقتي: رقم ${t.current_no}`);
    if (t.arrived === false) L.push("⏳ الصنايعي لسه مجاش — حجزك متسجّل");
    if (t.called) L.push("🔔 اتنادى عليك! تعالى الصالون");
    else if (t.near) L.push("اقترب دورك — جهّز نفسك");
  }
  return L.join("\n");
}
function ticketButtons(t) {
  if (t.status === "upcoming" && t.called) return [[mk("eta", { t: t.id, s: "on_way" }), "🚶 في الطريق"], [mk("eta", { t: t.id, s: "arrived" }), "📍 وصلت"], [mk("st", { t: t.id }), "🔄 حالة دوري"]];
  if (t.status === "upcoming") return [[mk("st", { t: t.id }), "🔄 حالة دوري"], [mk("cb", { t: t.id }), "👤 غيّر الحلاق"], [mk("cx", { t: t.id }), "❌ إلغاء الحجز"]];
  return [[mk("st", { t: t.id }), "🔄 حالة دوري"], [mk("book"), "📅 حجز جديد"]];
}
async function showTicket(S, id, pre, bundleId) {
  const t = await ticketInfo(S, id);
  if (!t) return S.env.send(text("مش لاقي حجز نشط على رقمك. اكتب «احجز» عشان تحجز دور."));
  t.id = id;
  if (["done", "cancelled", "no_show"].includes(t.status)) {
    return S.env.send(buttons(t.status === "done" ? "شكرًا لزيارتك 🙏 نورتنا." : t.status === "no_show" ? "الكاشير سجّل إنك مش موجود وقت دورك. تقدر تحجز دور جديد." : "الحجز اتلغى. تقدر تحجز دور جديد في أي وقت.", [[mk("book"), "📅 احجز دور جديد"]]));
  }
  if (bundleId === undefined) { const a = await activeTicket(S).catch(() => null); bundleId = a && a.id === id ? a.bundle_id : null; }
  const bd = bundleId ? (await bundles(S)).find(x => x.id === +bundleId) : null;
  await S.env.send(buttons((pre ? pre + "\n\n" : "") + ticketText(S, t, bd), ticketButtons(t)));
}

// ===== الإجراءات =====
const ACTIONS = {
  async info(S) { await S.env.send(buttons(`${S.cfg.salon_name}\n${contactLine(S) || "كلّمنا على الصالون."}`, [[mk("book"), "📅 احجز دور"], [mk("mine"), "🎫 حجزي"]])); },

  async mine(S, o) {
    const a = await activeTicket(S);
    if (!a) return S.env.send(buttons("معندكش حجز شغّال دلوقتي.", [[mk("book"), "📅 احجز دور"]]));
    if (o.cancel === "1") return ACTIONS.cx(S, { t: a.id });
    return showTicket(S, a.id);
  },
  async st(S, o) { return showTicket(S, +o.t); },

  async book(S) {
    if (!bookingOpen(S)) return S.env.send(text("الحجز بالواتساب متوقف حاليًا.\n" + contactLine(S)));
    const a = await activeTicket(S);
    if (a) return showTicket(S, a.id, "عندك حجز شغّال بالفعل — ده دورك 👇");
    return ACTIONS.cats(S, {});
  },

  async cats(S, o) {
    const sv = await services(S);
    const cats = [...new Set(sv.map(x => x.category || "قصات"))].sort((a, b) => { const r = c => { const i = SEC_ORDER.indexOf(c); return i < 0 ? 99 : i; }; return r(a) - r(b) || a.localeCompare(b, "ar"); });
    if (!cats.length) return S.env.send(text("مفيش خدمات متاحة دلوقتي."));
    const sel = sids(o);
    const body = sel.length ? `اخترت: ${sel.map(id => (sv.find(x => x.id === id) || {}).name).filter(Boolean).join(" + ")}\nتحب تضيف من أنهي قسم؟` : "اختار القسم:";
    const rows = cats.slice(0, 9).map((c, i) => [mk("svc", { c: i, pg: 0, S: o.S }), `${SEC_ICON[c] || "•"} ${c}`]);
    if (!sel.length && (await bundles(S)).length) rows.push([mk("bnd"), "🎁 الباقات", "أوفر من الخدمات لوحدها"]);
    S.cats = cats;
    await S.env.send(list(body, "الأقسام", rows, "الخدمات"));
  },

  async svc(S, o) {
    const sv = await services(S);
    const cats = [...new Set(sv.map(x => x.category || "قصات"))].sort((a, b) => { const r = c => { const i = SEC_ORDER.indexOf(c); return i < 0 ? 99 : i; }; return r(a) - r(b) || a.localeCompare(b, "ar"); });
    const cat = cats[+o.c]; if (cat === undefined) return ACTIONS.cats(S, o);
    const all = sv.filter(x => (x.category || "قصات") === cat), pg = +o.pg || 0, slice = all.slice(pg * PAGE, pg * PAGE + PAGE);
    const rows = slice.map(x => [mk("pick", { x: x.id, S: o.S }), x.option_label || x.name, `${x.group_name && x.option_label ? x.group_name + " · " : ""}${x.name === (x.option_label || x.name) ? "" : x.name + " · "}${fm(S, x.price)}`]);
    if ((pg + 1) * PAGE < all.length) rows.push([mk("svc", { c: o.c, pg: pg + 1, S: o.S }), "المزيد ▶", "باقي الخدمات"]);
    rows.push([mk("cats", { S: o.S }), "◀ الأقسام", ""]);
    await S.env.send(list(`${SEC_ICON[cat] || ""} ${cat}`.trim(), "الخدمات", rows, "اختار الخدمة"));
  },

  async pick(S, o) {
    const sv = await services(S), id = +o.x, s = sv.find(x => x.id === id);
    if (!s) return ACTIONS.cats(S, o);
    let sel = sids(o);
    if (!sel.includes(id)) {
      if (s.group_name) sel = sel.filter(x => { const y = sv.find(z => z.id === x); return !(y && y.group_name === s.group_name); });
      sel.push(id);
    }
    const S2 = sel.join("."), names = sel.map(i => sv.find(x => x.id === i)).filter(Boolean);
    const total = names.reduce((a, x) => a + (+x.price || 0), 0);
    await S.env.send(buttons(`تمام ✅\n${names.map(x => `• ${x.name} — ${fm(S, x.price)}`).join("\n")}\nالإجمالي: ${fm(S, total)}\n\nتحب تضيف خدمة تانية؟`, [[mk("cats", { S: S2 }), "➕ آه، خدمة تانية"], [mk("days", { S: S2 }), "✅ لأ، كمّل الحجز"], [mk("book"), "🔁 ابدأ من الأول"]]));
  },

  // ===== الباقات: بتتقرا من bundles_list (من غير أسعار ثابتة). الباقة = خدمات ثابتة + اختيار واحد لكل slot =====
  async bnd(S, o) {
    const B = await bundles(S);
    if (!B.length) { await S.env.send(text("مفيش باقات متاحة دلوقتي.")); return ACTIONS.cats(S, {}); }
    const pg = +o.pg || 0, slice = B.slice(pg * PAGE, pg * PAGE + PAGE);
    const rows = slice.map(b => [mk("bsl", { u: b.id }), b.name, `${(b.slots || []).length ? "من " : ""}${fm(S, b.price)} · وفّر ${fm(S, b.saving)}`]);
    if ((pg + 1) * PAGE < B.length) rows.push([mk("bnd", { pg: pg + 1 }), "المزيد ▶", "باقي الباقات"]);
    rows.push([mk("cats"), "◀ الأقسام", ""]);
    await S.env.send(list("🎁 الباقات — أوفر من الخدمات لوحدها", "الباقات", rows, "الباقات"));
  },

  async bsl(S, o) {
    const b = (await bundles(S)).find(x => x.id === +o.u);
    if (!b) return ACTIONS.bnd(S, {});
    const slots = b.slots || [], q = o.q ? String(o.q).split(".").filter(Boolean).map(Number) : [];
    for (let i = 0; i < q.length; i++) if (!slots[i] || !(slots[i].options || []).some(x => x.id === q[i])) return ACTIONS.bsl(S, { u: o.u });
    const first = !o.q;
    while (q.length < slots.length) {
      const s = slots[q.length], opts = s.options || [];
      if (!opts.length) { await S.env.send(text("الباقة دي مش متاحة دلوقتي.")); return ACTIONS.bnd(S, {}); }
      if (opts.length === 1) { q.push(opts[0].id); continue; }
      const base = opts.find(x => x.id === s.base), pre = q.join(".");
      const intro = first ? `🎁 ${b.name} — من ${fm(S, b.price)}${(b.services || []).length ? "\nبتشمل: " + b.services.map(x => x.name).join("، ") : ""}\n\n` : "";
      const rows = opts.slice(0, 10).map(x => { const d = base ? (+x.price || 0) - (+base.price || 0) : 0; return [mk("bsl", { u: o.u, q: (pre ? pre + "." : "") + x.id }), x.name, `${fm(S, x.price)} · ${x.id === s.base ? "الأساسي في الباقة" : d > 0 ? "زيادة " + fm(S, d) : d < 0 ? "أرخص " + fm(S, -d) : "من غير زيادة"}`]; });
      await S.env.send(list(`${intro}اختار ${s.group}:`, "الاختيارات", rows, s.group));
      return;
    }
    return ACTIONS.bcf(S, { u: o.u, q: q.join(".") });
  },

  async bcf(S, o) {
    const x = bundleExpand(await bundles(S), o.u, o.q);
    if (!x) return ACTIONS.bnd(S, {});
    const S2 = x.ids.join(".");
    await S.env.send(buttons(`🎁 ${x.b.name}\n${x.items.map(i => `• ${i.name} — ${fm(S, i.price)}`).join("\n")}\nالخدمات لوحدها: ${fm(S, x.full)}\nخصم الباقة: − ${fm(S, x.saving)}\nالإجمالي بعد الباقة: ${fm(S, x.total)}`, [[mk("days", { S: S2, u: o.u }), "✅ كمّل الحجز"], [mk("bnd"), "◀ باقة تانية"], [mk("book"), "🔁 ابدأ من الأول"]]));
  },

  async days(S, o) {
    if (!sids(o).length) return ACTIONS.cats(S, {});
    const sv = await services(S), ids = sids(o);
    const groom = ids.some(i => { const x = sv.find(y => y.id === i); return x && (x.category || "") === "خط العريس"; });
    const all = bookingDays(S.cfg, S.biz, S.env.now);
    const ds = (groom ? all : all.slice(0, 1)).filter(d => !d.off && (d.i > 0 || periodsFor(0, S.env.now).length));
    if (!ds.length) return S.env.send(text("مفيش مواعيد متاحة للحجز دلوقتي.\n" + contactLine(S)));
    if (ds.length === 1) return ACTIONS.per(S, { S: o.S, u: o.u, d: ds[0].iso });
    await S.env.send(list("اختار اليوم:", "الأيام", ds.map(d => [mk("per", { S: o.S, u: o.u, d: d.iso }), d.l, d.iso]), "اليوم"));
  },

  async per(S, o) {
    const d = bookingDays(S.cfg, S.biz, S.env.now).find(x => x.iso === o.d);
    if (!d || d.off) return ACTIONS.days(S, o);
    const ps = periodsFor(d.i, S.env.now);
    if (!ps.length) return S.env.send(text("الفترات اللي فاتت قفلت النهارده. اختار يوم تاني.")).then(() => ACTIONS.days(S, { S: o.S, u: o.u }));
    await S.env.send(list(`${d.l} — اختار الفترة:`, "الفترات", ps.map(p => [mk("bar", { S: o.S, u: o.u, d: o.d, p: p[0] }), p[2], p[3]]), "الفترة"));
  },

  async bar(S, o) {
    const p = PCODE[o.p]; if (!p) return ACTIONS.per(S, o);
    const d = bookingDays(S.cfg, S.biz, S.env.now).find(x => x.iso === o.d); if (!d) return ACTIONS.days(S, o);
    if (!periodsFor(d.i, S.env.now).some(x => x[0] === o.p)) return S.env.send(text("الفترة دي خلصت.")).then(() => ACTIONS.per(S, o));
    const { L, lv, arr } = await barbersFor(S, o.d, p[1]);
    const lvTxt = lv.length ? "\n🌴 في إجازة: " + lv.map(x => x.full_name).join("، ") : "";
    if (!L.length) { await S.env.send(text("مفيش حلاق متاح في الفترة دي، جرّب فترة تانية." + lvTxt)); return ACTIONS.per(S, o); }
    const rows = [[mk("cf", { ...o, b: "any" }), "أي حلاق", "الأقل زحمة — أسرع دور"]].concat(L.slice(0, 9).map(x => [mk("cf", { ...o, b: x.id }), x.full_name, brDesc(x, arr)]));
    await S.env.send(list(`اختار الحلاق:${lvTxt}`, "الحلاقين", rows, "الحلاق"));
  },

  async cf(S, o) {
    const sv = await services(S), sel = sids(o).map(i => sv.find(x => x.id === i)).filter(Boolean), p = PCODE[o.p];
    if (!sel.length || !p) return ACTIONS.cats(S, {});
    let bn = "أي حلاق (الأقل زحمة)";
    if (o.b !== "any") { const { L } = await barbersFor(S, o.d, p[1]); const b = L.find(x => x.id === o.b); if (!b) { await S.env.send(text("الحلاق ده مش متاح في الفترة دي.")); return ACTIONS.bar(S, { S: o.S, u: o.u, d: o.d, p: o.p }); } bn = b.full_name; }
    const total = sel.reduce((a, x) => a + (+x.price || 0), 0);
    await S.env.send(buttons(`راجع حجزك:\n${sel.map(x => `• ${x.name} — ${fm(S, x.price)}`).join("\n")}\n✂️ ${bn}\n📅 ${dayLabel(S, o.d)} · ${p[2]}\nالإجمالي: ${fm(S, total)}`, [[mk("ok", o), "✅ تأكيد الحجز"], [mk("days", { S: o.S, u: o.u }), "✏️ تعديل الميعاد"], [mk("menu"), "❌ إلغاء"]]));
  },

  async ok(S, o) {
    const p = PCODE[o.p], sel = sids(o);
    if (!p || !sel.length || !o.d) return ACTIONS.cats(S, {});
    if (!bookingOpen(S)) return S.env.send(text("الحجز بالواتساب متوقف حاليًا.\n" + contactLine(S)));
    const r = await S.env.rpc("public_book_v2", { p_name: profName(S.inp.name), p_phone: S.inp.phone, p_barber: o.b === "any" ? null : o.b, p_day: o.d, p_period: p[1], p_services: sel });
    const t = r && r.ticket;
    if (!t) throw new Error("الحجز لم يتأكد، جرّب تاني");
    if (r.existing) return showTicket(S, t.id, "عندك حجز شغّال بالفعل — ده دورك 👇");
    if (!o.u) return showTicket(S, t.id, "تم الحجز ✓");
    // الباقة: بنسجّلها بعد ما التذكرة تتعمل. لو فشلت متوعدش الزبون بسعر الباقة.
    const bd = (await bundles(S)).find(x => x.id === +o.u);
    let attached = false;
    try { await S.env.rpc("set_ticket_bundle", { p_id: t.id, p_bundle: +o.u, p_phone: S.inp.phone }); attached = true; } catch (e) { console.error("set_ticket_bundle", e && e.message); }
    return showTicket(S, t.id, attached ? "تم الحجز ✓" : "تم الحجز ✓\n⚠️ مقدرناش نسجّل الباقة على حجزك دلوقتي — الكاشير هيطبّق سعر الباقة وانت في الصالون.", attached && bd ? bd.id : null);
  },

  async menu(S) { return menu(S); },

  async eta(S, o) {
    if (!["on_way", "arrived"].includes(o.s)) return;
    await S.env.rpc("public_eta", { p_id: +o.t, p_phone: S.inp.phone, p_state: o.s });
    return showTicket(S, +o.t, o.s === "arrived" ? "تمام، الصالون عرف إنك وصلت ✅" : "تمام، مستنينك 👍");
  },

  async cx(S, o) {
    const t = await ticketInfo(S, +o.t);
    if (!t || t.status !== "upcoming" || t.called) return S.env.send(text("مينفعش تلغي الحجز ده دلوقتي. كلّم الصالون.\n" + contactLine(S)));
    await S.env.send(buttons(`تلغي حجزك رقم ${t.ticket_no}؟`, [[mk("cxy", { t: o.t }), "✅ آه، إلغاء"], [mk("st", { t: o.t }), "↩ لأ، سيبه"]]));
  },
  async cxy(S, o) {
    await S.env.rpc("public_cancel", { p_id: +o.t, p_phone: S.inp.phone });
    await S.env.send(buttons("اتلغى الحجز ✓ تقدر تحجز دور جديد في أي وقت.", [[mk("book"), "📅 احجز دور جديد"]]));
  },

  // تغيير الحلاق: دالة النقل المباشر (public_change_barber) متقفلة عمدًا في قاعدة البيانات (محتاجة موافقة).
  // فالبوت بيعمل إلغاء + حجز جديد بنفس الخدمات والميعاد — والرقم الجديد بيبقى في آخر الطابور. مفيش قفز في الدور.
  async cb(S, o) {
    const t = await ticketInfo(S, +o.t);
    if (!t || t.status !== "upcoming" || t.called) return S.env.send(text("مينفعش تغيّر الحلاق دلوقتي. كلّم الصالون.\n" + contactLine(S)));
    const p = PBYNAME[t.period]; if (!p) throw new Error("حصلت مشكلة مؤقتة");
    const { L, arr } = await barbersFor(S, t.day, p[1]);
    const O = L.filter(x => x.full_name !== t.barber_name);
    if (!O.length) return S.env.send(text("مفيش حلاق تاني متاح في الفترة دي."));
    await S.env.send(list("اختار الحلاق الجديد:", "الحلاقين", O.slice(0, 10).map(x => [mk("cbs", { t: o.t, b: x.id }), x.full_name, brDesc(x, arr)]), "غيّر الحلاق"));
  },
  async cbs(S, o) {
    const t = await ticketInfo(S, +o.t); if (!t) return menu(S);
    await S.env.send(buttons(`هنلغي حجزك الحالي (رقم ${t.ticket_no}) ونحجزلك مع الحلاق الجديد في نفس الميعاد.\n⚠️ هتاخد رقم جديد في آخر الطابور.`, [[mk("cbok", { t: o.t, b: o.b }), "✅ كمّل التغيير"], [mk("st", { t: o.t }), "↩ سيبه زي ما هو"]]));
  },
  async cbok(S, o) {
    const t = await ticketInfo(S, +o.t);
    if (!t || t.status !== "upcoming" || t.called) return S.env.send(text("مينفعش تغيّر الحلاق دلوقتي."));
    const sv = await services(S), ids = String(t.services || "").split(" + ").map(n => (sv.find(x => x.name === n.trim()) || {}).id);
    if (!ids.length || ids.some(x => !x)) return S.env.send(text("مقدرتش أنقل الخدمات تلقائي. كلّم الصالون عشان نغيّر الحلاق.\n" + contactLine(S)));
    const p = PBYNAME[t.period];
    const act = await activeTicket(S).catch(() => null), bid = act && act.id === +o.t ? act.bundle_id : null;
    await S.env.rpc("public_cancel", { p_id: +o.t, p_phone: S.inp.phone });
    let r; try { r = await S.env.rpc("public_book_v2", { p_name: profName(S.inp.name), p_phone: S.inp.phone, p_barber: o.b, p_day: t.day, p_period: p[1], p_services: ids }); } catch (e) {
      // رجّع الحجز بأي حلاق بدل ما الزبون يفضل من غير دور
      r = await S.env.rpc("public_book_v2", { p_name: profName(S.inp.name), p_phone: S.inp.phone, p_barber: null, p_day: t.day, p_period: p[1], p_services: ids });
      return rebundle(S, r.ticket.id, bid, "الحلاق ده اتحجز قبلك، فرجّعنا حجزك مع أي حلاق متاح:");
    }
    return rebundle(S, r.ticket.id, bid, "اتغيّر الحلاق ✓");
  },
};

// بعد إعادة الحجز (تغيير الحلاق) بنرجّع تسجيل الباقة لو كانت على التذكرة القديمة
async function rebundle(S, id, bid, pre) {
  if (!bid) return showTicket(S, id, pre);
  let ok = false; try { await S.env.rpc("set_ticket_bundle", { p_id: id, p_bundle: +bid, p_phone: S.inp.phone }); ok = true; } catch (e) { console.error("set_ticket_bundle", e && e.message); }
  return showTicket(S, id, ok ? pre : pre + "\n⚠️ مقدرناش نسجّل الباقة تاني على الحجز — الكاشير هيطبّق سعر الباقة وانت في الصالون.", ok ? +bid : null);
}

async function barbersFor(S, day, period) {
  const [L, arrRows, lv] = await Promise.all([
    S.env.rpc("available_barbers", { p_day: day, p_period: period }),
    S.env.rpc("barbers_arrival", { p_day: day }).catch(() => []),
    S.env.rpc("barbers_on_leave", { p_day: day }).catch(() => [])]);
  const arr = {}; (arrRows || []).forEach(r => { arr[r.barber_id] = r.arrived; });
  const ids = new Set((L || []).map(x => x.id));
  return { L: L || [], arr, lv: (lv || []).filter(x => !ids.has(x.id)) };
}
const brDesc = (x, arr) => `${+x.waiting ? "معاه " + x.waiting : "فاضي"} · ~${x.est_min || 0} د${arr[x.id] === false ? " · ⏳ لسه مجاش" : arr[x.id] === true ? " · ✅ وصل" : ""}`;

module.exports = { handle, localPhone, profName, parseId, mk, bookingDays, periodsFor, cairoNow, ACTIONS, PBYNAME };
