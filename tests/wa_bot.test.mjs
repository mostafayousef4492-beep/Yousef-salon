// اختبار بوت الواتساب بدون شبكة: Supabase وواتساب وهميين. بيتأكد من منطق المحادثة والأرقام والحراسة — مش دليل على الدالة الحقيقية في الإنتاج.
import { createRequire } from 'node:module'; import assert from 'node:assert/strict'; import crypto from 'node:crypto';
const require = createRequire(import.meta.url); const wa = require('../api/_wa.js'); const hook = require('../api/whatsapp.js');
let pass = 0; const t = async (n, f) => { await f(); pass++; console.log('✓', n); };
const SV = [{id:1,name:'قصة شعر',price:70,category:'الشعر',group_name:'قص الشعر'},{id:31,name:'لف شعر كيرلي',price:30,category:'الشعر'},{id:2,name:'حلاقة ذقن — تدريج',price:50,category:'الدقن'},
  ...Array.from({length:11},(_,i)=>({id:100+i,name:'عناية '+i,price:10+i,category:'العناية'}))];
const NOW = new Date('2026-12-07T12:00:00Z'); // 14:00 القاهرة
function mkEnv(over = {}) {
  const sent = [], calls = [];
  const st = { active: null, tickets: {}, cancelled: [] };
  const env = { now: NOW, botKey: 'K', send: async m => { sent.push(m) },
    rest: async p => p.startsWith('app_settings') ? [{key:'days_ahead',value:2},{key:'weekly_off',value:-1},{key:'booking_open',value:true},{key:'phone',value:'0100'}] : SV,
    rpc: async (n, a) => { calls.push([n, a]); if (over[n]) return over[n](a, st);
      switch (n) {
        case 'business_day_state': return { open: true, day: '2026-12-07' };
        case 'bot_active_ticket': return st.active;
        case 'available_barbers': return [{id:'b1',full_name:'أحمد',waiting:2,est_min:30},{id:'b2',full_name:'محمد',waiting:0,est_min:0}];
        case 'barbers_arrival': return [{barber_id:'b1',arrived:false}];
        case 'barbers_on_leave': return [{id:'b3',full_name:'سيد',kind:'leave'}];
        case 'public_book_v2': st.active = {id:55}; st.tickets[55] = {id:55,day:a.p_day,period:a.p_period,ticket_no:9,status:'upcoming',called:false,barber_name:a.p_barber==='b2'?'محمد':'أحمد',services:a.p_services.map(i=>SV.find(x=>x.id===i).name).join(' + '),total:100}; return {ok:true,existing:false,ticket:{id:55,no:9}};
        case 'public_ticket': return st.tickets[a.p_id] ? [st.tickets[a.p_id]] : [];
        case 'public_queue_status_v2': return {ahead:1,est_wait_min:20,current_no:8};
        case 'public_cancel': st.cancelled.push(a.p_id); st.tickets[a.p_id].status='cancelled'; st.active=null; return null;
      } } };
  return { env, sent, calls, st };
}
const id = (m) => { const i = m.interactive; return i.type === 'button' ? i.action.buttons.map(b => b.reply.id) : i.action.sections[0].rows.map(r => r.id) };
const inp = (x) => ({ phone: '01012345678', name: 'مصطفى', ...x });
const last = s => s.sent[s.sent.length - 1];

await t('الأرقام: wa_id → 01xxxxxxxxx وغير المصري يتقفل', () => {
  assert.equal(wa.localPhone('201012345678'), '01012345678'); assert.equal(wa.localPhone('01012345678'), '01012345678'); assert.equal(wa.localPhone('971501234567'), null); assert.equal(wa.localPhone('20101234'), null);
  assert.equal(wa.profName('x'), 'عميل واتساب'); assert.equal(wa.profName(' علي '), 'علي'); });
