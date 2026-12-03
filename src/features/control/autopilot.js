/* features/control/autopilot.js — التشغيل الذاتي: المالك يحدد السياسة مرة، والسيستم يقرر لوحده في حدودها ويرجعله بالاستثناءات */

const apAMissing=e=>e&&/autopilot_/i.test(e.message||"")&&/(does not exist|schema cache|Could not find)/i.test(e.message||"");
const AP_K={discount:"خصم",void:"إلغاء فاتورة",policy:"تغيير السياسة",mgr_redeem:"استبدال نقاط عميل",mgr_ch:"تحدي موظف",mgr_sredeem:"استبدال نقاط موظف",mgr_openday:"فتح اليوم"},AP_A={book:"الحجوزات والطابور",members:"الأعضاء والمتجر",stock:"المخزون",cash:"الخزنة وقفل اليوم",team:"الفريق",cust:"العملاء",debt:"الديون",cafe:"الكوفي",sec:"الإعدادات والصلاحيات",tasks:"المهام اليومية",purchase:"أوامر الشراء",attend:"الحضور",close:"قفل اليوم",report:"التقارير",retain:"العملاء",anomaly:"حاجات غريبة"},AP_D={approved:"✅ اتنفّذ تلقائي",escalated:"⬆️ اترفع للمالك",error:"⚠️ خطأ",changed:"✎"};
const apN=v=>{const s=String(v??"").trim().replace(/[٠-٩]/g,d=>"٠١٢٣٤٥٦٧٨٩".indexOf(d));const n=Number(s);return s!==""&&Number.isFinite(n)&&n>=0?n:NaN};

