/* features/customer/chair.js — الزبون يسجّل نفسه على الكرسي من باركود الكرسي
   الباركود اللي في /chairs بيفتح /?chair=N. الزبون بيكتب اسمه ورقمه ويختار الخدمات،
   والطلب بيتحفظ على الكرسي في الكاشير «مستني تأكيد» — الكاشير بيأكده بضغطة واحدة.
   لو النت قطع: الطلب بيتحفظ على الموبايل وبيتبعت لوحده أول ما النت يرجع. */

const CHAIR_QK = "salon_chair_q", CHAIR_SVK = "salon_chair_sv";

const chairN = () => { try { const v = Math.floor(+new URLSearchParams(location.search).get("chair")); return v >= 1 && v <= 12 ? v : 0 } catch (e) { return 0 } };
const chrDig = v => String(v || "").replace(/[٠-٩]/g, d => "٠١٢٣٤٥٦٧٨٩".indexOf(d)).replace(/\D/g, "");
const chrQ = () => { try { const a = JSON.parse(localStorage.getItem(CHAIR_QK) || "[]"); return Array.isArray(a) ? a : [] } catch (e) { return [] } };
const chrQSet = a => { try { localStorage.setItem(CHAIR_QK, JSON.stringify(a.slice(-20))) } catch (e) { } };
const chrSVCache = a => { try { localStorage.setItem(CHAIR_SVK, JSON.stringify({ at: Date.now(), sv: a })) } catch (e) { } };
const chrSVOld = () => { try { const o = JSON.parse(localStorage.getItem(CHAIR_SVK) || "null"); return o && o.sv && o.sv.length ? o.sv : null } catch (e) { return null } };

C.chr = { n: 0, sv: [], s: [], name: "", phone: "", busy: 0, sent: 0, queued: 0, err: "", done: null };

function chairView(n) { C.chr.n = n || chairN(); return V.chr() }

/* ===== تحميل الخدمات (بتتخزن على الموبايل عشان تفتح أوفلاين) ===== */
async function chrLoad() {
  const st = C.chr;
  try {
    const { data, error } = await sb.from("services").select("id,name,price,category,group_name,option_label,active").eq("active", true);
    if (!error && data && data.length) { st.sv = data; chrSVCache(data); return }
  } catch (e) { }
  const old = chrSVOld(); if (old) st.sv = old;
}

/* الاسم والرقم من حساب العميل لو داخل من حسابه */
async function chrPrefill() {
  const st = C.chr; if (st.name && st.phone) return;
  try {
    const { data: { session } } = await sb.auth.getSession(); if (!session) return;
    const { data } = await sb.from("customers").select("name,phone").eq("user_id", session.user.id).maybeSingle();
    if (data) { st.name = st.name || (data.name || ""); st.phone = st.phone || chrDig(data.phone || "") }
  } catch (e) { }
}

function chrGrab() {
  const st = C.chr, a = $("ch-n"), b = $("ch-p");
  if (a) st.name = a.value.trim();
  if (b) st.phone = b.value;
}

/* ===== اختيار الخدمات ===== */
function chrSvc(id) { chrGrab(); const st = C.chr; st.s = SG.tog(st.s, id, st.sv); chrDraw() }

function chrSvcHtml() {
  const st = C.chr, cur = C.cfg.currency || "ج.م", sel = st.s, SV = st.sv;
  if (!SV.length) return `<div class="box"><b>مش قادر أجيب الخدمات</b><div class="m">محتاج نت مرة واحدة عشان القائمة تنزل على الموبايل. اطلب من الكاشير يسجّلك.</div></div>`;
  const rk = c => { const i = SG.secOrder.indexOf(c); return i < 0 ? 99 : i };
  const cats = [...new Set(SV.map(x => x.category || ""))].sort((a, b) => rk(a) - rk(b) || String(a).localeCompare(String(b), "ar"));
  const row = x => { const on = sel.includes(x.id); return `<button type="button" class="svl-row${on ? " sel" : ""}" onclick="chrSvc(${x.id})" aria-pressed="${on ? "true" : "false"}"><span class="svl-n">${esc(SG.label(x))}</span><span class="svl-p">${num(x.price)}<i>${esc(cur)}</i><span class="svl-t">✓</span></span></button>` };
  const out = [], done = new Set();
  (cats.length > 1 ? cats : [null]).forEach(c => {
    const L = c ? SV.filter(x => (x.category || "") == c) : SV; if (!L.length) return;
    out.push(`<div class="svl-sec"><span class="svl-ico">${SG.secIcon[c] || ""}</span>${esc(c || "الخدمات")}</div>`);
    L.forEach(x => {
      if (x.group_name) {
        if (done.has(x.group_name)) return; done.add(x.group_name);
        const opts = L.filter(y => y.group_name == x.group_name);
        out.push(`<div class="svl-grp${opts.some(y => sel.includes(y.id)) ? " on" : ""}"><div class="svl-gh"><b>${esc(x.group_name)}</b><span>اختار واحد</span></div>${opts.map(row).join("")}</div>`);
      } else out.push(row(x));
    });
  });
  return `<div class="svl">${out.join("")}</div>`;
}

