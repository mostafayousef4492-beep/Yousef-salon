// POST /api/tryon  { cut: "Low Skin Fade", image: "data:image/jpeg;base64,..." }
// بيرجّع { image, service, style } — المفتاح ساكن هنا على السيرفر، مش في الصفحة
const { resolveStyle, serviceFor, buildPrompt } = require('./_tryon_styles.js');
const { generate } = require('./_tryon_providers.js');

const MAX_BODY = 3 * 1024 * 1024;   // الصورة بتتصغّر في المتصفح قبل الإرسال
const PER_IP_PER_HOUR = 5;
// حد الاستخدام اليومي: من إعدادات Vercel، و45 افتراضيًا (سقف ~97 جنيه/يوم على المسار المدفوع).
// لو رجعنا للمسار المجاني على Cloudflare، حط TRYON_DAILY_CAP=150
const DAILY_CAP = Number(process.env.TRYON_DAILY_CAP || 150);

const hits = new Map();             // ip -> [timestamps]
let dayKey = '';
let dayCount = 0;

function rateLimited(ip) {
  const now = Date.now();
  const today = new Date().toISOString().slice(0, 10);
  if (today !== dayKey) { dayKey = today; dayCount = 0; }
  if (dayCount >= DAILY_CAP) return 'الخدمة وصلت حدّها النهارده، جرّب بكرة.';
  const arr = (hits.get(ip) || []).filter(t => now - t < 3600 * 1000);
  if (arr.length >= PER_IP_PER_HOUR) return 'جرّبت كتير في وقت قصير. استنى شوية وجرّب تاني.';
  arr.push(now); hits.set(ip, arr); dayCount++;
  if (hits.size > 500) hits.clear();
  return null;
}

module.exports = async function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.status(405).json({ error: 'POST only' });
    return;
  }

  let body = req.body;
  if (typeof body === 'string') { try { body = JSON.parse(body); } catch (e) { body = null; } }
  if (!body || typeof body !== 'object') { res.status(400).json({ error: 'طلب غير صالح' }); return; }

  const style = resolveStyle(body.cut);
  if (!style) { res.status(400).json({ error: 'قصة غير معروفة' }); return; }
  if (typeof body.image !== 'string' || body.image.length > MAX_BODY) {
    res.status(413).json({ error: 'الصورة كبيرة أوي — جرّب صورة أصغر' }); return;
  }

  const ip = (req.headers['x-forwarded-for'] || '').split(',')[0].trim() || req.socket?.remoteAddress || 'unknown';
  const limited = rateLimited(ip);
  if (limited) { res.status(429).json({ error: limited }); return; }

  try {
    const started = Date.now();
    const out = await generate({ prompt: buildPrompt(style), dataUrl: body.image, w: Number(body.w) || 0, h: Number(body.h) || 0 });
    const service = serviceFor(style);
    res.status(200).json({
      image: out.image,
      provider: out.provider,
      ms: Date.now() - started,
      service,
      style: { en: style.en, ar: style.ar, cat: style.cat },
      book_url: '/book?service=' + service + '&cut=' + encodeURIComponent(style.en)
    });
  } catch (err) {
    const code = err && err.code;
    if (code === 'no_provider') {
      res.status(503).json({ error: 'خدمة تركيب القصة لسه مش متظبطة على السيرفر', code });
      return;
    }
    if (code === 'bad_image') { res.status(400).json({ error: err.message }); return; }
    if (code === 'image_too_big') { res.status(400).json({ error: err.message, code }); return; }
    console.error('[tryon] provider failed:', err && err.message);
    res.status(502).json({ error: 'مقدرناش نعمل الصورة دلوقتي، جرّب تاني' });
  }
};