V.auto=async function(){
if(!(me.role=="owner"||me.role=="manager"))return put(`<h1>التشغيل الذاتي</h1><p class="m">الشاشة دي للإدارة بس.</p>`);
const{data,error}=await sb.rpc("autopilot_get");
if(error)return put(`<h1>التشغيل الذاتي</h1><p class="m">${apAMissing(error)?"الميزة لسه مش متفعّلة: شغّل ملف patch_autopilot.sql في Supabase الأول.":esc(error.message)}</p>`);
const p=data.policy,own=!!data.owner,L=data.log||[],SG=data.suggestions||[];C.apPol=p;
const row=(t,k,v,sub)=>`<div class="row"><div><b>${t}</b>${sub?`<div class="m">${sub}</div>`:""}</div><div style="text-align:left"><b>${v}</b>${own?` <button class="btn s g" onclick="apEdit('${k}')">تعديل</button>`:""}</div></div>`;
const tg=(t,k,on,sub)=>`<div class="row"><div><b>${t}</b>${sub?`<div class="m">${sub}</div>`:""}</div><div>${own?`<button class="btn s ${on?"":"g"}" onclick="apToggle('${k}')">${on?"شغّال":"مقفول"}</button>`:`<b>${on?"شغّال":"مقفول"}</b>`}</div></div>`;
put(`<h1>التشغيل الذاتي</h1>
<p class="m">انت بتحدد الحدود مرة واحدة، والسيستم بيقرر لوحده جواها من غير ما حد يستنى حد. أي حاجة برّه الحدود بتتوقف وبتوصلك. كل قرار تلقائي بيتسجّل وبيوصلك إشعار. مفيش خصم رواتب ولا جزاءات ولا تغيير عمولات.</p>
${tg("التشغيل الذاتي (الزرار الرئيسي)","enabled",p.enabled,p.enabled?"السيستم بيقرر في حدود السياسة":"مقفول: كل الطلبات بتستنى قرار يدوي زي الأول")}
<h2>الخصومات</h2>
${tg("موافقة تلقائية على الخصم فوق حدّ الكاشير","disc_auto",p.disc_auto)}
${row("أقصى نسبة خصم تلقائي","disc_auto_max_pct",+p.disc_auto_max_pct+"%","فوقها بتستنى قرارك")}
${row("سقف الخصومات التلقائية في اليوم","disc_auto_daily_total",fm(p.disc_auto_daily_total),"إجمالي مبالغ الخصم")}
<h2>إلغاء الفواتير</h2>
${tg("إلغاء تلقائي لغلطة الموظف في فاتورته","void_auto",p.void_auto,"بس لفاتورة الموظف نفسه، واليوم مش مقفول")}
${row("مدة السماح بعد إنشاء الفاتورة","void_auto_minutes",p.void_auto_minutes+" دقيقة")}
${row("أقصى قيمة فاتورة","void_auto_max_total",fm(p.void_auto_max_total))}
${row("أقصى عدد إلغاءات تلقائية في اليوم","void_auto_daily_max",p.void_auto_daily_max)}
<h2>السيستم بدل المدير</h2>
<p class="m">هنا السيستم بينفّذ فعلًا (مش اقتراح) في حدود أرقامك. مفيش أي حركة فلوس، ومفيش قفل يوم (محتاج جرد حقيقي)، ومفيش تأكيد لمدفوعات العملاء.</p>
${tg("السيستم يقوم بدور المدير (الزرار الرئيسي لجزء التنفيذ)","mgr_on",p.mgr_on,p.mgr_on?"شغّال: ينفّذ في الحدود دي":"مقفول")}
${tg("استبدال نقاط العملاء","mgr_redeem",p.mgr_redeem,"بيتحقق من رصيد العميل بنفس دالة التطبيق")}
${row("أقصى عدد استبدال في اليوم","mgr_redeem_daily_max",p.mgr_redeem_daily_max)}
${tg("تأكيد تحديات الموظفين","mgr_ch",p.mgr_ch)}
${row("أقصى عدد تحديات في اليوم","mgr_ch_daily_max",p.mgr_ch_daily_max)}
${tg("استبدال نقاط الموظفين","mgr_sredeem",p.mgr_sredeem)}
${row("أقصى تكلفة نقاط للطلب","mgr_sredeem_max_cost",p.mgr_sredeem_max_cost)}
${row("أقصى عدد طلبات في اليوم","mgr_sredeem_daily_max",p.mgr_sredeem_daily_max)}
${tg("فتح يوم العمل","mgr_openday",p.mgr_openday,"لو مفيش يوم مفتوح، وبشرط إن امبارح اتقفل بالجرد")}
${row("يفتح اليوم بعد الساعة","mgr_open_hour",p.mgr_open_hour+":00")}
<h2>اقتراحات السيستم</h2>
<p class="m">باقي الأقسام «اقتراح فقط»: السيستم يفحص كل 15 دقيقة ويقترح، وإنت بتضغط تم أو تجاهل. مفيش أي حركة فلوس بتتم لوحدها.</p>
${tg("الحجوزات والطابور","book_on",p.book_on,"ينبّه لحجز عدّى ميعاده والعميل لسه ماوصلش")}
${row("التأخير قبل التنبيه","book_late_min",p.book_late_min+" دقيقة")}
${tg("الأعضاء والمتجر","members_on",p.members_on,"اشتراك قرّب يخلص، وحجز منتج واقف من فترة")}
${row("ينبّه قبل انتهاء الاشتراك بـ","mem_expiry_days",p.mem_expiry_days+" يوم")}
${row("حجز المنتج الواقف أكتر من","reserve_days",p.reserve_days+" يوم")}
${tg("المخزون","stock_on",p.stock_on,"خامة وصلت للحد الأدنى")}
${tg("الخزنة وقفل اليوم","cash_on",p.cash_on,"اليوم ماتقفلش، أو فرق في الدُرج")}
${row("ينبّه لو اليوم ماتقفلش بعد الساعة","cash_close_hour",p.cash_close_hour+":00")}
${row("أقصى فرق مقبول في الدُرج","cash_diff_limit",fm(p.cash_diff_limit))}
${tg("الفريق","team_on",p.team_on,"حضور مفتوح من غير انصراف، وتحديات وطلبات نقاط مستنية")}
${row("حضور مفتوح أكتر من","team_open_hours",p.team_open_hours+" ساعة")}
${tg("العملاء","cust_on",p.cust_on,"طلبات استبدال نقاط ومدفوعات العملاء اللي محدش راجعها")}
${tg("الديون","debt_on",p.debt_on,"فواتير آجلة قديمة لسه مسدّدتش")}
${row("الدين القديم بعد","debt_days",p.debt_days+" يوم")}
${tg("الكوفي","cafe_on",p.cafe_on,"منتج كوفي وصل للحد الأدنى")}
${tg("الإعدادات والصلاحيات","sec_on",p.sec_on,"ينبّه لتعديل المدير في الصلاحيات أو المرتبات أو العمولات أو الإعدادات، من غير ما يغيّر حاجة")}
<h2>مزايا المدير الذكي</h2>
<p class="m">كلها تنبيه واقتراح بس: مفيش خصم ولا حركة فلوس بتتم لوحدها.</p>
${tg("متابعة المهام اليومية","tasks_on",p.tasks_on,"مهام ناقصة آخر اليوم، ومهام مستنية تأكيد")}
${row("ينبّه للمهام الناقصة بعد","tasks_late_hour",(p.tasks_late_hour??18)+":00")}
${row("مهمة مستنية تأكيد بعد","tasks_confirm_min",(p.tasks_confirm_min??60)+" دقيقة")}
${tg("أوامر شراء جاهزة","purch_on",p.purch_on,"خامات وصلت للحد الأدنى، متجمّعة على آخر مورد اشتريت منه")}
${row("كمية الطلب = الحد الأدنى ×","purch_cover",p.purch_cover??2)}
${tg("غياب وتأخير الموظفين","att_on",p.att_on,"موظف ماسجّلش حضور أو اتأخر. الخصم وتسجيل الغياب بقرارك")}
${row("ينبّه بعد فتح الصالون بـ","att_absent_min",(p.att_absent_min??60)+" دقيقة")}
${row("أقل تأخير يتنبّه له","att_late_min",(p.att_late_min??15)+" دقيقة")}
${tg("تحضير قفل اليوم","prep_on",p.prep_on,"المتوقع في الدرج والتذاكر المفتوحة، وإنت تدخل الجرد بس")}
${row("يجهّز بعد الساعة","prep_hour",(p.prep_hour??22)+":00")}
${tg("تقرير الصبح والمساء","rep_on",p.rep_on,"ملخص يومي بالمبيعات والمصروفات والحضور والمهام وبيوصلك إشعار")}
${row("تقرير الصبح بعد","rep_morning_hour",(p.rep_morning_hour??9)+":00")}
${row("تقرير المساء بعد","rep_evening_hour",(p.rep_evening_hour??22)+":00")}
${tg("تذكير بالعملاء اللي اختفوا","ret_on",p.ret_on,"قايمة أسبوعية بعملاء كانوا بيجوا وبطّلوا")}
${row("العميل اللي ماجاش من","ret_days",(p.ret_days??45)+" يوم")}
${tg("كشف الحاجات الغريبة","anom_on",p.anom_on,"خصومات كتير من موظف واحد، ومصروف أكبر من المعتاد")}
${row("فواتير بخصم للموظف في اليوم","anom_disc_n",p.anom_disc_n??4)}
${row("المصروف أكبر من المتوسط بـ","anom_exp_mult",(p.anom_exp_mult??3)+"×")}
${row("أقل مصروف يتراجع","anom_exp_min",fm(p.anom_exp_min??200))}
<h2>الاقتراحات المفتوحة</h2>
${SG.length?SG.map(x=>`<div class="row"><div><b>${esc(x.title)}</b><div class="m">${AP_A[x.area]||""}</div><div class="m" style="white-space:pre-line">${esc(x.body||"")}</div></div><div style="text-align:left"><button class="btn s" onclick="apDecide(${x.id},true)">تم</button> <button class="btn s g" onclick="apDecide(${x.id},false)">تجاهل</button></div></div>`).join(""):`<p class="m">مفيش اقتراحات دلوقتي.</p>`}
<h2>سجل القرارات التلقائية</h2>
${L.length?L.map(x=>{const d=x.detail||{};return `<div class="row"><div><b>${AP_K[x.kind]||esc(x.kind)} · ${AP_D[x.decision]||esc(x.decision)}</b><div class="m">${esc(d.why||d.reason||d.err||(d.invoice_no?"فاتورة "+d.invoice_no+" · "+fm(d.total):"")||(d.pct?d.pct+"% · "+fm(d.amount):""))}</div><div class="m">${new Date(x.at).toLocaleString("ar-EG",{dateStyle:"short",timeStyle:"short"})}</div></div></div>`}).join(""):`<p class="m">لسه مفيش قرارات.</p>`}`)};

