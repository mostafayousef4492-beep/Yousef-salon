/* features/team/tasks-admin.js — شاشة «مهام الموظفين»: المالك يحط التاسكات اليومية لكل موظف على حدة.
   بتشتغل على جدول staff_ch_defs (patch_staff_wheel.sql + patch_staff_tasks.sql). التأكيد والمتابعة من شاشة الموظف/المدير. */

const TKM={sel:"all",defs:[],staff:[],log:[],days:[]};
const TKM_DAYS=["الأحد","الاثنين","الثلاثاء","الأربعاء","الخميس","الجمعة","السبت"];
const tkmHrs=h=>{h=+h||0;return h<1?"أقل من ساعة":Math.round(h)+" ساعة"};
const tkmDays=d=>!d||!d.length||d.length==7?"كل يوم":d.map(i=>TKM_DAYS[i]).join(" · ");
const tkmErr=e=>/staff_ch_|staff_id|42P01|PGRST205|42703/.test((e.code||"")+" "+(e.message||""))?"الميزة لسه مش متفعّلة: شغّل patch_staff_wheel.sql وبعده patch_staff_tasks.sql في Supabase.":esc(e.message||"");

V.tkm=async()=>{put(`<h1>مهام الموظفين</h1><p class="m">بنحمّل...</p>`);
  const[a,p,l,b]=await Promise.all([sb.from("staff_ch_defs").select("*").order("sort").order("id"),sb.from("profiles").select("id,full_name,role").in("role",["barber","assistant","cashier","manager"]).order("full_name"),sb.from("staff_ch_log").select("def_id,staff_id,status").eq("day",bizToday()),sb.rpc("mgr_board")]);
  if(a.error)return put(`<h1>مهام الموظفين</h1><p class="m">${tkmErr(a.error)}</p>`);
  TKM.defs=a.data||[];TKM.staff=p.data||[];TKM.log=l.data||[];TKM.days=[0,1,2,3,4,5,6];
  TKM.board=(!b||b.error)?null:(b.data||null);
  if(TKM.sel!="all"&&!TKM.staff.some(x=>x.id==TKM.sel))TKM.sel="all";tkmDraw()};

function tkmDraw(){const S=TKM.staff,D=TKM.defs,sel=TKM.sel,own=id=>D.filter(x=>x.staff_id==id),shared=D.filter(x=>!x.staff_id);
  const prog=id=>{const L=own(id).filter(x=>x.active);if(!L.length)return"";const dn=TKM.log.filter(g=>g.staff_id==id&&(g.status=="confirmed"||g.status=="spun")&&L.some(x=>x.id==g.def_id)).length;return` <span class="tag">${dn}/${L.length}</span>`};
  const chip=(k,t,x)=>`<button class="chip ${sel==k?"sel":""}" onclick="tkmPick('${k}')">${esc(t)}${x||""}</button>`;
  const row=x=>`<div class="box" style="margin:6px 0"><div class="row" style="align-items:center;gap:6px"><div style="flex:1"><b ${x.active?"":'style="opacity:.5;text-decoration:line-through"'}>${esc(x.title)}</b><div class="m">${tkmDays(x.days)}${x.staff_id?"":" · "+({all:"كل الموظفين",barber:"الصنايعية",assistant:"المساعدين"}[x.role]||"")}</div></div><button class="btn s g" onclick="tkmToggle(${x.id},${!x.active})">${x.active?"إيقاف":"تشغيل"}</button><button class="btn s g" onclick="tkmEdit(${x.id})">تعديل</button><button class="btn s g" onclick="tkmDel(${x.id})">مسح</button></div></div>`;
  let h=`<h1>مهام الموظفين</h1><p class="m">اختار الموظف وحط له المهام اللي مطلوبة منه كل يوم. بتظهر له أول ما يسجّل حضوره، والمدير أو الكاشير بيأكّدها.</p>`;
  const B=TKM.board;
  if(B){const OP=(B.list||[]).filter(x=>x.status=="open");
    h+=`<h2>اللي لسه مفتوح عند الفريق${B.late?` · <span style="color:var(--red)">${B.late} متأخر</span>`:""}</h2>`+(OP.length?OP.map(x=>`<div class="box" style="margin:6px 0"><div class="row" style="align-items:center;gap:6px"><div style="flex:1"><b>${esc(x.title)}</b><div class="m">${esc(x.who)}${x.late?` · <span style="color:var(--red)">متأخر</span>`:""} · فاتح من ${tkmHrs(x.hours_open)}</div>${x.detail?`<div class="m">${esc(x.detail)}</div>`:""}${x.evidence?`<div class="m" style="color:var(--red)">${esc(String(x.evidence))}</div>`:""}</div></div></div>`).join(""):`<p class="m">مفيش حاجة مفتوحة — كل حاجة اتقفلت.</p>`)}
  h+=`<h1 style="margin-top:14px">خطة المهام الأسبوعية</h1><p class="m">دي المهام اللي بتتكرر كل يوم أو في أيام معيّنة.</p>
<div class="chips">${chip("all","مهام عامة")}${S.map(x=>chip(x.id,x.full_name,prog(x.id))).join("")}</div>`;
  if(sel=="all"){h+=`<h2>مهام عامة (لكل الموظفين حسب الدور)</h2>${shared.length?shared.map(row).join(""):`<p class="m">مفيش مهام عامة.</p>`}`}
  else{const u=S.find(x=>x.id==sel),L=own(sel);h+=`<h2>مهام ${esc(u?u.full_name:"")}</h2>${L.length?L.map(row).join(""):`<p class="m">مفيش مهام لـ${esc(u?u.full_name:"الموظف")} لسه. ضيف من تحت.</p>`}`;
    if(shared.some(x=>x.active))h+=`<p class="m">غير مهامه، بتظهر له كمان المهام العامة (${shared.filter(x=>x.active).length}) حسب دوره.</p>`}
  h+=`<h2>إضافة مهمة${sel=="all"?" عامة":""}</h2><div class="box"><input id="tk_t" placeholder="${sel=="all"?"المهمة (لكل الموظفين)":"المهمة المطلوبة منه"}">${sel=="all"?`<select id="tk_r"><option value="all">كل الموظفين</option><option value="barber">الصنايعية بس</option><option value="assistant">المساعدين بس</option></select>`:""}<div class="m" style="margin:6px 0">الأيام:</div><div class="chips">${TKM_DAYS.map((n,i)=>`<label style="margin-inline-end:8px"><input type="checkbox" class="tk_d" value="${i}" checked> ${n}</label>`).join("")}</div><button class="btn" style="width:100%;margin-top:8px" onclick="tkmAdd()">إضافة المهمة</button></div>`;
  put(h)}

