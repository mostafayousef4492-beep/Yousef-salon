/* features/money/finance.js — المصروفات والموردين والرواتب */

// ---------- المالية (للمالك) ----------

V.fin=async()=>{C.fs=C.fs||"pur";const FS=[["pur","الموردين والمشتريات"],["pay","الرواتب"],["mon","أرباح شهرية"],["cat","تصنيفات المصروفات"]];
  put(`<h1>المالية</h1><div class="chips">${FS.map(x=>`<button class="chip ${C.fs==x[0]?"sel":""}" onclick="C.fs='${x[0]}';V.fin()">${x[1]}</button>`).join("")}</div><div id="fb">${SK}</div>`);
  try{await({pur:finPur,pay:finPay,mon:finMon,cat:finCat})[C.fs]()}catch(e){const b=$("fb");if(b)b.innerHTML=`<p class="m">حصلت مشكلة في تحميل القسم: ${esc(e.message||e)}</p><button class="btn g" onclick="V.fin()">إعادة المحاولة</button>`}};

async function finPur(){const box=$("fb");const[{data:sp,error},{data:pu},{data:allp},{data:py},{data:pr},{data:mt}]=await Promise.all([sb.from("suppliers").select("*").order("name"),dfQ(sb.from("purchases").select("*,suppliers(name),purchase_items(name,qty,unit_cost,product_id,material_id,item_kind)"),"bought_on","pur").order("bought_on",{ascending:false}).order("id",{ascending:false}).limit(dfOn("pur")?500:40),sb.from("purchases").select("supplier_id,total,paid"),sb.from("supplier_payments").select("id,supplier_id,amount,paid_on,note,suppliers(name)").order("paid_on",{ascending:false}).order("id",{ascending:false}),sb.from("products").select("id,name,cost").eq("active",true).eq("archived",false).order("name"),sb.from("materials").select("id,name,unit,cost,group_name,product_id").eq("active",true).eq("archived",false).order("name")]);
  if(error)return errBox(box,error);
  const bal={};(allp||[]).forEach(p=>{if(p.supplier_id)bal[p.supplier_id]=(bal[p.supplier_id]||0)+(+p.total)-(+p.paid)});(py||[]).forEach(p=>{bal[p.supplier_id]=(bal[p.supplier_id]||0)-(+p.amount)});
  C.fp={sp:sp||[],pr:pr||[],mt:(mt||[]).filter(x=>!x.product_id)};C.fpu=pu||[];const pyV=(py||[]).filter(p=>dfIn("pur",p.paid_on));
  box.innerHTML=`<h2>الموردين</h2>${(sp||[]).map(s=>{const b=bal[s.id]||0;return `<div class="row"><div><b>${esc(s.name)}</b><div class="m">${esc(s.phone||"")}${b>0?` · <span style="color:var(--red)">مستحق له ${fm(b)}</span>`:b<0?` · له رصيد عندنا ${fm(-b)}`:""}</div></div><button class="btn s g" onclick="supPayForm(${s.id})">تسديد</button></div><div id="sp${s.id}"></div>`}).join("")||`<p class="m">مفيش موردين لسه.</p>`}<div class="box" style="margin-top:8px"><input id="sn_n" placeholder="اسم مورد جديد"><input id="sn_p" type="tel" placeholder="موبايل (اختياري)"><button class="btn s" onclick="addSup()">+ إضافة مورد</button></div><div class="m" style="margin-top:10px">فلتر بالتاريخ (التسديدات والمشتريات)</div>${dfBar("pur","V.fin()")}
${pyV.length?`<h2>${dfOn("pur")?"التسديدات":"آخر التسديدات"}</h2>`+(dfOn("pur")?`<div class="m">${pyV.length} عملية · <b>${fm(sumOf(pyV,x=>x.amount))}</b></div>`:"")+pyV.slice(0,dfOn("pur")?500:15).map(p=>`<div class="row"><div><b>${fm(p.amount)}</b> · ${esc(p.suppliers?.name||"")}<div class="m">${p.paid_on}${p.note?" · "+esc(p.note):""}</div></div><button class="btn s g" onclick="ownerDel('supplier_payments','${p.id}',()=>V.fin(),'تحذف التسديد ده؟')">حذف</button></div>`).join(""):(dfOn("pur")?`<p class="m">مفيش تسديدات في الفترة دي.</p>`:"")}<h2>فاتورة شراء</h2><button class="btn" onclick="purForm()">+ فاتورة شراء جديدة</button><div id="pf"></div>
<h2>${dfOn("pur")?"المشتريات":"آخر المشتريات"}</h2>${dfOn("pur")?`<div class="m">${(pu||[]).length} فاتورة · <b>${fm(sumOf(pu||[],x=>x.total))}</b></div>`:""}${(pu||[]).map(p=>`<div class="row"><div><b>${esc(p.suppliers?.name||"بدون مورد")}</b> · ${fm(p.total)}<div class="m">${p.bought_on} · ${({stock:"بضاعة مخزون",materials:"خامات",mixed:"أنواع مختلطة"})[p.kind]||"مستلزمات"} · ${(p.purchase_items||[]).map(i=>esc(i.name)+" ×"+(+i.qty)).join("، ")}${+p.paid<+p.total?` · <span style="color:var(--red)">متبقي ${fm(p.total-p.paid)}</span>`:""}</div></div><div style="display:flex;gap:4px;flex-direction:column">${C.cfg.purchase_edit_enabled===false?"":`<button class="btn s g" onclick="purEdit(${p.id})">تعديل</button>`}<button class="btn s g" onclick="voidPur(${p.id})">إلغاء</button></div></div>`).join("")||`<p class="m">مفيش مشتريات.</p>`}`}