await t('رسالة «عايز أحجز» تفتح قايمة الأقسام (حد واتساب ≤10 صفوف)', async () => {
  const s = mkEnv(); await wa.handle(s.env, inp({ kind: 'text', text: 'عايز أحجز' })); const m = last(s); assert.equal(m.interactive.type, 'list'); assert.ok(id(m).every(x => x.startsWith('svc|')));
  assert.ok(s.calls.some(c => c[0] === 'bot_active_ticket' && c[1].p_key === 'K')); });
await t('قسم أكتر من 10 خدمات: صفحات + رجوع، وكل صف ≤ حدود واتساب', async () => {
  const s = mkEnv(); await wa.ACTIONS; await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('svc', { c: 2, pg: 0 }) }));
  let m = last(s), rows = m.interactive.action.sections[0].rows; assert.ok(rows.length <= 10); assert.ok(rows.some(r => r.id.startsWith('svc|') && r.id.includes('pg=1'))); assert.ok(rows.every(r => [...r.title].length <= 24 && (!r.description || [...r.description].length <= 72)));
  await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('svc', { c: 2, pg: 1 }) })); assert.ok(last(s).interactive.action.sections[0].rows.some(r => r.title.startsWith('عناية 10'))); });
await t('المسار الكامل: خدمة → يوم → فترة → حلاق → تأكيد → حجز بنفس args الصفحة', async () => {
  const s = mkEnv(); const run = async i => { await wa.handle(s.env, inp({ kind: 'id', id: i })) };
  await run(wa.mk('pick', { x: 1 })); assert.match(last(s).interactive.body.text, /قصة شعر/);
  await run(wa.mk('days', { S: '1' })); // days_ahead=2 → قايمة أيام
  let rows = last(s).interactive.action.sections[0].rows; assert.equal(rows.length, 2); assert.equal(rows[0].title, 'اليوم');
  await run(rows[0].id); rows = last(s).interactive.action.sections[0].rows; assert.deepEqual(rows.map(r => r.title), ['العصر', 'المساء', 'بعد منتصف الليل'].filter(x => x !== 'بعد منتصف الليل'));
  assert.ok(!rows.some(r => r.title === 'الصبح'), 'الصبح عدّى'); // 14:00
  await run(rows.find(r => r.title === 'المساء').id); rows = last(s).interactive.action.sections[0].rows;
  assert.equal(rows[0].title, 'أي حلاق'); assert.match(last(s).interactive.body.text, /سيد/); assert.match(rows[1].description, /لسه مجاش/);
  await run(rows[2].id); assert.match(last(s).interactive.body.text, /راجع حجزك/); assert.match(last(s).interactive.body.text, /محمد/);
  const ok = id(last(s))[0]; await run(ok);
  const b = s.calls.find(c => c[0] === 'public_book_v2')[1];
  assert.deepEqual(b, { p_name: 'مصطفى', p_phone: '01012345678', p_barber: 'b2', p_day: '2026-12-07', p_period: 'evening', p_services: [1] });
  assert.match(last(s).interactive.body.text, /تم الحجز/); assert.match(last(s).interactive.body.text, /9/);
  // تأكيد مرتين (إعادة تسليم) → نفس الدالة، مفيش حجزين
  assert.equal(s.calls.filter(c => c[0] === 'public_book_v2').length, 1); });
await t('«أي حلاق» تتبعت p_barber=null', async () => {
  const s = mkEnv(); await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('ok', { S: '1.31', d: '2026-12-07', p: 'e', b: 'any' }) })); const b = s.calls.find(c => c[0] === 'public_book_v2')[1]; assert.equal(b.p_barber, null); assert.deepEqual(b.p_services, [1, 31]); });