const chrTotal = () => (C.chr.s || []).reduce((a, id) => a + (+((C.chr.sv.find(x => x.id == id) || {}).price) || 0), 0);
const chrNames = () => (C.chr.s || []).map(id => (C.chr.sv.find(x => x.id == id) || {}).name).filter(Boolean);

/* ===== الشاشة ===== */
V.chr = async () => {
  const st = C.chr; if (!st.n) st.n = chairN();
  if (!st.n) return put(`<div class="box"><b>مفيش كرسي متحدد</b><div class="m">امسح الباركود اللي على الكرسي تاني.</div></div>`);
  if (!st.sv.length) await chrLoad();
  if (!st.loaded) { st.loaded = 1; await chrPrefill() }
  chrDraw();
  chrFlush();
};

function chrDraw() {
  const st = C.chr, cur = C.cfg.currency || "ج.م";
  if (st.sent) return put(chrDoneHtml());
  if (st.queued) return put(chrQueuedHtml());
  const n = st.n, tot = chrTotal(), cnt = st.s.length;
  put(`<div class="box" style="text-align:center;border-color:var(--gold,#c9a24a)">
  <div class="m">${esc(C.cfg.salon_name || "")}</div>
  <h1 style="margin:2px 0">كرسي ${num(n)}</h1>
  <div class="m">اكتب اسمك ورقمك واختار الخدمة اللي عايزها.<br>الكاشير هيأكد التسجيل على الكرسي، ومش هيسألك تاني.</div>
</div>
<div class="box">
  <label style="display:block;margin-bottom:8px">اسمك
    <input id="ch-n" autocomplete="name" placeholder="اسمك" value="${esc(st.name)}" oninput="C.chr.name=this.value" style="margin-top:4px">
  </label>
  <label style="display:block">رقم الموبايل
    <input id="ch-p" type="tel" inputmode="numeric" autocomplete="tel" maxlength="11" placeholder="01xxxxxxxxx" value="${esc(st.phone)}" oninput="C.chr.phone=this.value" style="margin-top:4px">
  </label>
</div>
<h2 style="margin:14px 0 6px">الخدمات <span class="m" style="font-size:14px">${cnt ? "✓ اخترت " + num(cnt) : "(اختار واحدة على الأقل)"}</span></h2>
${chrSvcHtml()}
${cnt ? `<div class="tot f" style="margin-top:10px"><span>المجموع التقديري</span><span class="pos-total">${fm(tot)}</span></div><div class="m" style="text-align:center">الكاشير يأكد السعر النهائي معاك.</div>` : ""}
${st.err ? `<div class="box" style="border-color:var(--red,#b91c1c);margin-top:10px"><b>${esc(st.err)}</b></div>` : ""}
<button class="btn" style="width:100%;margin-top:12px" ${st.busy ? "disabled" : ""} onclick="chairSend()">${st.busy ? "بيتبعت…" : "أرسل للكاشير"}</button>
<div class="m" style="text-align:center;margin-top:10px">لو النت قطع، بياناتك بتتحفظ على الموبايل وتتبعت لوحدها أول ما النت يرجع.</div>`);
}