async function addSup(){const n=$("sn_n").value.trim();if(n.length<2)return toast("اكتب اسم المورد");const{error}=await sb.from("suppliers").insert({name:n,phone:$("sn_p").value.trim()||null});error?toast(error.code=="23505"?"المورد ده موجود":error.message):(toast("تم ✓"),V.fin())}

function supPayForm(id){const e=$("sp"+id);if(e.innerHTML)return e.innerHTML="";e.innerHTML=`<div class="box" style="margin-bottom:10px"><input id="spa${id}" type="number" inputmode="decimal" placeholder="المبلغ"><select id="sps${id}">${paySrc("drawer")}</select><input id="spn${id}" placeholder="ملاحظة (اختياري)"><button class="btn s" onclick="saveSupPay(${id})">حفظ التسديد</button></div>`}

async function saveSupPay(id){const a=parseFloat($("spa"+id).value);if(!(a>0))return toast("اكتب المبلغ");const{error}=await sb.from("supplier_payments").insert({supplier_id:id,amount:a,paid_from:$("sps"+id).value,note:$("spn"+id).value||null,paid_on:bizToday()});error?toast(error.message):(toast("تم التسديد ✓"),V.fin())}

const PF_NEW=()=>({ty:"product",product_id:"",material_id:"",nm:"",unit:"جرام",grp:"",name:"",qty:1,unit_cost:"",pack:"",price:"",sale:false,cons:true});
function purEdit(id){if(me.role!="owner")return toast("تعديل الفاتورة للمالك بس");if(C.cfg.purchase_edit_enabled===false)return toast("تعديل فواتير المشتريات متوقف من الإعدادات");const p=(C.fpu||[]).find(x=>x.id==id);if(!p)return toast("الفاتورة مش موجودة");
  const it=(p.purchase_items||[]).map(i=>({...PF_NEW(),ty:i.material_id?"material":i.product_id?"product":"supplies",product_id:i.product_id||"",material_id:i.material_id||"",name:!i.material_id&&!i.product_id?i.name:"",qty:+i.qty,unit_cost:+i.unit_cost}));
  C.pf={edit:id,sup:p.supplier_id||"",date:p.bought_on,items:it.length?it:[PF_NEW()],paid:String(+p.paid),paid_from:p.paid_from||"drawer",upd:false,note:p.note||""};drawPur();const e=$("pf");if(e&&e.scrollIntoView)e.scrollIntoView({behavior:"smooth"})}