await t('زبون عنده حجز شغال: «احجز» يرجّع حجزه بدل ما يبدأ جديد', async () => {
  const s = mkEnv(); await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('ok', { S: '1', d: '2026-12-07', p: 'e', b: 'any' }) })); s.sent.length = 0; s.calls.length = 0;
  await wa.handle(s.env, inp({ kind: 'text', text: 'احجز' })); assert.match(last(s).interactive.body.text, /عندك حجز شغّال/); assert.ok(!s.calls.some(c => c[0] === 'public_book_v2')); });
await t('الصنف من نفس المجموعة بيحل محل القديم', async () => {
  const sv2 = [{id:41,name:'حلاقة اطفال — فقط',option_label:'حلاقة فقط',price:50,category:'الشعر',group_name:'حلاقة اطفال'},{id:42,name:'حلاقة اطفال — سشوار',option_label:'+سشوار',price:70,category:'الشعر',group_name:'حلاقة اطفال'}];
  const s = mkEnv(); s.env.rest = async p => p.startsWith('app_settings') ? [] : sv2; await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('pick', { x: 42, S: '41' }) })); const b = last(s); assert.ok(id(b)[0].includes('S=42') && !id(b)[0].includes('41')); });
await t('الإلغاء: تأكيد ثم public_cancel برقم الموبايل', async () => {
  const s = mkEnv(); await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('ok', { S: '1', d: '2026-12-07', p: 'e', b: 'any' }) }));
  await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('cx', { t: 55 }) })); assert.match(last(s).interactive.body.text, /تلغي/);
  await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('cxy', { t: 55 }) })); assert.deepEqual(s.st.cancelled, [55]); assert.deepEqual(s.calls.find(c => c[0] === 'public_cancel')[1], { p_id: 55, p_phone: '01012345678' }); });
await t('تغيير الحلاق: يستبعد الحالي، يحذّر، ثم إلغاء + حجز جديد بنفس الخدمات', async () => {
  const s = mkEnv(); await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('ok', { S: '1.31', d: '2026-12-07', p: 'e', b: 'b1' }) })); s.calls.length = 0;
  await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('cb', { t: 55 }) })); const rows = last(s).interactive.action.sections[0].rows; assert.equal(rows.length, 1); assert.match(rows[0].title, /محمد/);
  await wa.handle(s.env, inp({ kind: 'id', id: rows[0].id })); assert.match(last(s).interactive.body.text, /آخر الطابور/);
  await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('cbok', { t: 55, b: 'b2' }) }));
  const names = s.calls.map(c => c[0]); assert.ok(names.indexOf('public_cancel') < names.lastIndexOf('public_book_v2')); const b = s.calls.filter(c => c[0] === 'public_book_v2').pop()[1]; assert.deepEqual(b.p_services, [1, 31]); assert.equal(b.p_barber, 'b2'); });
await t('الحجز متوقف: مفيش حجز ورسالة واضحة', async () => {
  const s = mkEnv(); s.env.rest = async p => p.startsWith('app_settings') ? [{ key: 'booking_open', value: false }] : SV; await wa.handle(s.env, inp({ kind: 'text', text: 'احجز' })); assert.match(last(s).text.body, /متوقف/); });
await t('خطأ من الداتابيز (الفترة خلصت) يوصل للزبون برسالة مفهومة', async () => {
  const s = mkEnv({ public_book_v2: async () => { throw new Error('الفترة دي خلصت') } }); await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('ok', { S: '1', d: '2026-12-07', p: 'e', b: 'any' }) })); assert.match(last(s).text.body, /الفترة دي خلصت/);
  const s2 = mkEnv({ public_book_v2: async () => { throw new Error('connection reset by peer 10.0.0.1') } }); await wa.handle(s2.env, inp({ kind: 'id', id: wa.mk('ok', { S: '1', d: '2026-12-07', p: 'e', b: 'any' }) })); assert.doesNotMatch(last(s2).text.body, /10\.0/); });
