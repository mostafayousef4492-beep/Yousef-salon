/* ui/bundles-ui.js — الباقات في شاشات الحجز (تطبيق العميل، /book، التابلت)
   الحالة المشتركة: b = {s:[ids الخدمات], bd: id الباقة المختارة أو null}. لو الباقة اتقفلت أو الجدول مش موجود، القايمة بتبقى فاضية والحجز عادي. */
const BN={L:[]};

BN.SV=[];
BN.load=async function(client){try{const{data,error}=await client.rpc("bundles_list");BN.L=!error&&Array.isArray(data)?data:[]}catch(e){BN.L=[]}
  try{const{data}=await client.from("services").select("id,name,price,group_name,active").eq("active",true);BN.SV=data||[]}catch(e){BN.SV=[]}};
BN.get=id=>BN.L.find(x=>x.id==id);
BN.ids=bd=>(bd.services||[]).map(x=>x.id);                 // الخدمات الثابتة
BN.slots=bd=>bd.slots||[];                                 // خانات الاختيار [{group, options:[{id,name,price}]}]
BN.optIds=bd=>BN.slots(bd).flatMap(s=>(s.options||[]).map(o=>o.id));
BN.all=bd=>[...BN.ids(bd),...BN.optIds(bd)];
// الباقة مكتملة على قايمة خدمات: كل الثابتة + اختيار واحد على الأقل من كل خانة
BN.pr=id=>{const s=BN.SV.find(x=>x.id==id);if(s)return+s.price;for(const bd of BN.L){const f=(bd.services||[]).find(x=>x.id==id);if(f)return+f.price}return null};
// تبديل جوه الباقة: خدمة ثابتة ناقصة + خدمة تانية بنفس السعر بالظبط مش من الباقة ولا من خاناتها = بديل لها (نفس ترتيب السيرفر bundle_eff)
BN.swaps=(bd,sel)=>{const fx=BN.ids(bd),so=BN.optIds(bd),gr=BN.slots(bd).map(s=>s.group),used=new Set(),out={};
  const ext=sel.filter(i=>!fx.includes(i)&&!so.includes(i)).map(i=>BN.SV.find(s=>s.id==i)).filter(s=>s&&!(s.group_name&&gr.includes(s.group_name))).sort((a,b)=>a.id-b.id);
  fx.filter(i=>!sel.includes(i)).sort((a,b)=>a-b).forEach(n=>{const p=BN.pr(n),e=ext.find(s=>!used.has(s.id)&&+s.price===p);if(e){used.add(e.id);out[n]=e.id}});return out};
BN.swapOpts=(bd,sel,n)=>{const p=BN.pr(n),gr=BN.slots(bd).map(s=>s.group),al=BN.all(bd);
  return p==null?[]:BN.SV.filter(s=>s.id!=n&&+s.price===p&&!al.includes(s.id)&&!sel.includes(s.id)&&!(s.group_name&&gr.includes(s.group_name)))};
BN.swapTo=function(n,v){const b=BN.cur;if(!b||!b.bd||!v)return;const bd=BN.get(b.bd);if(!bd)return;const cur=BN.swaps(bd,b.s)[n]||n,nw=+v;
  let s=b.s.filter(x=>x!=cur);
  if(nw==n){if(!s.includes(n))s.push(n)}else if(!s.includes(nw))s=SG.tog(s,nw,BN.SV);
  b.s=s;BN.sync(b);if(BN.rd&&typeof window[BN.rd]=="function")window[BN.rd]()};
