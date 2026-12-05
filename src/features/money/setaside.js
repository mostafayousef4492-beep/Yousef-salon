/* features/money/setaside.js — «المجنَّب»: تجنيب يومي للمصاريف الثابتة وعمولات الصنايعية ومرتبات المساعدين يتجمّع لآخر الشهر (patch_setaside.sql) */

const SAS={st:null,comm:null,bars:[],all:false,commM:0};
const sasN=x=>fm(Math.round((+x||0)*100)/100);
const sasErr=e=>/setaside_|42P01|PGRST20/.test((e.code||"")+" "+(e.message||""))?"الميزة لسه مش متفعّلة: شغّل patch_setaside.sql في Supabase.":esc(e.message||"");

V.sas=async()=>{put(`<h1>المجنَّب</h1><p class="m">بنحمّل...</p>`);
  const day=bizToday(),{data:st,error}=await sb.rpc("setaside_status",{p_day:day});
  if(error)return put(`<h1>المجنَّب</h1><p class="m">${sasErr(error)}</p>`);
  // عمولات الصنايعية النهارده لحد دلوقتي (نفس حساب شاشة المؤشرات)
  let bars=[],comm=0,commM=0;const m0=day.slice(0,8)+"01";
  try{const{data:pr}=await sb.from("profiles").select("id,full_name,role").eq("role","barber");
    const sums=await Promise.all((pr||[]).map(s=>sb.rpc("staff_summary",{p_staff:s.id,p_from:day,p_to:day})));
    const sm=await Promise.all((pr||[]).map(s=>sb.rpc("staff_summary",{p_staff:s.id,p_from:m0,p_to:day})));commM=sm.reduce((a,r)=>a+(+r.data?.[0]?.commission||0),0);
    bars=(pr||[]).map((s,i)=>({n:s.full_name,c:+(sums[i].data?.[0]?.commission)||0})).filter(x=>x.c>0);comm=bars.reduce((a,x)=>a+x.c,0)}catch(e){}
  SAS.st=st;SAS.comm=Math.round(comm*100)/100;SAS.commM=Math.round(commM*100)/100;SAS.bars=bars;SAS.day=day;sasDraw()};

