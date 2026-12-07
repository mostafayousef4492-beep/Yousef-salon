// مزوّدو خدمة تركيب القصة على الصورة
// workersai = المسار المجاني (Cloudflare Workers AI) — محتاج CF_ACCOUNT_ID + CF_API_TOKEN
// fal       = المسار المدفوع (~0.04$ للصورة) — محتاج FAL_KEY
const CF_MODEL = process.env.CF_MODEL || '@cf/black-forest-labs/flux-2-klein-9b';
// اسم حقل الصورة في الـ multipart مش موثّق في صفحة الموديل، فبيتقدر يتغيّر من الإعدادات
const CF_IMAGE_FIELD = process.env.CF_IMAGE_FIELD || 'input_image_0';

function dataUrlToBuffer(dataUrl) {
  const m = /^data:(image\/(?:jpeg|jpg|png|webp));base64,([A-Za-z0-9+/=\s]+)$/.exec(dataUrl || '');
  if (!m) return null;
  return { mime: m[1] === 'image/jpg' ? 'image/jpeg' : m[1], buf: Buffer.from(m[2].replace(/\s/g, ''), 'base64') };
}

async function runWorkersAI({ prompt, image, mime }) {
  const account = process.env.CF_ACCOUNT_ID;
  const token = process.env.CF_API_TOKEN;
  if (!account || !token) {
    const e = new Error('مسار Cloudflare مش متظبط: محتاج CF_ACCOUNT_ID و CF_API_TOKEN');
    e.code = 'no_provider';
    throw e;
  }
  const form = new FormData();
  form.append('prompt', prompt);
  form.append(CF_IMAGE_FIELD, new Blob([image], { type: mime }), 'face.jpg');
  const r = await fetch(
    'https://api.cloudflare.com/client/v4/accounts/' + account + '/ai/run/' + CF_MODEL,
    { method: 'POST', headers: { Authorization: 'Bearer ' + token }, body: form }
  );
  const text = await r.text();
  let json = null;
  try { json = JSON.parse(text); } catch (e) {}
  if (!r.ok || !json || json.success === false) {
    const detail = (json && json.errors && json.errors[0] && json.errors[0].message) || text.slice(0, 300);
    const e = new Error('Cloudflare رجّع خطأ: ' + detail);
    e.code = 'provider_error';
    throw e;
  }
  const b64 = json.result && (json.result.image || json.result.images && json.result.images[0]);
  if (!b64) { const e = new Error('Cloudflare رجّع رد من غير صورة'); e.code = 'provider_error'; throw e; }
  return 'data:image/png;base64,' + b64;
}

async function runFal({ prompt, image, mime }) {
  const key = process.env.FAL_KEY;
  if (!key) { const e = new Error('مسار fal مش متظبط: محتاج FAL_KEY'); e.code = 'no_provider'; throw e; }
  const r = await fetch('https://fal.run/fal-ai/image-apps-v2/hair-change', {
    method: 'POST',
    headers: { Authorization: 'Key ' + key, 'Content-Type': 'application/json' },
    body: JSON.stringify({ image_url: 'data:' + mime + ';base64,' + image.toString('base64'), prompt })
  });
  const json = await r.json().catch(() => null);
  if (!r.ok || !json) { const e = new Error('fal رجّع خطأ'); e.code = 'provider_error'; throw e; }
  const url = (json.images && json.images[0] && json.images[0].url) || json.image && json.image.url;
  if (!url) { const e = new Error('fal رجّع رد من غير صورة'); e.code = 'provider_error'; throw e; }
  const img = await fetch(url);
  const buf = Buffer.from(await img.arrayBuffer());
  return 'data:image/png;base64,' + buf.toString('base64');
}

async function generate({ prompt, dataUrl }) {
  const parsed = dataUrlToBuffer(dataUrl);
  if (!parsed) { const e = new Error('الصورة مش مقروءة'); e.code = 'bad_image'; throw e; }
  const provider = (process.env.TRYON_PROVIDER || 'workersai').toLowerCase();
  const args = { prompt, image: parsed.buf, mime: parsed.mime };
  const out = provider === 'fal' ? await runFal(args) : await runWorkersAI(args);
  return { image: out, provider };
}

module.exports = { generate };