function purForm(){C.pf={sup:"",date:bizToday(),items:[PF_NEW()],paid:"",paid_from:"drawer",upd:false,note:""};drawPur()}
function pfTot(){return C.pf.items.reduce((a,i)=>a+(+i.qty||0)*(+i.unit_cost||0),0)}
function pfSet(i,k,v,quiet){const it=C.pf.items[i];it[k]=v;
  if(k=="product_id"&&v!="new"){const p=C.fp.pr.find(x=>x.id==v);if(p&&!it.unit_cost)it.unit_cost=p.cost}
  if(k=="material_id"&&v!="new"){const m=C.fp.mt.find(x=>x.id==v);if(m&&!it.unit_cost)it.unit_cost=m.cost}
  if(k=="ty"){it.product_id="";it.pack="";it.price="";it.material_id="";it.nm="";it.name="";it.unit_cost=""}
  if(quiet){const t=$("pf_t");if(t)t.textContent=fm(pfTot())}else drawPur()}
function pfLine(it,i){const P=C.fp,lbl=m=>(m.group_name?m.group_name+" — ":"")+m.name+" ("+m.unit+")";
  const typ=`<select onchange="pfSet(${i},'ty',this.value)"><option value="product" ${it.ty=="product"?"selected":""}>صنف (علبة/قطعة: بيزوّد المخزون)</option><option value="material" ${it.ty=="material"?"selected":""}>خامة قديمة غير مربوطة بصنف</option><option value="supplies" ${it.ty=="supplies"?"selected":""}>مستلزم (بيتحسب مصروف)</option></select>`;
  let pick="";
  if(it.ty=="product"){pick=`<select onchange="pfSet(${i},'product_id',this.value)"><option value="">اختار الصنف</option>${P.pr.map(p=>`<option value="${p.id}" ${it.product_id==p.id?"selected":""}>${esc(p.name)}</option>`).join("")}<option value="new" ${it.product_id=="new"?"selected":""}>+ صنف جديد (مش موجود)</option></select>`;
    if(it.product_id=="new")pick+=`<input placeholder="اسم الصنف (مثلًا ماسك صنفرة سيداج)" value="${esc(it.nm)}" oninput="pfSet(${i},'nm',this.value,1)">
<label class="row" style="cursor:pointer"><span>بيتستهلك في الخدمات (بالجرام/المللي)</span><input type="checkbox" ${it.cons?"checked":""} onchange="pfSet(${i},'cons',this.checked)" style="width:22px;height:22px;margin:0"></label>
${it.cons?`<div class="chips" style="margin:0"><input placeholder="الوحدة (جرام / مللي)" value="${esc(it.unit)}" style="width:130px" oninput="pfSet(${i},'unit',this.value,1)"><input type="number" inputmode="decimal" placeholder="العلبة فيها كام؟" value="${it.pack}" style="width:130px" oninput="pfSet(${i},'pack',this.value,1)"><input placeholder="المجموعة (اختياري)" list="pf_grp" value="${esc(it.grp)}" oninput="pfSet(${i},'grp',this.value,1)"></div>`:""}
<label class="row" style="cursor:pointer"><span>بيتباع في الكاشير</span><input type="checkbox" ${it.sale?"checked":""} onchange="pfSet(${i},'sale',this.checked)" style="width:22px;height:22px;margin:0"></label>
${it.sale?`<input type="number" inputmode="decimal" placeholder="سعر البيع" value="${it.price}" oninput="pfSet(${i},'price',this.value,1)">`:""}`}
  else if(it.ty=="material"){pick=`<select onchange="pfSet(${i},'material_id',this.value)"><option value="">اختار الخامة</option>${P.mt.map(m=>`<option value="${m.id}" ${it.material_id==m.id?"selected":""}>${esc(lbl(m))}</option>`).join("")}<option value="new" ${it.material_id=="new"?"selected":""}>+ نوع جديد (مش موجود)</option></select>`;
    if(it.material_id=="new")pick+=`<input placeholder="اسم النوع الجديد (مثلًا ماسك صنفرة ماركة كذا)" value="${esc(it.nm)}" oninput="pfSet(${i},'nm',this.value,1)"><div class="chips" style="margin:0"><input placeholder="الوحدة (جرام / قطعة / كيس)" value="${esc(it.unit)}" style="width:170px" oninput="pfSet(${i},'unit',this.value,1)"><input placeholder="المجموعة (اختياري، مثلًا ماسك صنفرة)" list="pf_grp" value="${esc(it.grp)}" oninput="pfSet(${i},'grp',this.value,1)"></div>`}
  else pick=`<input placeholder="اسم البند" value="${esc(it.name)}" oninput="pfSet(${i},'name',this.value,1)">`;
  return `<div style="border-top:1px dashed var(--line);padding-top:8px;margin-top:8px">${typ}${pick}<div class="chips" style="margin:0"><input type="number" inputmode="decimal" placeholder="عدد العلب/القطع" value="${it.qty}" style="width:90px" oninput="pfSet(${i},'qty',this.value,1)"><input type="number" inputmode="decimal" placeholder="سعر شراء الواحدة" value="${it.unit_cost}" style="width:120px" oninput="pfSet(${i},'unit_cost',this.value,1)">${C.pf.items.length>1?`<button class="btn s g" onclick="C.pf.items.splice(${i},1);drawPur()">حذف</button>`:""}</div></div>`}
