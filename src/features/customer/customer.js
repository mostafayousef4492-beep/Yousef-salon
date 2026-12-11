/* features/customer/customer.js — تطبيق العميل: حجز، دور، حسابي */

// ================= نظام الدور + العميل (مرة واحدة) =================

const PERIODS=[["morning","الصبح","6ص–12ظ",12],["afternoon","العصر","12–5م",17],["evening","المساء","5م–12",24],["night","بعد منتصف الليل","12–6ص",6]];

const PLB={morning:"الصبح",afternoon:"العصر",evening:"المساء",night:"بعد منتصف الليل"};

const GROOM="خط العريس";
const aheadN=()=>{const n=Math.max(+C.cfg.days_ahead||5,1);return C.b&&C.b.s&&C.b.s.some(id=>{const x=(C.sv||[]).find(y=>y.id==id);return x&&(x.category||"")===GROOM})?n:Math.min(n,1)};
const bkDays=()=>[...Array(aheadN())].map((_,i)=>{const d=bizBase();d.setDate(d.getDate()+i);return{i,iso:d.toLocaleDateString("en-CA"),off:d.getDay()==C.cfg.weekly_off,l:i?d.toLocaleDateString("ar-EG",{weekday:"short",day:"numeric",month:"short"}):"اليوم"}});

// ===== تبويبات تطبيق العميل: عميل عادي / عميل VIP / عريس =====
// التقسيم كله من البيانات: الباقات من bundles_list بالسعر، وخط العريس من قسم الخدمات «خط العريس».
// عتبة VIP قيمة واحدة: app_settings.vip_min_price (الإعدادات ← الحجز)، والافتراضي هنا 200.
// الباقة اللي سعرها بالظبط على العتبة بتظهر في التبويبين مع بعض (عادي وVIP) وهي نفس الباقة مش نسخة.
const TAB={};
const TAB_VIP_DEF=200;
const TAB_NAMES=[["n","عميل عادي"],["v","عميل VIP"],["g","عريس"]];
const TAB_TH=()=>{const v=+((C.cfg||{}).vip_min_price);return v>0?v:TAB_VIP_DEF};
const TAB_ar=s=>String(s??"").replace(/[0-9]/g,d=>"٠١٢٣٤٥٦٧٨٩"[+d]);
const TAB_groomSvc=()=>(C.sv||[]).filter(x=>(x.category||"")===GROOM).sort((a,b)=>(+a.price||0)-(+b.price||0));
// الباقة بتتحسب «عريس» لو اسمها كده أو فيها خدمة من قسم خط العريس — عشان ما تتسرّبش لتبويب VIP
function TAB_isGroom(bd){if(/عريس/.test(bd.name||""))return true;
  return (bd.services||[]).some(s=>{const x=(C.sv||[]).find(y=>y.id==s.id);return x&&(x.category||"")===GROOM})}
// الباقات المسموحة في التبويب: عادي لحد العتبة، VIP من العتبة وفوق (اللي على العتبة في الاتنين)
const TAB_bundles=k=>{const th=TAB_TH();
  return (BN.L||[]).filter(x=>!TAB_isGroom(x)&&(k=="v"?(+x.price||0)>=th:(+x.price||0)<=th)).sort((a,b)=>(+a.price||0)-(+b.price||0))};
TAB.bar=function(b){const t=b.tb||"n";
  return `<div class="hubbar" role="tablist" aria-label="نوع العميل">${TAB_NAMES.map(x=>`<button role="tab" aria-selected="${x[0]==t}" class="chip ${x[0]==t?"sel":""}" onclick="C.b.tb='${x[0]}';drawBk()">${x[1]}</button>`).join("")}</div>`};
// تنبيه صغير: فيه حاجة مختارة من تبويب تاني (الحساب واحد في كل التبويبات)
TAB.other=function(b){const t=b.tb||"n",vis=new Set();
  if(t=="g")TAB_groomSvc().forEach(x=>vis.add(x.id));
  else{TAB_bundles(t).forEach(x=>BN.all(x).forEach(i=>vis.add(i)));
    if(t=="n")(C.sv||[]).forEach(x=>{if((x.category||"")!==GROOM)vis.add(x.id)})}
  const n=(b.s||[]).filter(i=>!vis.has(i)).length;
  return n?`<div class="m" style="margin:2px 0 8px">فيه ${num(n)} مختار من تبويب تاني — بيتحسب في الإجمالي برضه.</div>`:""};
// قائمة الخدمات في تبويب عميل عادي: صفوف كبيرة بدل الشيبس الصغيرة (المنطق في SG.list)
TAB.svcList=function(SV,b){return SG.grid(SV,b.s||[],C.cfg.currency)};
TAB.body=function(b,fm){const t=b.tb||"n";
  if(t=="g")return TAB.groom(b,fm);
  const L=TAB_bundles(t);
  if(t=="v"){const sub=`(من ${fm(TAB_TH())} وفوق)`,bn=L.length?BN.html(b,"tgB",fm,L,sub):"";
    return bn||`<div class="box"><b>مفيش باقات في تبويب VIP دلوقتي</b><div class="m">الباقات اللي من ${fm(TAB_TH())} وفوق بتظهر هنا. الباقي في تبويب «عميل عادي».</div><button class="btn g s" style="margin-top:8px" onclick="C.b.tb='n';drawBk()">شوف باقات عميل عادي</button></div>`}
  // عميل عادي: كل خدمة لوحدها + الباقات لحد العتبة
  const sv=(C.sv||[]).filter(x=>(x.category||"")!==GROOM),bn=L.length?BN.html(b,"tgB",fm,L):"";
  const topc=SG.top(sv,b.s,C.cfg.currency,C.topSvc,C.myTop);
  const svc=sv.length?`<h2>الخدمات <span class="m" style="color:${b.s.length?"var(--mute)":"var(--red)"}">${b.s.length?"✓ اخترت "+b.s.length:"(لازم تختار خدمة واحدة على الأقل)"}</span></h2>${TAB.svcList(sv,b)}`:"";
  if(!bn&&!svc)return `<div class="box"><b>مفيش خدمات متاحة للحجز دلوقتي</b><div class="m">جرّب تاني بعد شوية${C.cfg.phone?` أو كلّمنا على ${esc(C.cfg.phone)}`:""}.</div></div>`;
  return bn+topc+svc};
// تبويب عريس: كروت باقات خط العريس بس (نفس كارت خط العريس اللي في صفحة الحجز)
// عدد الزيارات: من الوصف لو مكتوب فيه، وإلا عدد المراحل اللي بينها • — مفيش رقم من عندنا
TAB_visits=function(d){const s=String(d||"");
  if(/زيارة\s*واحدة|زياره\s*واحده/.test(s))return 1;
  if(/زيارتين|زيارتان/.test(s))return 2;
  const w=s.match(/(تلات|ثلاث|ثلاثة|أربع|اربع|أربعة)\s*زيارات/);
  if(w)return /تلات|ثلاث/.test(w[0])?3:4;
  const n=s.match(/([٠-٩0-9]+)\s*زيارات/);
  if(n)return +String(n[1]).replace(/[٠-٩]/g,c=>"٠١٢٣٤٥٦٧٨٩".indexOf(c));
  const st=s.split("•").map(x=>x.trim()).filter(Boolean);
  return st.length>1?st.length:1};
// سطر المدة: الزيارة والمدة، والمدة بتتقال «للزيارة» لو الباقة أكتر من زيارة
TAB.meta=function(x){const v=TAB_visits(x.description),d=+x.duration_min||0;if(!d)return"";
  const lbl=v==1?"زيارة واحدة":v==2?"زيارتين":TAB_ar(v)+" زيارات";
  return lbl+" · "+TAB_ar(d)+" دقيقة"+(v>1?" للزيارة":"")};
TAB.groom=function(b,fm){const L=TAB_groomSvc();
  if(!L.length)return `<div class="box"><b>قسم خط العريس مش متاح للحجز دلوقتي</b><div class="m">${C.cfg.phone?`كلّمنا على <a href="tel:${esc(C.cfg.phone)}">${esc(C.cfg.phone)}</a> ونظبطهولك.`:"كلّمنا ونظبطهولك."}</div></div>`;
  return `<div class="gr"><div class="gr-h"><div class="gr-t">خط العريس</div><div class="gr-s">قص ودقن وبشرة وفنش لوك<br>والعريس بيتم من أوله لآخره</div><div class="gr-hr"></div></div><div class="gr-cards">`+
    L.map(x=>TAB.card({name:x.name,price:Math.round(x.price).toLocaleString("ar-EG"),meta:TAB.meta(x),
      bullets:TAB.bullets(x.description),on:(b.s||[]).includes(x.id),click:`tgS(${x.id})`})).join("")+
    `</div><div class="gr-foot">الأسعار داخل المحل${+C.cfg.outside_fee>0?` · خارج المحل + ${fm(+C.cfg.outside_fee)}`:""}</div></div>`};
