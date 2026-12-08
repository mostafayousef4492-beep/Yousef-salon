// صالون أبو يوسف — صفحة الحجز المستقلة (/book): من غير تسجيل ولا تحميل تطبيق، الحجز برقم الموبايل
// مستقلة عن app.js: بتستخدم Supabase بدون جلسة (anon) فمبتأثرش على دخول الموظفين أو العملاء في المتصفح ده.
const sb=supabase.createClient(SUPABASE_URL,SUPABASE_KEY,{auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}});
const $=i=>document.getElementById(i),put=h=>$("app").innerHTML=h;
const esc=s=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const C={cfg:{salon_name:"صالون أبو يوسف",phone:"",address:"",currency:"ج.م",days_ahead:5,weekly_off:5,booking_open:true},sv:[],b:{s:[],day:0,period:null,barber:undefined},f:{n:"",p:""}};
const fm=n=>Math.round(n).toLocaleString("ar-EG")+" "+C.cfg.currency;
const toast=t=>{const e=document.createElement("div");e.className="toast";e.textContent=t;document.body.appendChild(e);setTimeout(()=>e.remove(),2600)};
const store={get(k){try{return JSON.parse(localStorage.getItem(k))}catch(e){return null}},set(k,v){try{localStorage.setItem(k,JSON.stringify(v))}catch(e){}},del(k){try{localStorage.removeItem(k)}catch(e){}}};
// وضع التابلت (/book?kiosk=1): التابلت مشترك بين زبائن كتير، فمبنحفظش بيانات زبون ولا تذكرته للزبون اللي بعده، وبيرجع لنموذج جديد بعد الحجز
const KIOSK=(()=>{try{if(/[?&]kiosk=1/.test(location.search))store.set("salon_kiosk",1);return !!store.get("salon_kiosk")}catch(e){return false}})();
function kioskReset(){clearInterval(C.poll);clearTimeout(C.kt);store.del("salon_book_last");store.del("salon_book_info");C.f.n="";C.f.p="";start()}
const dig=s=>String(s||"").replace(/[٠-٩]/g,d=>"٠١٢٣٤٥٦٧٨٩".indexOf(d)).replace(/\D/g,"");
const PERIODS=[["morning","الصبح","6ص–12ظ",12],["afternoon","العصر","12–5م",17],["evening","المساء","5م–12",24],["night","بعد منتصف الليل","12–6ص",6]];
const PLB={morning:"الصبح",afternoon:"العصر",evening:"المساء",night:"بعد منتصف الليل"};
const ST={upcoming:"قادم",checked_in:"وصل",in_service:"على الكرسي",done:"خلص",cancelled:"ملغي"};
const GROOM="خط العريس";
const aheadN=()=>{const n=Math.max(+C.cfg.days_ahead||5,1);return C.b.s.some(id=>{const x=C.sv.find(y=>y.id==id);return x&&(x.category||"")===GROOM})?n:Math.min(n,1)};
const bkDays=()=>[...Array(aheadN())].map((_,i)=>{const d=C.biz&&C.biz.open&&C.biz.day?new Date(C.biz.day+"T12:00:00"):new Date();d.setDate(d.getDate()+i);return{i,iso:d.toLocaleDateString("en-CA"),off:d.getDay()==C.cfg.weekly_off,l:i?d.toLocaleDateString("ar-EG",{weekday:"short",day:"numeric",month:"numeric"}):"اليوم"}});
// ===== خط العريس: كروت الباقات من جدول الخدمات (مفيش أسعار مكتوبة في الكود) =====
const groomSvc=()=>C.sv.filter(x=>(x.category||"")===GROOM).sort((a,b)=>(+a.price||0)-(+b.price||0));
const groomBullets=d=>String(d||"").split(".").map(s=>s.trim()).filter(Boolean).flatMap(s=>s.split("+").map(t=>t.trim()).filter(Boolean));
function groomHTML(b){const L=groomSvc();if(!L.length)return "";
  return `<div class="gr"><div class="gr-h"><div class="gr-t">خط العريس</div><div class="gr-s">قص ودقن وبشرة وفنش لوك<br>والعريس بيتم من أوله لآخره</div></div>`+
  L.map(x=>{const on=b.s.includes(x.id),bl=groomBullets(x.description);
    return `<button type="button" class="gr-card${on?" sel":""}" onclick="tgS(${x.id})" aria-pressed="${on?"true":"false"}"><div class="gr-top"><div class="gr-name">${esc(x.name)}</div><div class="gr-price">${fm(x.price)}</div></div>`+
      (x.duration_min?`<div class="gr-dur">~${x.duration_min} دقيقة</div>`:"")+
      (bl.length?`<ul class="gr-b">${bl.map(t=>`<li>${esc(t)}</li>`).join("")}</ul>`:"")+`</button>`}).join("")+
  `<div class="gr-foot">الأسعار داخل المحل${+C.cfg.outside_fee>0?` · خارج المحل + ${fm(+C.cfg.outside_fee)}`:""}</div></div>`}