BN.ok=(bd,sel)=>{const sw=BN.swaps(bd,sel);return BN.ids(bd).every(i=>sel.includes(i)||sw[i])&&BN.slots(bd).every(s=>(s.options||[]).some(o=>sel.includes(o.id)))};
// الاختيار الافتراضي لكل خانة = أرخص خيار (اللي الخصم محسوب عليه)
BN.baseOpt=s=>(s.options||[]).find(o=>o.id==s.base)||(s.options||[])[0]||null;   // الخيار اللي الباقة اتسعّرت عليه
BN.defOpt=s=>(BN.baseOpt(s)||{}).id;
// بيضيف خدمات الباقة (الثابتة + خيار لكل خانة لو مفيش) على قايمة sel
BN.fill=(bd,sel)=>{const o=[...new Set([...sel,...BN.ids(bd)])];BN.slots(bd).forEach(s=>{if(!(s.options||[]).some(x=>o.includes(x.id))&&BN.defOpt(s))o.push(BN.defOpt(s))});return o};
// بيشيل خدمات الباقة (الثابتة + أي خيار من خاناتها) من قايمة sel
BN.strip=(bd,sel)=>{const sw=Object.values(BN.swaps(bd,sel));return sel.filter(x=>!BN.all(bd).includes(x)&&!sw.includes(x))};
BN.names=bd=>[...(bd.services||[]).map(s=>esc(s.name)),...BN.slots(bd).map(s=>esc(s.group)+" (اختيار)")].join(" + ");

// اختيار/إلغاء باقة: بتنوّر خدماتها (بتتضاف لـ b.s) وبتشيل خدمات الباقة اللي قبلها
BN.pick=function(b,id){
  const old=b.bd&&BN.get(b.bd);
  if(b.bd==id){b.s=BN.strip(old,b.s);b.bd=null;return}
  if(old)b.s=BN.strip(old,b.s);
  const nw=BN.get(id);if(!nw)return;
  b.s=BN.fill(nw,b.s);b.bd=id};

// بعد أي تعديل في الخدمات: لو خدمات الباقة ما بقتش كلها موجودة، الباقة بتتشال (الخدمات الباقية بتتحسب بسعرها)
BN.sync=function(b){if(!b.bd)return;const bd=BN.get(b.bd);if(!bd||!BN.ok(bd,b.s))b.bd=null};

BN.calc=function(b,SV){const sv=SV.filter(x=>b.s.includes(x.id)),full=sv.reduce((a,x)=>a+(+x.price||0),0),bd=b.bd&&BN.get(b.bd),saving=bd?+bd.saving||0:0;
  return{full,saving,total:Math.max(full-saving,0),dur:sv.reduce((a,x)=>a+(+x.duration_min||0),0),bd}};

BN.star=(b,id)=>b.bd&&BN.get(b.bd)&&(BN.all(BN.get(b.bd)).includes(id)||Object.values(BN.swaps(BN.get(b.bd),b.s)).includes(id))?"★ ":"";

// كروت الباقات (fn = اسم دالة الاختيار في الصفحة) + ملخص الحساب لما تكون باقة مختارة
// باقة العريس بس: «من» على السعر الحالي + سعر قديم ثابت 1300 (الباقي زي ما هو)
const BN_GROOM=x=>x.id===2||String(x.name||"").trim()==="باقة العريس";
BN.html=function(b,fn,fm,L,sub){
  const list=L||BN.L;if(!list.length)return"";
  const sel="border-color:var(--gold,#c9a24a);box-shadow:0 0 0 2px var(--gold,#c9a24a) inset;";
  return`<h2>الباقات <span class="m">${sub||"(أوفر من الخدمات لوحدها)"}</span></h2>`+list.map(x=>{const g=BN_GROOM(x),old=g?1300:x.full,from=(BN.slots(x).length||g)?"من ":"";return `<button class="row" style="cursor:pointer;width:100%;text-align:right;${b.bd==x.id?sel:""}" onclick="${fn}(${x.id})"><div><b>${esc(x.name)}</b><div class="m">${BN.names(x)}</div>${x.description?`<div class="m">${esc(x.description)}</div>`:""}</div><div style="text-align:left;white-space:nowrap"><s class="m">${BN.slots(x).length?"من ":""}${fm(old)}</s><br><b>${from}${fm(x.price)}</b><br><span class="tag">وفّر ${fm(old-x.price)}</span></div></button>`}).join("")};