// الوصف المخزّن بيتقري جمل: سطر فيه «:» يبقى عنوان مرحلة، والباقي بنود على «+» — من غير كلام من عندنا
TAB.bullets=function(d){const out=[];
  String(d||"").split(/[\n.•]+|\.\s+/).map(x=>x.trim()).filter(Boolean).forEach(sn=>{
    const i=sn.indexOf(":");
    if(i>0){out.push({lbl:sn.slice(0,i).trim()});sn=sn.slice(i+1)}
    else if(!sn.includes("+")&&sn.length<=20){out.push({lbl:sn});return}
    sn.split("+").map(x=>x.trim()).filter(Boolean).forEach(t=>out.push({t}))});
  return out};
TAB.card=function(o){const li=x=>x.lbl?`<li class="lbl">${esc(TAB_ar(x.lbl))}</li>`:`<li${(x.t||"").length>22?' class="w"':''}>${esc(TAB_ar(x.t))}</li>`;
  return `<button type="button" class="gr-card${o.on?" sel":""}" onclick="${o.click}" aria-pressed="${o.on?"true":"false"}">`+
    `<div class="gr-hd"><div class="gr-name">${esc(o.name)}</div><div class="gr-pr">`+
      `<div class="gr-price"><span class="gr-tick">✓</span>${o.from?'<span class="gr-from">من</span>':""}${o.price}<i>${esc(C.cfg.currency)}</i></div>`+
      (o.dur?`<div class="gr-dur">${o.dur}</div>`:"")+`</div></div>`+
    (o.meta?`<div class="gr-meta">${esc(o.meta)}</div>`:"")+
    (o.bullets&&o.bullets.length?`<ul class="gr-b">${o.bullets.map(li).join("")}</ul>`:"")+
    (o.foot?`<div class="gr-foot-r">${o.foot}</div>`:"")+`</button>`};

V.book=async()=>{if(!C.cfg.booking_open)return put(`<h1>احجز دورك</h1><p class="m">الحجز متوقف حاليًا.</p>`);
const{data}=await sb.from("services").select("*").eq("active",true).order("id");C.sv=data||[];await BN.load(sb);C.b=C.b||{s:[],bd:null,barber:undefined,day:0,period:null};await loadTop();drawBk()};
async function loadTop(){C.topSvc=null;C.myTop=null;try{const{data:t,error}=await sb.rpc("top_services",{p_days:90,p_limit:4});if(!error)C.topSvc=(t||[]).map(x=>+x.service_id)}catch(e){}
try{const{data:h}=await sb.rpc("my_history");const cnt={};(h||[]).filter(x=>x.status=="done").forEach(v=>String(v.services||"").split("+").forEach(n=>{n=n.trim();if(n)cnt[n]=(cnt[n]||0)+1}));const bst=Object.entries(cnt).sort((a,b)=>b[1]-a[1])[0];const sv=bst&&(C.sv||[]).find(s=>String(s.name).trim()===bst[0]);if(sv)C.myTop=sv.id}catch(e){}}

// ---- حجز لشخص تابع (ابن/أخ من غير موبايل): كل تابع ملف لوحده ----
async function loadDeps(){C.deps=C.deps||[];try{const{data,error}=await sb.rpc("my_dependents");C.depsOff=!!error;C.deps=error?[]:(data||[])}catch(e){C.depsOff=true}if(C.b)drawBk()}
function depBox(){const b=C.b,D=C.deps||[];if(C.depsOff)return"";
  return `<h2>الحجز لمين؟</h2><div class="chips"><button class="chip ${!b.for?"sel":""}" onclick="C.b.for=null;drawBk()">أنا</button>${D.map(d=>`<button class="chip ${b.for==d.id?"sel":""}" onclick="C.b.for=${d.id};drawBk()">${esc(d.name)}</button>`).join("")}<button class="chip" onclick="addDep()">+ شخص تاني (ابن/أخ)</button></div>${b.for?`<div class="m" style="margin:4px 0">الحجز بإسم «${esc((D.find(d=>d.id==b.for)||{}).name||"")}» ونقاطه وزياراته ليه لوحده. <a href="#" onclick="remDep();return false">مسح الشخص ده</a></div>`:""}`}
async function addDep(){const n=(await askInput("اسم الشخص (ابن/أخ... اللي مفيش معاه موبايل)")||"").trim();if(!n)return;const{data,error}=await sb.rpc("add_dependent",{p_name:n});if(error)return toast(/Could not find the function/i.test(error.message||"")?"الميزة دي لسه ما اتفعلتش":error.message);await loadDeps();C.b.for=data;drawBk()}
async function remDep(){const id=C.b&&C.b.for;if(!id||!await askConfirm("تمسح الشخص ده؟"))return;const{error}=await sb.rpc("remove_dependent",{p_id:id});if(error)return toast(error.message);C.b.for=null;await loadDeps()}
function drawBk(){if(C.deps===undefined)loadDeps();if(C.myco===undefined){C.myco=null;coMy().then(()=>{if(C.myco&&typeof tab!="undefined"&&tab=="book")drawBk()})}const b=C.b,days=bkDays(),sv0=C.sv.filter(x=>b.s.includes(x.id)),dur0=sv0.reduce((a,x)=>a+(+x.duration_min||0),0);if(b.day>=days.length){b.day=0;b.period=null;b.barber=undefined}
if(b.urgent)return drawUrg();
put(`<div class="booking-hero"><div class="hello">أهلاً ${esc((me.full_name||"").split(" ")[0])}</div><h1>احجز دورك</h1><div class="booking-badges"><span class="tag">${sv0.length?num(sv0.length)+" خدمة":"اختار خدماتك"}</span>${dur0?`<span class="tag">~${num(dur0)} دقيقة</span>`:""}</div></div>${C.cfg.urgent_enabled!==false?`<button class="row premium-cta" style="cursor:pointer;width:100%;text-align:right;border-color:var(--red)" onclick="C.b.urgent=1;C.b.barber=undefined;drawBk()"><div><b>⚡ محتاج تدخل دلوقتي؟ (دخول مستعجل)</b><div class="m">بتدخل بعد اللي على الكرسي مباشرة بعد موافقة الصالون · الخدمة بـ ×${+C.cfg.urgent_multiplier||2}</div></div></button>`:""}${TAB.bar(b)}${coBanner()}${+C.cfg.outside_fee>0?`<div style="display:grid;grid-template-columns:1fr 1fr;gap:8px;margin:10px 0"><button class="chip ${b.out?"":"sel"}" style="justify-content:center;min-height:44px" onclick="C.b.out=0;drawBk()"><b>🏪 داخل المحل</b></button><button class="chip ${b.out?"sel":""}" style="justify-content:center;min-height:44px" onclick="C.b.out=1;drawBk()"><b>🏠 خارج المحل</b><span class="m">+ ${fm(+C.cfg.outside_fee)}</span></button></div>`:""}${TAB.other(b)}${TAB.body(b,fm)}${BN.summary(b,C.sv,fm,"drawBk")}${b.out&&+C.cfg.outside_fee>0?`<div class="row"><span>🏠 خدمة خارج المحل</span><b>+ ${fm(+C.cfg.outside_fee)}</b></div>`:""}
${depBox()}<h2>اليوم</h2><div class="chips">${days.map(x=>`<button class="chip ${b.day==x.i?"sel":""}" ${x.off?"disabled":""} onclick="C.b.day=${x.i};C.b.period=null;C.b.barber=undefined;drawBk()">${x.l}</button>`).join("")}</div>
<h2>الفترة</h2><div class="chips">${PERIODS.map(p=>`<button class="chip ${b.period==p[0]?"sel":""}" ${b.day==0&&new Date().getHours()>=p[3]?"disabled":""} onclick="C.b.period='${p[0]}';C.b.barber=undefined;drawBk()">${p[1]} <span class="m">${p[2]}</span></button>`).join("")}</div><div id="bl"></div>`);if(b.period)loadBarbers()}

function tgS(id){const b=C.b;b.s=SG.tog(b.s,id,C.sv);BN.sync(b);drawBk()}
function tgB(id){BN.pick(C.b,id);drawBk()}