function chrDoneHtml() {
  const st = C.chr, d = st.done || {}, n = st.n;
  return `<div class="box" style="text-align:center;border-color:var(--gold,#c9a24a)">
  <div style="font-size:46px;line-height:1">✓</div>
  <h1 style="margin:6px 0">تم التسجيل على كرسي ${num(n)}</h1>
  <div class="m">${esc(st.name)}${st.phone ? " · " + esc(st.phone) : ""}</div>
</div>
<div class="box">
  <b>الخدمات اللي طلبتها</b>
  <div class="m" style="margin-top:6px">${chrNames().map(esc).join(" + ") || "—"}</div>
  ${d.total ? `<div class="tot f" style="margin-top:10px"><span>المجموع التقديري</span><span class="pos-total">${fm(+d.total)}</span></div>` : ""}
</div>
<div class="box"><b>مستني تأكيد الكاشير</b><div class="m">الكاشير هيشوف تسجيلك على كرسي ${num(n)} في شاشته ويأكده بضغطة، وبعدها يبدأ الشغل على طول. لو حابب تغيّر الخدمة، عدّلها من هنا.</div></div>
<button class="btn g" style="width:100%" onclick="chairEdit()">تعديل الاختيار</button>`;
}

function chrQueuedHtml() {
  const st = C.chr;
  return `<div class="box" style="text-align:center;border-color:#b45309">
  <div style="font-size:40px;line-height:1">📶</div>
  <h1 style="margin:6px 0">مفيش نت دلوقتي</h1>
  <div class="m">اسمك ورقمك والخدمات محفوظين على الموبايل. هيتابعوا للكاشير لوحدهم أول ما النت يرجع، ومش محتاج تعمل حاجة.</div>
</div>
<div class="box"><b>كرسي ${num(st.n)}</b><div class="m">${esc(st.name)}${st.phone ? " · " + esc(st.phone) : ""}</div><div class="m">${chrNames().map(esc).join(" + ") || "—"}</div></div>
<div class="chips" style="margin-top:10px"><button class="btn s" onclick="chrFlush(1)">جرّب يبعت دلوقتي</button><button class="btn s g" onclick="chairEdit()">تعديل</button></div>`;
}

function chairEdit() { const st = C.chr; st.sent = 0; st.queued = 0; st.err = ""; chrDraw() }

/* ===== الإرسال ===== */
function chrErr(m) {
  const s = String(m || "");
  if (/Could not find the function|schema cache|PGRST202/i.test(s)) return "التسجيل من الموبايل لسه مش مفعّل في السيستم — كلّم الكاشير يسجّلك";
  if (/مشغول/.test(s)) return "الكرسي ده اتأخد دلوقتي — كلّم الكاشير";
  if (/غير مصرح|JWT|401/i.test(s)) return "مش قادر أسجّل دلوقتي — كلّم الكاشير";
  if (/الكرسي|الموبايل|اسمك|اختار|متاحة/.test(s)) return s;
  return "حصلت مشكلة والإرسال متمّش — جرّب تاني أو كلّم الكاشير";
}

async function chairSend() {
  const st = C.chr; chrGrab();
  st.err = "";
  if (String(st.name || "").trim().length < 2) return toast("اكتب اسمك");
  st.phone = chrDig(st.phone);
  if (!/^01\d{9}$/.test(st.phone)) return toast("رقم الموبايل لازم 11 رقم ويبدأ بـ 01");
  if (!st.s.length) return toast("اختار الخدمة اللي عايزها");
  const payload = { chair: st.n, name: st.name.trim(), phone: st.phone, services: st.s.slice(), at: new Date().toISOString() };
  if (navigator.onLine === false) { chrQSet([...chrQ().filter(x => !(x.chair == payload.chair && x.phone == payload.phone)), payload]); st.queued = 1; return chrDraw() }
  st.busy = 1; chrDraw();
  try {
    const { data, error } = await sb.rpc("chair_register", { p_chair: st.n, p_name: payload.name, p_phone: payload.phone, p_services: st.s });
    if (error) { st.busy = 0; st.err = chrErr(error.message); return chrDraw() }
    st.busy = 0; st.sent = 1; st.done = data || {};
    return chrDraw();
  } catch (e) {
    chrQSet([...chrQ().filter(x => !(x.chair == payload.chair && x.phone == payload.phone)), payload]);
    st.busy = 0; st.queued = 1; return chrDraw();
  }
}