BN.swapHtml=function(b,bd){const sw=BN.swaps(bd,b.s),nm=id=>{const s=BN.SV.find(x=>x.id==id);return s?s.name:""};
  const rows=(bd.services||[]).map(f=>{const o=BN.swapOpts(bd,b.s,f.id),cur=sw[f.id];if(!o.length&&!cur)return"";
    return`<div class="m" style="padding-top:4px">${cur?`${esc(f.name)} ← بدلتها بـ <b>${esc(nm(cur))}</b>`:esc(f.name)} <select aria-label="بدّل ${esc(f.name)}" onchange="BN.swapTo(${f.id},this.value)" style="width:auto;display:inline-block"><option value="">بدّل بنفس السعر…</option>${cur?`<option value="${f.id}">رجّع «${esc(f.name)}»</option>`:""}${o.map(s=>`<option value="${s.id}">${esc(s.name)}</option>`).join("")}</select></div>`}).join("");
  return rows?`<div style="margin-top:6px"><div class="m"><b>تبديل جوه الباقة</b> (بنفس السعر بالظبط، والباقة بتفضل بسعرها)</div>${rows}</div>`:""};
BN.summary=function(b,SV,fm,rd){const c=BN.calc(b,SV);if(!c.bd)return"";BN.cur=b;BN.rd=rd||null;
  const gx=BN_GROOM(c.bd)?Math.max(0,1300-(+c.bd.full||0)):0;   // باقة العريس: نفس السعر القديم (١٣٠٠) اللي على الكارت
  return`<div class="box" style="margin:10px 0;border-color:var(--gold,#c9a24a)"><b>🎁 ${esc(c.bd.name)}</b>
${BN.slots(c.bd).map(s=>{const o=(s.options||[]).find(x=>b.s.includes(x.id)),base=BN.baseOpt(s),d=o&&base?+o.price-+base.price:0;return`<div class="m" style="padding-top:4px">${esc(s.group)}: <b>${o?esc(o.name):"اختار نوع من الخدمات تحت"}</b>${d>0?` · زيادة ${fm(d)} عن «${esc(base.name)}»`:d<0?` · أرخص ${fm(-d)} من «${esc(base.name)}»`:""}</div>`}).join("")}
${BN.swapHtml(b,c.bd)}<div style="display:flex;justify-content:space-between;padding-top:6px"><span>الخدمات دي كلها لوحدها</span><span>${fm(c.full+gx)}</span></div>
<div style="display:flex;justify-content:space-between"><span>خصم الباقة</span><b style="color:var(--ok,#2ea66b)">− ${fm(c.saving+gx)}</b></div>
<div style="display:flex;justify-content:space-between;border-top:1px solid var(--line,#2a2f3a);margin-top:6px;padding-top:6px"><b>الإجمالي بعد الباقة</b><b>${fm(c.total)}</b></div></div>`};

// بعد ما التذكرة تتحجز: نربط الباقة بيها (السيرفر بيتأكد إن الخدمات مطابقة). phone للزائر من غير حساب.
BN.attach=async function(client,b,ticketId,phone){if(!b.bd||!ticketId)return true;
  try{const{error}=await client.rpc("set_ticket_bundle",{p_id:ticketId,p_bundle:b.bd,p_phone:phone||null});return!error}catch(e){return false}};

/* ===== خيارات الخدمة (SG): خدمة ليها اختيارات كل واحد بسعره (مثلًا قص الشعر: كلاسيك / تدريج)
   كل اختيار خدمة حقيقية في جدول services ليها group_name (اسم المجموعة) و option_label (اسم الاختيار)؛
   باقي النظام (الحجز، الكاشير، الفواتير، التقارير) بيشوف الاختيار كخدمة عادية. العميل بيختار اختيار واحد بس من المجموعة. */
