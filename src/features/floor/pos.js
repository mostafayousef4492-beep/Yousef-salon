/* features/floor/pos.js — الكراسي والكاشير */

// ===== كاشير =====
const posOfflineNow=()=>navigator.onLine===false||(typeof netOk==="function"&&!netOk());

function posPromoBase(P){const b=P.bn&&BN.get(P.bn.id);if(!b)return 0;let pb=+b.price||0;BN.slots(b).forEach(sl=>{const base=BN.baseOpt(sl),ch=(sl.options||[]).find(o=>P.s.includes(o.id))||base;if(base&&ch&&ch.id!=base.id)pb+=(+ch.price||0)-(+base.price||0)});return Math.max(pb,0)}
function posPromo(sub,bdS){const P=C.P;if(!P||!P.bnOn||!P.bn||!P.promo||!P.promo.eligible||!(bdS>0))return 0;const pct=+P.promo.pct||0,pb=posPromoBase(P);return(pct>0&&pb>0)?Math.round(pb*pct)/100:0}
async function posPromoLoad(){const P=C.P;if(!P)return;P.promo=null;const id=P.bn&&P.bn.id;if(!id)return;try{const{data,error}=await sb.rpc("vip_promo_for",{p_bundle:id});P.promo=error?null:(data||null)}catch(e){P.promo=null}}
function drawPos(){const P=C.P,svS=P.s.reduce((a,i)=>a+P.sv.find(x=>x.id==i).price,0),urF=P.ur?svS*(P.ur-1):0,outF=(P.out&&+C.cfg.outside_fee>0)?+C.cfg.outside_fee:0,sub=svS+urF+outF+P.p.reduce((a,i)=>a+P.pr.find(x=>x.id==i.id).price*i.q,0),bdS=posBdS(P),d0=bdS>0?Math.min(sub,bdS):Math.min(sub,sub*P.disc/100+(+P.dfx||0)),rdv=(P.vs||[]).find(v=>String(v.id)==String(P.rid)),rdw=rdv&&rdv.loyalty_rewards,rd=rdw?Math.max(0,Math.min(sub-d0,rdw.kind=="amount"?+rdw.value:rdw.kind=="pct"?sub*(+rdw.value)/100:(P.sv.find(x=>x.id==rdw.service_id&&P.s.includes(x.id))||{price:0}).price)):0,cd=coCalc(P,bdS),pr=posPromo(sub,bdS),d=Math.min(sub,d0+rd+cd+pr),cb=P.cust?`<div class="cust-pick"><div><b>${esc(P.cust.name)}</b><div class="m">${esc(P.cust.phone||"")} · ${P.cust.visits} زيارة · ${P.cust.points} نقطة</div></div><button class="btn s g" onclick="chCust(null)">تغيير</button></div>`:P.walk?`<div class="cust-pick"><div><b>عميل عابر</b><div class="m">من غير رقم موبايل</div></div><button class="btn s g" onclick="chCust(null)">تغيير</button></div>`:`<div class="cust-find"><input id="cp" type="tel" inputmode="numeric" autocomplete="off" placeholder="رقم موبايل العميل (01xxxxxxxxx)" oninput="chPh()"><div id="cpr"></div><button class="btn s g" onclick="chCust('walk')">عميل عابر (من غير رقم)</button><button class="btn s g" onclick="chNm()">عميل بالاسم بس (يتسجل ويتربط بعدين)</button><div id="cnm"></div></div>`;chSave();
const cfT=(P.cf||[]).reduce((a,i)=>a+((P.cm.find(x=>x.id==i.id)||{price:0}).price*i.q),0);P.cft=cfT;const lines=P.s.map(id=>{const v=P.sv.find(x=>x.id==id);const sb=P.sb&&P.sb[id]?P.br.find(b=>b.id==P.sb[id]):null;return `<div class="pos-line"><span style="min-width:0">${esc(v.name)}${sb?`<span class="m" style="display:block;font-size:11px">حلاق: ${esc(sb.full_name)}</span>`:""}</span><b style="white-space:nowrap">${fm(v.price)}</b></div>`}).concat(P.p.map(c=>{const v=P.pr.find(x=>x.id==c.id);return `<div class="pos-line"><span style="min-width:0">${esc(v.name)} ×${c.q}</span><b style="white-space:nowrap">${fm(v.price*c.q)}</b></div>`})).join("")+(urF>0?`<div class="pos-line"><span>⚡ رسوم مستعجل (×${P.ur})</span><b>${fm(urF)}</b></div>`:"")+(outF>0?`<div class="pos-line"><span>🏠 خدمة خارج المحل</span><b>${fm(outF)}</b></div>`:"");
const payBtns=[["cash","كاش"],["card","كارت"],["wallet","محفظة / إنستا باي"]].filter(x=>(x[0]!="card"||C.cfg.pay_card_enabled!==false)&&(x[0]!="wallet"||C.cfg.pay_wallet_enabled!==false)).map(x=>`<button class="chip ${P.pay==x[0]?"sel":""}" onclick="C.P.pay='${x[0]}';drawPos()">${x[1]}</button>`).join("")+(P.mem?`<button class="chip ${P.pay=="member"?"sel":""}" onclick="C.P.pay='member';drawPos()">رصيد اشتراك (${fm(+P.mem.paid+ +P.mem.bonus)})</button>`:"");
put(`<div class="ch-bar"><button class="btn s g" onclick="chBack()">‹ الكراسي</button></div><div class="pos-head"><h1>كرسي ${P.chair}</h1><span class="m">الفاتورة بتتحفظ تلقائي</span></div>
<div class="pos-grid">
<section class="box pos-cust"><h3 class="sec">العميل</h3>${cb}${coBox(P)}${posDebtBox(P)}${P.vs?.length?`<select onchange="C.P.rid=this.value;chSave()"><option value="">بدون كوبون ولاء</option>${P.vs.map(v=>`<option value="${v.id}" ${P.rid==v.id?"selected":""}>${esc(v.loyalty_rewards.name)} (${v.code})</option>`).join("")}</select>`:""}<h3 class="sec" style="position:relative">الحلاق${P.br.length>1?`<button class="chip" style="position:absolute;left:0;top:50%;transform:translateY(-50%);min-height:24px;padding:0 8px;font-size:11px;white-space:nowrap" onclick="posSplit()">${P.spOn?"تمام":(posSplitN(P)?`حلاقين ${posSplitN(P)}`:"إضافة خدمة لحلاق تاني")}</button>`:""}</h3><select onchange="C.P.bid=this.value;chSave()"><option value="">اختار الحلاق</option>${P.br.map(c=>`<option value="${c.id}" ${P.bid==c.id?"selected":""}>${esc(c.full_name)}</option>`).join("")}</select>
${P.as.length&&P.s.length?`<h3 class="sec">المساعد (اختياري)</h3>${P.s.map(id=>{const v=P.sv.find(x=>x.id==id);return `<div class="m" style="margin-top:6px">${esc(v.name)}</div><select onchange="P_a(${id},this.value)"><option value="">بدون مساعد</option>${P.as.map(a=>`<option value="${a.id}" ${P.sa[id]==a.id?"selected":""}>${esc(a.full_name)} (${+a.commission_pct}%)</option>`).join("")}</select>`}).join("")}`:""}</section>
${P.br.length>1&&P.spOn?`<section><h3 class="sec">حلاق كل خدمة (لو الخدمة عملها حلاق تاني)</h3><p class="m">سيبها «زي حلاق الفاتورة» وهتتحسب زي النهاردة بالحرف.</p>${P.s.map(id=>{const v=P.sv.find(x=>x.id==id);return `<div class="m" style="margin-top:6px">${esc(v.name)}</div><select onchange="P_sb(${id},this.value)"><option value="">زي حلاق الفاتورة</option>${P.br.map(b=>`<option value="${b.id}" ${P.sb[id]==b.id?"selected":""}>${esc(b.full_name)}</option>`).join("")}</select>`}).join("")}</section>`:""}
<section class="box pos-items">${+C.cfg.outside_fee>0?`<div style="display:grid;grid-template-columns:1fr 1fr;gap:8px;margin-bottom:10px"><button class="chip ${P.out?"":"sel"}" style="justify-content:center;min-height:44px" onclick="C.P.out=0;drawPos()"><b>🏪 داخل المحل</b></button><button class="chip ${P.out?"sel":""}" style="justify-content:center;min-height:44px" onclick="C.P.out=1;drawPos()"><b>🏠 خارج المحل</b><span class="m">+ ${fm(+C.cfg.outside_fee)}</span></button></div>`:""}<h3 class="sec">الخدمات</h3><div class="pos-tiles">${posBnTiles(P)}${SG.render(P.sv,P.s,(x,s,sh)=>`<button class="chip ${s?"sel":""}" onclick="P_s(${x.id})"><b>${esc(sh?SG.label(x):x.name)}</b><span class="m">${fm(x.price)}</span></button>`)}</div><h3 class="sec">المنتجات</h3><div class="chips pos-tiles">${P.pr.map(x=>{const c=P.p.find(y=>y.id==x.id);return `<button class="chip ${c?"sel":""}" ${x.stock<=0?"disabled":""} onclick="P_p(${x.id})"><b>${esc(x.name)}${c?" ×"+c.q:""}</b><span class="m">${fm(x.price)}</span></button>`}).join("")}</div>${P.cm&&P.cm.length?`<h3 class="sec">☕ كوفي كورنر <span class="m">(حسابه منفصل، مش داخل في العمولة ولا الخصم)</span></h3><div class="chips pos-tiles">${P.cm.map(x=>{const c=(P.cf||[]).find(y=>y.id==x.id);return `<button class="chip ${c?"sel":""}" ${x.track&&x.stock<=0?"disabled":""} onclick="P_cf(${x.id},1)"><b>${esc(x.name)}${c?" ×"+c.q:""}</b><span class="m">${fm(x.price)}</span></button>`}).join("")}</div>`:""}</section>
<section class="box pos-bill"><h3 class="sec">الفاتورة</h3><div class="pos-lines">${lines||(cfT?"":`<p class="m">اختار خدمة أو منتج عشان يتضاف هنا.</p>`)}</div>${cfT?`<div class="pos-lines" style="border-top:1px dashed var(--line);margin-top:6px;padding-top:6px"><div class="m">☕ كوفي كورنر (منفصل)</div>${P.cf.map(c=>{const v=P.cm.find(x=>x.id==c.id)||{name:"?",price:0};return `<div class="pos-line"><span>${esc(v.name)} ×${c.q} <button class="chip" style="min-height:28px;padding:0 10px" onclick="P_cf(${c.id},-1)">−</button></span><b>${fm(v.price*c.q)}</b></div>`}).join("")}</div>`:""}
${posOmHtml()}<div class="chips">${discOpts().map(x=>`<button class="chip ${P.disc==x&&!P.dfx?"sel":""}" onclick="pickDisc(${x})">خصم ${x}%${x>discLim()?" 🔒":""}</button>`).join("")}${fixOpts().map(x=>`<button class="chip ${P.dfx==x?"sel":""}" onclick="pickFix(${x})">خصم ${x} ج${fxPct(x,sub)>discLim()?" 🔒":""}</button>`).join("")}</div>${P.bnOn&&P.promo&&P.promo.eligible?`<div class="m" style="margin:6px 0">🎁 عرض VIP شغّال على الباقة — الخصم اليدوي مقفول، مش بيتجمّع مع الباقة.</div>`:""}
<div class="chips">${payBtns}</div>${posEp(P)}
<div class="tot"><span class="m">المجموع</span><span>${fm(sub)}</span></div>${d0>0?`<div class="tot"><span class="m">${bdS>0?"🎁 خصم باقة "+esc(P.bn.name):"الخصم"}</span><span>- ${fm(d0)}</span></div>`:""}${rd>0?`<div class="tot"><span class="m">🎟 كوبون ولاء</span><span>- ${fm(rd)}</span></div>`:""}${pr>0?`<div class="tot"><span class="m">🎁 خصم باقات VIP (${num(+P.promo.pct)}%)</span><span>- ${fm(pr)}</span></div>`:""}${cd>0?`<div class="tot"><span class="m">🏢 خصم ${esc(P.co.name)} (${+P.co.pct}%)</span><span>- ${fm(cd)}</span></div>`:""}${posBn(P)}<div class="tot f"><span>المطلوب</span><span class="pos-total">${fm(sub-d)}</span></div>${cfT?`<div class="tot"><span class="m">☕ كوفي كورنر</span><span>${fm(cfT)}</span></div><div class="tot f"><span>الإجمالي المطلوب من العميل</span><span class="pos-total">${fm(sub-d+cfT)}</span></div>`:""}${(P.req=sub-d,"")}<div class="chips" style="align-items:center;margin-top:6px"><input id="pd_v" type="number" inputmode="decimal" min="0" placeholder="المدفوع الفعلي (أكتر = زيادة · أقل = الباقي دين)" value="${P.paid||""}" oninput="posPaid(this.value)" style="flex:1;margin:0"><span class="m" id="pd_x">${P.paid>P.req?"زيادة "+fm(P.paid-P.req):(P.paid&&P.paid<P.req?"الباقي دين "+fm(P.req-P.paid):"")}</span></div><button class="btn" style="width:100%;margin-top:10px" ${sub?"":"disabled"} onclick="checkout()">دفع وإغلاق الفاتورة</button><button class="btn g" style="width:100%;margin-top:8px" onclick="chCancel()">إلغاء الفاتورة وتفضية الكرسي</button></section>
</div>`)}