/* الطلبات اللي اتخزنت أوفلاين: بتتبعت أول ما النت يرجع */
let chrFlushing = 0;
async function chrFlush(manual) {
  if (chrFlushing) return; const q = chrQ();
  if (!q.length) { if (manual) toast("مفيش حاجة مستنية"); if (C.chr.queued) { C.chr.queued = 0; chrDraw() } return }
  chrFlushing = 1;
  const left = [];
  try {
    for (const it of q) {
      let ok = 0;
      try {
        const { error } = await sb.rpc("chair_register", { p_chair: it.chair, p_name: it.name, p_phone: it.phone, p_services: it.services });
        ok = !error;
        if (error && /Could not find the function|schema cache|PGRST202/i.test(error.message)) { left.push(it); break }
      } catch (e) { }
      if (!ok) left.push(it);
      else if (it.chair == C.chr.n && chrDig(it.phone) == chrDig(C.chr.phone)) { C.chr.sent = 1; C.chr.queued = 0; C.chr.done = C.chr.done || {}; C.chr.done.total = 0; C.chr.s = it.services || C.chr.s; }
    }
  } finally { chrFlushing = 0; chrQSet(left) }
  if (!left.length && C.chr.queued) { C.chr.queued = 0; C.chr.sent = 1; if (!$("ch-n")) chrDraw(); return }
  if (manual) { toast(left.length ? "لسه مفيش نت" : "اتبعت ✓"); if (!$("ch-n")) chrDraw() }
}

addEventListener("online", () => { if (C.chr.n) chrFlush() });
/* features/customer/chair.js — الزبون يسجّل نفسه على الكرسي من باركود الكرسي
   الباركود اللي في /chairs بيفتح /?chair=N. الزبون بيكتب اسمه ورقمه ويختار الخدمات،
   والطلب بيتحفظ على الكرسي في الكاشير «مستني تأكيد» — الكاشير بيأكده بضغطة واحدة.
   لو النت قطع: الطلب بيتحفظ على الموبايل وبيتبعت لوحده أول ما النت يرجع. */

const CHAIR_QK = "salon_chair_q", CHAIR_SVK = "salon_chair_sv";

const chairN = () => { try { const v = Math.floor(+new URLSearchParams(location.search).get("chair")); return v >= 1 && v <= 12 ? v : 0 } catch (e) { return 0 } };
const chrDig = v => String(v || "").replace(/[٠-٩]/g, d => "٠١٢٣٤٥٦٧٨٩".indexOf(d)).replace(/\D/g, "");
const chrQ = () => { try { const a = JSON.parse(localStorage.getItem(CHAIR_QK) || "[]"); return Array.isArray(a) ? a : [] } catch (e) { return [] } };
const chrQSet = a => { try { localStorage.setItem(CHAIR_QK, JSON.stringify(a.slice(-20))) } catch (e) { } };
const chrSVCache = a => { try { localStorage.setItem(CHAIR_SVK, JSON.stringify({ at: Date.now(), sv: a })) } catch (e) { } };
const chrSVOld = () => { try { const o = JSON.parse(localStorage.getItem(CHAIR_SVK) || "null"); return o && o.sv && o.sv.length ? o.sv : null } catch (e) { return null } };

C.chr = { n: 0, sv: [], s: [], name: "", phone: "", busy: 0, sent: 0, queued: 0, err: "", done: null };

function chairView(n) { C.chr.n = n || chairN(); return V.chr() }

/* ===== تحميل الخدمات (بتتخزن على الموبايل عشان تفتح أوفلاين) ===== */
async function chrLoad() {
  const st = C.chr;
  try {
    const { data, error } = await sb.from("services").select("id,name,price,category,group_name,option_label,active").eq("active", true);
    if (!error && data && data.length) { st.sv = data; chrSVCache(data); return }
  } catch (e) { }
  const old = chrSVOld(); if (old) st.sv = old;
}