const AP_LP={tasks_late_hour:"ينبّه للمهام الناقصة بعد الساعة (1 إلى 23)",tasks_confirm_min:"ينبّه لمهمة مستنية تأكيد بعد (دقيقة)",purch_cover:"كمية الطلب = الحد الأدنى × (1 إلى 10)",att_absent_min:"ينبّه لعدم تسجيل الحضور بعد فتح الصالون بـ (دقيقة)",att_late_min:"أقل تأخير يتنبّه له (دقيقة)",prep_hour:"يجهّز قفل اليوم بعد الساعة (0 إلى 23)",rep_morning_hour:"تقرير الصبح بعد الساعة (0 إلى 23)",rep_evening_hour:"تقرير المساء بعد الساعة (0 إلى 23)",ret_days:"العميل اللي ماجاش من (يوم)",anom_disc_n:"عدد الفواتير بخصم للموظف في اليوم قبل التنبيه",anom_exp_mult:"المصروف أكبر من متوسط البند بـ (ضعف)",anom_exp_min:"أقل مبلغ مصروف يتراجع (جنيه)"};
const apIsPlus=k=>/^(tasks|purch|att|prep|rep|ret|anom)_/.test(k);
async function apSave(o){const{error}=await sb.rpc(Object.keys(o).some(k=>k.startsWith("mgr_"))?"autopilot_save_mgr":Object.keys(o).some(apIsPlus)?"autopilot_save_plus":"autopilot_save",{p_policy:o});error?toast(error.message):(toast("اتحفظ ✓"),V.auto())}
async function apDecide(id,ok){const{error}=await sb.rpc("autopilot_suggestion_decide",{p_id:id,p_done:ok});error?toast(error.message):V.auto()}
async function apToggle(k){const p=C.apPol||{},on=!p[k];
if(k=="mgr_on"&&on&&!await askConfirm("تفعيل دور المدير؟ السيستم هينفّذ لوحده: استبدال نقاط العملاء، تأكيد تحديات الموظفين، استبدال نقاط الموظفين، وفتح اليوم، كله في الحدود اللي تحت. مفيش حركة فلوس. راجع الأرقام الأول."))return;
if(k=="enabled"&&on&&!await askConfirm("تشغيل التشغيل الذاتي؟ السيستم هيوافق على الخصومات ويلغي الفواتير لوحده في حدود السياسة اللي تحتها. راجع الأرقام الأول."))return;
apSave({[k]:on})}
async function apEdit(k){const p=C.apPol||{},L={disc_auto_max_pct:"أقصى نسبة خصم تلقائي (%)",disc_auto_daily_total:"سقف الخصومات التلقائية في اليوم (جنيه)",void_auto_minutes:"مدة السماح بعد إنشاء الفاتورة (دقيقة، 0 إلى 240)",void_auto_max_total:"أقصى قيمة فاتورة تتلغي تلقائي (جنيه)",mgr_redeem_daily_max:"أقصى عدد استبدال نقاط عملاء في اليوم",mgr_ch_daily_max:"أقصى عدد تحديات في اليوم",mgr_sredeem_max_cost:"أقصى تكلفة نقاط للطلب الواحد",mgr_sredeem_daily_max:"أقصى عدد طلبات نقاط موظفين في اليوم",mgr_open_hour:"يفتح اليوم بعد الساعة (0 إلى 23)",book_late_min:"التأخير قبل التنبيه (دقيقة، 5 إلى 240)",mem_expiry_days:"قبل انتهاء الاشتراك بكام يوم (1 إلى 60)",reserve_days:"حجز المنتج الواقف أكتر من كام يوم (1 إلى 30)",cash_close_hour:"الساعة (0 إلى 23)",team_open_hours:"حضور مفتوح أكتر من كام ساعة (6 إلى 24)",debt_days:"الدين القديم بعد كام يوم (1 إلى 90)",cash_diff_limit:"أقصى فرق مقبول في الدُرج (جنيه)",void_auto_daily_max:"أقصى عدد إلغاءات تلقائية في اليوم"};
Object.assign(L,AP_LP);const v=apN(await askInput(L[k],String(p[k])));if(Number.isNaN(v))return toast("الرقم غلط");apSave({[k]:v})}