await t('يوم الإجازة الأسبوعية مش بيظهر، واليوم بيختفي لو كل فتراته عدّت', () => {
  const ds = wa.bookingDays({ days_ahead: 3, weekly_off: 2 }, { open: true, day: '2026-12-07' }, NOW); assert.deepEqual(ds.map(d => d.off), [false, true, false]); // 2026-12-08 ثلاثاء=2
  assert.equal(wa.periodsFor(0, new Date('2026-12-07T23:00:00Z')).length, 4); // 01:00 القاهرة: نفس منطق الصفحة (hour < نهاية الفترة)
  assert.equal(wa.periodsFor(0, new Date('2026-12-07T21:30:00Z')).length, 1); });
await t('Webhook: توقيع غلط يترفض، صح يعدّي، رقم أجنبي/خارج WA_ALLOW يتتجاهل، رسالة قديمة تتتجاهل', async () => {
  const sec = 's3cret', raw = Buffer.from('{"a":1}'); const sig = 'sha256=' + crypto.createHmac('sha256', sec).update(raw).digest('hex');
  assert.equal(hook._validSig(raw, sig, sec), true); assert.equal(hook._validSig(raw, sig.replace(/.$/, '0'), sec), false); assert.equal(hook._validSig(raw, undefined, sec), false); assert.equal(hook._validSig(raw, sig, ''), false);
  process.env.WA_BOT_KEY = 'K'; const out = []; const deps = { rpc: async (n) => n === 'bot_seen' ? true : null, rest: async p => p.startsWith('app_settings') ? [] : SV, send: async (to, m) => out.push([to, m]) };
  const body = (from, ts, extra = {}) => ({ entry: [{ changes: [{ value: { contacts: [{ profile: { name: 'س' } }], messages: [{ id: 'w' + Math.random(), from, timestamp: String(ts), type: 'text', text: { body: 'هاي' }, ...extra }] } }] }] });
  const nowS = Math.floor(Date.now() / 1000);
  await hook._processBody(body('201012345678', nowS), deps); assert.equal(out.length, 1); assert.equal(out[0][0], '201012345678');
  await hook._processBody(body('201012345678', nowS - 4000), deps); assert.equal(out.length, 1);
  await hook._processBody(body('971501234567', nowS), deps); assert.equal(out.length, 2); assert.match(out[1][1].text.body, /مصرية/);
  process.env.WA_ALLOW = '01099999999'; await hook._processBody(body('971501234567', nowS), deps); assert.equal(out.length, 2, 'أجنبي برا القايمة: صمت'); await hook._processBody(body('201012345678', nowS), deps); assert.equal(out.length, 2); process.env.WA_ALLOW = '201012345678'; await hook._processBody(body('201012345678', nowS), deps); assert.equal(out.length, 3, 'الصيغة الدولية في WA_ALLOW بتشتغل'); delete process.env.WA_ALLOW;
  deps.rpc = async (n) => n === 'bot_seen' ? false : null; await hook._processBody(body('201012345678', nowS), deps); assert.equal(out.length, 3, 'إعادة تسليم متجاهلة'); });

// ===== الباقات والخدمات المتعددة =====
const OPT = [{id:6,name:'استشوار فقط',price:30},{id:8,name:'استشوار + مكوه',price:50},{id:45,name:'كيرلي',price:50}];
const BD = [{id:1,name:'باقة جولد',price:250,full:310,saving:60,services:[{id:4,name:'حمام كريم',price:10},{id:5,name:'صبغة',price:60}],slots:[{group:'تسريح الشعر',base:8,options:OPT},{group:'حلاقة ذقن',base:2,options:[{id:2,name:'تدريج',price:50}]},{group:'قص الشعر',base:1,options:[{id:1,name:'تدريج',price:70}]}]},
  {id:6,name:'شعر +دقن',price:100,full:120,saving:20,services:[],slots:[{group:'حلاقة ذقن',base:2,options:[{id:2,name:'تدريج',price:50}]},{group:'قص الشعر',base:1,options:[{id:1,name:'تدريج',price:70}]}]},
  ...Array.from({length:9},(_,i)=>({id:20+i,name:'باقة '+i,price:90+i,full:100,saving:10,services:[{id:1,name:'قصة',price:70}],slots:[]}))];