const SG={};
// اختيار/إلغاء خدمة: لو من مجموعة، بيشيل أي اختيار تاني من نفس المجموعة
SG.tog=function(sel,id,SV){if(sel.includes(id))return sel.filter(x=>x!=id);
  const s=SV.find(x=>x.id==id),g=s&&s.group_name;
  return[...(g?sel.filter(x=>{const o=SV.find(y=>y.id==x);return!(o&&o.group_name==g)}):sel),id]};
// item(x,isSel,short): بيرجّع زرار الخدمة؛ short=true للاختيارات جوه المجموعة (اسم الاختيار بس)
SG.secOrder=["الشعر","الدقن","الصبغات","التصفيف","العناية","إضافات"];SG.secIcon={"الشعر":"✂️","الدقن":"🧔","الصبغات":"🎨","التصفيف":"💇","العناية":"🧖","إضافات":"➕"};
SG.render=function(SV,sel,item){const seen={},out=[];let loose=[];
  const rk=c=>{const i=SG.secOrder.indexOf(c);return i<0?99:i};
  const cats=[...new Set(SV.map(x=>x.category||""))];
  if(cats.length>1){SV=SV.map((x,i)=>[x,i]).sort((a,b)=>rk(a[0].category)-rk(b[0].category)||String(a[0].category||"").localeCompare(String(b[0].category||""),"ar")||a[1]-b[1]).map(a=>a[0])}
  let lastC=null;
  const flush=()=>{if(loose.length){out.push(`<div class="chips">${loose.join("")}</div>`);loose=[]}};
  SV.forEach(x=>{const g=x.group_name;
    if(cats.length>1&&x.category&&x.category!==lastC&&!(g&&seen[g])){lastC=x.category;flush();out.push(`<div class="m" style="margin:12px 0 4px;width:100%"><b>${SG.secIcon[x.category]||""} ${esc(x.category)}</b></div>`)}
    if(!g){loose.push(item(x,sel.includes(x.id),false));return}
    if(seen[g])return;seen[g]=1;flush();
    const opts=SV.filter(y=>y.group_name==g),pick=opts.some(y=>sel.includes(y.id));
    out.push(`<div style="border:1px solid ${pick?"var(--gold,#c9a24a)":"var(--line,#2a2f3a)"};border-radius:14px;padding:10px;margin:8px 0;width:100%;box-sizing:border-box"><div style="margin-bottom:8px"><b>${esc(g)}</b> <span class="m">(اختار واحد)</span></div><div class="chips">${opts.map(y=>item(y,sel.includes(y.id),true)).join("")}</div></div>`)});
  flush();return out.join("")};
SG.label=x=>x.option_label||x.name;
// قائمة الخدمات كصفوف كبيرة (نفس تقسيم SG.render) — مستخدمة في شاشة الحجز وتطبيق العميل
SG.list=function(SV,sel,cur){sel=sel||[];const out=[],seen={};let lastC=null;
  const rk=c=>{const i=SG.secOrder.indexOf(c);return i<0?99:i};
  const cats=[...new Set(SV.map(x=>x.category||""))];
  const L=cats.length>1?SV.map((x,i)=>[x,i]).sort((a,b)=>rk(a[0].category)-rk(b[0].category)||String(a[0].category||"").localeCompare(String(b[0].category||""),"ar")||a[1]-b[1]).map(a=>a[0]):SV;
  const row=x=>{const on=sel.includes(x.id);return `<button type="button" class="svl-row${on?" sel":""}" onclick="tgS(${x.id})" aria-pressed="${on?"true":"false"}"><span class="svl-n">${esc(SG.label(x))}</span><span class="svl-p">${num(x.price)}<i>${esc(cur||"")}</i><span class="svl-t">✓</span></span></button>`};
  L.forEach(x=>{const g=x.group_name;
    if(cats.length>1&&x.category&&x.category!==lastC&&!(g&&seen[g])){lastC=x.category;out.push(`<div class="svl-sec"><span class="svl-ico">${SG.secIcon[x.category]||""}</span>${esc(x.category)}</div>`)}
    if(!g){out.push(row(x));return}
    if(seen[g])return;seen[g]=1;
    const opts=L.filter(y=>y.group_name==g),pick=opts.some(y=>sel.includes(y.id));
    out.push(`<div class="svl-grp${pick?" on":""}"><div class="svl-gh"><b>${esc(g)}</b><span>اختار واحد</span></div>${opts.map(row).join("")}</div>`)});
  return `<div class="svl">${out.join("")}</div>`};