function barberLoad(x){const n=+x.waiting||0;return (n?`<b style="color:var(--gold,#c9a24a)">معاه ${n} ${n==1?"زبون":n==2?"زبونين":"زباين"}</b>`:`<b style="color:var(--ok,#6fe3a4)">فاضي دلوقتي</b>`)+` · ~${x.est_min||0} دقيقة`}
async function arrMap(day){try{const{data,error}=await sb.rpc("barbers_arrival",{p_day:day});if(error||!data)return{};const m={};data.forEach(r=>{m[r.barber_id]=r.arrived});return m}catch(e){return{}}}
const arrTag=(m,id)=>m[id]===false?` <small style="font-weight:400;color:var(--gold,#c9a24a)">⏳ لسه مجاش</small>`:m[id]===true?` <small style="font-weight:400;color:var(--ok,#6fe3a4)">✅ وصل</small>`:"";
async function lvList(day){try{const{data}=await sb.rpc("barbers_on_leave",{p_day:day});return data||[]}catch(e){return[]}}
function lvRows(V,L){const ids=new Set((L||[]).map(x=>x.id));return V.filter(x=>!ids.has(x.id)).map(x=>`<div class="row" style="opacity:.55"><b>${esc(x.full_name)}</b><span class="m">${x.kind=="leave"?"🌴 في إجازة"+(x.back_on?" · يرجع "+x.back_on:""):"🌴 راحة النهارده"}</span></div>`).join("")}
async function loadBarbers(){const b=C.b,d=bkDays()[b.day];const{data,error}=await sb.rpc("available_barbers",{p_day:d.iso,p_period:b.period});if(error)return toast(error.message);
const AR=await arrMap(d.iso),LV=await lvList(d.iso),L=data||[],sel=v=>b.barber===v?"border-color:var(--gold);box-shadow:0 0 0 2px var(--gold-soft,rgba(201,162,75,.22)) inset;":"";
const sv=C.sv.filter(x=>b.s.includes(x.id)),tot=BN.calc(b,C.sv).total+(b.out&&+C.cfg.outside_fee>0?+C.cfg.outside_fee:0),dur=sv.reduce((a,x)=>a+x.duration_min,0);
$("bl").innerHTML=`<h2>الحلاق</h2>`+(L.length?`<button class="row barber-option" style="cursor:pointer;${sel(null)}" onclick="C.b.barber=null;loadBarbers()"><b>أي حلاق (الأقل زحمة)</b><span class="m">أسرع دور</span></button>`+L.map(x=>`<button class="row barber-option" style="cursor:pointer;${sel(x.id)}" onclick="C.b.barber='${x.id}';loadBarbers()"><b>${esc(x.full_name)}${arrTag(AR,x.id)}</b><span class="m">${barberLoad(x)}</span></button>`).join("")+lvRows(LV,L)+`<button class="btn" style="width:100%;margin-top:8px" ${b.s.length&&b.barber!==undefined?"":"disabled"} onclick="bookNow()">تأكيد وخد رقم دورك · ${fm(tot)} · ~${dur} دقيقة</button>`:`<p class="m">مفيش حلاق متاح في الفترة دي، جرّب فترة تانية.</p>`+lvRows(LV,L))}

const curPer=()=>{const h=new Date().getHours();return h>=6&&h<12?"morning":h>=12&&h<17?"afternoon":h>=17?"evening":"night"};
function drawUrg(){const b=C.b,m=+C.cfg.urgent_multiplier||2;
put(`<div class="hello">أهلاً ${esc((me.full_name||"").split(" ")[0])}</div><h1>⚡ دخول مستعجل</h1><div class="box" style="border-color:var(--red)"><div class="m">هتدخل بعد اللي على الكرسي مباشرة لو الصالون وافق على طلبك. حساب الخدمات بيتضرب في ${m}.</div></div><h2>الخدمات <span class="m" style="color:${b.s.length?"var(--mute)":"var(--red)"}">${b.s.length?"✓ اخترت "+b.s.length:"(لازم تختار خدمة)"}</span></h2>${SG.render(C.sv,b.s,(x,s,sh)=>`<button class="chip ${s?"sel":""}" onclick="tgS(${x.id})">${esc(sh?SG.label(x):x.name)} · ${x.price}</button>`)}<div id="bl"></div><button class="btn g" style="width:100%;margin-top:8px" onclick="C.b.urgent=0;drawBk()">‹ رجوع للحجز العادي</button>`);loadUrgBarbers()}
async function loadUrgBarbers(){const b=C.b,m=+C.cfg.urgent_multiplier||2;const{data,error}=await sb.rpc("available_barbers",{p_day:bizToday(),p_period:curPer()});if(error||!$("bl"))return;
const AR=await arrMap(bizToday()),L=data||[],sel=v=>b.barber===v?"border-color:var(--gold);box-shadow:0 0 0 2px rgba(201,162,75,.22) inset;":"",tot=C.sv.filter(x=>b.s.includes(x.id)).reduce((a,x)=>a+x.price,0)*m;
$("bl").innerHTML=`<h2>الحلاق</h2>`+(L.length?`<button class="row barber-option" style="cursor:pointer;${sel(null)}" onclick="C.b.barber=null;loadUrgBarbers()"><b>أي حلاق متاح</b></button>`+L.map(x=>`<button class="row barber-option" style="cursor:pointer;${sel(x.id)}" onclick="C.b.barber='${x.id}';loadUrgBarbers()"><b>${esc(x.full_name)}${arrTag(AR,x.id)}</b><span class="m">${x.waiting} في الدور</span></button>`).join("")+`<button class="btn" style="width:100%;margin-top:8px;background:var(--red);color:#fff" ${b.s.length&&b.barber!==undefined?"":"disabled"} onclick="urgNow()">⚡ اطلب دخول مستعجل · ${fm(tot)}</button>`:`<p class="m">مفيش حلاق متاح دلوقتي.</p>`)}
async function urgNow(){const b=C.b;if(!b.s.length)return toast("اختار خدمة واحدة على الأقل");const m=+C.cfg.urgent_multiplier||2,tot=C.sv.filter(x=>b.s.includes(x.id)).reduce((a,x)=>a+x.price,0)*m;
if(!await askConfirm("تطلب دخول مستعجل؟\nالحساب هيبقى "+fm(tot)+" (الخدمات ×"+m+"). الطلب بيستنى موافقة الصالون."))return;
const{error}=await sb.rpc("request_urgent",{p_barber:b.barber||null,p_services:b.s});if(error)return toast(/Could not find the function/i.test(error.message||"")?"الخدمة دي لسه ما اتفعلتش":error.message);C.b=null;toast("اتبعت طلبك المستعجل ⚡ استنى موافقة الصالون");go("queue")}

async function bookNow(){const b=C.b,d=bkDays()[b.day];if(!b.s.length)return toast("اختار خدمة واحدة على الأقل");const{data:tid,error}=await sb.rpc("book_ticket",{p_barber:b.barber||null,p_day:d.iso,p_period:b.period,p_services:b.s,...(b.for?{p_for:b.for}:{})});
if(error)return toast(error.code=="23505"?"حد حجز قبلك، جرّب تاني":/p_for/.test(error.message||"")?"الميزة دي لسه ما اتفعلتش":error.message);if(b.bd&&!(await BN.attach(sb,b,tid)))toast("اتحجز دورك، بس الباقة ماتسجّلتش — قول للكاشير");if(b.out&&+C.cfg.outside_fee>0){const{error:oe}=await sb.rpc("set_ticket_outside",{p_id:tid,p_outside:true});if(oe)toast("اتحجز دورك، بس «خارج المحل» ماتسجّلتش — قول للكاشير")}C.b=null;toast("تم الحجز ✓ ده رقم دورك");go("queue")}

function namesBox(L){if(!L||!L.length)return"";const ST={in_service:"على الكرسي دلوقتي",checked_in:"وصل ومستني",upcoming:"مستني"};return `<div class="box" style="margin:10px 0"><b>اللي قبلك (${L.length})</b>${L.map((x,i)=>`<div class="row" style="margin-top:6px"><div><span class="m">${i+1}.</span> <b>${esc(x.name||"عميل")}</b></div><span class="tag">${ST[x.status]||""}</span></div>`).join("")}<div class="m" style="margin-top:6px">بنعرض الاسم الأول بس لخصوصية الزباين.</div></div>`}
V.queue=async()=>{const{data:h}=await sb.rpc("my_history");const L=h||[],act=L.find(x=>["upcoming","checked_in","in_service"].includes(x.status)),fin=L.find(x=>x.status=="done"&&!x.rated&&x.day==bizToday());
if(act){const{data:q}=await sb.rpc("queue_status",{p_id:act.id});if(!q?.[0])return;const qs=q[0];try{const{data:v2,error:e2}=await sb.rpc("queue_status_v2",{p_id:act.id});if(!e2&&v2){qs.ahead=v2.ahead;qs.est_min=v2.est_wait_min;qs.current_no=v2.current_no;qs.ticket_no=v2.ticket_no;qs.ticket_code=v2.ticket_code;qs.near_turn=v2.near_turn;qs.barber_arrived=v2.barber_arrived}}catch(e){}try{const{data:tq}=await sb.from("ticket_transfers").select("id").eq("appointment_id",act.id).eq("status","pending").maybeSingle();qs.trq=tq?tq.id:null}catch(e){}try{const{data:ug}=await sb.rpc("my_urgent");qs.urg=ug}catch(e){}try{const{data:nq}=await sb.rpc("queue_names",{p_id:act.id});qs.names=Array.isArray(nq)?nq:[]}catch(e){qs.names=[]}startNotif();drawQ(qs);clearInterval(C.poll);C.poll=setInterval(()=>tab=="queue"&&($("app").classList.add("still"),V.queue()),8000);return}
if(fin){if(await payGate(fin.id))return;return rateView2(fin.id)}
const ns=L[0]&&L[0].status=="no_show"&&L[0].day==bizToday();
put(`<h1>دوري</h1>${unratedBox(L)}<div class="box" style="text-align:center">${ns?`<p class="m" style="color:var(--red)">اتلغى دورك لأنك ما حضرتش في الميعاد.</p>`:""}<p class="m">مفيش دور نشط دلوقتي.</p><button class="btn" onclick="go('book')">احجز دورك</button></div>`)};