/* الاسم والرقم من حساب العميل لو داخل من حسابه */
async function chrPrefill() {
  const st = C.chr; if (st.name && st.phone) return;
  try {
    const { data: { session } } = await sb.auth.getSession(); if (!session) return;
    const { data } = await sb.from("customers").select("name,phone").eq("user_id", session.user.id).maybeSingle();
    if (data) { st.name = st.name || (data.name || ""); st.phone = st.phone || chrDig(data.phone || "") }
  } catch (e) { }
}

function chrGrab() {
  const st = C.chr, a = $("ch-n"), b = $("ch-p");
  if (a) st.name = a.value.trim();
  if (b) st.phone = b.value;
}

/* ===== اختيار الخدمات ===== */
function chrSvc(id) { chrGrab(); const st = C.chr; st.s = SG.tog(st.s, id, st.sv); chrDraw() }

function chrSvcHtml() {
  const st = C.chr, cur = C.cfg.currency || "ج.م", sel = st.s, SV = st.sv;
  if (!SV.length) return `<div class="box"><b>مش قادر أجيب الخدمات</b><div class="m">محتاج نت مرة واحدة عشان القائمة تنزل على الموبايل. اطلب من الكاشير يسجّلك.</div></div>`;
  const rk = c => { const i = SG.secOrder.indexOf(c); return i < 0 ? 99 : i };
  const cats = [...new Set(SV.map(x => x.category || ""))].sort((a, b) => rk(a) - rk(b) || String(a).localeCompare(String(b), "ar"));
  const row = x => { const on = sel.includes(x.id); return `<button type="button" class="svl-row${on ? " sel" : ""}" onclick="chrSvc(${x.id})" aria-pressed="${on ? "true" : "false"}"><span class="svl-n">${esc(SG.label(x))}</span><span class="svl-p">${num(x.price)}<i>${esc(cur)}</i><span class="svl-t">✓</span></span></button>` };
  const out = [], done = new Set();
  (cats.length > 1 ? cats : [null]).forEach(c => {
    const L = c ? SV.filter(x => (x.category || "") == c) : SV; if (!L.length) return;
    out.push(`<div class="svl-sec"><span class="svl-ico">${SG.secIcon[c] || ""}</span>${esc(c || "الخدمات")}</div>`);
    L.forEach(x => {
      if (x.group_name) {
        if (done.has(x.group_name)) return; done.add(x.group_name);
        const opts = L.filter(y => y.group_name == x.group_name);
        out.push(`<div class="svl-grp${opts.some(y => sel.includes(y.id)) ? " on" : ""}"><div class="svl-gh"><b>${esc(x.group_name)}</b><span>اختار واحد</span></div>${opts.map(row).join("")}</div>`);
      } else out.push(row(x));
    });
  });
  return `<div class="svl">${out.join("")}</div>`;
}

const chrTotal = () => (C.chr.s || []).reduce((a, id) => a + (+((C.chr.sv.find(x => x.id == id) || {}).price) || 0), 0);
const chrNames = () => (C.chr.s || []).map(id => (C.chr.sv.find(x => x.id == id) || {}).name).filter(Boolean);

/* ===== الشاشة ===== */
V.chr = async () => {
  const st = C.chr; if (!st.n) st.n = chairN();
  if (!st.n) return put(`<div class="box"><b>مفيش كرسي متحدد</b><div class="m">امسح الباركود اللي على الكرسي تاني.</div></div>`);
  if (!st.sv.length) await chrLoad();
  if (!st.loaded) { st.loaded = 1; await chrPrefill() }
  chrDraw();
  chrFlush();
};