// ===== خصم الشركات =====
function coCalc(P,bdS){const c=P.co;if(!c||P.disc&&!P.bnOn||P.dfx&&!P.bnOn)return 0;if(bdS>0&&!c.bundles)return 0;const ex=c.excluded||[];let e=P.s.filter(i=>!ex.includes(i)).reduce((a,i)=>a+((P.sv.find(x=>x.id==i)||{price:0}).price),0);e=Math.max(e-(bdS||0),0);let v=Math.round(e*c.pct)/100;if(c.max)v=Math.min(v,+c.max);return v>0?v:0}
function coBox(P){const L=P.cos||[];if(!L.length&&!P.co)return"";
if(P.co)return`<h3 class="sec">🏢 خصم شركة</h3><div class="cust-pick"><div><b>${esc(P.co.name)}</b><div class="m">خصم ${+P.co.pct}% · من غير موافقة مدير</div></div><button class="btn s g" onclick="coSet(null)">شيل</button></div>${(P.disc||P.dfx)&&!P.bnOn?`<div class="m" style="color:var(--red)">شيل الخصم اليدوي عشان خصم الشركة يتطبّق</div>`:""}`;
return`<h3 class="sec">🏢 خصم شركة</h3><select onchange="coSet(this.value)"><option value="">بدون شركة</option>${L.map(c=>`<option value="${c.id}">${esc(c.name)} (${+c.pct}%)</option>`).join("")}</select><div class="chips" style="margin-top:6px"><input id="co_c" placeholder="أو اكتب كود الشركة" dir="ltr" style="flex:1;margin:0"><button class="btn s g" onclick="coCode()">تطبيق</button></div>`}
function coSet(id){const P=C.P;P.co=id?(P.cos||[]).find(c=>c.id==id)||null:null;if(P.co&&(P.disc||P.dfx)&&!P.bnOn){P.disc=0;P.dfx=0;toast("اتشال الخصم اليدوي عشان خصم الشركة")}drawPos()}
async function coCode(){const P=C.P,v=(($("co_c")||{}).value||"").trim();if(!v)return;const{data,error}=await sb.rpc("company_by_code",{p_code:v});if(error)return toast(error.message);const c=data&&(P.cos||[]).find(x=>x.id==data.id);if(!c)return toast("الكود غلط أو الاتفاق مش شغّال");coSet(c.id)}
// خامات اختيارية (موس بلاستيك، فوطة...): بتتخصم من المخزون، وتمنها بيتخصم قبل نسبة الصنايعي، والعميل مش بيدفع زيادة
async function posOmLoad(){const P=C.P;P.om=[];try{const{data,error}=await sb.from("materials").select("id,name,cost,opt_qty,unit,opt_auto").eq("active",true).eq("optional",true).order("name");if(!error){P.oa=C.cfg.optional_materials_auto===false?[]:(data||[]).filter(m=>m.opt_auto!==false);P.om=(data||[]).filter(m=>C.cfg.optional_materials_auto===false||m.opt_auto===false)}}catch(e){}P.mo=(P.mo||[]).filter(id=>P.om.some(m=>m.id==id))}
function posOmHtml(){const P=C.P;if(!P||!P.s.length)return"";const au=(P.oa||[]).length?`<div class="m" style="border-top:1px dashed var(--line);margin-top:8px;padding-top:8px">بتتخصم تلقائي مع الفاتورة: ${P.oa.map(m=>esc(m.name)+" × "+matFm(m.opt_qty)).join("، ")}</div>`:"";if(!(P.om||[]).length)return au;
return `<div style="border-top:1px dashed var(--line);margin-top:8px;padding-top:8px"><h3 class="sec">خامات اختيارية</h3><div class="m" style="margin-bottom:6px">بتتخصم من المخزون، وتمنها بيتخصم من المبلغ قبل نسبة الصنايعي. العميل مش بيدفع زيادة.</div><div class="chips">${P.om.map(m=>`<button class="chip ${(P.mo||[]).includes(m.id)?"sel":""}" onclick="posOmTog(${m.id})">${esc(m.name)} · ${fm(m.cost*m.opt_qty)}</button>`).join("")}</div></div>${au}`}
function posOmTog(id){const P=C.P;if(!P)return;const s=new Set(P.mo||[]);s.has(id)?s.delete(id):s.add(id);P.mo=[...s];chSave();drawPos()}
async function posCoLoad(){const P=C.P;P.cos=[];try{const{data,error}=await sb.rpc("company_list");if(!error)P.cos=(data||[]).filter(c=>c.valid)}catch(e){}}
async function coPre(){const P=C.P;P.co=null;if(!P.cust||!(P.cos||[]).length)return;try{const{data}=await sb.from("customers").select("company_id").eq("id",P.cust.id).maybeSingle();const c=data&&data.company_id&&P.cos.find(x=>x.id==data.company_id);if(c)P.co=c}catch(e){}}

function P_s(id){const P=C.P;if(P.s.includes(id)){delete P.sa[id];if(P.sb)delete P.sb[id];}P.s=SG.tog(P.s,id,P.sv);drawPos()}

function P_a(id,v){if(v)C.P.sa[id]=v;else delete C.P.sa[id];chSave()}
function P_sb(id,v){if(!C.P.sb)C.P.sb={};if(v)C.P.sb[id]=v;else delete C.P.sb[id];chSave()}
function posSplitN(P){P=P||C.P;return P&&P.sb?Object.keys(P.sb).filter(k=>P.sb[k]).length:0}
function posSplit(){const P=C.P;if(!P)return;P.spOn=!P.spOn;drawPos()}

function P_cf(id,d){const P=C.P,m=P.cm.find(x=>x.id==id);if(!m)return;P.cf=P.cf||[];let c=P.cf.find(x=>x.id==id);if(!c){if(d<0)return;c={id,q:0};P.cf.push(c)}c.q+=d;if(m.track&&c.q>m.stock){c.q=m.stock;toast("المخزون مش كفاية")}if(c.q<=0)P.cf=P.cf.filter(x=>x.id!=id);drawPos()}
function P_p(id){const P=C.P,c=P.p.find(x=>x.id==id),pr=P.pr.find(x=>x.id==id);if(c){c.q<pr.stock?c.q++:toast("الكمية خلصت")}else P.p.push({id,q:1});drawPos()}