function sasDraw(){const st=SAS.st,ALL=SAS.all,I=(st.items||[]).filter(x=>x.active),cm=st.commission,as=st.assistants||{daily:0,people:[],balance:0},cf=st.cfg||{commission:true,assistants:true},showC=cf.commission||+cm.balance>0,showA=cf.assistants||+as.balance>0,day=SAS.day,asDelta=cf.assistants&&+as.daily>0?Math.round(+as.daily*(ALL?+as.missed||0:(as.done_today?0:1))*100)/100:0;
  const cnt=x=>ALL?+x.missed||0:(x.done_today?0:1),todayFixed=I.filter(x=>cnt(x)>0&&x.monthly>0),fx=todayFixed.reduce((a,x)=>a+(+x.daily||0)*cnt(x),0),cmDelta=!cf.commission?0:Math.max(0,Math.round(((ALL?SAS.commM:SAS.comm)-(ALL?(+cm.month_set||0):(+cm.today_set||0)))*100)/100),total=Math.round((fx+cmDelta+asDelta)*100)/100;
  const doneAll=!todayFixed.length&&cmDelta<=0&&asDelta<=0,anyToday=I.some(x=>x.done_today)||+cm.today_set>0||!!as.done_today;
  const tot=(st.items||[]).reduce((a,x)=>a+(+x.balance||0),0)+(+cm.balance||0)+(+as.balance||0);
  put(`<h1>المجنَّب</h1><p class="m">كل يوم جنّب جزء من الدرج للمصاريف الثابتة وعمولات الصنايعية، وهتلاقيهم متجمّعين آخر الشهر.</p>
<div class="box" style="text-align:center"><div class="m">إجمالي المجنَّب دلوقتي</div><b style="font-size:28px">${sasN(tot)}</b></div>
<h2>${ALL?"جنّب من أول الشهر لحد "+day:"جنّب النهارده — "+day}</h2>
<div class="chips" style="margin-bottom:8px"><button class="btn s ${ALL?"g":""}" onclick="SAS.all=false;sasDraw()">النهارده بس</button><button class="btn s ${ALL?"":"g"}" onclick="SAS.all=true;sasDraw()">من أول الشهر</button></div>
<div class="box">${st.closed?`<p class="m">اليوم اتقفل، مينفعش تجنّب عليه.</p>`:`
${todayFixed.map(x=>`<div class="row"><div>${esc(x.name)}<div class="m">${sasN(x.monthly)} في الشهر ÷ ${st.days_in_month} يوم${ALL?" × "+cnt(x)+" يوم":""}</div></div><b>${sasN((+x.daily||0)*cnt(x))}</b></div>`).join("")}
${cf.commission?`<div class="row"><div>عمولات الصنايعية النهارده<div class="m">${ALL?"من أول الشهر":""} ${SAS.bars.length?SAS.bars.map(b=>esc(b.n)+" "+sasN(b.c)).join(" · "):"لسه مفيش شغل"}${+cm.today_set?` · اتجنّب منها ${sasN(cm.today_set)}`:""}</div></div><b>${sasN(cmDelta)}</b></div>`:""}
${cf.assistants&&+as.daily>0?`<div class="row"><div>مرتبات المساعدين<div class="m">${ALL?(+as.missed||0)+" يوم · ":""}${(as.people||[]).map(p=>esc(p.name)+" "+sasN(p.daily)).join(" · ")} (المرتب ÷ ${st.days_in_month} يوم)${!ALL&&as.done_today?" · اتجنّبت النهارده":""}</div></div><b>${sasN(asDelta)}</b></div>`:""}
<div class="row" style="border-top:1px solid var(--line,#444);margin-top:4px;padding-top:6px"><b>الإجمالي اللي هيتسحب من الدرج</b><b style="font-size:20px">${sasN(total)}</b></div>
<button class="btn" style="width:100%;margin-top:8px" ${doneAll?"disabled":""} onclick="sasDo()">${doneAll?(ALL?"كله متجنّب من أول الشهر ✓":"اتجنّب النهارده ✓"):"طلّعها من الدرج وجنّبها"}</button>
<div class="m" style="margin-top:6px">بتتسجّل سحبة من الدرج بتصنيف «تجنيب» فجرد الدرج يفضل مظبوط. لو الشغل زاد بعد ما جنّبت، اضغط تاني وهيزوّد الفرق بس.</div>
${anyToday?`<button class="btn s g" style="margin-top:6px" onclick="sasUndo()">إلغاء تجنيب النهارده</button>`:""}`}</div>
<h2>المجنَّب لحد دلوقتي</h2>
${I.map(x=>{const p=x.monthly>0?Math.min(100,Math.round((+x.month_set/+x.monthly)*100)):0;return `<div class="box"><div class="row"><div><b>${esc(x.name)}</b><div class="m">المطلوب شهريًا ${sasN(x.monthly)} · اتجنّب الشهر ده ${sasN(x.month_set)} · اتصرف ${sasN(x.month_spent)}</div></div><b style="font-size:20px">${sasN(x.balance)}</b></div><div style="height:6px;border-radius:4px;background:rgba(128,128,128,.25);margin:6px 0"><div style="height:6px;border-radius:4px;width:${p}%;background:var(--gold,#c9a24d)"></div></div><button class="btn s g" ${+x.balance>0?"":"disabled"} onclick="sasSpend(${x.id},'${esc(x.name).replace(/'/g,"")}',${+x.balance})">صرف من المجنَّب</button></div>`}).join("")}
${showC?`<div class="box"><div class="row"><div><b>عمولات الصنايعية</b><div class="m">اتجنّب الشهر ده ${sasN(cm.month_set)} · اتصرف ${sasN(cm.month_spent)}</div></div><b style="font-size:20px">${sasN(cm.balance)}</b></div><button class="btn s g" ${+cm.balance>0?"":"disabled"} onclick="sasSpend(null,'عمولات الصنايعية',${+cm.balance})">صرف من المجنَّب</button></div>`:""}
${showA&&(+as.monthly>0||+as.balance>0)?`<div class="box"><div class="row"><div><b>مرتبات المساعدين</b><div class="m">المطلوب شهريًا ${sasN(as.monthly)} · اتجنّب الشهر ده ${sasN(as.month_set)} · اتصرف ${sasN(as.month_spent)}</div></div><b style="font-size:20px">${sasN(as.balance)}</b></div><button class="btn s g" ${+as.balance>0?"":"disabled"} onclick="sasSpend(null,'مرتبات المساعدين',${+as.balance},'assistant')">صرف من المجنَّب</button></div>`:""}
<h2>إيه اللي يتجنّب؟</h2>
<div class="box"><label class="m" style="display:flex;gap:8px;align-items:center;margin:4px 0"><input type="checkbox" style="width:auto" ${cf.commission?"checked":""} onchange="sasCfg('commission',this.checked)"> عمولات الصنايعية</label><label class="m" style="display:flex;gap:8px;align-items:center;margin:4px 0"><input type="checkbox" style="width:auto" ${cf.assistants?"checked":""} onchange="sasCfg('assistants',this.checked)"> مرتبات المساعدين</label><div class="m">لو شلتهم ما بيتجنّبوش تاني، والمجنَّب القديم يفضل ظاهر لحد ما تصرفه.</div></div>
<h2>بنود المصاريف الثابتة</h2>
${(st.items||[]).map(x=>`<div class="row" style="align-items:center"><div style="flex:1"><b ${x.active?"":'style="opacity:.5"'}>${esc(x.name)}</b><div class="m">${sasN(x.monthly)} في الشهر${x.active?"":" · موقوف"}</div></div><button class="btn s g" onclick="sasItem(${x.id})">تعديل</button></div>`).join("")||`<p class="m">مفيش بنود لسه. ضيف الإيجار والكهربا وغيرهم.</p>`}
<button class="btn s" style="margin-top:8px" onclick="sasItem(0)">+ بند جديد</button>`)}