async function eta(st){const{error}=await sb.rpc("ticket_eta",{p_id:C.qid,p_state:st});error?toast(error.message):(toast(st=="arrived"?"تمام، الصالون عرف إنك وصلت":"تمام، مستنينك"),V.queue())}

async function cancelT(){if(!await askConfirm("تلغي الحجز؟"))return;const{error}=await sb.rpc("cancel_my_appt",{p_id:C.qid});error?toast(error.message):go("book")}

// ---- الدفع قبل التقييم: كاش أو فودافون كاش أو إنستا باي (يدوي: الزبون يحوّل ويكتب رقم العملية أو يبعت صورة، والكاشير يتأكد ويقفل الفاتورة) ----
C.paySkip=C.paySkip||{};
const PAYCH={vodafone_cash:"فودافون كاش",instapay:"إنستا باي"};
// لينك الدفع الشخصي بتاع الصالون (إنستاباي) — بيفتح التطبيق ببياناته، والعميل بيكتب المبلغ والرقم السري
const IP_PAYLINK="https://ipn.eg/S/mostafayousef3132/instapay/1IjxVm";
async function payGate(id){if(C.paySkip[id])return false;let b=null,cl=null;
  try{const r=await sb.rpc("ticket_bill",{p_id:id});b=r.data}catch(e){}
  if(!b||b.paid||!(+b.total>0))return false;
  try{const r=await sb.rpc("my_pay_claim",{p_appt:id});cl=r.data}catch(e){}
  if(cl&&cl.status=="paid")return false;
  C.PY={id,total:+b.total,cl,vf:String(C.cfg.vodafone_cash_number||"").trim(),ip:String(C.cfg.instapay_address||"").trim(),handle:String((cl&&cl.handle)||"").trim(),ch:null,open:cl&&cl.status=="pending"?1:0};drawPay();return true}
const payTarget=ch=>{const Y=C.PY;return ch=="instapay"?Y.ip:Y.vf};
function drawPay(){const Y=C.PY;let h=`<h1 style="text-align:center">حساب تذكرتك</h1><div class="box" style="text-align:center"><div class="m">المطلوب</div><b style="font-size:30px">${fm(Y.total)}</b></div>`;
  if(Y.cl&&Y.cl.status=="pending")h+=`<div class="box" style="margin-top:10px"><b>📲 بلّغنا الكاشير بتحويلك</b><div class="m">${PAYCH[Y.cl.channel]||PAYCH.vodafone_cash} · رقم العملية: <b dir="ltr">${esc(Y.cl.ref)}</b> · ${fm(Y.cl.amount)}<br>الكاشير هيتأكد من وصول الفلوس ويقفل حسابك. مش محتاج تستنى هنا.</div></div>`;
  else{if(Y.cl&&Y.cl.status=="rejected")h+=`<div class="box" style="margin-top:10px;border-color:var(--red,#c0392b)"><b>الكاشير ماقدرش يتأكد من التحويل</b><div class="m">راجع رقم العملية أو ادفع كاش للكاشير.</div></div>`;
    h+=`<h2>هتدفع إزاي؟</h2><button class="btn" style="width:100%;margin:6px 0" onclick="payCash()">💵 كاش للكاشير</button>`;
    if(Y.vf)h+=`<button class="btn g" style="width:100%;margin:6px 0" onclick="C.PY.open=1;C.PY.ch='vodafone_cash';drawPay()">📲 فودافون كاش</button>`;
    if(Y.ip)h+=`<button class="btn g" style="width:100%;margin:6px 0" onclick="C.PY.open=1;C.PY.ch='instapay';drawPay()">🏦 إنستا باي</button>`;
    const ch=Y.open&&Y.ch?Y.ch:"",tgt=ch?payTarget(ch):"";
    if(tgt)h+=`<div class="box" style="margin-top:8px"><div class="m">1) ${ch=="instapay"?"حوّل المبلغ ده من تطبيق إنستاباي:":"ادفع "+fm(Y.total)+" من تطبيق فودافون كاش:"}</div>${ch=="instapay"?`<a class="btn" href="${IP_PAYLINK}" target="_blank" rel="noopener" style="display:block;text-align:center;margin:8px 0">🏦 ادفع بإنستا باي</a><div class="m" style="text-align:center" dir="ltr">${esc(tgt)}</div><div class="m" style="margin-top:4px">اكتب ${fm(Y.total)} جوه إنستاباي، وبعد ما تحوّل كمّل من تحت.</div>`:`<a class="btn" href="http://vf.eg/vfcash?id=mt&amp;qrId=997Ni2" target="_blank" rel="noopener" style="display:block;text-align:center;margin:8px 0">💳 ادفع بفودافون كاش</a><div style="text-align:center;margin:6px 0"><b dir="ltr" style="font-size:22px;letter-spacing:1px">${esc(tgt)}</b> <button class="btn s g" onclick="payCopy()">نسخ الرقم</button></div><div class="m" style="text-align:center">أو حوّل ${fm(Y.total)} على الرقم ده من تطبيق فودافون كاش.</div>`}${ch=="instapay"?`<div class="box" style="margin-top:8px"><div class="m">عايز تدفع من غير سكرين؟ سيب رقمك أو عنوان إنستا باي، والكاشير يبعتلك طلب تحصيل بالمبلغ بالظبط:</div><input id="py_h" placeholder="name@instapay" dir="ltr" value="${esc(Y.handle||"")}" style="margin:6px 0"><div class="m">أو رقم موبايل بيبدأ بـ 01</div><button class="btn" style="width:100%" onclick="payAsk()">ابعت الطلب للكاشير</button>${Y.handle?`<div class="m" style="margin-top:6px">اتبعت ✓ الكاشير هيبعتلك طلب تحصيل على <b dir="ltr">${esc(Y.handle)}</b></div>`:""}</div>`:""}${Y.man?`<div class="m">2) اكتب رقم العملية من رسالة التأكيد:</div><input id="py_r" placeholder="رقم العملية" dir="ltr" style="margin:6px 0"><button class="btn" style="width:100%" onclick="paySend()">حوّلت — ابعت للكاشير</button>`:`<div class="m">2) ارفق صورة (اسكرين) رسالة تأكيد التحويل كاملة:</div>${Y.prev?`<img src="${Y.prev}" alt="صورة التحويل" style="width:96px;height:96px;object-fit:cover;border-radius:12px;display:block;margin:6px 0">`:""}<label class="btn g" style="display:block;text-align:center;margin:6px 0;cursor:pointer">${Y.img?"✅ تم اختيار الصورة — تبدّلها":"📷 ارفق صورة التحويل"}<input type="file" id="py_f" accept="image/*" onchange="payPick(this)" style="display:none"></label><button class="btn" style="width:100%" ${Y.img&&!Y.busy?"":"disabled"} onclick="payProof()">${Y.busy?"بنتحقق من الصورة…":"حوّلت — ابعت الصورة للتحقق"}</button><div class="m" style="margin-top:6px">السيستم بيقرا رقم العملية والمبلغ من الصورة وبيتأكد منهم. الصورة بتتبعت لـ Google (Gemini) لقراءتها وبتتحفظ عند الصالون كإثبات للدفع.</div>`}<div class="m" style="margin-top:6px">الفلوس بتتحوّل من موبايلك أنت، والحساب بيتقفل بعد ما الكاشير يتأكد من وصولها.</div></div>`}
  h+=`<button class="btn s g" style="width:100%;margin-top:12px" onclick="payNext()">كمّل للتقييم ←</button>`;put(`<div id="payflow">`+h+`</div>`)}