SG.sec=function(name,icon,col,inner){return `<section aria-label="${esc(name||"")}" style="border:1px solid ${col}2e;border-inline-start:3px solid ${col};border-radius:14px;background:${col}0f;padding:3px 7px 7px"><div style="display:flex;align-items:center;gap:6px;padding:1px 1px 5px"><span style="display:inline-flex;align-items:center;justify-content:center;width:20px;height:20px;border-radius:7px;background:${col}26;font-size:11px;line-height:1">${icon||"•"}</span><b style="font-size:12.5px;font-weight:800;color:${col}">${esc(name||"خدمات")}</b><span style="flex:1;height:1px;background:${col}33"></span></div><div style="display:grid;grid-template-columns:1fr 1fr;gap:5px">${inner}</div></section>`};
SG.tile=function(x,on,cur,lbl){return `<button type="button" onclick="tgS(${x.id})" aria-pressed="${on?"true":"false"}" style="display:flex;flex-direction:column;justify-content:center;gap:2px;min-height:46px;padding:5px 7px;border-radius:10px;border:1px solid ${on?"var(--gold2,#c9a35a)":"var(--line,#2a2f3a)"};background:${on?"rgba(201,163,90,.16)":"rgba(255,255,255,.03)"};text-align:right;line-height:1.15"><span style="font-size:12px;font-weight:700;overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical">${esc(lbl||SG.label(x))}</span><span style="font-size:11px;opacity:.72">${num(x.price)} ${esc(cur||"")}</span></button>`};
SG.grid=function(SV,sel,cur){sel=sel||[];const rk=c=>{const i=SG.secOrder.indexOf(c);return i<0?99:i};
  const cats=[...new Set(SV.map(x=>x.category||""))].sort((a,b)=>rk(a)-rk(b)||String(a).localeCompare(String(b),"ar"));
  const grp=cats.length>1?cats:[null];
  const PAL=["#c9a35a","#4f9d8b","#8a6fd1","#d1785a","#5a86c9","#b0658f","#6fa84f"];
  return `<div style="display:flex;flex-direction:column;gap:10px">`+grp.map((c,i)=>{const L=c?SV.filter(x=>(x.category||"")===c):SV;if(!L.length)return"";
    return SG.sec(c,SG.secIcon[c],PAL[i%PAL.length],L.map(x=>SG.tile(x,sel.includes(x.id),cur)).join(""))}).join("")+`</div>`};
SG.top=function(SV,sel,cur,ids,mine){const out=[];(ids||[]).forEach(id=>{const x=SV.find(y=>y.id==id);if(x&&!out.some(z=>z.id==x.id))out.push(x)});
  const m=mine&&SV.find(y=>y.id==mine);if(m&&!out.some(z=>z.id==m.id))out.unshift(m);else if(m)out.sort((a,b)=>a.id==m.id?-1:b.id==m.id?1:0);
  if(!out.length)return"";
  return `<div style="margin:0 0 10px">`+SG.sec("الأكثر طلباً","🔥","#e0b15f",out.map(x=>SG.tile(x,sel.includes(x.id),cur,x.name)).join(""))+`</div>`};
if(typeof window.num!=="function")window.num=function(v){return Math.round(+v||0).toLocaleString("ar-EG")};