// ===== كاشير: كل كرسي = فاتورة مفتوحة (محفوظة على السيرفر، كل الأجهزة تشوفها) =====

const chN=()=>Math.min(12,Math.max(1,+C.cfg.chairs||4));

const chTot=(r,sv,pr)=>{const sub=(r.services||[]).reduce((a,id)=>a+(+(sv.find(x=>x.id==id)||{}).price||0),0)+(r.products||[]).reduce((a,i)=>a+(+(pr.find(x=>x.id==i.id)||{}).price||0)*i.q,0);return Math.max(0,sub-sub*(+r.discount_pct||0)/100-(+r.discount_fixed||0))};

async function chLoadRefs(){const[svr,prr]=await Promise.all([sb.from("services").select("*").eq("active",true),sb.from("products").select("*").eq("active",true)]);let cm=[];try{const r=await sb.rpc("cafe_menu");if(!r.error)cm=r.data||[]}catch(e){}if(svr.data?.length&&prr.data)await SalonOffline.cacheRefs({sv:svr.data,pr:prr.data.filter(p=>p.for_sale!==false),cm});if((!svr.data||!prr.data)&&!navigator.onLine){const old=await SalonOffline.refs();if(old)return old}return{sv:svr.data||[],pr:(prr.data||[]).filter(p=>p.for_sale!==false),cm}}

async function posOfflineView(){const refs=await SalonOffline.refs(),drafts=await SalonOffline.drafts(),sales=await SalonOffline.list();if(!refs)return put(`<h1>الكاشير</h1><div class="box"><b>مفيش اتصال بالإنترنت</b><p class="m">افتح شاشة الكاشير مرة واحدة والإنترنت شغال عشان نحفظ قائمة الخدمات على الجهاز.</p></div>`);const mine=drafts.filter(x=>x.user_id===me.id),cards=mine.map(x=>`<button class="box ch ch-busy" onclick="chOpen(${x.chair})"><b>مسودة أوفلاين · كرسي ${x.chair}</b><div class="m">${esc((x.services||[]).map(id=>refs.sv.find(s=>s.id==id)?.name||"").filter(Boolean).join(" + ")||"لسه من غير خدمة")}</div></button>`).join("");const queued=sales.filter(x=>x.user_id===me.id).length;return put(`<h1>الكاشير <span class="tag" style="background:#b91c1c;color:#fff">أوفلاين</span></h1><div class="box" style="border-color:#b91c1c"><b>الفواتير هنا محفوظة على الجهاز ده فقط</b><div class="m">وقت المزامنة هنتأكد إن السعر لسه زي ما هو. المزامنة الأوفلاين متاحة للخدمات المدفوعة كاش فقط، من غير خصم أو منتجات أو كوفي.</div><div class="m">فواتير مستنية المزامنة: ${queued}</div></div>${can("cash_ops")?`<button class="btn s g" style="margin:6px 0" onclick="cxToggle()">+ مصروف / سحب / سلفة</button><div id="cx"></div>`:""}<h3>مسودات الكراسي</h3><div class="ch-grid">${cards}${Array.from({length:chN()},(_,i)=>mine.some(x=>x.chair===i+1)?"":`<button class="box ch ch-free" onclick="chOpen(${i+1})"><b>كرسي ${i+1}</b><div class="m">فاتورة محلية على الجهاز</div></button>`).join("")}</div>`)}

V.pos=async()=>{if(C.chOpenAfter){const n=C.chOpenAfter;C.chOpenAfter=null;return chOpen(n)}
C.chEdit=0;C.cxOpen=0;if(C.P&&!C.P.chair)C.P=null;
if(posOfflineNow()){C.offlineMode=1;return posOfflineView()}
const[{data:L,error},R]=await Promise.all([sb.from("open_invoices").select("*,customers(name,phone),profiles(full_name)").order("chair"),chLoadRefs()]);
if(error){if(await SalonOffline.refs()){C.offlineMode=1;return posOfflineView()}return put(`<h1>الكاشير</h1><p class="m">مقدرتش أحمّل الكراسي: ${esc(error.message)}<br>لو ده أول مرة، شغّل patch_open_invoices.sql في Supabase.</p>`)}C.offlineMode=0;if(Date.now()-await SalonOffline.staffSavedAt()>12*3600e3){try{const[b,a]=await Promise.all([sb.from("profiles").select("id,full_name").eq("role","barber"),sb.from("profiles").select("id,full_name,commission_pct").eq("role","assistant")]);if(b.data)await SalonOffline.cacheStaff({br:b.data,as:a.data||[]})}catch(e){}}
C.OI=L||[];const pending=(await SalonOffline.list()).filter(x=>x.user_id===me.id),N=chN(),by=Object.fromEntries(C.OI.map(r=>[r.chair,r]));let h=`<h1>الكاشير</h1>${pending.length?`<div class="box" style="border-color:#b45309"><b>فواتير أوفلاين مستنية المزامنة: ${pending.length}</b>${pending.map(x=>`<div class="m">${new Date(x.created_at).toLocaleString("ar-EG")} · ${fm(x.total)}${x.last_error?` · ${esc(x.last_error)} <button class="btn s g" onclick="offDiscard('${x.request_id}')">مسح</button>`:" · هتترحل تلقائيًا"}</div>`).join("")}<button class="btn s" onclick="SalonOffline.sync()">جرّب المزامنة</button></div>`:""}${waLastCard()}${can("cash_ops")?`<button class="btn s g" style="margin:6px 0" onclick="cxToggle()">+ مصروف / سحب / سلفة</button><div id="cx"></div>`:""}<button class="btn s g" style="margin:6px 0 6px 6px" onclick="dbOpen()">💳 ديون الزبائن</button><div class="m">${C.OI.length} من ${N} كراسي شغالة</div><div class="ch-grid">`;
for(let i=1;i<=N;i++){const r=by[i];
if(!r){h+=`<button class="box ch ch-free" onclick="chOpen(${i})"><div class="ch-no">كرسي ${i}</div><div class="m">متاح</div><div class="ch-plus">+ فاتورة جديدة</div></button>`;continue}
const nms=(r.services||[]).map(id=>(R.sv.find(x=>x.id==id)||{}).name).filter(Boolean),pn=(r.products||[]).length,pay=r.status=="paying";
if(r.status=="pending"){const mins=Math.max(0,Math.round((Date.now()-new Date(r.opened_at||Date.now()).getTime())/60000));
h+=`<div class="box ch" style="border-color:#b45309;border-style:dashed"><div class="ch-top"><span class="ch-no">كرسي ${i}</span><span class="tag" style="background:#b45309;color:#fff">📱 من الموبايل</span></div><b>${esc(r.customers?.name||"عميل")}</b><div class="m" style="direction:ltr;text-align:right">${esc(r.customers?.phone||"")}</div><div class="m ch-sv">${nms.map(esc).join(" + ")||"لسه من غير خدمات"}</div><div class="ch-t">${fm(chTot(r,R.sv,R.pr))}</div>${mins>=15?`<div class="m">مستني من ${mins} دقيقة</div>`:""}<div style="display:flex;gap:6px;margin-top:8px"><button class="btn s" style="flex:1" onclick="chAccept(${i})">تأكيد وفتح الفاتورة</button><button class="btn s g" onclick="chDrop(${i})">مسح</button></div></div>`;continue}
h+=`<button class="box ch ch-busy" onclick="chOpen(${i})"><div class="ch-top"><span class="ch-no">كرسي ${i}</span><span class="tag ${pay?"st-checked_in":"st-in_service"}">${pay?"بتتدفع":"شغالة"}</span></div><b>${esc(r.profiles?.full_name||"من غير حلاق")}</b><div class="m">${esc(r.customers?.name||"عميل عابر")}</div><div class="m ch-sv">${nms.map(esc).join(" + ")||"لسه من غير خدمات"}${pn?" · "+pn+" منتج":""}</div><div class="ch-t">${fm(chTot(r,R.sv,R.pr))}</div></button>`}
put(h+`</div>`+(C.OI.length?"":`<p class="m">كل الكراسي متاحة. افتح فاتورة جديدة لما يبدأ عميل.</p>`));setTimeout(posQrDraw,0);
clearInterval(C.poll);C.poll=setInterval(()=>{if(tab=="pos"&&!C.chEdit&&!C.cxOpen){$("app").classList.add("still");V.pos()}},12000)};

