// تخصيص النسخة لصالون تاني وقت النشر (Vercel build / GitHub Action) من غير ما نلمس الكود الأصلي.
// الاستخدام:  node scripts/brand.mjs [--config salons/x.json | env SALON_CONFIG_JSON] [--root dir] [--dry]
// من غير config بيخرج بدون أي تغيير (نسخة أبو يوسف الأصلية). الملفات بتتعدّل في مكان النشر المؤقت بس، مش في الريبو.
// ملاحظة: دومينات الإيميل الداخلية (abu-yousef-salon.com) عمدًا مش بتتغيّر — مجرد معرّف داخلي ومش ظاهر، وكل صالون ليه قاعدة بياناته.
import fs from "node:fs"; import path from "node:path";

const args = process.argv.slice(2), arg = k => { const i = args.indexOf(k); return i < 0 ? null : args[i + 1]; };
const root = path.resolve(arg("--root") || "."), dry = args.includes("--dry");
const raw = process.env.SALON_CONFIG_JSON || (arg("--config") && fs.readFileSync(arg("--config"), "utf8"));
if (!raw) { console.log("brand: مفيش config — النسخة الأصلية زي ما هي."); process.exit(0); }
const cfg = JSON.parse(raw);

const DEF = { name: "صالون أبو يوسف", short: "أبو يوسف", persona: "يوسف", address: "المنشية الجديدة، أمام مدرسة الصنايع بنات", phone: "01061815828", supabase_url: "https://vjesigpmaddlhupbymoy.supabase.co", supabase_key: "sb_publishable_X1YLnIdUeSuQ5EmIYmztFQ_rIwzHVTX" };
const must = ["name", "short", "supabase_url", "supabase_key"]; const miss = must.filter(k => !cfg[k]); if (miss.length) { console.error("brand: ناقص في الـconfig:", miss.join(", ")); process.exit(2); }
if (/abu-yousef|vjesigpmaddlhupbymoy/.test(cfg.supabase_url)) { console.error("brand: supabase_url بتاع الإنتاج الأصلي — ممنوع لصالون تاني"); process.exit(2); }

// الترتيب مهم: الأطول الأول
const R = [[DEF.supabase_url, cfg.supabase_url], [DEF.supabase_key, cfg.supabase_key], [DEF.address, cfg.address || ""], [DEF.phone, cfg.phone || ""],
  ["إنت «" + DEF.persona + "»", "إنت «" + (cfg.persona || cfg.short) + "»"], [DEF.name, cfg.name], [DEF.short, cfg.short]];
if (cfg.vapid_public) R.push(["BMqc1dJ5ziNSlqExVRM_Kb83BD7bdCqjpGnq0XCqfy45nUCSOlfq4YifKAHTVrcfp0I17iDZS3Wp6SPBM_2MMUc", cfg.vapid_public]);
if (cfg.project_ref) R.push(["PROJECT_REF: vjesigpmaddlhupbymoy", "PROJECT_REF: " + cfg.project_ref]);

const SKIP = new Set(["node_modules", ".git", "_archive", "sql", "tests", "docs", "salons", "scripts"]);
const EXT = /\.(html|js|ts|css|webmanifest|json|yml|md)$/;
let files = 0, reps = 0; const left = [];
(function walk(d) { for (const e of fs.readdirSync(d, { withFileTypes: true })) {
  if (e.isDirectory()) { if (!SKIP.has(e.name)) walk(path.join(d, e.name)); continue; }
  if (!EXT.test(e.name)) continue; const p = path.join(d, e.name); let s = fs.readFileSync(p, "utf8"), o = s;
  for (const [a, b] of R) if (a && s.includes(a)) { reps += s.split(a).length - 1; s = s.split(a).join(b); }
  if (s !== o) { files++; if (!dry) fs.writeFileSync(p, s); }
  if (/أبو يوسف|ابو يوسف|vjesigpmaddlhupbymoy/.test(s)) left.push(path.relative(root, p));
} })(root);

// أيقونات الصالون: salons/<id>/icons/* بتتنسخ فوق أيقونات الجذر (اختياري)
if (cfg.icons_dir) { const d = path.resolve(root, cfg.icons_dir); if (fs.existsSync(d)) for (const f of fs.readdirSync(d)) if (!dry) fs.copyFileSync(path.join(d, f), path.join(root, f)); }
console.log(`brand: ${files} ملف اتعدّل، ${reps} استبدال${dry ? " (تجربة بدون كتابة)" : ""}.`);
if (left.length) console.log("brand: لسه فيها هوية قديمة (راجعها يدويًا):", left.join(", "));
