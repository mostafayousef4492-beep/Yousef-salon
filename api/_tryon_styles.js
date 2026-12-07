// كتالوج القصص + ربط كل قصة بخدمة قابلة للحجز
// الملف _styles.json متولّد من catalog.html عن طريق scripts/gen-styles.js — شغّله لو ضفت قصص جديدة
const STYLES = require('./_styles.json');

const byName = new Map(STYLES.map(s => [s.en.toLowerCase(), s]));

// كود الخدمة في جدول services (Supabase) حسب نوع القصة
const SERVICE_BY_CATEGORY = {
  Fades: 1,      // قصة شعر
  Classic: 1,
  Modern: 1,
  Military: 1,
  Creative: 1,
  Design: 1,
  Curly: 1,
  Long: 1,
  Beard: 2,      // حلاقة ذقن — تدريج
  Color: 20      // صبغه شعر الوان
};

function resolveStyle(name) {
  if (typeof name !== 'string') return null;
  return byName.get(name.trim().toLowerCase()) || null;
}

function serviceFor(style) {
  return SERVICE_BY_CATEGORY[style.cat] || 1;
}

// برومبت إنجليزي ثابت: بنغيّر الشعر بس، وبنقفل كل حاجة تانية
function buildPrompt(style) {
  return [
    'Edit this portrait photograph of a man.',
    'Keep his face, facial features, identity, skin tone, facial hair, expression, pose, clothing, background and lighting exactly the same.',
    'Change ONLY the hair on his head to a barbershop "' + style.en + '" haircut (' + style.cat + ' family).',
    'Photorealistic barbershop result, natural hair texture, same camera angle, same framing.',
    'Do not change the face. Do not add text, watermarks or extra people.'
  ].join(' ');
}

module.exports = { STYLES, resolveStyle, serviceFor, buildPrompt };