async function chOpen(n){if(posOfflineNow()||C.offlineMode){const refs=await SalonOffline.refs(),staff=await SalonOffline.staff();if(!refs){toast("افتح الكاشير والإنترنت شغال الأول عشان نحفظ القائمة");return}let r=await SalonOffline.draft(me.id+":"+n);if(!r){r={id:me.id+":"+n,user_id:me.id,chair:n,services:[],products:[],barber_id:null,created_at:new Date().toISOString()};await SalonOffline.saveDraft(r)}C.P={chair:n,sv:refs.sv||[],pr:refs.pr||[],cm:[],cf:[],cu:[],br:staff?.br||[],as:[],sa:{},s:r.services||[],p:r.products||[],cid:"",cust:null,bid:r.barber_id||"",appt:null,disc:r.disc||0,dfx:r.dfx||0,pay:r.pay||"cash",ch:r.ch||"",ref:r.ref||"",rid:"",vs:[],offlineDraft:true};C.chEdit=1;clearInterval(C.poll);drawPos();return}let{data:r}=await sb.from("open_invoices").select("*").eq("chair",n).maybeSingle();
if(!r){const ins=await sb.from("open_invoices").insert({chair:n}).select("*").single();if(ins.error){toast(ins.error.code=="23505"?"الكرسي ده اتفتح من جهاز تاني":ins.error.message);return go("pos")}r=ins.data}
if(r.status=="paying"){if(!await askConfirm("الفاتورة دي معلّقة وبتتدفع (يمكن من جهاز تاني). تفتحها تاني؟"))return go("pos");await sb.from("open_invoices").update({status:"open"}).eq("chair",n)}
if(r.status=="pending"){const up=await sb.from("open_invoices").update({status:"open"}).eq("chair",n).eq("status","pending");if(up.error){toast(up.error.message);return go("pos")}r={...r,status:"open"}}
const[R,{data:br},{data:asx},cr]=await Promise.all([chLoadRefs(),sb.from("profiles").select("id,full_name").eq("role","barber"),sb.from("profiles").select("id,full_name,commission_pct").eq("role","assistant"),r.customer_id?sb.from("customers").select("id,name,phone,points,visits").eq("id",r.customer_id).maybeSingle():Promise.resolve({data:null})]);
C.P={chair:n,sv:R.sv,pr:R.pr,cm:R.cm||[],cf:(Array.isArray(r.cafe)?r.cafe:[]).filter(i=>(R.cm||[]).some(x=>x.id==i.id)),cu:[],br:br||[],as:asx||[],sa:r.assistants||{},sb:r.barbers||{},mo:Array.isArray(r.mats)?r.mats:[],om:[],s:(r.services||[]).filter(id=>R.sv.some(x=>x.id==id)),p:(r.products||[]).filter(i=>R.pr.some(x=>x.id==i.id)),cid:r.customer_id?String(r.customer_id):"",cust:cr.data||null,bid:r.barber_id||"",appt:r.appointment_id||null,disc:+r.discount_pct||0,dfx:+r.discount_fixed||0,pay:r.payment_method||"cash",rid:r.redemption_id?String(r.redemption_id):"",vs:[]};
if(br?.length)await SalonOffline.cacheStaff({br,as:asx||[]});
if(C.P.appt){try{const{data:ap}=await sb.from("appointments").select("is_urgent,urgent_state").eq("id",C.P.appt).maybeSingle();try{const{data:ao}=await sb.from("appointments").select("outside").eq("id",C.P.appt).maybeSingle();if(ao&&ao.outside)C.P.out=1}catch(e){}if(ap&&ap.is_urgent&&ap.urgent_state=="approved")C.P.ur=Math.max(+C.cfg.urgent_multiplier||2,1)}catch(e){}
  }
await posBnLoad();await posCoLoad();await posOmLoad();await coPre();
C.chEdit=1;clearInterval(C.poll);C.P.cid?loadV():drawPos()}

let chT=0;

function chSave(){clearTimeout(chT);chT=setTimeout(chSaveNow,500)}

async function chSaveNow(){clearTimeout(chT);const P=C.P;if(!P||!P.chair||P.paying)return;if(P.offlineDraft){await SalonOffline.saveDraft({id:me.id+":"+P.chair,user_id:me.id,chair:P.chair,services:P.s||[],products:P.p||[],barbers:P.sb||{},disc:P.disc||0,dfx:+P.dfx||0,pay:P.pay||"cash",ch:P.ch||"",ref:P.ref||"",barber_id:P.bid||null,updated_at:new Date().toISOString()});return}const{error}=await sb.from("open_invoices").update({barber_id:P.bid||null,customer_id:P.cid?+P.cid:null,appointment_id:P.appt||null,services:P.s,products:P.p,cafe:P.cf||[],mats:P.mo||[],assistants:P.sa||{},barbers:P.sb||{},discount_pct:P.disc||0,discount_fixed:+P.dfx||0,payment_method:P.pay,redemption_id:P.rid?+P.rid:null,updated_at:new Date().toISOString()}).eq("chair",P.chair).eq("status","open");if(error)toast("مقدرتش أحفظ الفاتورة: "+error.message)}

async function chBack(){await chSaveNow();go("pos")}

// تأكيد تسجيل الزبون من الموبايل: الكرسي بقى فاتورة مفتوحة بنفس الاسم والخدمات، من غير كتابة تانية
async function chAccept(n){const{error}=await sb.from("open_invoices").update({status:"open",updated_at:new Date().toISOString()}).eq("chair",n).eq("status","pending");if(error)return toast(error.message);return chOpen(n)}
async function chDrop(n){if(!await askConfirm("تمسح تسجيل الزبون على كرسي "+n+"؟ الخدمات اللي كتبها هتتمسح."))return;const{error}=await sb.from("open_invoices").delete().eq("chair",n).eq("status","pending");if(error)return toast(error.message);toast("اتمسح كرسي "+n);V.pos()}

async function chCancel(){const P=C.P;if(!await askConfirm("تلغي الفاتورة المفتوحة دي وتفضّي الكرسي؟"))return;P.paying=1;clearTimeout(chT);if(P.offlineDraft){await SalonOffline.removeDraft(me.id+":"+P.chair);C.P=null;toast("اتلغت المسودة المحلية");return go("pos")}const{error}=await sb.from("open_invoices").delete().eq("chair",P.chair);if(error){P.paying=0;return toast(error.message)}C.P=null;toast("اتفضّى كرسي "+P.chair);go("pos")}

// تحديد العميل برقم الموبايل: لو موجود نستخدمه، ولو جديد نطلب الاسم بس

const chDig=v=>String(v||"").replace(/[٠-٩]/g,d=>"٠١٢٣٤٥٦٧٨٩".indexOf(d)).replace(/\D/g,"");

function chCust(c){const P=C.P;if(c=="walk"){P.cid="";P.cust=null;P.walk=1}else if(c){P.cid=String(c.id);P.cust=c;P.walk=0}else{P.cid="";P.cust=null;P.walk=0}P.rid="";coPre().then(loadV)}

async function chPh(){const el=$("cp");if(!el)return;const ph=chDig(el.value),o=$("cpr");if(!o)return;
if(ph.length<11){o.innerHTML=ph.length?`<div class="m">${ph.length}/11</div>`:"";return}
if(!/^01\d{9}$/.test(ph)){o.innerHTML=`<div class="m" style="color:var(--red)">الرقم لازم يبدأ بـ 01 ويبقى 11 رقم</div>`;return}
o.innerHTML=`<div class="m">بندوّر...</div>`;
const{data,error}=await sb.from("customers").select("id,name,phone,points,visits").in("phone",[ph,"+2"+ph,"2"+ph]).order("id").limit(5);
if(error){o.innerHTML=`<div class="m" style="color:var(--red)">${esc(error.message)}</div>`;return}
if(data&&data.length){if(data.length>1)toast("تنبيه: الرقم ده متسجل لأكتر من عميل. استخدمت الأقدم.");return chCust(data[0])}
try{const al=await sb.from("customer_phones").select("customer_id").eq("phone",ph).limit(1);if(!al.error&&al.data&&al.data[0]){const{data:cc}=await sb.from("customers").select("id,name,phone,points,visits").eq("id",al.data[0].customer_id).maybeSingle();if(cc){toast("الرقم ده رقم تاني للعميل "+cc.name);return chCust(cc)}}}catch(e){}
o.innerHTML=`<div class="box" style="margin-top:8px"><div class="m">عميل جديد · ${ph}</div><input id="cn" placeholder="اسم العميل"><button class="btn s" onclick="chNew('${ph}')">إضافة وإكمال</button></div>`}

async function chNew(ph){const n=($("cn")?.value||"").trim();if(n.length<2)return toast("اكتب اسم العميل");
const{error}=await sb.rpc("add_customer",{p_name:n,p_phone:ph});if(error)return toast(error.message);
const{data}=await sb.from("customers").select("id,name,phone,points,visits").eq("phone",ph).order("id").limit(1);
if(!data||!data[0])return toast("اتضاف العميل بس مقدرتش أجيبه، دوّر عليه تاني");okFlash("تمت إضافة العميل",n);chCust(data[0])}

function posPaid(v){const P=C.P;if(!P)return;P.paid=v===""?0:+v;const x=$("pd_x");if(x)x.textContent=P.paid>P.req+(P.cft||0)?"زيادة "+fm(P.paid-P.req-(P.cft||0)):(P.paid&&P.paid<P.req+(P.cft||0)?(P.cft>0?"الدفع الجزئي مش متاح مع الكوفي كورنر":"الباقي دين "+fm(P.req-P.paid)):"")}

async function checkoutOffline(){const P=C.P;if(!P||P.paying)return;
if(!(P.s?.length||P.p?.length))return toast("اختار خدمة أو منتج الأول");
if(P.rid||P.bnOn||P.co||P.appt||P.cf?.length||P.mo?.length||Object.keys(P.sa||{}).length||Object.keys(P.sb||{}).length||P.paid)return toast("أوفلاين: خدمات ومنتجات بس، من غير باقة أو شركة أو كوفي أو خامات أو مساعد أو دفع جزئي");
if(P.disc&&P.dfx)return toast("اختار نسبة أو مبلغ، مش الاتنين");
if(P.disc>discLim())return toast("الخصم ده فوق حدّك ومحتاج موافقة المدير — مش متاح أوفلاين");
if(P.dfx&&fxPct(+P.dfx,subOf(P))>discLim())return toast("الخصم ده فوق حدّك ومحتاج موافقة المدير — مش متاح أوفلاين");
if(P.pay=="member")return toast("الدفع من الرصيد محتاج إنترنت");if(!["cash","card","wallet"].includes(P.pay))return toast("اختار طريقة الدفع");
const ref=(P.ref||"").trim();if(P.pay=="wallet"&&(!P.ch||ref.length<4))return toast("اختار قناة الدفع واكتب مرجع العملية (4 حروف على الأقل)");
const bad=(P.s||[]).some(id=>!(P.sv.find(x=>x.id==id)||{}).price)||(P.p||[]).some(x=>!P.pr.find(y=>y.id==x.id));if(bad)return toast("راجع الأسعار المحفوظة على الجهاز");
const total=Math.round((+P.req||0)*100)/100;if(!(total>0))return toast("راجع الفاتورة");
P.paying=1;const request_id=crypto.randomUUID?crypto.randomUUID():"offline-"+Date.now()+"-"+Math.random().toString(16).slice(2);
try{await SalonOffline.enqueue({request_id,user_id:me.id,barber_id:P.bid||null,items:[...P.s.map(id=>({type:"service",id,qty:1})),...(P.p||[]).map(x=>({type:"product",id:x.id,qty:x.q}))],total,chair:P.chair,method:P.pay,pay_channel:P.pay=="wallet"?P.ch:null,pay_ref:P.pay=="wallet"?ref:null,disc_pct:P.dfx?0:(P.disc||0),disc_fixed:+P.dfx||0,v:2,created_at:new Date().toISOString()});await SalonOffline.removeDraft(me.id+":"+P.chair);C.P=null;toast("اتحفظت على الجهاز — هتتزامن لما النت يرجع");go("pos")}catch(e){P.paying=0;toast("ماقدرتش أحفظ الفاتورة على الجهاز؛ ما تقفلش الشاشة وجرب تاني")}}