function payCash(){toast("ادفع للكاشير كاش 💵");payNext()}
function payNext(){C.paySkip[C.PY.id]=1;rateView2(C.PY.id)}
async function payCopy(){const v=String(payTarget(C.PY.ch)||"");try{navigator.clipboard.writeText(v).then(async ()=>toast("اتنسخ ✓"))}catch(e){await askInput("انسخ:",v)}}
// صورة التحويل بتتصغّر لـ 1400 بكسل JPEG على جهاز العميل قبل ما تتبعت
function payPick(inp){const f=inp.files&&inp.files[0];if(!f)return;if(!/^image\//.test(f.type))return toast("اختار صورة");
  const r=new FileReader();r.onload=()=>{const im=new Image();im.onload=()=>{const k=Math.min(1,1400/Math.max(im.width,im.height)),cv=document.createElement("canvas");cv.width=Math.max(1,Math.round(im.width*k));cv.height=Math.max(1,Math.round(im.height*k));cv.getContext("2d").drawImage(im,0,0,cv.width,cv.height);const u=cv.toDataURL("image/jpeg",0.8);C.PY.img=u.split(",")[1];C.PY.prev=u;drawPay()};im.onerror=()=>toast("الصورة مش مفهومة، جرّب تاني");im.src=r.result};r.readAsDataURL(f)}
async function payProof(){const Y=C.PY;if(Y.busy||!Y.img)return;Y.busy=true;drawPay();
  try{const{data,error}=await sb.functions.invoke("verify_pay_proof",{body:{appt:Y.id,mime:"image/jpeg",image:Y.img,channel:Y.ch||"vodafone_cash"}});Y.busy=false;
    if(error){let m="حصلت مشكلة، جرّب تاني",st=0;try{st=error.context.status;const j=await error.context.json();if(j&&j.error)m=j.error}catch(e){}
      if(st>=500)Y.man=1;drawPay();return toast(m+(st>=500?" — تقدر تكتب رقم العملية بإيدك":""))}
    Y.cl=data;Y.img=null;Y.prev=null;toast("اتبعت للكاشير ✓");drawPay()}catch(e){Y.busy=false;Y.man=1;drawPay();toast("مفيش اتصال، جرّب تاني")}}
async function paySend(){const r=($("py_r").value||"").trim();if(r.length<4)return toast("اكتب رقم العملية من الرسالة");const{data,error}=await sb.rpc("submit_pay_claim",{p_appt:C.PY.id,p_ref:r,p_channel:C.PY.ch||"vodafone_cash"});if(error)return toast(/submit_pay_claim|PGRST202|42883/.test(error.code+" "+error.message)?"الخدمة دي لسه مش متفعّلة":error.message);C.PY.cl=data;toast("اتبعت للكاشير ✓");drawPay()}
async function payAsk(){const el=$("py_h"),h=((el&&el.value)||"").trim();if(h.length<3)return toast("اكتب رقمك أو عنوان إنستا باي");const{data,error}=await sb.rpc("set_pay_handle",{p_appt:C.PY.id,p_handle:h});if(error)return toast(/set_pay_handle|PGRST202|42883/.test(error.code+" "+error.message)?"الخدمة دي لسه مش متفعّلة":error.message);C.PY.handle=(data&&data.handle)||h;toast("تمام، الكاشير هيبعتلك طلب تحصيل ✓");drawPay()}
// تقييم زيارة فاتت: متاح في أي وقت بعد ما الحلقة تخلص (ساعة أو يوم أو أكتر)، مرة واحدة لكل حلقة، والنقاط بتنزل مرة واحدة مع التقييم (السيرفر بيمنع التكرار)
const unratedList=L=>(L||[]).filter(x=>x.status=="done"&&!x.rated).slice(0,5);
function unratedBox(L){const u=unratedList(L);if(!u.length)return"";
  return `<div class="box"><b>قيّم زياراتك واكسب ${C.cfg.review_bonus} نقطة على كل تقييم 🎁</b>${u.map(x=>`<div class="row" style="align-items:center"><div><b>${esc(x.day||"")}</b><div class="m">${esc(x.services||"")}${x.barber_name?" مع "+esc(x.barber_name):""}</div></div><button class="btn s" onclick="rateStart(${x.id})">قيّم ⭐</button></div>`).join("")}</div>`}
async function rateStart(id){if(window.svcClose)try{svcClose()}catch(e){}if(await payGate(id))return;rateView2(id)}
function rateView2(id){C.R2={id,b:0,s:0,p:0,tg:[],note:""};drawR2()}

const stars=(k,v)=>`<div class="stars" style="text-align:center">${[1,2,3,4,5].map(i=>`<button class="${v>=i?"on":""}" aria-label="${i}" onclick="C.R2.${k}=${i};drawR2()">★</button>`).join("")}</div>`;

function drawR2(){const R=C.R2,tags=["نظافة المكان","دقة الدور","مهارة الحلاق","سعر مناسب","تعامل راقي"];
put(`<h1 style="text-align:center">خلصت؟ قيّم تجربتك</h1><p class="m" style="text-align:center">هتاخد ${C.cfg.review_bonus} نقطة هدية على تقييمك 🎁</p><h2>الحلاق</h2>${stars("b",R.b)}<h2>الخدمة</h2>${stars("s",R.s)}<h2>المكان</h2>${stars("p",R.p)}<div class="chips" style="margin-top:8px">${tags.map(t=>`<button class="chip ${R.tg.includes(t)?"sel":""}" onclick="C.R2.tg=C.R2.tg.includes('${t}')?C.R2.tg.filter(x=>x!='${t}'):[...C.R2.tg,'${t}'];drawR2()">${t}</button>`).join("")}</div><input placeholder="ملاحظات (اختياري)" value="${esc(R.note)}" oninput="C.R2.note=this.value"><button class="btn s g" style="width:100%;margin-top:8px" onclick="go('mine')">هقيّم بعدين</button><button class="btn" style="width:100%" ${R.b&&R.s&&R.p?"":"disabled"} onclick="sendR2()">إرسال</button>`)}

async function sendR2(){const R=C.R2;const{error}=await sb.rpc("rate_ticket",{p_appt:R.id,p_barber:R.b,p_service:R.s,p_place:R.p,p_tags:R.tg,p_note:R.note});error?toast(error.message):(toast("شكرًا! اتضافت نقاط لحسابك 🎁"),go("loy"))}

V.mine=async()=>{const{data:h}=await sb.rpc("my_history");C.hist=h||[];const L=h||[],dn=L.filter(x=>x.status=="done"),paid=dn.reduce((a,x)=>a+(+x.paid||0),0);
put(`<h1>حجوزاتي</h1>${unratedBox(L)}<div style="display:grid;grid-template-columns:repeat(3,1fr);gap:8px"><div class="box" style="text-align:center"><div class="m">زياراتك</div><b>${dn.length}</b></div><div class="box" style="text-align:center"><div class="m">آخر زيارة</div><b style="font-size:13px">${dn[0]?.day||"—"}</b></div><div class="box" style="text-align:center"><div class="m">إجمالي دفعك</div><b style="font-size:14px">${fm(paid)}</b></div></div><h2>السجل</h2>`+(L.length?L.map(x=>`<div class="row" role="button" tabindex="0" style="cursor:pointer" onclick="cdVisit(${x.id})"><div><b>${x.day||""}</b> · ${PLB[x.period]||""} · دور ${x.ticket_no||"-"}<div class="m">${esc(x.services)} مع ${esc(x.barber_name||"-")}</div></div><div style="text-align:left"><span class="tag">${ST[x.status]}</span>${x.paid!=null?`<div><b>${fm(x.paid)}</b></div>`:""}${x.points?`<div class="m">+${x.points} نقطة</div>`:""}</div></div>`).join(""):`<p class="m">لسه معندكش حجوزات.</p>`))};

const RSN={purchase:"شراء",welcome:"هدية التسجيل",review:"تقييم",referral:"دعوة صديق",birthday:"هدية عيد ميلاد",visit:"مكافأة زيارات",redeem:"استبدال مكافأة",adjust:"تعديل من الإدارة",wheel:"لفة عجلة الحظ",challenge:"تحدي ABO YOUSEF",challenge_spin:"لفة عجلة التحدي"};

async function redeem(id){if(!await askConfirm("تستبدل النقاط دي؟"))return;const{data,error}=await sb.rpc("redeem_reward",{p_reward:id});error?toast(error.message):(toast("كود الكوبون: "+data),V.loy())}

V.menu=async()=>{await coMy();const{data}=await sb.from("services").select("*").eq("active",true).order("category").order("price");C.svcs={};(data||[]).forEach(x=>C.svcs[x.id]=x);
const g={};(data||[]).forEach(x=>(g[x.category||"خدمات"]=g[x.category||"خدمات"]||[]).push(x));
const O=["الشعر","الدقن","الصبغات","التصفيف","العناية","إضافات"],rk=k=>{const i=O.indexOf(k);return i<0?99:i};
const PAL=["#c9a35a","#4f9d8b","#8a6fd1","#d1785a","#5a86c9","#b0658f","#6fa84f"];
const tile=x=>`<button type="button" onclick="cdSvc(${x.id})" style="display:flex;flex-direction:column;justify-content:center;gap:2px;min-height:46px;padding:5px 7px;border-radius:10px;border:1px solid var(--line,#2a2f3a);background:rgba(255,255,255,.03);text-align:right;line-height:1.15"><span style="font-size:12px;font-weight:700;overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical">${esc(x.name)}</span><span style="font-size:11px;opacity:.72">${coPrice(x)}</span></button>`;
put(`<h1>منيو الخدمات</h1>${coBanner()}<a class="btn s g" href="/catalog" style="display:inline-block;margin-bottom:8px;text-decoration:none">✂ كتالوج القصات</a>`+`<div style="display:flex;flex-direction:column;gap:10px">`+Object.entries(g).sort((a,b)=>rk(a[0])-rk(b[0])).map(([k,a],i)=>SG.sec(k,({"الشعر":"✂️","الدقن":"🧔","الصبغات":"🎨","التصفيف":"💇","العناية":"🧖","إضافات":"➕"})[k]||"•",PAL[i%PAL.length],a.map(tile).join(""))).join("")+`</div>`)};


function arrivalBox(s){if(s.barber_arrived===false)return `<div class="box" role="status" style="margin:10px 0"><b>⏳ الصنايعي لسه مجاش</b><div class="m">حجزك متسجّل وفي الطابور، والحالة بتتحدّث لوحدها أول ما يوصل</div></div>`;if(s.barber_arrived===true)return `<div class="box" role="status" style="margin:10px 0"><b>✅ الصنايعي وصل</b></div>`;return ""}
function drawQ(s){C.qid=s.id;C.qcur=s;const st=s.status,steps=[["مستني دورك",1],["اتنادى عليك",s.called||st!="upcoming"],["وصلت الصالون",st=="checked_in"||st=="in_service"],["بدأت الخدمة",st=="in_service"],["خلصت — ادفع عند الكاشير",s.finished]];
let cur=-1;steps.forEach((x,i)=>{if(x[1])cur=i});
put(`<div class="hello">دورك مع ${esc(s.barber_name)}</div><h1>دوري</h1>
<div class="pass"><div class="pass-top"><div class="m">رقم دورك</div><div class="pass-no" dir="ltr">${s.ticket_code||(s.ticket_no==null?"—":num(s.ticket_no))}</div><div class="m">${PLB[s.period]} · ${s.day}</div></div><div class="perf"></div>
<div class="pass-bot"><div><div class="m">بيحلق دلوقتي</div><b class="big2">${s.current_no?"#"+num(s.current_no):"—"}</b></div><div><div class="m">قدامك</div><b class="big2">${s.ahead==null?"—":num(s.ahead)}</b></div><div><div class="m">الوقت المتوقع</div><b class="big2">${s.est_min==null?"—":num(s.est_min)+"<small> دقيقة</small>"}</b></div></div></div>
<div class="row" style="margin-top:14px"><span>${esc(s.services)}</span><b style="color:var(--gold2);font-family:var(--display);font-size:20px">${fm(s.total)}</b></div>
${namesBox(s.names)}
${arrivalBox(s)}
${s.near_turn&&!s.called&&st=="upcoming"?`<div class="nearbox" role="status"><div><b>اقترب دورك</b><div class="m">جهّز نفسك وتعالى الصالون</div></div></div>`:""}
${s.called&&st=="upcoming"?`<div class="callbox"><b>اتنادى عليك</b><div class="m" style="margin:2px 0 10px">قولنا إنت فين</div><div class="chips" style="margin:0"><button class="btn" ${s.eta=="on_way"?"disabled":""} onclick="eta('on_way')">أنا في الطريق</button><button class="btn" style="background:linear-gradient(180deg,#52C08C,#2E8B5E);color:#fff" onclick="eta('arrived')">وصلت</button></div></div>`:""}
<ul class="tl">${steps.map((x,i)=>`<li class="${x[1]?(i==cur?"now":"done"):""}">${x[0]}</li>`).join("")}</ul>
${!s.called&&st=="upcoming"?`<button class="btn g" style="width:100%" onclick="cancelT()">إلغاء الحجز</button>`:""}
${st=="upcoming"||st=="checked_in"?(s.trq?`<div class="box" style="margin-top:8px"><div class="m">طلب النقل لحلاق تاني مستني موافقة</div><button class="btn s g" onclick="trCancel(${s.trq})">إلغاء الطلب</button></div>`:`<button class="btn g" style="width:100%;margin-top:8px" onclick="trForm()">أطلب حلاق تاني</button><div id="trf"></div>`):""}`)}

// طلب نقل لحلاق تاني (بيحتاج موافقة الحلاق أو المدير؛ التذكرة بتفضل مكانها لحد الموافقة)
async function trForm(){const s=C.qcur,e=$("trf");if(!s||!e)return;if(e.innerHTML)return e.innerHTML="";const{data}=await sb.rpc("available_barbers",{p_day:s.day,p_period:s.period});const L=(data||[]).filter(b=>b.full_name!=s.barber_name);e.innerHTML=L.length?`<div class="box" style="margin-top:8px"><div class="m">اختار الحلاق اللي عايز تنتقل له</div><div class="chips">${L.map(b=>`<button class="chip" onclick="trSend('${b.id}')">${esc(b.full_name)} · قدامه ${num(b.waiting)}</button>`).join("")}</div></div>`:`<p class="m">مفيش حلاق تاني متاح دلوقتي.</p>`}

async function trSend(b){const{error}=await sb.rpc("request_transfer",{p_id:C.qid,p_to:b,p_reason:null});error?toast(error.message):(toast("اتبعت الطلب، مستني الموافقة"),V.queue())}

async function trCancel(id){const{error}=await sb.rpc("cancel_transfer_request",{p_req:id});error?toast(error.message):V.queue()}


V.loy=async()=>{const{data:{user}}=await sb.auth.getUser();const{data:c}=await sb.from("customers").select("id,name,phone,points,lifetime_points,visits").eq("user_id",user.id).single();
const[{data:tr},{data:rw},{data:vo},{data:lg},{data:hi}]=await Promise.all([sb.rpc("loyalty_tier",{p_life:c.lifetime_points}),sb.from("loyalty_rewards").select("*").eq("active",true).order("cost"),sb.from("loyalty_redemptions").select("code,loyalty_rewards(name)").eq("customer_id",c.id).eq("status","active"),sb.from("loyalty_ledger").select("*").eq("customer_id",c.id).order("created_at",{ascending:false}).limit(15),sb.rpc("my_history")]);
const t=tr[0],pct=t.next_at?Math.min(100,c.lifetime_points/t.next_at*100):100,g=C.cfg;C.rws={};(rw||[]).forEach(x=>C.rws[x.id]=x);C.lc=c;C.lgs=lg||[];
const mvP=(lg||[]).map(l=>({t:l.created_at||"",kind:"pts",txt:((l.reason=="adjust"&&l.note&&l.note.trim())||RSN[l.reason]||l.reason||""),pts:l.points})),mvV=(hi||[]).filter(x=>x.status=="done").map(x=>({t:x.completed_at||x.day||"",kind:"visit",txt:(x.services||"زيارة"),day:x.day||""})),mvAll=[...mvP,...mvV].sort((x,y)=>String(y.t).localeCompare(String(x.t))).slice(0,15),mvBlock=`<h2>آخر الحركات</h2>`+(mvAll.length?mvAll.map(m=>m.kind=="visit"?`<div class="row"><div>✂ ${esc(m.txt)}<div class="m">زيارة · ${esc(m.day)}</div></div><b style="opacity:.65">زيارة</b></div>`:`<div class="row"><div>${esc(m.txt)}<div class="m">${m.t?new Date(m.t).toLocaleDateString("ar-EG"):""}</div></div><b style="color:${m.pts>0?"var(--ok)":"var(--red)"}">${m.pts>0?"+":""}${m.pts}</b></div>`).join(""):`<p class="m">لسه مفيش حركات.</p>`);
put(`<button class="row" role="button" tabindex="0" style="cursor:pointer;width:100%;text-align:right;align-items:center;margin-bottom:10px" onclick="go('mv')"><div><b>آخر الحركات</b><div class="m">حركات النقاط والزيارات</div></div><span class="tag" aria-hidden="true">‹</span></button><div class="vip"><div class="vip-top"><span class="vip-brand">${esc(g.salon_name)}</span><span class="vip-tier">${t.name}${t.mult>1?" · ×"+t.mult:""}</span></div><div class="vip-pts">${num(c.points)}<small>نقطة</small></div><div class="vip-bar"><i style="width:${pct}%"></i></div><div class="vip-foot"><span>${t.next_at?"باقي "+num(t.next_at-c.lifetime_points)+" نقطة للمستوى الجاي":"وصلت لأعلى مستوى"}</span><span>${esc(c.name)} · ${esc((c.phone||"").slice(-4))}</span></div></div>
${vo?.length?`<h2>كوبوناتك — قدّم الكود للكاشير</h2>`+vo.map(v=>`<div class="row" role="button" tabindex="0" style="cursor:pointer" onclick="cdCoupon('${esc(v.code)}','${esc(v.loyalty_rewards.name).replace(/'/g,"")}')"><span>${esc(v.loyalty_rewards.name)}</span><b style="font-family:var(--display);font-size:24px;letter-spacing:3px;color:var(--gold2)">${v.code}</b></div>`).join(""):""}
<h2>استبدل نقاطك</h2>`+(rw||[]).map(x=>`<div class="row" role="button" tabindex="0" style="cursor:pointer" onclick="cdReward(${x.id})"><div><b>${esc(x.name)}</b><div class="m">${x.cost} نقطة · تفاصيل ‹</div></div><button class="btn s" ${c.points<x.cost?"disabled":""} onclick="event.stopPropagation();redeem(${x.id})">استبدل</button></div>`).join("")+`<button class="btn g" style="margin-top:10px;width:100%" onclick="svcRedeem()">✂ استبدل نقاطك بخدمة</button><div id="refbox"></div><h2>إزاي تكسب نقاط؟</h2><div class="box m" style="line-height:2">كل ${g.points_per_currency} ${g.currency} = نقطة (× مستواك)<br>${g.review_bonus} نقطة على كل تقييم<br>${g.visit_bonus_points} نقطة كل ${g.visit_bonus_every} زيارات<br>${g.welcome_bonus} نقطة هدية التسجيل<br>ادعي صاحبك: انت وهو تاخدوا نقاط لما يدفع أول فاتورة (لو البرنامج شغّال)</div>`);drawRef()};

V.mv=async()=>{const{data:{user}}=await sb.auth.getUser();
const{data:c}=await sb.from("customers").select("id").eq("user_id",user.id).maybeSingle();if(!c)return put(`<p class="m">مفيش حساب عميل.</p>`);
const[{data:lg},{data:hi}]=await Promise.all([sb.from("loyalty_ledger").select("*").eq("customer_id",c.id).order("created_at",{ascending:false}).limit(150),sb.rpc("my_history")]);
const MV=[...(lg||[]).map(l=>({t:l.created_at||"",k:"pts",txt:((l.reason=="adjust"&&l.note&&l.note.trim())||RSN[l.reason]||l.reason||""),pts:l.points})),
...(hi||[]).filter(x=>x.status=="done").map(x=>({t:x.completed_at||x.day||"",k:"visit",txt:"زيارة — "+(x.services||"زيارة")}))]
.sort((x,y)=>String(y.t).localeCompare(String(x.t)));
const MN=["يناير","فبراير","مارس","أبريل","مايو","يونيو","يوليو","أغسطس","سبتمبر","أكتوبر","نوفمبر","ديسمبر"];
let out="",lastM="";
MV.forEach(m=>{const d=m.t?new Date(m.t):null,mi=d&&!isNaN(d)?d.getMonth()+"-"+d.getFullYear():"";
 if(mi&&mi!==lastM){lastM=mi;out+=`<div style="margin:14px 2px 4px;font-size:12px;font-weight:800;opacity:.65">${MN[d.getMonth()]} ${d.getFullYear()}</div>`}
 const day=d&&!isNaN(d)?d.getDate()+"/"+(d.getMonth()+1):"";
 out+=m.k=="visit"
  ?`<div style="display:flex;align-items:center;gap:8px;padding:7px 2px;border-bottom:1px solid var(--line,#232936)"><span style="flex:1;min-width:0;font-size:13px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">✂ ${esc(m.txt)}</span><span style="font-size:11px;opacity:.55;white-space:nowrap">${day}</span><b style="min-width:44px;text-align:left;font-size:12px;opacity:.55">زيارة</b></div>`
  :`<div style="display:flex;align-items:center;gap:8px;padding:7px 2px;border-bottom:1px solid var(--line,#232936)"><span style="flex:1;min-width:0;font-size:13px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(m.txt)}</span><span style="font-size:11px;opacity:.55;white-space:nowrap">${day}</span><b style="min-width:44px;text-align:left;font-size:14px;color:${m.pts>0?"var(--ok,#2ea66b)":"var(--red,#d9534f)"}">${m.pts>0?"+":""}${m.pts}</b></div>`});
put(`<h1>آخر الحركات</h1>`+(out||`<p class="m">لسه مفيش حركات.</p>`)+`<button class="btn g s" style="margin-top:14px;width:100%" onclick="go('loy')">رجوع لحسابي</button>`)};
async function startNotif(){if(C.nch||APP_MODE!="customer")return;try{const{data:{user}}=await sb.auth.getUser();if(!user)return;C.nch=sb.channel("cn-"+user.id).on("postgres_changes",{event:"INSERT",schema:"public",table:"customer_notifications"},p=>{const n=p.new||{};toast((n.title||"")+(n.body?" — "+n.body:""));try{if(window.Notification&&Notification.permission=="granted")new Notification(n.title||"",{body:n.body||""})}catch(e){}tab=="queue"&&V.queue()}).subscribe();if(window.Notification&&Notification.permission=="default")Notification.requestPermission()}catch(e){}}

// ===== حسابي (العميل): النقاط + بياناتي + المنيو + خروج في مكان واحد =====

const loy0=V.loy;

V.loy=async()=>{await loy0();if(tab!="loy")return;const{data:{user}}=await sb.auth.getUser(),{data:c}=await sb.from("customers").select("name,phone,visits").eq("user_id",user.id).maybeSingle();if(!c||tab!="loy")return;const pf=await myProfile(true);if(tab!="loy")return;
await coMy();if(tab!="loy")return;$("app").insertAdjacentHTML("afterbegin",myPhotoBox(pf));$("app").insertAdjacentHTML("beforeend",`<h2>بياناتي</h2><div class="box"><b>${esc(c.name)}</b><div class="m" dir="ltr" style="text-align:right">${esc(c.phone||"")}</div><div class="m">${c.visits||0} زيارة</div></div>${coMyBox()}<div class="chips" style="margin-top:10px"><button class="btn g" onclick="go('menu')">منيو الخدمات</button><button class="btn s g" onclick="go('out')">تسجيل خروج</button></div>`)};

function okFlash(t,m){const d=document.createElement("div");d.className="okf";d.setAttribute("role","status");d.innerHTML=`<div class="okc"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg></div><b>${esc(t)}</b><div class="m">${esc(m||"")}</div>`;document.body.appendChild(d);setTimeout(()=>d.classList.add("out"),1100);setTimeout(()=>d.remove(),1400)}

// كود العميل السري: بيظهر بضغطة زرار بس (مش مكشوف على الشاشة)

function refMsg(r,nm){return (nm?nm+" بيدعوك":"تعالى")+" تجرّب صالون أبو يوسف ✂️\nسجّل من الرابط ده وهتاخد "+r.points+" نقطة بعد أول زيارة 🎁\n"+location.origin+"/?ref="+encodeURIComponent(r.code)+"\n(أو اكتب كود الدعوة: "+r.code+")"}
const RFS={registered:["سجّل","لسه ما زارش"],visited:["زار","مستني أول فاتورة"],rewarded:["اتكافأتوا","✅"]};
async function refList(){try{const{data,error}=await sb.rpc("my_referral_list");const e=$("reflist");if(error||!e||!(data||[]).length)return;e.innerHTML=`<h2>دعواتي</h2><div class="box">${data.map(x=>`<div class="row"><div><b>${esc(x.first_name||"عميل")}</b><div class="m">${new Date(x.created_at).toLocaleDateString("ar-EG")}</div></div><span class="tag">${x.status=="rewarded"?"✅ اتكافأتوا":x.status=="visited"?"زار · مستني الفاتورة":"سجّل · لسه ما زارش"}</span></div>`).join("")}</div>`}catch(e){}}
async function drawRef(){const o=$("refbox");if(!o)return;const{data:r,error}=await sb.rpc("my_referral");if(error||!r||r.enabled===false)return;
let nm="";try{nm=String((await myProfile()).name||"").trim().split(/\s+/)[0]||""}catch(e){}
const msg=refMsg(r,nm);
window._refMsg=msg;
o.innerHTML=`<h2>ادعي صاحبك واكسبوا نقاط 🎁</h2><div class="box"><div class="m">كودك — لما صاحبك يدفع أول فاتورة، هو ياخد ${r.points} نقطة وانت تاخد ${r.referrer_points}</div><div class="code-big" dir="ltr">${esc(r.code)}</div><div class="chips"><a class="btn s" target="_blank" rel="noopener" href="https://wa.me/?text=${encodeURIComponent(msg)}">ابعت على واتساب</a><button class="btn s g" onclick="copyRef()">نسخ الدعوة</button></div><div class="m" style="margin-top:8px">دعيت ${r.invited} · اتكافأوا ${r.rewarded} · كسبت ${r.earned} نقطة</div></div>`+(r.can_apply?`<div class="box" style="margin-top:8px"><div class="m">جاي عن طريق صاحبك؟ اكتب كود الدعوة أو رقم موبايله</div><input id="refin" placeholder="كود أو رقم الموبايل" autocomplete="off"><button class="btn s" onclick="applyRef()">تأكيد</button></div>`:r.referrer?`<div class="m" style="margin-top:8px">جيت عن طريق: ${esc(r.referrer)}</div>`:"")+`<div id="reflist"></div>`;refList()}
async function svcRedeem(){const{data,error}=await sb.rpc("redeem_service_options");if(error)return toast(error.message);window._svcOpts=data.items||[];
dsOpen("استبدال النقاط بخدمة",`<div class="m" style="margin-bottom:8px">نقاطك: <b>${num(data.points)}</b> — اختار الخدمة، النقاط بتتخصم من حسابك وتدفع الباقي عند الكاشير.</div>`+(window._svcOpts.length?window._svcOpts.map(x=>`<div class="row"><div><b>${esc(x.name)}</b><div class="m">السعر ${fm(x.price)} · ${x.ok?`هتستخدم ${num(x.use)} نقطة ${+x.pay?"وتدفع "+fm(x.pay):"والخدمة ببلاش"}`:`محتاج ${num(x.min)} نقطة على الأقل`}</div></div><button class="btn s" ${x.ok?"":"disabled"} onclick="svcRedeemGo(${x.id})">استبدل</button></div>`).join(""):dsEmpty("مفيش خدمات متاحة.")),{list:1})}
async function svcRedeemGo(id){const x=(window._svcOpts||[]).find(z=>z.id==id);if(!x||!await askConfirm(`تستبدل ${x.use} نقطة بخصم ${x.discount} على «${x.name}»؟\nهتدفع ${x.pay} عند الكاشير.`))return;const{data,error}=await sb.rpc("redeem_service",{p_service:id});if(error)return toast(error.message);
dsOpen("تم الاستبدال ✓",`<div class="box" style="text-align:center"><div class="m">قدّم الكود للكاشير</div><div style="font-family:var(--display);font-size:34px;letter-spacing:4px;color:var(--gold2);margin:8px 0">${esc(data.code)}</div><div class="m">${esc(data.service)} · السعر ${fm(data.price)}<br>اتخصم ${num(data.points_used)} نقطة (خصم ${fm(data.discount)})<br><b>المطلوب منك دفعه: ${fm(data.pay)}</b></div></div>`);V.loy()}
function copyRef(){try{navigator.clipboard.writeText(window._refMsg).then(()=>toast("اتنسخت ✓"),()=>toast("مقدرتش أنسخ"))}catch(e){toast("مقدرتش أنسخ")}}
async function applyRef(){const v=($("refin")?.value||"").trim();if(!v)return toast("اكتب الكود أو الرقم");const{data,error}=await sb.rpc("apply_referral",{p_key:v});if(error)return toast(error.message);toast("تم ✓ هتاخد نقاطك بعد أول فاتورة (دعوة "+data+")");drawRef()}


// بانر حالة الطلب المستعجل فوق صفحة الدور
const drawQ0=drawQ;drawQ=function(qs){drawQ0(qs);const u=qs&&qs.urg;if(!u||!u.state)return;const a=$("app");if(!a)return;
a.insertAdjacentHTML("afterbegin",`<div class="box" style="border-color:var(--red);margin-bottom:10px"><b>⚡ ${u.state=="requested"?"طلبك المستعجل في انتظار موافقة الصالون":u.state=="approved"?"اتوافق على دخولك المستعجل — هتدخل بعد اللي على الكرسي مباشرة":"الصالون ماقدرش يوافق على المستعجل، دورك العادي محفوظ"}</b>${u.state=="approved"?`<div class="m">حساب الخدمات ×${+u.multiplier||2}</div>`:""}</div>`)};

// حجوزات التابعين النشطة تحت صفحة الدور، مع إلغاء
(()=>{const q=V.queue;if(!q)return;V.queue=async()=>{await q();try{const{data,error}=await sb.rpc("my_family_tickets");if(error||!data||!data.length||!$("app"))return;
  $("app").insertAdjacentHTML("beforeend",`<div class="box" style="margin:10px 0"><b>حجوزات الأشخاص التابعين</b>${data.map(t=>`<div class="row" style="margin-top:6px"><div><b>${esc(t.person)}</b><div class="m">دور #${t.ticket_no||"-"} · ${t.day} · ${PLB[t.period]||""}${t.barber?" · "+esc(t.barber):""}</div></div>${t.status=="upcoming"?`<button class="btn s g" onclick="cancelDep(${t.id})">إلغاء</button>`:`<span class="tag">${{checked_in:"وصل",in_service:"على الكرسي"}[t.status]||""}</span>`}</div>`).join("")}</div>`)}catch(e){}}})();
async function cancelDep(id){if(!await askConfirm("تلغي الحجز ده؟"))return;const{error}=await sb.rpc("cancel_my_appt",{p_id:id});if(error)return toast(error.message);toast("اتلغى");go("queue")}

// ---- تابعنا واكسب نقط: العميل يدوس «تابعت» والكاشير يوافق (مفيش تحقق تلقائي من المنصات) ----
const SOC=[["tiktok","تيك توك","social_tiktok"],["instagram","إنستجرام","social_instagram"],["facebook","فيسبوك","social_facebook"]];
async function socBox(){try{const{data,error}=await sb.rpc("my_social_claims");const off=!!error;const pts=+C.cfg.social_follow_points||5,links=SOC.filter(x=>C.cfg[x[2]]);if(!links.length)return"";
  const M={};(error?[]:data||[]).forEach(r=>M[r.platform]=r.status);const n=Object.values(M).filter(v=>v=="approved").length,all=links.length;
  return `<div class="box" style="margin:10px 0"><b>📲 تابعنا واكسب ${pts} نقط على كل منصة${all>1?" (لحد "+pts*all+")":""}</b><div class="m" style="margin:4px 0">${n&&n>=all?"✅ خدت مكافأة كل المنصات":"تابعنا، دوس «تابعت»، والكاشير هيأكد ويتضاف لك "+pts+" نقط عن كل منصة (مرة واحدة لكل منصة)."+(n?" خدت "+n*pts+" لحد دلوقتي.":"")}</div>${links.map(x=>{const st=M[x[0]];return `<div class="row" style="margin-top:6px"><a class="btn s g" href="${esc(C.cfg[x[2]])}" target="_blank" rel="noopener">${x[1]}</a>${st=="approved"?`<span class="tag">✅ اتأكدت</span>`:st=="pending"?`<span class="tag">⏳ مستني التأكيد</span>`:st=="rejected"?`<span class="tag">مترفضة</span>`:off?"":`<button class="btn s" onclick="socClaim('${x[0]}')">تابعت ✓</button>`}</div>`}).join("")}</div>`}catch(e){return""}}
async function socClaim(p){const{error}=await sb.rpc("claim_social_follow",{p_platform:p});if(error)return toast(/Could not find the function/i.test(error.message||"")?"الميزة دي لسه ما اتفعلتش":error.message);toast("اتبعت طلبك، مستني تأكيد الكاشير ✓");socFill()}
async function socFill(){if(tab!="hm"||!$("app")||$("soc"))return;const h=await socBox();if(!h||tab!="hm"||!$("app")||$("soc"))return;const d=document.createElement("div");d.id="soc";d.innerHTML=h;const a=$("app");a.children.length>1?a.children[0].after(d):a.appendChild(d)}


// ===== خصم الشركة (تطبيق العميل) =====
async function coMy(){try{const{data,error}=await sb.rpc("my_company");C.coOff=!!error;C.myco=error?null:(data||null)}catch(e){C.coOff=true;C.myco=null}}
function coPrice(x){const c=C.myco;if(!c||!c.valid||(c.excluded||[]).includes(x.id))return fm(x.price);return `<s class="m">${fm(x.price)}</s> ${fm(Math.round(x.price*(100-c.pct))/100)}`}
function coBanner(){const c=C.myco;if(!c||!c.valid)return"";return `<div class="box" style="margin:8px 0">🏢 خصم <b>${esc(c.name)}</b> ${+c.pct}% بيتطبّق عند الدفع${c.bundles?"":" (مش على الباقات)"}</div>`}
function coMyBox(){const c=C.myco;if(c)return `<h2>🏢 شركتي</h2><div class="box"><b>${esc(c.name)}</b><div class="m">خصم ${+c.pct}%${c.valid?"":" — الاتفاق مش شغّال حاليًا"}${c.end?" · لحد "+esc(c.end):""}</div><button class="btn s g" style="margin-top:8px" onclick="coLeave()">فك الربط</button></div>`;
if(C.coOff)return"";return `<h2>🏢 موظف في شركة متعاقدة؟</h2><div class="box"><input id="co_code" placeholder="كود الشركة" dir="ltr" autocomplete="off"><button class="btn s" style="margin-top:8px" onclick="coJoin()">اربط حسابي</button></div>`}
async function coJoin(){const v=(($("co_code")||{}).value||"").trim();if(!v)return toast("اكتب كود الشركة");const{data,error}=await sb.rpc("company_join",{p_code:v});if(error)return toast(error.message);toast("اتربط حسابك بـ «"+data.name+"» ✓");go("loy")}
async function coLeave(){if(!await askConfirm("تفك ربط حسابك بالشركة؟"))return;const{error}=await sb.rpc("company_leave");if(error)return toast(error.message);go("loy")}
// رابط الشركة ?co=CODE: يتحفظ ويتربط الحساب تلقائي بعد التسجيل/الدخول
try{const u=new URLSearchParams(location.search).get("co");if(u&&/^[A-Za-z0-9]{3,20}$/.test(u))localStorage.setItem("salon_co",u.toUpperCase())}catch(e){}
async function coAuto(){let k=null;try{k=localStorage.getItem("salon_co")}catch(e){}if(!k)return;const rm=()=>{try{localStorage.removeItem("salon_co")}catch(e){}};
try{const{data,error}=await sb.rpc("company_join",{p_code:k});rm();if(error)return/Could not find|schema cache/i.test(error.message||"")?0:toast(error.message);if(data){C.myco=undefined;toast("اتربط حسابك بـ «"+data.name+"» وخصمك "+(+data.pct)+"% ✓")}}catch(e){}}
