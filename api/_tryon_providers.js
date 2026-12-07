// مزوّدو خدمة تركيب القصة على الصورة
// workersai = المسار المجاني (Cloudflare Workers AI) — محتاج CF_ACCOUNT_ID + CF_API_TOKEN
// fal       = المسار المدفوع (~0.04$ للصورة) — محتاج FAL_KEY
const CF_MODEL = process.env.CF_MODEL || '@cf/black-forest-labs/flux-2-klein-9b';
// اسم حقل الصورة في الـ multipart مش موثّق في صفحة الموديل، فبيتقدر يتغيّر من الإعدادات
const CF_IMAGE_FIELD = process.env.CF_IMAGE_FIELD || 'input_image_0';
// موديل FLUX.2 klein بياخد لحد 4 صور مرجع بأسماء input_image_0..3،
// وشرط إن كل صورة أصغر من 512x512 — لو أكبر، الموديل بيطنّشها ويرسم وش جديد.
const REF_MAX = 512;

// مقاس الصورة المطلوبة: نفس نسبة صورة العميل، أطول ضلع 1024
function targetSize(w, h) {
  if (!w || !h) return { width: 1024, height: 1024 };
  const k = 1024 / Math.max(w, h);
  const cl = v => Math.min(1920, Math.max(256, Math.round((v * k) / 8) * 8));
  return { width: cl(w), height: cl(h) };
}

// قراءة مقاس الصورة من الهيدر (JPEG/PNG) عشان نتأكد إن المرجع داخل الحد
function imageSize(buf) {
  if (!buf || buf.length < 24) return null;
  if (buf[0] === 0x89 && buf[1] === 0x50) return { w: buf.readUInt32BE(16), h: buf.readUInt32BE(20) };
  if (buf[0] === 0xFF && buf[1] === 0xD8) {
    let i = 2;
    while (i < buf.length - 9) {
      if (buf[i] !== 0xFF) { i++; continue; }
      const m = buf[i + 1];
      const len = buf.readUInt16BE(i + 2);
      if (m >= 0xC0 && m <= 0xCF && m !== 0xC4 && m !== 0xC8 && m !== 0xCC) {
        return { h: buf.readUInt16BE(i + 5), w: buf.readUInt16BE(i + 7) };
      }
      i += 2 + len;
    }
  }
  return null;
}

function dataUrlToBuffer(dataUrl) {
  const m = /^data:(image\/(?:jpeg|jpg|png|webp));base64,([A-Za-z0-9+/=\s]+)$/.exec(dataUrl || '');
  if (!m) return null;
  return { mime: m[1] === 'image/jpg' ? 'image/jpeg' : m[1], buf: Buffer.from(m[2].replace(/\s/g, ''), 'base64') };
}

async function runWorkersAI({ prompt, image, mime, w, h }) {
  const account = process.env.CF_ACCOUNT_ID;
  const token = process.env.CF_API_TOKEN;
  if (!account || !token) {
    const e = new Error('مسار Cloudflare مش متظبط: محتاج CF_ACCOUNT_ID و CF_API_TOKEN');
    e.code = 'no_provider';
    throw e;
  }
  const size = imageSize(image);
  if (size && Math.max(size.w, size.h) > REF_MAX) {
    const e = new Error('الصورة كبيرة على الموديل — حدّث الصفحة وجرّب تاني');
    e.code = 'image_too_big';
    throw e;
  }
  const out = targetSize(w, h);

  // بعض إصدارات الموديل بترفض width/height مع صورة مرجع، فبنجرب بالمقاس
  // الأول، ولو رجع خطأ بنعيد من غير المقاس. الاتنين بيشتغلوا، واحد أنضف.
  async function call(withSize) {
    const form = new FormData();
    form.append('prompt', prompt);
    form.append(CF_IMAGE_FIELD, new Blob([image], { type: mime }), 'face.jpg');
    if (withSize) {
      form.append('width', String(out.width));
      form.append('height', String(out.height));
    }
    const r = await fetch(
      'https://api.cloudflare.com/client/v4/accounts/' + account + '/ai/run/' + CF_MODEL,
      { method: 'POST', headers: { Authorization: 'Bearer ' + token }, body: form }
    );
    const text = await r.text();
    let json = null;
    try { json = JSON.parse(text); } catch (e) {}
    return { ok: r.ok && json && json.success !== false, json, text };
  }

  let res = await call(true);
  if (!res.ok) res = await call(false);
  const { json, text } = res;
  if (!res.ok || !json || json.success === false) {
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

async function generate({ prompt, dataUrl, w, h }) {
  const parsed = dataUrlToBuffer(dataUrl);
  if (!parsed) { const e = new Error('الصورة مش مقروءة'); e.code = 'bad_image'; throw e; }
  const provider = (process.env.TRYON_PROVIDER || 'workersai').toLowerCase();
  const args = { prompt, image: parsed.buf, mime: parsed.mime, w, h };
  const out = provider === 'fal' ? await runFal(args) : await runWorkersAI(args);
  return { image: out, provider };
}

module.exports = { generate };