function drawPur(){const f=C.pf,P=C.fp,grps=[...new Set(P.mt.map(m=>m.group_name).filter(Boolean))];
  $("pf").innerHTML=`<div class="box" style="margin-top:8px"><label class="m">المورد</label><select onchange="C.pf.sup=this.value"><option value="">بدون مورد</option>${P.sp.filter(s=>s.active).map(s=>`<option value="${s.id}" ${f.sup==s.id?"selected":""}>${esc(s.name)}</option>`).join("")}</select>
<input type="date" value="${f.date}" onchange="C.pf.date=this.value"><datalist id="pf_grp">${grps.map(g=>`<option value="${esc(g)}">`).join("")}</datalist>
${f.edit?`<div class="m" style="color:var(--red);margin-bottom:6px">بتعدّل الفاتورة #${f.edit}. عند الحفظ بيتشال أثرها القديم من المخزون والمصروفات وبيتسجّل الجديد، وهتاخد رقم جديد.</div>`:""}<div class="m">كل بند ليه نوعه، ينفع تجمع منتجات وخامات ومستلزمات في فاتورة واحدة.</div>
${f.items.map(pfLine).join("")}
<button class="btn s g" style="margin:8px 0" onclick="C.pf.items.push(PF_NEW());drawPur()">+ بند</button>
<div style="display:flex;justify-content:space-between;font-weight:800;margin-bottom:8px"><span>الإجمالي</span><span id="pf_t">${fm(pfTot())}</span></div>
<input type="number" inputmode="decimal" placeholder="المدفوع دلوقتي (اكتب 0 لو آجل)" value="${f.paid}" oninput="C.pf.paid=this.value"><select onchange="C.pf.paid_from=this.value">${paySrc(f.paid_from)}</select>
${f.items.some(i=>i.ty!="supplies")?`<label class="row" style="cursor:pointer"><span>حدّث تكلفة المنتج/الخامة بسعر الشراء ده <small class="m">(بيسري على الاستهلاك الجاي بس، اللي فات ما بيتغيّرش)</small></span><input type="checkbox" ${f.upd?"checked":""} onchange="C.pf.upd=this.checked" style="width:22px;height:22px;margin:0"></label>`:""}
<input placeholder="ملاحظة (اختياري)" value="${esc(f.note)}" oninput="C.pf.note=this.value"><div class="chips"><button class="btn" onclick="savePur()">${f.edit?"حفظ التعديل":"حفظ الفاتورة"}</button><button class="btn g" onclick="$('pf').innerHTML=''">إلغاء</button></div></div>`}
async function savePur(){const f=C.pf;if(f.paid==="")return toast("اكتب المدفوع (اكتب 0 لو آجل)");
  const items=[];for(const i of f.items){const b={type:i.ty,qty:+i.qty,unit_cost:+i.unit_cost};
    if(i.ty=="product"){if(!i.product_id)return toast("اختار الصنف في كل بند");
      if(i.product_id=="new"){if(!(i.nm||"").trim())return toast("اكتب اسم الصنف الجديد");if(i.cons&&!(+i.pack>0))return toast("اكتب العلبة فيها كام");if(i.sale&&!(+i.price>=0&&String(i.price)!==""))return toast("اكتب سعر البيع");
        b.new_item={name:i.nm.trim(),unit:(i.unit||"").trim()||"قطعة",pack:i.cons?+i.pack:1,price:i.sale?+i.price:0,for_sale:!!i.sale,group:(i.grp||"").trim(),consumable:!!i.cons}}else b.product_id=+i.product_id}
    else if(i.ty=="material"){if(!i.material_id)return toast("اختار الخامة في كل بند");
      if(i.material_id=="new"){if(!(i.nm||"").trim())return toast("اكتب اسم النوع الجديد");b.new_material={name:i.nm.trim(),unit:(i.unit||"").trim(),group:(i.grp||"").trim()}}else b.material_id=+i.material_id}
    else{if(!(i.name||"").trim())return toast("اكتب اسم كل بند");b.name=i.name.trim()}
    items.push(b)}
  if(f.edit&&!await askConfirm("تعدّل الفاتورة #"+f.edit+"؟ المخزون والمصروفات هتتظبط على البيانات الجديدة."))return;
  const{error}=await sb.rpc(f.edit?"purchase_edit":"record_purchase_v2",{...(f.edit?{p_id:f.edit}:{}),p_supplier:f.sup?+f.sup:null,p_date:f.date,p_items:items,p_paid:+f.paid,p_paid_from:f.paid_from,p_note:f.note||null,p_update_cost:!!f.upd});
  error?toast(/purchase_edit|record_purchase_v2/.test(error.message||"")&&/(does not exist|schema cache|Could not find)/i.test(error.message||"")?"شغّل ملف patch_purchase_all_types.sql (وpatch_purchase_edit.sql للتعديل) في Supabase الأول":error.message):(toast(f.edit?"اتعدّلت الفاتورة ✓":"تم تسجيل الفاتورة ✓"),V.fin())}

async function voidPur(id){if(!await askConfirm("تلغي فاتورة الشراء دي؟ هترجّع المخزون وتمسح المصروف المرتبط بيها."))return;const{error}=await sb.rpc("void_purchase",{p_id:id});error?toast(error.message):(toast("تم الإلغاء"),V.fin())}

async function finPay(){const box=$("fb");const now=ymd(new Date());C.pm=C.pm||now.slice(0,7)+"-01";const[a,b]=monthR(C.pm);
  const{data:st,error}=await sb.from("profiles").select("id,full_name,role").neq("role","owner").neq("role","customer").order("full_name");if(!error)await addSalary(st);if(error)return errBox(box,error);
  const[sums,{data:pays,error:e2}]=await Promise.all([Promise.all((st||[]).map(s=>sb.rpc("staff_summary",{p_staff:s.id,p_from:a.toISOString(),p_to:b.toISOString()}))),sb.from("salary_payments").select("*,profiles(full_name)").eq("period",C.pm).order("id",{ascending:false})]);
  if(e2)return errBox(box,e2);
  const paid={};(pays||[]).forEach(p=>paid[p.staff_id]=(paid[p.staff_id]||0)+(+p.amount));
  const rows=(st||[]).map((s,i)=>{const net=sums[i].data?.[0]?.net,due=net==null?0:+net,pd=paid[s.id]||0,rem=Math.max(0,due-pd);return{s,due,pd,rem}});
  const T=rows.reduce((o,r)=>({due:o.due+r.due,pd:o.pd+r.pd,rem:o.rem+r.rem}),{due:0,pd:0,rem:0});C.fp={rows,pays:pays||[],m:C.pm};
  box.innerHTML=`<div class="chips" style="align-items:center"><input type="month" value="${C.pm.slice(0,7)}" style="width:auto;margin:0" onchange="C.pm=(this.value||'${now.slice(0,7)}')+'-01';V.fin()"></div><div class="m" style="margin:6px 0">المستحق = الراتب الثابت + العمولة + المكافآت − السحب − الخصومات (عن ${mAr(C.pm)})</div>
<div style="display:grid;grid-template-columns:repeat(3,1fr);gap:8px">${kc("المستحق",fm(T.due),"","fpDue()")}${kc("اتصرف",fm(T.pd),"var(--ok)","fpPaid()")}${kc("المتبقي",fm(T.rem),T.rem>0?"var(--red)":"inherit","fpRem()")}</div>
<h2>الموظفين</h2>${tbl(["الموظف","المستحق","اتصرف","المتبقي",""],rows.map(r=>[`${esc(r.s.full_name)}<div class="m">${RL[r.s.role]||r.s.role}</div>`,fm(r.due),fm(r.pd),`<b style="color:${r.rem>0?"var(--red)":"var(--ok)"}">${fm(r.rem)}</b>`,`<button class="btn s" onclick="payForm('${r.s.id}',${r.rem})">صرف</button>`]))}<div id="pyf"></div>
<h2>سجل الصرف</h2>${(pays||[]).map(p=>`<div class="row"><div><b>${esc(p.profiles?.full_name||"—")}</b> · ${fm(p.amount)}<div class="m">${p.paid_on} · ${p.paid_from=="drawer"?"من الدرج":"من برا الدرج"}${p.note?" · "+esc(p.note):""}</div></div><button class="btn s g" onclick="delPay(${p.id})">حذف</button></div>`).join("")||`<p class="m">مفيش صرف الشهر ده.</p>`}`}

function payForm(id,rem){C.py=id;$("pyf").innerHTML=`<div class="box" style="margin-top:10px"><div class="m">صرف راتب</div><input id="py_a" type="number" inputmode="decimal" value="${rem||""}" placeholder="المبلغ"><select id="py_s">${paySrc("drawer")}</select><input id="py_pv" type="number" inputmode="decimal" placeholder="منها كام اتصرف من فلوس أيام فاتت؟ (اختياري)"><input id="py_n" placeholder="ملاحظة (اختياري)"><div class="chips"><button class="btn" onclick="savePay()">حفظ الصرف</button><button class="btn g" onclick="$('pyf').innerHTML=''">إلغاء</button></div></div>`;$("py_a").focus()}

async function savePay(){const a=parseFloat($("py_a").value);if(!(a>0))return toast("اكتب المبلغ");const pv=parseFloat(($("py_pv")||{}).value)||0;if(pv<0||pv>a)return toast("اللي من أيام فاتت لازم يكون من صفر لحد المبلغ");const{error}=await sb.from("salary_payments").insert({staff_id:C.py,period:C.pm,amount:a,paid_from:$("py_s").value,note:$("py_n").value||null,paid_on:bizToday(),...(pv>0?{prev_amount:pv}:{})});error?toast(/prev_amount/.test(error.message)?"شغّل patch_salary_prev.sql في Supabase الأول":error.message):(toast("تم صرف الراتب ✓"),V.fin())}

function delPay(id){return ownerDel("salary_payments",id,()=>V.fin(),"تحذف سجل الصرف ده؟")}

async function finMon(){const box=$("fb");const{data,error}=await sb.rpc("monthly_profit",{p_months:12});if(error)return errBox(box,error);const L=data||[];C.mon=L;
  box.innerHTML=`<h2>صافي الربح كل شهر</h2>${bars(L.slice().reverse(),x=>mAr(x.month),x=>Math.max(0,+x.profit))}<h2>التفاصيل</h2>${tbl(["الشهر","المبيعات","تكلفة","عمولات ورواتب","مصروفات","الصافي"],L.map(x=>[mAr(x.month),fm(x.revenue),fm(x.cogs),fm(+x.commissions+ +x.salaries+ +x.bonuses- +x.deductions),fm(x.expenses),`<b style="color:${+x.profit>=0?"var(--ok)":"var(--red)"}">${fm(x.profit)}</b>`]))}<div class="chips" style="margin-top:12px"><button class="btn g s" onclick="exportMonthly()">⬇ تصدير Excel</button></div><div id="fbm"></div>`;finMat()}

// مقارنة: اللي اتصرف على «مستلزمات» (مصروف) واللي اتسجّل استهلاكه من المخزون. للمتابعة بس ومش داخلة في الصافي علشان ما تتحسبش مرتين.
async function finMat(){const e=$("fbm");if(!e)return;const{data,error}=await sb.rpc("materials_vs_supplies",{p_months:6});if(error||!data)return;
  e.innerHTML=`<h2>المستلزمات: مصروف ولا استهلاك مسجّل؟</h2><div class="m" style="margin-bottom:4px">مصروف «مستلزمات» داخل في الصافي. استهلاك الخامات من المخزون للمتابعة بس (مش بيتخصم تاني).</div>${tbl(["الشهر","مصروف مستلزمات","استهلاك مسجّل","غير مفسّر"],data.map(x=>[mAr(x.month),fm(x.supplies),fm(x.consumed),`<b>${fm(+x.supplies- +x.consumed)}</b>`]))}<p class="m">الفرق الكبير معناه إن المستلزمات بتتشتري ومبتتسجّلش وهي بتتصرف (اربط الخامات بالخدمات واعمل جرد)، أو إنها بتتصرف على حاجات تانية.</p>`}

async function finCat(){const box=$("fb");const{data,error}=await sb.from("expense_categories").select("*").order("id");if(error)return errBox(box,error);
  box.innerHTML=`<div class="m" style="margin-bottom:8px">التصنيفات دي بتظهر عند تسجيل مصروف. الرواتب مش تصنيف: بتتسجل من تاب "الرواتب" عشان ما تتحسبش مرتين.</div>${(data||[]).map(c=>`<div class="row"><b>${esc(c.name)}${c.active?"":" · موقوف"}</b><button class="btn s g" onclick="togCat(${c.id},${!c.active})">${c.active?"إيقاف":"تفعيل"}</button></div>`).join("")}<div class="box"><input id="cat_n" placeholder="تصنيف جديد"><button class="btn s" onclick="addCat()">+ إضافة</button></div>`}

async function addCat(){const n=$("cat_n").value.trim();if(!n)return toast("اكتب اسم التصنيف");const{error}=await sb.from("expense_categories").insert({name:n});error?toast(error.code=="23505"?"التصنيف ده موجود":error.message):V.fin()}

async function togCat(id,v){await sb.from("expense_categories").update({active:v}).eq("id",id);V.fin()}