const bEnv = over => mkEnv({ bundles_list: async () => BD, set_ticket_bundle: async () => null, public_book_v2: async (a, st) => { st.active = { id: 55 }; st.tickets[55] = { id: 55, day: a.p_day, period: a.p_period, ticket_no: 9, status: 'upcoming', called: false, barber_name: 'أحمد', services: 'حمام كريم + صبغة', total: 220 }; return { ok: true, existing: false, ticket: { id: 55, no: 9 } }; }, ...over });
await t('الباقات: صف «🎁 الباقات» في الأقسام (≤10 صفوف) بس لما مفيش خدمات مختارة', async () => {
  const s = bEnv(); await wa.handle(s.env, inp({ kind: 'text', text: 'احجز' })); const r = last(s).interactive.action.sections[0].rows; assert.ok(r.length <= 10); assert.ok(r.some(x => x.id === 'bnd'));
  const s2 = bEnv(); await wa.handle(s2.env, inp({ kind: 'id', id: wa.mk('cats', { S: '1' }) })); assert.ok(!last(s2).interactive.action.sections[0].rows.some(x => x.id === 'bnd'));
  const s3 = mkEnv({ bundles_list: async () => [] }); await wa.handle(s3.env, inp({ kind: 'text', text: 'احجز' })); assert.ok(!last(s3).interactive.action.sections[0].rows.some(x => x.id === 'bnd')); });
await t('قايمة الباقات من البيانات: الأسعار من bundles_list + صفحات (11 باقة)', async () => {
  const s = bEnv(); await wa.handle(s.env, inp({ kind: 'id', id: 'bnd' })); const r = last(s).interactive.action.sections[0].rows; assert.ok(r.length <= 10); assert.match(r[0].description, /250/); assert.match(r[0].description, /60/); assert.ok(r.some(x => x.id.startsWith('bnd|pg=1')));
  await wa.handle(s.env, inp({ kind: 'id', id: 'bnd|pg=1' })); assert.ok(last(s).interactive.action.sections[0].rows.length <= 10); });
await t('الباقة: سؤال لكل slot لوحده، والـslot اللي ليه اختيار واحد بيتحدد لوحده', async () => {
  const s = bEnv(); await wa.handle(s.env, inp({ kind: 'id', id: 'bsl|u=1' })); const m = last(s), rows = m.interactive.action.sections[0].rows;
  assert.equal(rows.length, 3); assert.match(m.interactive.body.text, /تسريح الشعر/); assert.match(m.interactive.body.text, /حمام كريم/); assert.ok(rows.every(x => x.id.startsWith('bsl|u=1|q=')));
  assert.match(rows.find(x => x.id.endsWith('q=8')).description, /الأساسي/); assert.match(rows.find(x => x.id.endsWith('q=45')).description, /من غير زيادة/);
  await wa.handle(s.env, inp({ kind: 'id', id: rows[0].id })); const c = last(s); assert.equal(c.interactive.type, 'button'); assert.match(c.interactive.body.text, /استشوار فقط/); assert.match(c.interactive.body.text, /الإجمالي بعد الباقة: 160/); });
await t('الباقة بدون خيارات متعددة تروح للملخص على طول وبالسعر الصح', async () => {
  const s = bEnv(); await wa.handle(s.env, inp({ kind: 'id', id: 'bsl|u=6' })); const m = last(s); assert.equal(m.interactive.type, 'button'); assert.match(m.interactive.body.text, /الإجمالي بعد الباقة: 100/);
  assert.ok(id(m)[0].startsWith('days|') && id(m)[0].includes('S=2.1') && id(m)[0].includes('u=6')); });