function tkmPick(k){TKM.sel=k;tkmDraw()}
function tkmChecked(){const d=[...document.querySelectorAll(".tk_d")].filter(x=>x.checked).map(x=>+x.value);return d.length==7||!d.length?null:d}
async function tkmAdd(){const t=($("tk_t").value||"").trim();if(!t)return toast("اكتب المهمة");
  const row={title:t,days:tkmChecked(),sort:999,active:true,...(TKM.sel=="all"?{role:$("tk_r").value,staff_id:null}:{role:"all",staff_id:TKM.sel})};
  const{error}=await sb.from("staff_ch_defs").insert(row);error?toast(error.message):(toast("اتضافت ✓"),V.tkm())}
async function tkmToggle(id,on){const{error}=await sb.from("staff_ch_defs").update({active:on}).eq("id",id);error?toast(error.message):V.tkm()}
async function tkmDel(id){if(!await askConfirm("تمسح المهمة دي؟ السجل القديم بيفضل."))return;const{error}=await sb.from("staff_ch_defs").delete().eq("id",id);error?toast(error.message):V.tkm()}
function tkmEdit(id){const x=TKM.defs.find(d=>d.id==id);if(!x)return;
  dsOpen("تعديل المهمة",`<div class="box"><input id="te_t" value="${esc(x.title)}"><div class="m" style="margin:6px 0">الأيام:</div><div class="chips">${TKM_DAYS.map((n,i)=>`<label style="margin-inline-end:8px"><input type="checkbox" class="te_d" value="${i}" ${!(x.days||[]).length||x.days.includes(i)?"checked":""}> ${n}</label>`).join("")}</div><button class="btn" style="width:100%;margin-top:8px" onclick="tkmSave(${id})">حفظ</button></div>`)}
async function tkmSave(id){const t=($("te_t").value||"").trim();if(!t)return toast("اكتب المهمة");const d=[...document.querySelectorAll(".te_d")].filter(x=>x.checked).map(x=>+x.value);
  const{error}=await sb.from("staff_ch_defs").update({title:t,days:d.length==7||!d.length?null:d}).eq("id",id);if(error)return toast(error.message);svcClose();toast("اتحفظ ✓");V.tkm()}