async function checkout(){const P=C.P;if(P.paying)return;if(P.offlineDraft)return checkoutOffline();if(P.pay=="member"){if(!P.cid)return toast("الدفع من الرصيد لعميل مسجّل بس");if((P.cft||0)>0)return toast("الدفع من الرصيد مش متاح مع الكوفي كورنر");if(P.paid)return toast("الدفع من الرصيد مش بيتجمّع مع دفع جزئي أو مبلغ مختلف");const{data:mq,error:mqe}=await sb.rpc("member_quote",{p_customer:+P.cid,p_total:P.req});if(mqe)return toast(/member_quote|PGRST202/.test((mqe.code||"")+" "+(mqe.message||""))?"شغّل patch_membership_pay.sql في Supabase":mqe.message);if(!mq||!mq.usable)return toast("الاشتراك مش متاح للدفع");P.memDiff=mq.cash_due>0.004;if(!await askConfirm("هيتخصم (حسب إجمالي الشاشة) من الرصيد الأساسي "+fm(mq.use_paid)+" ومن الهدية "+fm(mq.use_bonus)+(P.memDiff?" والفرق "+fm(mq.cash_due)+" بيتحصّل دلوقتي (هتختار الطريقة)":"")+". تكمل؟"))return;P.memDiffM="cash";if(P.memDiff){const dm=await memPickDiff(mq.cash_due);if(!dm)return;P.memDiffM=dm}}if(P.pay=="wallet"){const e=await epCheck(P);if(e)return toast(e)}let unp=0,dn="",dp="";if(P.paid&&P.paid<P.req+(P.cft||0)-0.004){if(P.cft>0)return toast("الدفع الجزئي مش متاح مع طلبات الكوفي كورنر — احسبها لوحدها");unp=Math.round((P.req-P.paid)*100)/100;if(unp<=0)return toast("المدفوع أقل من المطلوب");
if(!P.cid){dn=(await askInput("الباقي "+fm(unp)+" دين — اكتب اسم الزبون:")||"").trim();if(dn.length<2)return toast("لازم اسم الزبون عشان نسجل عليه الباقي");dp=(await askInput("رقم موبايله (اختياري):")||"").trim()}
if(!await askConfirm("هيتسجل مدفوع "+fm(P.paid)+" والباقي "+fm(unp)+" دين على "+(P.cust?P.cust.name:dn)+". تكمل؟"))return}
if(Object.keys(P.sa||{}).length&&!P.bid)return toast("اختار الحلاق الأول قبل ما تحدد مساعد");
if(P.co&&!P.bnOn&&(P.disc||P.dfx))return toast("خصم الشركة مش بيتجمّع مع خصم يدوي — شيل واحد منهم");
const ch=P.chair;await chSaveNow();P.paying=1;
const{data:lk,error:le}=await sb.from("open_invoices").update({status:"paying"}).eq("chair",ch).eq("status","open").select("chair");
if(le||!lk||!lk.length){P.paying=0;return toast("الفاتورة دي بتتدفع من جهاز تاني أو اتقفلت")}
posBnOn();const items=[...P.s.map(id=>({type:"service",id,qty:1,assistant:(P.sa||{})[id]||null,barber:(P.sb||{})[id]||null})),...P.p.map(x=>({type:"product",id:x.id,qty:x.q})),...(P.s.length?(P.mo||[]).filter(id=>(P.om||[]).some(m=>m.id==id)).map(id=>({type:"material",id,qty:1})):[])];
const ckA={p_customer:P.cid?+P.cid:null,p_barber:P.bid||null,p_items:items,p_discount_pct:P.bnOn||P.co?0:(P.disc||0),p_discount_fixed:P.bnOn||P.co?0:(P.dfx||0),p_method:P.pay,p_appointment:P.appt,p_redemption:P.rid?+P.rid:null,p_request:P.rqid||null},cfc=(P.cf||[]).map(x=>({id:x.id,qty:x.q}));
const wb=!P.appt&&P.bnOn&&P.bn?P.bn.id:null,ob=!!(P.out&&+C.cfg.outside_fee>0),co=P.co?+P.co.id:null;const memA=(()=>{const{p_method,...r}=ckA;return{...r,p_bundle:wb,p_outside:ob,p_company:co,p_cash_diff:!!P.memDiff,...(P.memDiff&&P.memDiffM&&P.memDiffM!="cash"?{p_diff_method:P.memDiffM}:{})}})();let{data,error}=P.pay=="member"?await sb.rpc("member_checkout",memA):(wb||ob||co)?await sb.rpc("pos_checkout_b",{...ckA,p_bundle:wb,p_cafe:cfc.length?cfc:null,p_outside:ob,...(co?{p_company:co}:{})}):cfc.length?await sb.rpc("pos_checkout_cafe",{...ckA,p_cafe:cfc}):await sb.rpc("pos_checkout",ckA);if((wb||ob||co)&&error&&/pos_checkout_b|PGRST202/.test((error.code||"")+" "+(error.message||"")))error={message:co?"شغّل patch_companies.sql في Supabase الأول":"شغّل patch_outside_fee.sql في Supabase الأول"};
if(error){P.paying=0;await sb.from("open_invoices").update({status:"open"}).eq("chair",ch);return toast(error.message)}
let pm="";if(P.pay=="wallet"&&P.ch){const r3=await sb.rpc("invoice_set_payment",{p_invoice:data,p_channel:P.ch,p_ref:P.ref||null});if(r3.error)pm+=" (تنبيه: قناة الدفع ماتسجلتش: "+r3.error.message+")"}
if(unp>0){const r4=await sb.rpc("invoice_set_unpaid",{p_invoice:data,p_unpaid:unp,p_name:dn||null,p_phone:dp||null});if(r4.error){const m4="⚠️ الباقي ("+fm(unp)+") ماتسجلش كدين والفاتورة اتسجلت مدفوعة بالكامل: "+(/Could not find the function/i.test(r4.error.message||"")?"شغّل patch_partial_pay.sql في Supabase":r4.error.message);pm+=" · "+m4;alert(m4)}else pm+=" · دين "+fm(unp)}
if(P.paid&&P.paid>P.req+(P.cft||0)+0.004){const r2=await sb.rpc("invoice_set_paid",{p_invoice:data,p_paid:P.paid-(P.cft||0)});pm+=r2.error?" (تنبيه: المبلغ الفعلي ماتسجلش: "+r2.error.message+")":" · مدفوع "+fm(P.paid)}
const wc=P.cust,wcid=P.cid;let de=(await sb.from("open_invoices").delete().eq("chair",ch)).error;if(de)await sb.from("open_invoices").delete().eq("chair",ch);
C.P=null;await waPrep(data,wc,wcid);okFlash("تم الدفع","فاتورة رقم "+(data&&typeof data=="object"?JSON.stringify(data):data)+" · كرسي "+ch+" اتفضّى"+pm);go("pos")}

async function payAppt(id){const a=(C.A||[]).find(x=>x.id==id);if(!a)return;const{data:L}=await sb.from("open_invoices").select("chair,appointment_id");
const ex=(L||[]).find(r=>r.appointment_id==id);let n=ex?ex.chair:0;
if(!n){const used=new Set((L||[]).map(r=>r.chair));for(let i=1;i<=chN();i++)if(!used.has(i)){n=i;break}
if(!n){toast("كل الكراسي مشغولة. اقفل فاتورة الأول");return go("pos")}
const ins=await sb.from("open_invoices").insert({chair:n,customer_id:a.customer_id,barber_id:a.barber_id||null,appointment_id:id,services:(a.appointment_services||[]).map(x=>x.service_id)});
if(ins.error){toast(ins.error.code=="23505"?"الكرسي ده اتاخد، جرّب تاني":ins.error.message);return go("pos")}}
C.chOpenAfter=n;go("pos")}

// تغيير حالة تذكرة: بدء الخدمة للكاشير بس (start_service)، والإلغاء بيمرّ على حارس الحالات في قاعدة البيانات
async function setS(id,s){const r=s=="in_service"?await sb.rpc("start_service",{p_id:id}):await sb.from("appointments").update({status:s}).eq("id",id);if(r.error)return toast(netErr(r.error)?"التحديث لم يتأكد — النت واقف":/شغّالة بالفعل/.test(r.error.message||"")?"الحلاق لسه معاه عميل على الكرسي — اضغط «انتهت» أو «دفع» للعميل اللي معاه الأول، وبعدها ابدأ اللي بعده":r.error.message);go(tab=="home"?"home":"appts")}