async function sasCfg(k,v){const c=Object.assign({commission:true,assistants:true},SAS.st.cfg||{});c[k]=v;const{error}=await sb.rpc("setaside_cfg_set",{p_commission:c.commission,p_assistants:c.assistants});if(error){toast(sasErr(error));return V.sas()}toast("اتحفظ ✓");V.sas()}
async function sasDo(){if(!await askConfirm("تجنّب النهارده وتطلّعها من الدرج؟"))return;
  const{data,error}=await sb.rpc("setaside_do",{p_day:SAS.day,p_commission:SAS.all?SAS.commM:SAS.comm,p_from:SAS.all?SAS.day.slice(0,8)+"01":null,p_comm_today:SAS.comm});if(error)return toast(sasErr(error));toast("اتجنّب "+sasN(data.total)+" ✓");V.sas()}
async function sasUndo(){if(!await askConfirm("تلغي تجنيب النهارده؟ هيتشال من المجنَّب وبيرجع للدرج."))return;const{error}=await sb.rpc("setaside_undo",{p_day:SAS.day});if(error)return toast(sasErr(error));toast("اتلغى ✓");V.sas()}
async function sasSpend(id,name,bal,bucket){const v=await askInput("اتصرف كام من «"+name+"»؟ (المتاح "+sasN(bal)+")",String(bal));if(v==null)return;const a=parseFloat(v);if(!(a>0))return toast("اكتب مبلغ صحيح");
  const ex=id?await askConfirm("تسجّله كمصروف «"+name+"» من برا الدرج؟\n(اختار موافق لو دفعته فعلًا، وإلغاء لو مش عايز يتسجّل مصروف)"):false;
  const{error}=await sb.rpc("setaside_spend",{p_item:id,p_amount:a,p_as_expense:!!ex,p_note:null,p_day:SAS.day,p_bucket:bucket||"commission"});if(error)return toast(sasErr(error));toast("اتسجّل الصرف ✓");V.sas()}
function sasItem(id){const x=id?(SAS.st.items||[]).find(i=>i.id==id):null;
  dsOpen(x?"تعديل بند":"بند مصروف ثابت جديد",`<div class="box"><input id="sa_n" placeholder="الاسم (إيجار، كهربا، إنترنت...)" value="${esc(x?x.name:"")}"><input id="sa_m" type="number" inputmode="decimal" placeholder="المبلغ في الشهر" value="${x?x.monthly:""}">${x?`<label class="m" style="display:flex;gap:8px;align-items:center;margin:6px 0"><input type="checkbox" id="sa_a" style="width:auto" ${x.active?"checked":""}> شغّال</label>`:""}<button class="btn" style="width:100%" onclick="sasItemSave(${id||0})">حفظ</button>${x?`<button class="btn s g" style="width:100%;margin-top:6px" onclick="sasItemDel(${id})">مسح البند</button>`:""}</div>`)}
async function sasItemSave(id){const n=($("sa_n").value||"").trim(),m=parseFloat($("sa_m").value);if(!n)return toast("اكتب الاسم");if(!(m>=0))return toast("اكتب المبلغ الشهري");
  const{error}=await sb.rpc("setaside_item_save",{p_id:id||null,p_name:n,p_monthly:m,p_active:$("sa_a")?$("sa_a").checked:true});if(error)return toast(sasErr(error));svcClose();toast("اتحفظ ✓");V.sas()}
async function sasItemDel(id){if(!await askConfirm("تمسح البند ده؟"))return;const{error}=await sb.rpc("setaside_item_delete",{p_id:id});if(error)return toast(sasErr(error));svcClose();V.sas()}
