// Webhook واتساب Cloud API لحجز الصالون. من غير ذكاء اصطناعي وبدون مكتبات.
// المتغيرات (Vercel → Settings → Environment Variables):
//   WA_VERIFY_TOKEN  كلمة تختارها وتكتبها في Meta وقت تفعيل الـWebhook
//   WA_APP_SECRET    App Secret بتاع تطبيق Meta (للتحقق من توقيع كل رسالة)
//   WA_TOKEN         التوكن الدائم (System User)
//   WA_PHONE_ID      Phone number ID
//   WA_BOT_KEY       المفتاح اللي بيطلع من sql/patch_wa_bot.sql
//   WA_ALLOW         (اختياري) أرقام مسموح لها بس، مفصولة بفاصلة، مثال 01012345678 أو 201012345678 — فاضي = الكل
//   WA_ENABLED       (اختياري) اكتب 0 لإيقاف البوت فورًا من غير حذف حاجة
const crypto = require("crypto");
const wa = require("./_wa");

const SB_URL = process.env.SUPABASE_URL || "https://vjesigpmaddlhupbymoy.supabase.co";
const SB_KEY = process.env.SUPABASE_KEY || "sb_publishable_X1YLnIdUeSuQ5EmIYmztFQ_rIwzHVTX";
const GRAPH = "https://graph.facebook.com/v21.0";

async function sbFetch(path, opt = {}) {
  const r = await fetch(SB_URL + path, { ...opt, headers: { apikey: SB_KEY, Authorization: "Bearer " + SB_KEY, "Content-Type": "application/json", ...(opt.headers || {}) } });
  const t = await r.text(); let j = null; try { j = t ? JSON.parse(t) : null; } catch (_) { }
  if (!r.ok) { const e = new Error((j && (j.message || j.hint)) || "supabase " + r.status); e.code = j && j.code; throw e; }
  return j;
}
const rpc = (name, args) => sbFetch("/rest/v1/rpc/" + name, { method: "POST", body: JSON.stringify(args || {}) });
const rest = path => sbFetch("/rest/v1/" + path);

function readRaw(req) {
  return new Promise((res, rej) => { const c = []; req.on("data", d => c.push(d)); req.on("end", () => res(Buffer.concat(c))); req.on("error", rej); });
}
function validSig(raw, header, secret) {
  if (!secret || !header || !header.startsWith("sha256=")) return false;
  const a = Buffer.from(header.slice(7), "hex"), b = crypto.createHmac("sha256", secret).update(raw).digest();
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
async function sendWa(to, msg) {
  const r = await fetch(`${GRAPH}/${process.env.WA_PHONE_ID}/messages`, { method: "POST", headers: { Authorization: "Bearer " + process.env.WA_TOKEN, "Content-Type": "application/json" }, body: JSON.stringify({ messaging_product: "whatsapp", to, ...msg }) });
  if (!r.ok) console.error("wa send failed", r.status, (await r.text()).slice(0, 300));
}

async function processBody(body, deps) {
  const allow = String(process.env.WA_ALLOW || "").split(",").map(s => wa.localPhone(s.trim())).filter(Boolean); // يقبل 01012345678 أو 201012345678
  for (const en of body.entry || []) for (const ch of en.changes || []) {
    const v = ch.value || {}; const name = v.contacts && v.contacts[0] && v.contacts[0].profile && v.contacts[0].profile.name;
    for (const m of v.messages || []) {
      if (+m.timestamp && Date.now() / 1000 - +m.timestamp > 600) continue; // رسالة قديمة (إعادة تسليم متأخرة)
      const phone = wa.localPhone(m.from);
      const send = msg => deps.send(m.from, msg);
      if (allow.length && !allow.includes(phone)) { console.log("ignored (not in WA_ALLOW)", m.from); continue; } // أول فحص: أي رقم خارج القايمة يتتجاهل (حتى الأجنبي وأحداث الاختبار)
      if (!phone) { await send({ type: "text", text: { body: "الحجز بالواتساب متاح للأرقام المصرية. كلّمنا على الصالون." } }); continue; }
      console.log("wa message", phone, m.type);
      // منع الرد المكرر لو Meta أعادت التسليم (لو الدالة مش موجودة نكمّل عادي)
      try { const first = await deps.rpc("bot_seen", { p_key: process.env.WA_BOT_KEY, p_id: m.id }); if (first === false) continue; } catch (e) { console.error("bot_seen", e.message); }
      let inp = { phone, name, kind: "other" };
      if (m.type === "text") inp = { ...inp, kind: "text", text: m.text && m.text.body };
      else if (m.type === "interactive" && m.interactive) { const r = m.interactive.button_reply || m.interactive.list_reply; if (r) inp = { ...inp, kind: "id", id: r.id }; }
      await wa.handle({ rpc: deps.rpc, rest: deps.rest, send, botKey: process.env.WA_BOT_KEY }, inp);
    }
  }
}

module.exports = async (req, res) => {
  if (req.method === "GET") { // تحقق Meta
    const q = req.query || {};
    if (q["hub.mode"] === "subscribe" && process.env.WA_VERIFY_TOKEN && q["hub.verify_token"] === process.env.WA_VERIFY_TOKEN) return res.status(200).send(String(q["hub.challenge"] || ""));
    return res.status(403).send("forbidden");
  }
  if (req.method !== "POST") return res.status(405).send("method not allowed");
  if (!process.env.WA_APP_SECRET) return res.status(500).send("not configured");
  const raw = await readRaw(req);
  if (!validSig(raw, req.headers["x-hub-signature-256"], process.env.WA_APP_SECRET)) return res.status(401).send("bad signature");
  if (process.env.WA_ENABLED === "0") return res.status(200).send("disabled");
  try { await processBody(JSON.parse(raw.toString("utf8")), { rpc, rest, send: sendWa }); } catch (e) { console.error("wa webhook error", e && e.message); }
  return res.status(200).send("ok"); // دايمًا 200 عشان Meta ما تعيدش الإرسال
};
module.exports.config = { api: { bodyParser: false } };
module.exports._processBody = processBody; module.exports._validSig = validSig;