function cxToggle(){const b=$("cx");if(!b)return;if(C.cxOpen){C.cxOpen=0;b.innerHTML="";return}C.cxOpen=1;b.innerHTML=`<p class="m">بنحمّل...</p>`;cxLoad()}

async function cxLoad(){const box=$("cx");if(!box)return;C.cxq=((await SalonOffline.opsList())||[]).filter(x=>x.user_id===me.id);
let data=null,error=null;if(!posOfflineNow()){const r=await sb.rpc("cashier_board");data=r.data;error=r.error}else error={message:"Failed to fetch"};
if(error){if(/fetch|network|load failed/i.test(error.message||"")){const b=await SalonOffline.board();if(b){C.cx={...b,offline:true,expenses:[],moves:[],advances:[]};return cxDraw()}box.innerHTML=`<p class="m">أوفلاين: افتح تسجيل الخزنة مرة واحدة والإنترنت شغال عشان القايمة تتحفظ على الجهاز.</p>`;return}
box.innerHTML=`<p class="m">${/Could not find the function/i.test(error.message||"")?"شغّل ملف cashier_ops.sql في Supabase الأول":esc(error.message)}</p>`;return}
try{await SalonOffline.cacheBoard({staff:data.staff||[],cats:data.cats||[],closed:false})}catch(e){}
C.cx=data;cxDraw()}

function cxDraw(){const box=$("cx"),d=C.cx;if(!box||!d)return;const K={withdraw:"سحب من الدرج",deposit:"إضافة للدرج"},cats=d.cats&&d.cats.length?d.cats:["إيجار","كهرباء ومياه","صيانة","تسويق","أخرى"];
const qrows=(C.cxq||[]).map(x=>`<div class="row"><div><b>${({expense:"مصروف",move:"سحب/إضافة درج",advance:"سلفة"})[x.kind]||x.kind} · ${fm(x.args.amount)}</b> <span class="tag" style="background:#b45309;color:#fff">أوفلاين</span><div class="m">${esc(x.args.note||x.args.category||"")}${x.last_error?" · "+esc(x.last_error)+` <button class="btn s g" onclick="offDiscardOp('${x.request_id}')">مسح</button>`:" · هتتسجل لما النت يرجع"}</div></div></div>`).join("");
const form=d.closed?`<p class="m">اليوم اتقفل — مينفعش تسجل عمليات جديدة.</p>`:`<div class="box"><select id="cx_k" onchange="cxKind()"><option value="expense">مصروف</option><option value="withdraw">سحب من الدرج (مالك / إيداع بنك)</option><option value="deposit">إضافة للدرج (فكة / ضخ)</option><option value="advance">سلفة / سحب موظف</option></select><div id="cx_e"><select id="cx_c">${cats.map(c=>`<option>${esc(c)}</option>`).join("")}</select><select id="cx_p">${paySrc("drawer")}</select></div><div id="cx_a" style="display:none"><select id="cx_s"><option value="">اختار الموظف</option>${(d.staff||[]).map(x=>`<option value="${x.id}">${esc(x.name)}</option>`).join("")}</select></div><input id="cx_m" type="number" inputmode="decimal" placeholder="المبلغ"><input id="cx_n" placeholder="ملاحظة (اختياري)"><button class="btn" style="width:100%" onclick="cxSave()">حفظ</button></div>`;
const rows=[...(d.expenses||[]).map(x=>[`مصروف · ${esc(x.category)}${x.paid_from=="other"?" (من برا الدرج)":""}`,x.amount,x.note]),...(d.moves||[]).map(x=>[K[x.kind]||x.kind,x.amount,x.note]),...(d.advances||[]).map(x=>[`سلفة · ${esc(x.staff)}`,x.amount,x.note])];
box.innerHTML=`<div class="chips" style="align-items:center;justify-content:space-between"><h2>تسجيل من الخزنة</h2><button class="btn s g" onclick="cxToggle()">إغلاق</button></div>${d.offline?`<div class="box" style="border-color:#b91c1c"><b>أوفلاين</b><div class="m">العمليات هتتحفظ على الجهاز وتتسجل في يوم العمل المفتوح لما النت يرجع. زامنها قبل قفل اليوم.</div></div>`:""}${form}${qrows?`<h2>مستنية المزامنة</h2>${qrows}`:""}<h2>عمليات النهارده</h2>`+(rows.length?rows.map(r=>`<div class="row"><div><b>${r[0]}</b> · ${fm(r[1])}<div class="m">${esc(r[2]||"")}</div></div></div>`).join(""):`<p class="m">لسه مفيش عمليات النهارده.</p>`)}

function cxKind(){const k=$("cx_k").value;$("cx_e").style.display=k=="expense"?"":"none";$("cx_a").style.display=k=="advance"?"":"none"}

async function cxSave(){if(C.cxBusy)return;const k=$("cx_k").value,a=parseFloat($("cx_m").value),n=$("cx_n").value.trim()||null;if(!(a>0))return toast("اكتب المبلغ");
let fn,args,txt;
if(k=="expense"){fn="cashier_add_expense";args={p_category:$("cx_c").value,p_amount:a,p_note:n,p_paid_from:$("cx_p").value};txt="مصروف "+$("cx_c").value}
else if(k=="advance"){const sel=$("cx_s");if(!sel.value)return toast("اختار الموظف");fn="cashier_add_advance";args={p_staff:sel.value,p_amount:a,p_note:n};txt="سلفة "+sel.options[sel.selectedIndex].text}
else{fn="cashier_add_move";args={p_kind:k,p_amount:a,p_note:n};txt=k=="withdraw"?"سحب من الدرج":"إضافة للدرج"}
if(!await askConfirm("تسجّل "+txt+" بمبلغ "+fm(a)+"؟"))return;
C.cxBusy=1;try{const kind=k=="expense"?"expense":k=="advance"?"advance":"move",oa=k=="expense"?{category:args.p_category,amount:a,note:n,paid_from:args.p_paid_from}:k=="advance"?{staff:args.p_staff,amount:a,note:n}:{kind:k,amount:a,note:n},rid=crypto.randomUUID?crypto.randomUUID():null,at=new Date().toISOString();
const queue=async()=>{await SalonOffline.enqueueOp({request_id:rid,user_id:me.id,kind,args:oa,created_at:at});toast("اتحفظت على الجهاز — هتتسجل لما النت يرجع");await cxLoad()};
if(rid&&posOfflineNow())return await queue();
let{error}=rid?await sb.rpc("cashier_offline_op",{p_request_id:rid,p_kind:kind,p_args:oa,p_at:at}):{error:{code:"PGRST202"}};
if(error&&rid&&/fetch|network|load failed/i.test(error.message||""))return await queue();
if(error&&(error.code=="PGRST202"||/cashier_offline_op/.test(error.message||"")))({error}=await sb.rpc(fn,args));
if(error)return toast(/Could not find the function/i.test(error.message||"")?"شغّل ملف cashier_ops.sql في Supabase الأول":error.message);toast("تم التسجيل ✓");cxLoad()}finally{C.cxBusy=0}}

function chNm(){const o=$("cnm");if(!o)return;if(o.innerHTML)return o.innerHTML="";o.innerHTML=`<div class="box" style="margin-top:8px"><input id="cnn" placeholder="اسم العميل" oninput="chNmQ()"><div id="cnr"></div><button class="btn s" onclick="chNmNew()">تسجيل باسم جديد وإكمال</button></div>`;$("cnn").focus()}
async function chNmQ(){const n=($("cnn")?.value||"").trim(),o=$("cnr");if(!o)return;if(n.length<2){o.innerHTML="";return}
const{data}=await sb.from("customers").select("id,name,phone,points,visits").is("phone",null).ilike("name","%"+n.replace(/[%_,()]/g," ")+"%").limit(6);
window._cnm=data||[];o.innerHTML=(data||[]).map((c,i)=>`<button class="btn s g" onclick="chCust(window._cnm[${i}])">${esc(c.name)} · ${c.points} نقطة</button>`).join("")}
async function chNmNew(){const n=($("cnn")?.value||"").trim();if(n.length<2)return toast("اكتب اسم العميل");
const{data:id,error}=await sb.rpc("add_customer",{p_name:n,p_phone:null});if(error)return toast(error.message);
const{data}=await sb.from("customers").select("id,name,phone,points,visits").eq("id",id).maybeSingle();if(!data)return toast("اتسجل بس مقدرتش أجيبه");okFlash("تم تسجيل العميل",n);chCust(data)}


// ---- الباقات في الكاشير: الخصم بيتحسب على السيرفر من تذكرة الحجز؛ هنا للعرض وتطبيق/إلغاء باقة على التذكرة ----
async function posBnLoad(){const P=C.P;await posClaimLoad();try{await BN.load(sb)}catch(e){}if(!P||!P.appt){if(P){const w=P.wbn&&BN.get(P.wbn);P.bn=w?{id:w.id,name:w.name,price:+w.price,service_ids:BN.ids(w),slots:(BN.slots(w)).map(s=>({group:s.group,option_ids:(s.options||[]).map(o=>o.id)}))}:null;P.bnOn=false;if(P.bn)posBnOn();await posPromoLoad()}return}
  try{await BN.load(sb);const{data}=await sb.rpc("ticket_bundle",{p_id:P.appt});P.bn=data||null}catch(e){P.bn=null}
  await posPromoLoad();posBnOn()}