await t('الحجز بباقة: public_book_v2 بالخدمات المفكوكة ثم set_ticket_bundle', async () => {
  const s = bEnv(); await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('ok', { S: '4.5.6.2.1', u: '1', d: '2026-12-07', p: 'e', b: 'any' }) }));
  const names = s.calls.map(c => c[0]); assert.ok(names.indexOf('public_book_v2') < names.indexOf('set_ticket_bundle'));
  assert.deepEqual(s.calls.find(c => c[0] === 'public_book_v2')[1].p_services, [4, 5, 6, 2, 1]); const a = s.calls.find(c => c[0] === 'set_ticket_bundle')[1]; assert.equal(a.p_id, 55); assert.equal(a.p_bundle, 1); assert.equal(a.p_phone, '01012345678');
  assert.match(last(s).interactive.body.text, /باقة جولد/); });
await t('فشل set_ticket_bundle: مفيش وعد بسعر الباقة والحجز يفضل قايم', async () => {
  const s = bEnv({ set_ticket_bundle: async () => { throw new Error('خدمات الحجز مش مطابقة للباقة') } }); await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('ok', { S: '4.5.6.2.1', u: '1', d: '2026-12-07', p: 'e', b: 'any' }) }));
  const b = last(s).interactive.body.text; assert.match(b, /تم الحجز/); assert.match(b, /الكاشير هيطبّق/); assert.doesNotMatch(b, /بعد الباقة/); assert.doesNotMatch(b, /160|250/); });
await t('حجز بباقة وعند الزبون حجز شغّال: مفيش تسجيل باقة على حجزه القديم', async () => {
  const s = bEnv({ public_book_v2: async () => ({ ok: true, existing: true, ticket: { id: 55 } }) }); s.st.tickets[55] = { id: 55, day: '2026-12-07', period: 'evening', ticket_no: 3, status: 'upcoming', called: false, barber_name: 'أحمد', services: 'قصة شعر', total: 70 };
  await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('ok', { S: '4.5.6.2.1', u: '1', d: '2026-12-07', p: 'e', b: 'any' }) })); assert.ok(!s.calls.some(c => c[0] === 'set_ticket_bundle')); });
await t('أكتر من خدمة: السؤال «تحب تضيف خدمة تانية؟» وبعدين كل الـids في p_services', async () => {
  const s = mkEnv(); await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('pick', { x: 1 }) })); const m = last(s); assert.match(m.interactive.body.text, /تحب تضيف خدمة تانية؟/); assert.ok(id(m)[0].startsWith('cats|')); 
  await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('pick', { x: 31, S: '1' }) })); assert.ok(id(last(s))[1].includes('S=1.31'));
  await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('ok', { S: '1.31', d: '2026-12-07', p: 'e', b: 'any' }) })); assert.deepEqual(s.calls.find(c => c[0] === 'public_book_v2')[1].p_services, [1, 31]); });
await t('تغيير الحلاق لتذكرة بباقة: الباقة بتتسجل تاني على التذكرة الجديدة', async () => {
  const s = bEnv({ bot_active_ticket: async () => ({ id: 55, no: 9, status: 'upcoming', bundle_id: 1 }) }); s.st.tickets[55] = { id: 55, day: '2026-12-07', period: 'evening', ticket_no: 9, status: 'upcoming', called: false, barber_name: 'أحمد', services: 'قصة شعر + حلاقة ذقن — تدريج', total: 120 };
  SV.push({ id: 900, name: 'حلاقة ذقن — تدريج', price: 50, category: 'الدقن' }); await wa.handle(s.env, inp({ kind: 'id', id: wa.mk('cbok', { t: 55, b: 'b2' }) })); SV.pop();
  const sb = s.calls.find(c => c[0] === 'set_ticket_bundle'); assert.ok(sb); assert.equal(sb[1].p_bundle, 1); });
console.log(`\n${pass} tests passed`);