function chrDraw() {
  const st = C.chr, cur = C.cfg.currency || "ج.م";
  if (st.sent) return put(chrDoneHtml());
  if (st.queued) return put(chrQueuedHtml());
  const n = st.n, tot = chrTotal(), cnt = st.s.length;
  put(`<div class="box" style="text-align:center;border-color:var(--gold,#c9a24a)">
  <div class="m">${esc(C.cfg.salon_name || "")}</div>
  <h1 style="margin:2px 0">كرسي ${num(n)}</h1>
  <div class="m">اكتب اسمك ورقمك واختار الخدمة اللي عايزها.<br>الكاشير هيأكد التسجيل على الكرسي، ومش هيسألك تاني.</div>
</div>
<div class="box">
  <label style="display:block;margin-bottom:8px">اسمك
    <input id="ch-n" autocomplete="name" placeholder="اسمك" value="${esc(st.name)}" oninput="C.chr.name=this.value" style="margin-top:4px">
  </label>
  <label style="display:block">رقم الموبايل
    <input id="ch-p" type="tel" inputmode="numeric" autocomplete="tel" maxlength="11" placeholder="01xxxxxxxxx" value="${esc(st.phone)}" oninput="C.chr.phone=this.value" style="margin-top:4px">
  </label>
</div>
<h2 style="margin:14px 0 6px">الخدمات <span class="m" style="font-size:14px">${cnt ? "✓ اخترت " + num(cnt) : "(اختار واحدة على الأقل)"}</span></h2>
${chrSvcHtml()}
${cnt ? `<div class="tot f" style="margin-top:10px"><span>المجموع التقديري</span><span class="pos-total">${fm(tot)}</span></div><div class="m" style="text-align:center">الكاشير يأكد السعر النهائي معاك.</div>` : ""}
${st.err ? `<div class="box" style="border-color:var(--red,#b91c1c);margin-top:10px"><b>${esc(st.err)}</b></div>` : ""}
<button class="btn" style="width:100%;margin-top:12px" ${st.busy ? "disabled" : ""} onclick="chairSend()">${st.busy ? "بيتبعت…" : "أرسل للكاشير"}</button>
<div class="m" style="text-align:center;margin-top:10px">لو النت قطع، بياناتك بتتحفظ على الموبايل وتتبعت لوحدها أول ما النت يرجع.</div>`);
}

function chrDoneHtml() {
  const st = C.chr, d = st.done || {}, n = st.n;
  return `<div class="box" style="text-align:center;border-color:var(--gold,#c9a24a)">
  <div style="font-size:46px;line-height:1">✓</div>
  <h1 style="margin:6px 0">تم التسجيل على كرسي ${num(n)}</h1>
  <div class="m">${esc(st.name)}${st.phone ? " · " + esc(st.phone) : ""}</div>
</div>
<div class="box">
  <b>الخدمات اللي طلبتها</b>
  <div class="m" style="margin-top:6px">${chrNames().map(esc).join(" + ") || "—"}</div>
  ${d.total ? `<div class="tot f" style="margin-top:10px"><span>المجموع التقديري</span><span class="pos-total">${fm(+d.total)}</span></div>` : ""}
</div>
<div class="box"><b>مستني تأكيد الكاشير</b><div class="m">الكاشير هيشوف تسجيلك على كرسي ${num(n)} في شاشته ويأكده بضغطة، وبعدها يبدأ الشغل على طول. لو حابب تغيّر الخدمة، عدّلها من هنا.</div></div>
<button class="btn g" style="width:100%" onclick="chairEdit()">تعديل الاختيار</button>`;
}

function chrQueuedHtml() {
  const st = C.chr;
  return `<div class="box" style="text-align:center;border-color:#b45309">
  <div style="font-size:40px;line-height:1">📶</div>
  <h1 style="margin:6px 0">مفيش نت دلوقتي</h1>
  <div class="m">اسمك ورقمك والخدمات محفوظين على الموبايل. هيتابعوا للكاشير لوحدهم أول ما النت يرجع، ومش محتاج تعمل حاجة.</div>
</div>
<div class="box"><b>كرسي ${num(st.n)}</b><div class="m">${esc(st.name)}${st.phone ? " · " + esc(st.phone) : ""}</div><div class="m">${chrNames().map(esc).join(" + ") || "—"}</div></div>
<div class="chips" style="margin-top:10px"><button class="btn s" onclick="chrFlush(1)">جرّب يبعت دلوقتي</button><button class="btn s g" onclick="chairEdit()">تعديل</button></div>`;
}

function chairEdit() { const st = C.chr; st.sent = 0; st.queued = 0; st.err = ""; chrDraw() }

/* ===== الإرسال ===== */
function chrErr(m) {
  const s = String(m || "");
  if (/Could not find the function|schema cache|PGRST202/i.test(s)) return "التسجيل من الموبايل لسه مش مفعّل في السيستم — كلّم الكاشير يسجّلك";
  if (/مشغول/.test(s)) return "الكرسي ده اتأخد دلوقتي — كلّم الكاشير";