// خصم الباقة المعروض (نفس معادلة السيرفر): الخدمات الثابتة + سعر الخيار الأساسي لكل خانة − سعر الباقة (ثابت حتى لو العميل غيّر الخيار)
function posBdS(P){const p=P.bn;if(!p)return 0;const pr=i=>(P.sv.find(x=>x.id==i)||{price:0}).price,b=BN.get(p.id);
if(b){if(!BN.ok(b,P.s))return 0;let t=BN.ids(b).reduce((a,i)=>a+pr(i),0);BN.slots(b).forEach(sl=>{const o=BN.baseOpt(sl);if(o)t+=pr(o.id)});return Math.max(t-(+b.price),0)}
if(!(p.service_ids||[]).length||(p.slots||[]).length||!p.service_ids.every(i=>P.s.includes(i)))return 0;return Math.max(p.service_ids.reduce((a,i)=>a+pr(i),0)-p.price,0)}
function posBnOn(){const P=C.P,b=P.bn;P.bnOn=!!(b&&((b.service_ids||[]).length||(b.slots||[]).length)&&(b.service_ids||[]).every(i=>P.s.includes(i))&&(b.slots||[]).every(s=>(s.option_ids||[]).some(i=>P.s.includes(i))))}
function posBn(P){
  const cand=(BN.L||[]).filter(b=>(!P.bn||b.id!=P.bn.id)&&BN.ok(b,P.s));
  return(P.bn?`<div class="m" style="margin:6px 0">${P.bnOn?"🎁 باقة «"+esc(P.bn.name)+"» مطبّقة (مفيش خصم يدوي معاها)":"باقة «"+esc(P.bn.name)+"» على التذكرة بس خدماتها مش كلها في الفاتورة"} <button class="btn s g" onclick="posBnSet(null)">إلغاء الباقة</button></div>`:"")
   +cand.map(b=>`<button class="btn s g" style="margin:4px 0;width:100%" onclick="posBnSet(${b.id})">🎁 طبّق باقة ${esc(b.name)} · وفّر ${fm(b.saving)}</button>`).join("")}
async function posBnSet(id){const P=C.P;if(!P)return;if(!P.appt){P.wbn=id;await posBnLoad();return drawPos()}const{error}=await sb.rpc("set_ticket_bundle",{p_id:P.appt,p_bundle:id});if(error)return toast(error.message);await posBnLoad();drawPos()}


// ---- الدفع الإلكتروني: فودافون كاش / إنستا باي (بتتسجّل كمحفظة + قناة + رقم العملية) ----
const EPCH=[["vodafone_cash","فودافون كاش"],["instapay","إنستا باي"],["other_wallet","محفظة تانية"]];

async function posClaimLoad(){const P=C.P;if(!P||!P.appt){if(P){P.claim=null;P.handle=""}return}try{const{data}=await sb.rpc("pay_claim_for",{p_appt:P.appt});P.claim=data||null}catch(e){P.claim=null}try{const{data:h}=await sb.rpc("pay_handle_for",{p_appt:P.appt});P.handle=h||""}catch(e){P.handle=""}}
function posClaim(P){const c=P.claim;if(!c)return"";return`<div class="box" style="margin:8px 0;border-color:var(--gold)"><b>📲 الزبون بلّغ إنه حوّل ${c.channel=="instapay"?"إنستا باي":"فودافون كاش"}</b><div class="m">رقم العملية: <b dir="ltr">${esc(c.ref)}</b> · المبلغ: <b>${fm(c.amount)}</b><br>اتأكد من رسالة الفلوس على موبايل المحل قبل ما تقفل. لو مش وصلت اضغط رفض.</div>${posProofInfo(c)}<div class="row" style="margin-top:6px"><button class="btn s" onclick="posClaimUse()">استخدم الرقم ده</button><button class="btn s g" onclick="posClaimRej()">رفض</button></div></div>`}
// نتيجة تحقق السيستم من صورة التحويل (لو الزبون رفق صورة)
function posProofInfo(c){if(!c.verdict)return"";const k=c.checks||{},o=c.ocr||{},L=[["receipt","إيصال ناجح"],["amount","المبلغ مطابق"+(o.amount!=null?" ("+fm(o.amount)+")":"")],["to",(c.channel=="instapay"?"العنوان المحوَّل له هو عنوان المحل":"الرقم المحوَّل له هو رقم المحل")+((c.channel=="instapay"?o.to_address:o.to_number)?" ("+esc(c.channel=="instapay"?(o.to_address||""):(o.to_number||""))+")":"")],["time","الوقت حديث"+(o.datetime?" ("+esc(String(o.datetime).replace("T"," ").slice(0,16))+")":"")]];
  return `<div style="margin:6px 0;padding:6px 8px;border-radius:10px;background:${c.verdict=="ok"?"rgba(46,160,67,.12)":"rgba(230,126,34,.14)"}"><b>${c.verdict=="ok"?"✅ بيانات الإيصال مطابقة":"⚠️ راجع بنفسك: فيه بيانات مش مطابقة"}</b>${L.map(x=>`<div class="m">${k[x[0]]?"✔":"✖"} ${x[1]}</div>`).join("")}${c.proof?`<button class="btn s g" style="margin-top:4px" onclick="posProofView('${esc(c.proof)}')">عرض صورة التحويل</button>`:""}<div class="m">السيستم قرا الصورة بس، مش بيتأكد من وصول الفلوس: شوف رسالة موبايل المحل.</div></div>`}