const contact=()=>`<div class="foot m">${C.cfg.phone?`للاستفسار: <a href="tel:${esc(C.cfg.phone)}">${esc(C.cfg.phone)}</a>`:""}${C.cfg.address?`<div>${esc(C.cfg.address)}</div>`:""}<div style="margin-top:8px"><a href="/">تطبيق الصالون (النقاط والعروض)</a></div></div>`;

async function init(){
  try{const{data:bz}=await sb.rpc("business_day_state");if(bz)C.biz=bz}catch(e){}
  const{data}=await sb.from("app_settings").select("*");(data||[]).forEach(r=>C.cfg[r.key]=r.value);
  document.title="احجز دورك - "+C.cfg.salon_name;$("bn").textContent=C.cfg.salon_name;
  if(KIOSK){store.del("salon_book_last");store.del("salon_book_info")}
  const i=KIOSK?null:store.get("salon_book_info");if(i){C.f.n=i.n||"";C.f.p=i.p||""}
  try{const q=new URLSearchParams(location.search),tid=q.get("t"),tp=(q.get("p")||"").replace(/\D/g,"");
    if(tid&&/^\d+$/.test(tid)&&tp){store.set("salon_book_last",{id:+tid,p:tp});history.replaceState(null,"",location.pathname)}}catch(e){}
  if(store.get("salon_book_last"))return showTicket();
// مستقلة عن app.js: بتستخدم Supabase بدون جلسة (anon) فمبتأثرش على دخول الموظفين أو العملاء في المتصفح ده.
const sb=supabase.createClient(SUPABASE_URL,SUPABASE_KEY,{auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false}});
const $=i=>document.getElementById(i),put=h=>$("app").innerHTML=h;
const esc=s=>String(s??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const C={cfg:{salon_name:"صالون أبو يوسف",phone:"",address:"",currency:"ج.م",days_ahead:5,weekly_off:5,booking_open:true},sv:[],b:{s:[],day:0,period:null,barber:undefined},f:{n:"",p:""}};
const fm=n=>Math.round(n).toLocaleString("ar-EG")+" "+C.cfg.currency;
const toast=t=>{const e=document.createElement("div");e.className="toast";e.textContent=t;document.body.appendChild(e);setTimeout(()=>e.remove(),2600)};
const store={get(k){try{return JSON.parse(localStorage.getItem(k))}catch(e){return null}},set(k,v){try{localStorage.setItem(k,JSON.stringify(v))}catch(e){}},del(k){try{localStorage.removeItem(k)}catch(e){}}};
// وضع التابلت (/book?kiosk=1): التابلت مشترك بين زبائن كتير، فمبنحفظش بيانات زبون ولا تذكرته للزبون اللي بعده، وبيرجع لنموذج جديد بعد الحجز
const KIOSK=(()=>{try{if(/[?&]kiosk=1/.test(location.search))store.set("salon_kiosk",1);return !!store.get("salon_kiosk")}catch(e){return false}})();
function kioskReset(){clearInterval(C.poll);clearTimeout(C.kt);store.del("salon_book_last");store.del("salon_book_info");C.f.n="";C.f.p="";start()}
const dig=s=>String(s||"").replace(/[٠-٩]/g,d=>"٠١٢٣٤٥٦٧٨٩".indexOf(d)).replace(/\D/g,"");
const PERIODS=[["morning","الصبح","6ص–12ظ",12],["afternoon","العصر","12–5م",17],["evening","المساء","5م–12",24],["night","بعد منتصف الليل","12–6ص",6]];
const PLB={morning:"الصبح",afternoon:"العصر",evening:"المساء",night:"بعد منتصف الليل"};
const ST={upcoming:"قادم",checked_in:"وصل",in_service:"على الكرسي",done:"خلص",cancelled:"ملغي"};
const GROOM="خط العريس";
const aheadN=()=>{const n=Math.max(+C.cfg.days_ahead||5,1);return C.b.s.some(id=>{const x=C.sv.find(y=>y.id==id);return x&&(x.category||"")===GROOM})?n:Math.min(n,1)};
const bkDays=()=>[...Array(aheadN())].map((_,i)=>{const d=C.biz&&C.biz.open&&C.biz.day?new Date(C.biz.day+"T12:00:00"):new Date();d.setDate(d.getDate()+i);return{i,iso:d.toLocaleDateString("en-CA"),off:d.getDay()==C.cfg.weekly_off,l:i?d.toLocaleDateString("ar-EG",{weekday:"short",day:"numeric",month:"numeric"}):"اليوم"}});
// ===== كروت الباقات: كارت واحد للعريس وللباقات، والبيانات كلها من الجداول =====
function pkgCard(o){
  const li=x=>x.lbl?`<li class="lbl">${esc(ar(x.lbl))}</li>`:`<li${(x.t||"").length>22?' class="w"':''}>${esc(x.t)}</li>`;
  return `<button type="button" class="gr-card${o.on?" sel":""}" onclick="${o.click}" aria-pressed="${o.on?"true":"false"}">`+
    `<div class="gr-hd"><div class="gr-name">${esc(o.name)}</div><div class="gr-pr">`+
      `<div class="gr-price"><span class="gr-tick">✓</span>${o.from?'<span class="gr-from">من</span>':""}${o.price}<i>${esc(C.cfg.currency)}</i></div>`+
      (o.dur?`<div class="gr-dur">${o.dur}</div>`:"")+`</div></div>`+
    (o.bullets&&o.bullets.length?`<ul class="gr-b">${o.bullets.map(li).join("")}</ul>`:"")+
    (o.foot?`<div class="gr-foot-r">${o.foot}</div>`:"")+`</button>`}

const ar=s=>String(s??"").replace(/[0-9]/g,d=>"٠١٢٣٤٥٦٧٨٩"[+d]);
// الوصف المخزّن بيتقري جمل وجملة فيها «:» بتبقى عنوان، والباقي بنود على «+» — من غير أي كلام من عندنا
function pkgBullets(d){const out=[];
  String(d||"").split(".").map(x=>x.trim()).filter(Boolean).forEach(sn=>{
    const i=sn.indexOf(":");
    if(i>0){out.push({lbl:sn.slice(0,i).trim()});sn=sn.slice(i+1)}
    sn.split("+").map(x=>x.trim()).filter(Boolean).forEach(t=>out.push({t}))});
  return out}

// خدمات خط العريس (قسم في جدول الخدمات) — كروت بسعر ومدة ومحتوى من السجل نفسه
const groomSvc=()=>C.sv.filter(x=>(x.category||"")===GROOM).sort((a,b)=>(+a.price||0)-(+b.price||0));
function groomHTML(b){const L=groomSvc();if(!L.length)return"";
  return `<div class="gr"><div class="gr-h"><div class="gr-t">خط العريس</div><div class="gr-s">قص ودقن وبشرة وفنش لوك<br>والعريس بيتم من أوله لآخره</div><div class="gr-hr"></div></div><div class="gr-cards">`+
  L.map(x=>pkgCard({name:x.name,price:Math.round(x.price).toLocaleString("ar-EG"),dur:x.duration_min?ar(x.duration_min)+" دقيقة":"",
    bullets:pkgBullets(x.description),on:b.s.includes(x.id),click:`tgS(${x.id})`})).join("")+
  `</div><div class="gr-foot">الأسعار داخل المحل${+C.cfg.outside_fee>0?` · خارج المحل + ${fm(+C.cfg.outside_fee)}`:""}</div></div>`}

// الباقات (جدول bundles عن طريق bundles_list) — الكارت بيوضّح اللي جواها من الخدمات والخانات
function bundlesHTML(b){const L=(BN.L||[]).slice().sort((a,b)=>(+a.price||0)-(+b.price||0));if(!L.length)return"";
  return `<h2>الباقات <span class="m">(أوفر من الخدمات لوحدها)</span></h2><div class="gr-cards">`+
  L.map(x=>{const sl=BN.slots(x),full=+x.full||0,pr=+x.price||0;
    const bl=[...(x.services||[]).map(s=>({t:s.name})),...sl.map(s=>({t:s.group+" (اختيار)"}))];
    return pkgCard({name:x.name,from:sl.length>0,price:Math.round(pr).toLocaleString("ar-EG"),dur:x.dur?ar(x.dur)+" دقيقة":"",
      bullets:bl,foot:full>pr?`<span>الخدمات لوحدها ${fm(full)}</span><span class="sep"></span><span>توفير ${fm(full-pr)}</span>`:"",
      on:b.bd==x.id,click:`tgB(${x.id})`})}).join("")+
  `</div>`}

const contact=()=>`<div class="foot m">${C.cfg.phone?`للاستفسار: <a href="tel:${esc(C.cfg.phone)}">${esc(C.cfg.phone)}</a>`:""}${C.cfg.address?`<div>${esc(C.cfg.address)}</div>`:""}<div style="margin-top:8px"><a href="/">تطبيق الصالون (النقاط والعروض)</a></div></div>`;

async function init(){
  try{const{data:bz}=await sb.rpc("business_day_state");if(bz)C.biz=bz}catch(e){}
  const{data}=await sb.from("app_settings").select("*");(data||[]).forEach(r=>C.cfg[r.key]=r.value);
  document.title="احجز دورك - "+C.cfg.salon_name;$("bn").textContent=C.cfg.salon_name;
  if(KIOSK){store.del("salon_book_last");store.del("salon_book_info")}
  const i=KIOSK?null:store.get("salon_book_info");if(i){C.f.n=i.n||"";C.f.p=i.p||""}
  try{const q=new URLSearchParams(location.search),tid=q.get("t"),tp=(q.get("p")||"").replace(/\D/g,"");
    if(tid&&/^\d+$/.test(tid)&&tp){store.set("salon_book_last",{id:+tid,p:tp});history.replaceState(null,"",location.pathname)}}catch(e){}
  if(store.get("salon_book_last"))return showTicket();
  start()}
async function start(){
  if(C.cfg.booking_open===false||C.cfg.booking_open==="false")return put(`<h1>احجز دورك</h1><div class="box"><p class="m">الحجز أونلاين متوقف حاليًا.</p></div>${contact()}`);
  const{data,error}=await sb.from("services").select("*").eq("active",true).order("id");
  if(error)return put(`<h1>احجز دورك</h1><p class="m">مقدرناش نحمّل الخدمات، جرّب تاني بعد شوية.</p>`);
  C.sv=data||[];await BN.load(sb);C.b={s:[],bd:null,day:0,period:null,barber:undefined};
  // جاي من كتالوج القصص: /book?service=1&cut=Low%20Skin%20Fade — بنحدد الخدمة والقصة مسبقًا
  try{const q=new URLSearchParams(location.search),sid=+q.get("service"),cut=q.get("cut");
    if(sid&&C.sv.some(x=>x.id===sid)){C.b.s=[sid];C.fromCut=cut||""}}catch(e){}
  draw()}

function draw(){const b=C.b,days=bkDays();if(b.day>=days.length){b.day=0;b.period=null;b.barber=undefined}
  put(`<h1>احجز دورك</h1><p class="m" style="margin:0 0 4px">من غير تسجيل ولا تحميل تطبيق — اختار وخد رقم دورك.</p>${C.fromCut?`<div class="box" style="margin:8px 0;border-color:var(--gold2)"><b>القصة اللي اخترتها: ${esc(C.fromCut)}</b><div class="m">الخدمة متحددة تحت — كمّل الحجز.</div></div>`:""}
${+C.cfg.outside_fee>0?`<div style="display:grid;grid-template-columns:1fr 1fr;gap:8px;margin:10px 0"><button class="chip ${b.out?"":"sel"}" style="justify-content:center;min-height:44px" onclick="C.b.out=0;draw()"><b>🏪 داخل المحل</b></button><button class="chip ${b.out?"sel":""}" style="justify-content:center;min-height:44px" onclick="C.b.out=1;draw()"><b>🏠 خارج المحل</b><span class="m">+ ${fm(+C.cfg.outside_fee)}</span></button></div>`:""}${bundlesHTML(b)}${groomHTML(b)}<h2>الخدمات <span class="m" style="color:${b.s.length?"var(--mute)":"var(--red,#d9534f)"}">${b.s.length?"✓ اخترت "+b.s.length:"(لازم تختار خدمة واحدة على الأقل)"}</span></h2>${SG.render(C.sv.filter(x=>(x.category||"")!==GROOM),b.s,(x,s,sh)=>`<button class="chip ${s?"sel":""}" onclick="tgS(${x.id})">${BN.star(b,x.id)}${esc(sh?SG.label(x):x.name)} · ${x.price}</button>`)}${BN.summary(b,C.sv,fm,"draw")}
<h2>اليوم</h2><div class="chips">${days.map(x=>`<button class="chip ${b.day==x.i?"sel":""}" ${x.off?"disabled":""} onclick="C.b.day=${x.i};C.b.period=null;C.b.barber=undefined;draw()">${x.l}</button>`).join("")}</div>
<h2>الفترة</h2><div class="chips">${PERIODS.map(p=>`<button class="chip ${b.period==p[0]?"sel":""}" ${b.day==0&&new Date().getHours()>=p[3]?"disabled":""} onclick="C.b.period='${p[0]}';C.b.barber=undefined;draw()">${p[1]} <span class="m">${p[2]}</span></button>`).join("")}</div>
<div id="bl"></div>
<h2>بياناتك</h2><div class="box"><input id="fn" placeholder="اسمك" value="${esc(C.f.n)}" autocomplete="name" oninput="C.f.n=this.value"><input id="fp" type="tel" inputmode="numeric" pattern="[0-9٠-٩]{11}" placeholder="رقم موبايلك (01xxxxxxxxx)" value="${esc(C.f.p)}" autocomplete="tel" oninput="C.f.p=this.value">
<button class="btn" id="cbtn" style="width:100%" onclick="bookNow()" disabled>تأكيد وخد رقم دورك</button></div>${contact()}`);
  if(b.period)loadBarbers();upd()}
function tgS(id){const b=C.b;b.s=SG.tog(b.s,id,C.sv);BN.sync(b);draw()}
function tgB(id){BN.pick(C.b,id);draw()}
function upd(){const b=C.b,sv=C.sv.filter(x=>b.s.includes(x.id)),tot=BN.calc(b,C.sv).total+(b.out&&+C.cfg.outside_fee>0?+C.cfg.outside_fee:0),dur=sv.reduce((a,x)=>a+(x.duration_min||0),0),btn=$("cbtn");if(!btn)return;
  btn.disabled=!(b.s.length&&b.period&&b.barber!==undefined)||!!C.busy;
  btn.textContent=!b.s.length?"اختار الخدمة الأول":b.s.length?`تأكيد وخد رقم دورك · ${fm(tot)}${dur?" · ~"+dur+" دقيقة":""}`:"تأكيد وخد رقم دورك"}
function barberLoad(x){const n=+x.waiting||0;return (n?`<b style="color:var(--gold,#c9a24a)">معاه ${n} ${n==1?"زبون":n==2?"زبونين":"زباين"}</b>`:`<b style="color:var(--ok,#6fe3a4)">فاضي دلوقتي</b>`)+` · ~${x.est_min||0} دقيقة`}
async function arrMap(day){try{const{data,error}=await sb.rpc("barbers_arrival",{p_day:day});if(error||!data)return{};const m={};data.forEach(r=>{m[r.barber_id]=r.arrived});return m}catch(e){return{}}}
const arrTag=(m,id)=>m[id]===false?` <small style="font-weight:400;color:var(--gold,#c9a24a)">⏳ لسه مجاش</small>`:m[id]===true?` <small style="font-weight:400;color:var(--ok,#6fe3a4)">✅ وصل</small>`:"";
async function lvList(day){try{const{data}=await sb.rpc("barbers_on_leave",{p_day:day});return data||[]}catch(e){return[]}}
function lvRows(V,L){const ids=new Set((L||[]).map(x=>x.id));return V.filter(x=>!ids.has(x.id)).map(x=>`<div class="row" style="opacity:.55"><b>${esc(x.full_name)}</b><span class="m">${x.kind=="leave"?"🌴 في إجازة"+(x.back_on?" · يرجع "+x.back_on:""):"🌴 راحة النهارده"}</span></div>`).join("")}
async function loadBarbers(){const b=C.b,d=bkDays()[b.day];
  const{data,error}=await sb.rpc("available_barbers",{p_day:d.iso,p_period:b.period});if(error)return toast(error.message);
  const AR=await arrMap(d.iso),LV=await lvList(d.iso),L=data||[],sel=v=>b.barber===v?"border-color:var(--blue);box-shadow:0 0 0 2px var(--blue) inset;":"";
  if(b.barber&&!L.some(x=>x.id==b.barber))b.barber=undefined;
  $("bl").innerHTML=`<h2>الحلاق</h2>`+(L.length?`<button class="row" style="cursor:pointer;${sel(null)}" onclick="C.b.barber=null;loadBarbers();upd()"><b>أي حلاق (الأقل زحمة)</b><span class="m">أسرع دور</span></button>`+L.map(x=>`<button class="row" style="cursor:pointer;${sel(x.id)}" onclick="C.b.barber='${x.id}';loadBarbers();upd()"><b>${esc(x.full_name)}${arrTag(AR,x.id)}</b><span class="m">${barberLoad(x)}</span></button>`).join("")+lvRows(LV,L):`<p class="m">مفيش حلاق متاح في الفترة دي، جرّب فترة تانية.</p>`+lvRows(LV,L));upd()}

const isNetErr=e=>!!e&&!e.code&&!e.hint&&!e.details;
async function bookNow(){if(C.busy)return;const b=C.b,d=bkDays()[b.day],n=(C.f.n||"").trim(),ph=dig(C.f.p);
  if(!b.s.length)return toast("اختار خدمة واحدة على الأقل");if(n.length<2)return toast("اكتب اسمك");if(!/^01\d{9}$/.test(ph))return toast("الموبايل لازم 11 رقم ويبدأ بـ 01");
  const btn=$("cbtn");C.busy=true;btn.disabled=true;
  const args={p_name:n,p_phone:ph,p_barber:b.barber||null,p_day:d.iso,p_period:b.period,p_services:b.s};
  let r=await sb.rpc("public_book_v2",args),t=null,existing=false;
  if(!r.error&&r.data&&r.data.ticket){t=r.data.ticket;existing=!!r.data.existing}
  // مفيش fallback للدالة القديمة: public_book_v2 هي اللي بتضمن حجز نشط واحد + القفل. لو مش موجودة الحجز بيتوقف برسالة واضحة.
  else if(r.error&&(r.error.code=="PGRST202"||r.error.code=="42883"||/public_book_v2/.test(r.error.message||""))){C.busy=false;if(btn)btn.disabled=false;return toast("الحجز الأونلاين متوقف مؤقتًا لتحديث النظام. كلّمنا على الصالون.")}
  C.busy=false;
  if(r.error||!t){if(btn)btn.disabled=false;
    // مفيش تأكيد وهمي: الحجز ما اتأكدش. لو الرد ضاع بعد ما اتحفظ، إعادة المحاولة هترجّع نفس الحجز (حجز نشط واحد لكل رقم).
    return toast(isNetErr(r.error)?"الحجز لم يتأكد — النت واقف. جرّب تاني (مش هيتكرر).":(r.error?.code=="23505"?"حد حجز قبلك، جرّب تاني":(r.error?.message||"الحجز لم يتأكد، جرّب تاني")))}
  C.f.p=ph;if(!KIOSK)store.set("salon_book_info",{n,p:ph});store.set("salon_book_last",{id:t.id,p:ph});
  if(b.bd&&!existing&&!(await BN.attach(sb,b,t.id,ph)))toast("اتحجز دورك، بس الباقة ماتسجّلتش — قول للكاشير");
  if(b.out&&!existing&&+C.cfg.outside_fee>0){const{error:oe}=await sb.rpc("set_ticket_outside",{p_id:t.id,p_outside:true,p_phone:ph});if(oe)toast("اتحجز دورك، بس «خارج المحل» ماتسجّلتش — قول للكاشير")}
  toast(existing?"عندك حجز نشط بالفعل — ده دورك":"تم الحجز ✓ ده رقم دورك");showTicket();if(KIOSK){clearTimeout(C.kt);C.kt=setTimeout(kioskReset,45000)}}

// ===== تذكرة الدور (بتتحدّث لوحدها كل 8 ثواني) =====
async function showTicket(quiet){const L=store.get("salon_book_last");if(!L)return start();
  const{data,error}=await sb.rpc("public_ticket",{p_id:L.id,p_phone:L.p});const s=data?.[0];
  if(!error&&s){try{const{data:bl}=await sb.rpc("ticket_bill",{p_id:L.id,p_phone:L.p});s.bill=bl||null}catch(e){}try{const{data:tb}=await sb.rpc("ticket_bundle",{p_id:L.id,p_phone:L.p});s.bundle=tb||null}catch(e){}try{const{data:v2,error:e2}=await sb.rpc("public_queue_status_v2",{p_id:L.id,p_phone:L.p});if(!e2&&v2){s.ahead=v2.ahead;s.est_min=v2.est_wait_min;s.current_no=v2.current_no;s.ticket_no=v2.ticket_no;s.near_turn=v2.near_turn;s.barber_arrived=v2.barber_arrived}}catch(e){}}
  if(!error&&s){try{const{data:nq}=await sb.rpc("public_queue_names",{p_id:L.id,p_phone:L.p});s.names=Array.isArray(nq)?nq:[]}catch(e){s.names=[]}}
  if(error||!s){clearInterval(C.poll);store.del("salon_book_last");return start()}
  if(s.status=="done"||s.status=="cancelled"||s.status=="no_show"){clearInterval(C.poll);store.del("salon_book_last");
    return put(`<h1>${s.status=="done"?"شكرًا لزيارتك 🙏":s.status=="no_show"?"الكاشير تخطّى دورك":"اتلغى الحجز"}</h1><div class="box" style="text-align:center"><p class="m">${s.status=="done"?(s.bill&&s.bill.paid?"إجمالي فاتورتك: "+fm(s.bill.total)+" — ":"")+"نورتنا — نتمنى نشوفك تاني قريب.":s.status=="no_show"?"الكاشير سجّل إنك مش موجود وقت دورك. كلّم الصالون أو احجز دور جديد.":"تقدر تحجز دور جديد في أي وقت."}</p><button class="btn" onclick="start()">احجز دور جديد</button></div>${contact()}`)}
  drawT(s,quiet);clearInterval(C.poll);C.poll=setInterval(()=>showTicket(true),8000)}
function namesBox(L){if(!L||!L.length)return"";const ST={in_service:"على الكرسي دلوقتي",checked_in:"وصل ومستني",upcoming:"مستني"};return `<div class="box" style="margin:10px 0"><b>اللي قبلك (${L.length})</b>${L.map((x,i)=>`<div class="row" style="margin-top:6px"><div><span class="m">${i+1}.</span> <b>${esc(x.name||"عميل")}</b></div><span class="tag">${ST[x.status]||""}</span></div>`).join("")}<div class="m" style="margin-top:6px">بنعرض الاسم الأول بس لخصوصية الزباين.</div></div>`}
function arrivalBox(s){if(s.barber_arrived===false)return `<div class="box" role="status" style="margin:10px 0"><b>⏳ الصنايعي لسه مجاش</b><div class="m">حجزك متسجّل وفي الطابور، والحالة بتتحدّث لوحدها أول ما يوصل</div></div>`;if(s.barber_arrived===true)return `<div class="box" role="status" style="margin:10px 0"><b>✅ الصنايعي وصل</b></div>`;return ""}
function drawT(s,quiet){C.qid=s.id;const st=s.status,steps=[["مستني دورك",1],["اتنادى عليك",s.called||st!="upcoming"],["وصلت الصالون",st=="checked_in"||st=="in_service"],["بدأت الخدمة",st=="in_service"],["خلصت — ادفع عند الكاشير",s.finished]];
  put(`${KIOSK?`<button class="btn" style="width:100%;margin-bottom:10px" onclick="kioskReset()">تمام — حجز لزبون تاني</button>`:""}<h1>دورك</h1><div class="box" style="text-align:center"><div class="m">رقمك</div><div style="font-size:64px;font-weight:800;color:var(--red);line-height:1.1">${s.ticket_no==null?"—":s.ticket_no}</div><div class="m">${PLB[s.period]||""} · ${s.day}</div>
<div style="display:grid;grid-template-columns:1fr 1fr;gap:8px;margin-top:12px"><div><div class="m">بيحلق دلوقتي مع ${esc(s.barber_name||"—")}</div><b style="font-size:22px">${s.current_no?"رقم "+s.current_no:"لسه محدش"}</b></div><div><div class="m">قدامك</div><b style="font-size:22px">${s.ahead==null?"—":s.ahead+" زبون"}</b></div></div>${s.est_min==null?"":`<div class="m" style="margin-top:8px">الوقت المتوقع: حوالي ${s.est_min} دقيقة</div>`}</div>
${arrivalBox(s)}
${namesBox(s.names)}
${s.near_turn&&!s.called&&st=="upcoming"?`<div class="box" style="margin:10px 0;border-color:var(--gold2)"><b>اقترب دورك</b><div class="m">جهّز نفسك وتعالى الصالون</div></div>`:""}
${st=="in_service"&&!s.services?`<div class="box" style="margin:10px 0"><b>الخدمة بدأت</b><div class="m">قول للكاشير الخدمات اللي عملتها وهيحسبها عليك</div></div>`:""}${(st=="upcoming"||st=="checked_in")?(s.services?`<div style="margin-top:10px"><button class="btn g" style="width:100%" onclick="pickSv()">تعديل الخدمات</button></div>`:`<div class="box" style="margin:10px 0;border-color:var(--red)"><b>اختار الخدمات اللي هتعملها</b><div class="m">عشان الصنايعي والكاشير يعرفوا حسابك</div><button class="btn" style="width:100%;margin-top:8px" onclick="pickSv()">اختار الخدمات</button></div>`):""}
<div class="row" style="margin-top:10px"><span>${esc(s.services)}</span><b>${fm(s.bill&&s.bill.total!=null?s.bill.total:s.total)}</b></div>${s.bill&&s.bill.urgent_fee>0?`<div class="m">شامل رسوم الدخول المستعجل ${fm(s.bill.urgent_fee)}</div>`:""}${s.bundle?`<div class="box" style="margin:10px 0;border-color:var(--gold2)"><b>🎁 ${esc(s.bundle.name)}</b><div style="display:flex;justify-content:space-between;padding-top:6px"><span>خصم الباقة</span><b>− ${fm(s.bundle.saving)}</b></div><div style="display:flex;justify-content:space-between;border-top:1px solid var(--line);margin-top:6px;padding-top:6px"><b>حسابك بعد الباقة</b><b>${fm(s.bundle.price)}</b></div></div>`:""}
${s.called&&st=="upcoming"?`<div class="box" style="margin:10px 0;border-color:var(--red)"><b>🔔 اتنادى عليك!</b><div class="chips" style="margin-top:8px"><button class="btn" ${s.eta=="on_way"?"disabled":""} onclick="eta('on_way')">أنا في الطريق</button><button class="btn" style="background:var(--ok)" onclick="eta('arrived')">وصلت</button></div></div>`:""}
<div style="margin:12px 0">${steps.map(x=>`<div style="padding:3px 0;${x[1]?"":"opacity:.4"}">${x[1]?"✓":"○"} ${x[0]}</div>`).join("")}</div>
${!s.called&&st=="upcoming"?`<button class="btn g" style="width:100%;margin-bottom:8px" onclick="changeB()">تغيير الحلاق</button><button class="btn g" style="width:100%" onclick="cancelT()">إلغاء الحجز</button>`:""}${contact()}`)}
async function eta(state){const L=store.get("salon_book_last");if(!L)return;const{error}=await sb.rpc("public_eta",{p_id:L.id,p_phone:L.p,p_state:state});error?toast(error.message):(toast(state=="arrived"?"تمام، الصالون عرف إنك وصلت":"تمام، مستنينك"),showTicket())}
async function changeB(){const L=store.get("salon_book_last");if(!L)return;
  const{data:t}=await sb.rpc("public_ticket",{p_id:L.id,p_phone:L.p});const s=t?.[0];if(!s)return toast("مقدرناش نحمّل الحجز");
  const{data,error}=await sb.rpc("available_barbers",{p_day:s.day,p_period:s.period});if(error)return toast(error.message);
  const O=(data||[]).filter(x=>x.full_name!==s.barber_name);if(!O.length)return toast("مفيش حلاق تاني متاح في الفترة دي");
  put(`<h1>غيّر الحلاق</h1><p class="m">هتفضل محتفظ بأسبقية تسجيلك قدر الإمكان.</p>${O.map(x=>`<button class="row" style="cursor:pointer" onclick="doChangeB('${x.id}')"><b>${esc(x.full_name)}</b><span class="m">${x.waiting} في الدور</span></button>`).join("")}<button class="btn g" style="width:100%;margin-top:10px" onclick="showTicket()">رجوع</button>`)}
async function doChangeB(id){const L=store.get("salon_book_last");if(!L||C.busy)return;C.busy=true;
  const{error}=await sb.rpc("public_change_barber",{p_id:L.id,p_phone:L.p,p_barber:id});C.busy=false;
  if(error)return toast(isNetErr(error)?"التغيير لم يتأكد — النت واقف":error.message);toast("تم تغيير الحلاق ✓");showTicket()}
async function cancelT(){if(!await askConfirm("تلغي الحجز؟"))return;const L=store.get("salon_book_last");if(!L)return;const{error}=await sb.rpc("public_cancel",{p_id:L.id,p_phone:L.p});
  if(error)return toast(error.message);clearInterval(C.poll);store.del("salon_book_last");toast("اتلغى الحجز");start()}
if(KIOSK){let it;const bump=()=>{clearTimeout(it);it=setTimeout(()=>{if(!store.get("salon_book_last"))kioskReset()},180000)};["touchstart","click","input"].forEach(e=>addEventListener(e,bump,{passive:true}));bump()}
init();


// اختيار/تعديل خدمات التذكرة من لينك الحجز (للحجز اللي الصالون عمله من غير خدمات) — الباقات زي صفحة الحجز
async function pickSv(){const L=store.get("salon_book_last");if(!L)return;clearInterval(C.poll);
  if(!C.sv||!C.sv.length){const{data}=await sb.from("services").select("*").eq("active",true).order("id");C.sv=data||[]}
  await BN.load(sb);
  if(!C.pk){const{data:t}=await sb.rpc("public_ticket",{p_id:L.id,p_phone:L.p});const nm=String(t&&t[0]&&t[0].services||"").split(" + ");C.pk={s:C.sv.filter(x=>nm.includes(x.name)).map(x=>x.id),bd:null}}
  drawPick()}
function drawPick(){const b=C.pk,sel=b.s,tot=BN.calc(b,C.sv).total;
  put(`<h1>اختار خدماتك</h1><div class="box">${BN.html(b,"tgPb",fm)}<h2 style="margin-top:0">الخدمات ${sel.length?`<span class="m">✓ اخترت ${sel.length} · ${fm(tot)}</span>`:""}</h2>${SG.render(C.sv,sel,(x,s,sh)=>`<button class="chip ${s?"sel":""}" onclick="tgTs(${x.id})">${BN.star(b,x.id)}${esc(sh?SG.label(x):x.name)} · ${x.price}</button>`)}${BN.summary(b,C.sv,fm,"drawPick")}<button class="btn" id="svb" style="width:100%;margin-top:12px" ${sel.length?"":"disabled"} onclick="saveSv()">تأكيد الخدمات</button><button class="btn g" style="width:100%;margin-top:8px" onclick="C.pk=null;showTicket()">رجوع</button></div>`)}
function tgTs(id){const b=C.pk;b.s=SG.tog(b.s,id,C.sv);BN.sync(b);drawPick()}
function tgPb(id){BN.pick(C.pk,id);drawPick()}
async function saveSv(){const L=store.get("salon_book_last"),b=C.pk;if(!L||!b||!b.s.length||C.busy)return;C.busy=true;
  const{error}=await sb.rpc("set_ticket_services",{p_id:L.id,p_services:b.s,p_phone:L.p});
  if(error){C.busy=false;return toast(/Could not find the function/i.test(error.message||"")?"الخدمة دي لسه مش متفعّلة — كلّم الصالون":error.message)}
  let bok=true;if(b.bd)bok=await BN.attach(sb,b,L.id,L.p);C.busy=false;
  C.pk=null;toast(bok?"اتسجّلت خدماتك ✓":"اتسجّلت الخدمات، بس الباقة ماتسجّلتش — قول للكاشير");showTicket()}