async function posProofView(path){const{data,error}=await sb.storage.from("pay-proofs").createSignedUrl(path,300);if(error||!data)return toast("ماقدرتش أفتح الصورة");dsOpen("صورة التحويل",`<img src="${data.signedUrl}" alt="صورة التحويل" style="width:100%;border-radius:12px;display:block">`)}
function posClaimUse(){const P=C.P;if(!P||!P.claim)return;P.pay="wallet";P.ch=P.claim.channel=="instapay"?"instapay":"vodafone_cash";P.ref=P.claim.ref;drawPos()}
async function posClaimRej(){const P=C.P;if(!P||!P.claim)return;if(!await askConfirm("رفض طلب التحويل ده؟"))return;const{error}=await sb.rpc("reject_pay_claim",{p_id:P.claim.id});if(error)return toast(error.message);P.claim=null;drawPos()}
// الزبون ساب رقمه/عنوانه لطلب تحصيل إنستا باي (من غير سكرين)
function posCollect(P){const h=P.handle;if(!h)return"";return`<div class="box" style="margin:8px 0;border-color:var(--gold)"><b>🏦 الزبون طالب تحصيل إنستا باي</b><div class="m">المبلغ: <b>${fm(P.req)}</b> · على: <b dir="ltr">${esc(h)}</b> <button class="btn s g" onclick="posCopyHandle()">نسخ</button><br>افتح إنستاباي → تحصيل (Collect) → الصق الرقم → اكتب ${fm(P.req)} → ابعت. الزبون بيأكد برقمه السري.</div><div class="row" style="margin-top:6px"><button class="btn s" onclick="posCollectUse()">تم — سجّل إنستا باي</button></div></div>`}
function posCopyHandle(){const h=(C.P||{}).handle||"";if(!h)return toast("مفيش رقم");try{navigator.clipboard.writeText(String(h)).then(()=>toast("اتنسخ ✓"))}catch(e){}}
function posCollectUse(){const P=C.P;if(!P)return;P.pay="wallet";P.ch="instapay";drawPos()}
// ===== كود الدفع =====
// إنستاباي: كود كل مستخدم فيه عنوانه (IPA) بس — العميل بيصوّره، تطبيق إنستا باي بيفتح صفحة التحويل بالعنوان جاهز، والعميل بيكتب المبلغ ويأكد بالـ PIN بتاعه.
// فودافون كاش: مفيش كود استقبال على حساب شخصي، فبنعرض كود فيه الرقم نص عادي — العميل يمسحه ياخد الرقم ويكتبه في التطبيق — ومعاه المبلغ.
function posQrInfo(P){const ipa=P.ch=="instapay"?String(C.cfg.instapay_address||"").trim():"",vc=P.ch=="vodafone_cash"?String(C.cfg.vodafone_cash_number||"").trim():"";return{ipa,vc,val:ipa||vc}}
function posQr(P){if(P.pay!="wallet"||!P.ch||P.ch=="other_wallet")return"";const q=posQrInfo(P);if(!q.val)return"";
  const nm=q.ipa?"إنستا باي":"فودافون كاش";
  return `<div style="text-align:center;border-top:1px dashed var(--line);margin-top:8px;padding-top:10px">
   <div class="m">${nm} · المطلوب من العميل بالظبط</div>
   <div style="font:800 42px/1.4 system-ui,sans-serif;color:var(--ink);margin:2px 0 8px;letter-spacing:1px">${fm(P.req)}</div>
   <div id="pos_qr" style="display:inline-block;background:#fff;padding:10px;border-radius:14px;margin:6px 0;line-height:0"></div>
   ${q.vc?`<div class="m" style="margin-top:0">امسح الكود بالموبايل تطلعلك الرقم جاهز</div>`:""}
   <div style="direction:ltr;font:700 20px/1.4 system-ui,sans-serif;letter-spacing:.5px">${esc(q.val)}</div>
   <div class="chips" style="justify-content:center;margin-top:8px"><button class="btn s g" onclick="epCopy()">نسخ ${q.ipa?"العنوان":"الرقم"}</button><button class="btn s g" onclick="posAmtCopy()">نسخ المبلغ</button></div>
   <div class="m" style="margin-top:8px">${q.ipa?`العميل يصوّر الكود بكاميرا الموبايل، تطبيق إنستا باي بيفتح على صفحة التحويل والعنوان جاهز، يكتب المبلغ ويؤكد بالـ PIN بتاعه. لو الكود مش فتح المحفظة عنده، يكتب العنوان اللي فوق في خانة العنوان اللحظي (IPA) في التطبيق.`:`الكود اللي فوق فيه رقم المحفظة بس، مفيش تحويل مباشر منه. العميل يصوّره بكاميرا الموبايل فيطلعله الرقم، يكتبه في تطبيق أنا فودافون أو يطلب *9# ويحوّل المبلغ. فودافون كاش مفيهاش كود استقبال على حساب شخصي، الكود عند التجار بس.`}</div>
  </div>`}

function posQrDraw(){const el=document.getElementById("pos_qr");if(!el||!C.P)return;const q=posQrInfo(C.P);if(!q.val)return;
  if(typeof QRCode=="undefined"){el.innerHTML='<div style="font:600 13px system-ui;color:#b91c1c;padding:8px">الكود مش بيظهر — اتأكد من النت</div>';return}
  el.innerHTML="";try{new QRCode(el,{text:q.val,width:200,height:200,correctLevel:QRCode.CorrectLevel.M})}catch(e){el.innerHTML=""}}

async function posAmtCopy(){const v=String(Math.round(+((C.P||{}).req)||0));try{await navigator.clipboard.writeText(v);toast("اتنسخ ✓")}catch(e){await askInput("انسخ:",v)}}

function posEp(P){if(P.pay!="wallet")return posClaim(P);
  const info=P.ch=="vodafone_cash"?C.cfg.vodafone_cash_number:P.ch=="instapay"?C.cfg.instapay_address:"",need=P.ch=="vodafone_cash"||P.ch=="instapay";
  return posClaim(P)+posCollect(P)+`<div class="box" style="margin:8px 0"><div class="chips">${EPCH.map(x=>`<button class="chip ${P.ch==x[0]?"sel":""}" onclick="C.P.ch='${x[0]}';C.P.ref='';drawPos()">${x[1]}</button>`).join("")}</div>${!P.ch?`<div class="m">اختار القناة اللي العميل هيدفع بيها</div>`:""}
${need?`<div class="m" style="margin-top:6px">${info?posQr(P):`ضيف ${P.ch=="vodafone_cash"?"رقم فودافون كاش":"عنوان إنستا باي"} من الإعدادات ← الكاشير`}</div><input id="ep_r" placeholder="رقم العملية من رسالة التأكيد (مطلوب)" value="${esc(P.ref||"")}" oninput="C.P.ref=this.value" style="margin-top:6px"><div class="m">اتأكد إن الرسالة وصلت على موبايل المحل وإن المبلغ مطابق قبل ما تقفل الفاتورة.</div>`:""}</div>`}

async function epCopy(){const P=C.P,v=P.ch=="vodafone_cash"?C.cfg.vodafone_cash_number:C.cfg.instapay_address;try{navigator.clipboard.writeText(String(v||"")).then(async ()=>toast("اتنسخ ✓"))}catch(e){await askInput("انسخ:",v)}}

// تحقق قبل الدفع: القناة مختارة، رقم العملية مكتوب ومش مستخدم قبل كده
async function epCheck(P){if(!P.ch)return"اختار قناة الدفع (فودافون كاش / إنستا باي / محفظة تانية)";
  if(P.ch=="other_wallet")return"";const r=(P.ref||"").trim();if(r.length<4)return"اكتب رقم العملية من رسالة التأكيد";
  const{data,error}=await sb.rpc("epay_ref_used",{p_channel:P.ch,p_ref:r});
  if(error)return/epay_ref_used|PGRST202|42883/.test(error.code+" "+error.message)?"شغّل patch_epay_channels.sql في Supabase الأول":error.message;
  return data?"رقم العملية ده اتسجّل قبل كده على فاتورة تانية":""}

// الباقات كأزرار في الكاشير: الضغط بيضيف خدماتها ويطبّق سعر الباقة، والضغط تاني بيشيلها
function posBnTiles(P){if(!BN.L||!BN.L.length)return"";
  return BN.L.map(b=>{const on=!!(P.bn&&P.bn.id==b.id&&P.bnOn);return`<button class="chip ${on?"sel":""}" onclick="P_bn(${b.id})"><b>🎁 ${esc(b.name)}</b><span class="m">${BN.slots(b).length?"من ":""}${fm(b.price)}</span></button>`}).join("")}
async function P_bn(id){const P=C.P,b=BN.get(id);if(!P||!b)return;const ids=BN.ids(b);
  if(ids.some(i=>!P.sv.some(x=>x.id==i))||BN.slots(b).some(s=>!(s.options||[]).some(o=>P.sv.some(x=>x.id==o.id))))return toast("الباقة فيها خدمة مش متاحة دلوقتي");
  const on=!!(P.bn&&P.bn.id==id&&P.bnOn);
  if(on){const al=BN.all(b);P.s=P.s.filter(x=>!al.includes(x));al.forEach(i=>delete P.sa[i])}else P.s=BN.fill(b,P.s);
  await chSaveNow();
  if(P.appt){const{error}=await sb.rpc("set_ticket_bundle",{p_id:P.appt,p_bundle:on?null:id});if(error)toast(error.message)}
  else P.wbn=on?null:id;
  await posBnLoad();drawPos()}


/* ===== ديون الزبائن (دفع جزئي) ===== */
function posDebtBox(P){const L=P.dbt||[];if(!L.length)return"";const t=L.reduce((a,x)=>a+(+x.remaining),0);return`<div class="box" style="margin:8px 0;border:1px solid var(--red)"><b style="color:var(--red)">⚠️ عليه دين ${fm(t)}</b><div class="m">${L.map(x=>"فاتورة #"+x.no+" · "+fm(x.remaining)).join(" — ")}</div><button class="btn s" style="margin-top:6px" onclick="dbOpen(${P.cid})">سدّد دلوقتي</button></div>`}
async function dbOpen(cid){const{data,error}=await sb.rpc("debts_list",{p_customer:cid?+cid:null});if(error)return toast(/Could not find the function/i.test(error.message||"")?"شغّل patch_partial_pay.sql في Supabase الأول":error.message);
C.DB=data||[];C.dbF=cid||null;dbDraw()}
function dbRows(q){const L=C.DB||[],n=String(q||"").trim().toLowerCase(),F=n?L.filter(x=>(x.name||"").toLowerCase().includes(n)||(x.phone||"").includes(n)):L;
return F.length?F.map(x=>`<div class="box" style="margin-bottom:8px"><div style="display:flex;justify-content:space-between;gap:8px"><div><b>${esc(x.name)}</b>${x.phone?` · <span dir="ltr">${esc(x.phone)}</span>`:""}<div class="m">فاتورة #${x.no} · ${new Date(x.created_at).toLocaleDateString("ar-EG")}${x.barber?" · "+esc(x.barber):""}</div><div class="m">الدين الأصلي ${fm(x.unpaid)}${+x.collected>0?" · اتسدد "+fm(x.collected):""}</div></div><b style="color:var(--red)">${fm(x.remaining)}</b></div><div class="chips" style="align-items:center;margin-top:6px"><input id="db_a${x.invoice_id}" type="number" inputmode="decimal" min="0" value="${+x.remaining}" style="flex:1;margin:0"><select id="db_m${x.invoice_id}" style="margin:0;width:auto"><option value="cash">كاش</option><option value="card">كارت</option><option value="wallet">محفظة</option></select><button class="btn s" onclick="dbPay(${x.invoice_id})">سدّد</button></div></div>`).join(""):`<p class="m">مفيش ديون ${n?"بالبحث ده":"مفتوحة"} ✓</p>`}
function dbDraw(){const tot=(C.DB||[]).reduce((a,x)=>a+(+x.remaining),0);dsOpen("ديون الزبائن · "+fm(tot),`<input id="db_q" placeholder="ابحث بالاسم أو الموبايل" oninput="$('db_l').innerHTML=dbRows(this.value)" style="margin-bottom:8px"><div id="db_l">${dbRows("")}</div>`)}
async function dbPay(id){if(C.dbBusy)return;const a=+($("db_a"+id)?.value||0),m=$("db_m"+id)?.value||"cash",x=(C.DB||[]).find(r=>r.invoice_id==id);if(!x)return;if(!(a>0))return toast("اكتب مبلغ السداد");if(a>+x.remaining+0.004)return toast("المبلغ أكبر من المتبقي ("+fm(x.remaining)+")");
if(!await askConfirm("تسجيل سداد "+fm(a)+" من "+x.name+(a<+x.remaining?" (الباقي بعده "+fm(+x.remaining-a)+")":" (سداد كامل)")+"؟"))return;C.dbBusy=1;
try{const{error}=await sb.rpc("debt_collect",{p_invoice:id,p_amount:a,p_method:m});if(error)return toast(error.message);toast("اتسجل السداد ✓ ودخل الدرج النهارده");
if(C.P&&C.P.cid){const r=await sb.rpc("debts_list",{p_customer:+C.P.cid});C.P.dbt=r.data||[]}
await dbOpen(C.dbF);if(C.P&&C.P.chair)drawPos()}finally{C.dbBusy=0}}

async function offDiscard(id){if(!await askConfirm("تمسح الفاتورة الأوفلاين دي من الجهاز؟ مش هتتسجّل في السيستم أبدًا.",{danger:true,ok:"مسح"}))return;await SalonOffline.remove(id);go("pos")}
async function offDiscardOp(id){if(!await askConfirm("تمسح العملية الأوفلاين دي من الجهاز؟ مش هتتسجّل في السيستم أبدًا.",{danger:true,ok:"مسح"}))return;await SalonOffline.removeOp(id);cxLoad()}

// الباقة (وعرض VIP اللي عليها) مش بيتجمّعوا مع خصم يدوي — السيرفر بيرفض، وهنا بنمنعه من الأول
function posNoManualDisc(){const P=C.P;return !!(P&&P.bnOn&&P.bn)}
const pickDisc0=typeof pickDisc=="function"?pickDisc:null;
if(pickDisc0)pickDisc=function(x){if(posNoManualDisc())return toast("الباقة مش بتتجمّع مع خصم يدوي — سيب الخصم صفر");return pickDisc0.apply(this,arguments)};
const pickFix0=typeof pickFix=="function"?pickFix:null;
if(pickFix0)pickFix=function(x){if(posNoManualDisc())return toast("الباقة مش بتتجمّع مع خصم يدوي — سيب الخصم صفر");return pickFix0.apply(this,arguments)};
