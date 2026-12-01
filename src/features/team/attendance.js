/* features/team/attendance.js — الحضور والورديات */

// ===== شيفت وإجازة (المالك) =====

async function openShift(id){
const[{data:p},{data:sh},{data:lv}]=await Promise.all([sb.from("profiles").select("full_name").eq("id",id).single(),sb.from("staff_shifts").select("*").eq("staff_id",id),sb.from("staff_leaves").select("*").eq("staff_id",id).order("from_date",{ascending:false}).limit(15)]);
C.sid=id;const DN=["الأحد","الاثنين","الثلاثاء","الأربعاء","الخميس","الجمعة","السبت"];
put(`<button class="btn g s" style="margin-top:12px" onclick="V.team()">‹ رجوع</button><h1>شيفت ${esc(p.full_name)}</h1><h2>الأسبوع</h2>`+DN.map((d,i)=>{const x=(sh||[]).find(y=>y.weekday==i)||{is_off:false,start_time:"10:00",end_time:"20:00"};return `<div class="row" style="flex-wrap:wrap;gap:6px"><b style="min-width:62px">${d}</b><label class="m"><input type="checkbox" id="o${i}" ${x.is_off?"checked":""}> إجازة</label><span class="m">من</span>${t24("a"+i,x.start_time)}<span class="m">إلى</span>${t24("b"+i,x.end_time)}</div>`}).join("")+`<button class="btn" style="width:100%" onclick="saveShift()">حفظ الشيفت</button>
<h2>إجازة محددة</h2><div class="box"><label class="m">من</label><input type="date" id="lf"><label class="m">إلى</label><input type="date" id="lt"><input id="lr" placeholder="السبب (اختياري)"><button class="btn" onclick="addLeave()">إضافة الإجازة</button></div>`+(lv||[]).map(l=>`<div class="row"><div>${l.from_date} ← ${l.to_date}<div class="m">${esc(l.reason||"")}</div></div><button class="btn s g" onclick="delLeave(${l.id})">حذف</button></div>`).join(""))}

async function saveShift(){const rows=[0,1,2,3,4,5,6].map(i=>({staff_id:C.sid,weekday:i,is_off:$("o"+i).checked,start_time:$("a"+i).value||"10:00",end_time:$("b"+i).value||"20:00"}));
if(rows.some(r=>!r.is_off&&r.start_time===r.end_time))return toast("وقت البداية والنهاية مينفعش يبقوا نفس الوقت");
const{error}=await sb.from("staff_shifts").upsert(rows);error?toast(error.message):toast("تم حفظ الشيفت")}

async function addLeave(){const f=$("lf").value,t=$("lt").value||f;if(!f)return toast("اختار تاريخ البداية");if(t<f)return toast("تاريخ النهاية قبل البداية");
const rs=$("lr").value;const{error}=await sb.from("staff_leaves").insert({staff_id:C.sid,from_date:f,to_date:t,reason:rs});if(error)return toast(error.message);toast("تمت إضافة الإجازة");
// إجازة بدون أجر: خصم يوم الراتب بتأكيد المالك (الراتب ÷ 30 × عدد الأيام، وبتقدر تعدّل المبلغ)
if(me.role=="owner"&&C.cfg.leave_deduct_prompt!==false&&await askConfirm("الإجازة دي بدون أجر؟ هنحسب خصم من الراتب. (إلغاء = إجازة مدفوعة)",{ok:"بدون أجر، احسب الخصم"})){
const days=Math.round((new Date(t+"T12:00:00")-new Date(f+"T12:00:00"))/864e5)+1;let sal=0;try{const{data}=await sb.rpc("owner_salaries");sal=Number(((data||[]).find(r=>r.id==C.sid)||{}).salary)||0}catch(e){}
const def=sal>0?Math.round(sal/30*days):"";const v=await askInput("خصم إجازة "+days+" يوم"+(sal>0?"\n(الراتب "+sal+" ÷ 30 × "+days+" يوم). تقدر تعدّل المبلغ:":"\nمفيش راتب مسجّل، اكتب مبلغ الخصم:"),String(def));
const amt=Number(String(v??"").trim().replace(/[٠-٩]/g,d=>"٠١٢٣٤٥٦٧٨٩".indexOf(d)));
if(v!==null&&amt>0){const r=await sb.from("staff_transactions").insert({staff_id:C.sid,kind:"deduction",amount:amt,note:"إجازة بدون أجر "+f+(t!=f?" ← "+t:"")+(rs?" ("+rs+")":"")});r.error?toast(r.error.message):toast("اتسجّل خصم "+amt+" ✓")}}
openShift(C.sid)}

async function delLeave(id){await sb.from("staff_leaves").delete().eq("id",id);openShift(C.sid)}

async function att(f){if(C.attBusy)return;C.attBusy=1;const bs=[...document.querySelectorAll('[onclick^="att("]')];bs.forEach(b=>b.disabled=true);let ok=false;try{toast("بنحدد موقعك...");const g=await getPos();const{data,error}=await sb.rpc(f,{p_lat:g.lat??null,p_lng:g.lng??null});if(error){const m=error.message||"";toast(/duplicate key|unique/i.test(m)?"حضورك متسجل قبل كده":m)}else{ok=true;toast(data);await C.reload()}}finally{C.attBusy=0;if(!ok)bs.forEach(b=>b.disabled=false)}}

// ===== حضور يدوي (المالك): تسجيل / تعديل / حذف عن يوم فات =====

async function attSave(sid){const g=i=>$(i).value,d=g("aa_d"),i=g("aa_i"),o=g("aa_o"),l=g("aa_l");if(!d||!i)return toast("اختار التاريخ ووقت الحضور");if(l!==""&&!(+l>=0))return toast("دقايق التأخير غير صحيحة");const{data,error}=await sb.rpc("admin_att_save",{p_id:C.aid?String(C.aid):null,p_staff:sid,p_day:d,p_in:i,p_out:o||null,p_late_min:l===""?null:Math.round(+l),p_note:g("aa_n")||null});if(error)return toast(error.message);C.aid=null;toast((data?.msg||"اتسجل ✓")+(data?.open?" (لسه مفتوح)":"")+(data?.pay_recalculated?" · الأجر اليومي اتحسب تاني":""));C.reload()}

function attEdit(rid){const r=(C.attRows||{})[String(rid)];if(!r)return;const a=new Date(r.check_in),b=r.check_out?new Date(r.check_out):null,hh=x=>x.toTimeString().slice(0,5);C.aid=String(rid);$("aa_d").value=a.toLocaleDateString("en-CA");t24v("aa_i",hh(a));t24v("aa_o",b?hh(b):"");$("aa_l").value=r.late_min??"";$("aa_n").value=r.note||"";$("aa_t").textContent=b?"تعديل تسجيل حضور":"تسجيل انصراف";$("aa_b").textContent="حفظ التعديل";$("aa_c").style.display="";$("aa_box").scrollIntoView({behavior:"smooth",block:"center"});if(!b)$("aa_o").parentNode.querySelector("select").focus()}

function attCancel(){C.aid=null;C.reload()}

async function attDel(rid){if(!await askConfirm("حذف تسجيل الحضور ده؟ (هيتسجّل في سجل التعديلات)"))return;const{data,error}=await sb.rpc("admin_att_delete",{p_id:String(rid)});if(error)return toast(error.message);toast("اتحذف"+(data?.pay_recalculated?" · الأجر اليومي اتحسب تاني":" · راجع الأجر اليومي لليوم ده لو متفعّل"));C.reload()}

async function setHere(){const g=await getPos();if(g.lat==null)return toast("فعّل الموقع واسمح للمتصفح");$("s_salon_lat").value=g.lat;$("s_salon_lng").value=g.lng;toast("اتحط موقعك الحالي، اضغط حفظ الإعدادات")}

// ================= كشف حساب الموظف (زي البنك) + لوحة الحضور =================

const STK={salary:"راتب يوم",commission:"عمولة",wage:"يومية حضور",deposit:"إيداع",adj:"تسوية ساعات",withdraw:"سحب",deduction:"خصم",payout:"صرف راتب",settle:"تسوية حساب"};

const dsHm=d=>new Date(d).toLocaleTimeString("ar-EG",{hour:"2-digit",minute:"2-digit",hourCycle:"h23"});

async function stmtLoad(id){if(!$("stmt"))return;const[f,t]=rangeOf(C.rg);
  const{data,error}=await sb.rpc("staff_statement",{p_staff:id,p_from:f,p_to:t});if(!$("stmt"))return;
  if(error)return $("stmt").innerHTML=`<h2>كشف الحساب</h2><p class="m">${esc(error.message)}</p>`;
  C.sm=data;drawStmt()}

function stmtFilter(f){C.smf=f;drawStmt()}

// من غير صلاحية الفواتير: عمولات اليوم الواحد بتتجمّع في سطر واحد من غير تفاصيل الفواتير
function stmtGroup(a){const o=[];a.forEach(x=>{if(x.kind!="commission")return o.push(x);const day=new Date(x.at).toLocaleDateString("en-CA"),p=o[o.length-1];if(p&&p._g&&p._day==day){p.credit=(+p.credit||0)+(+x.credit||0);p.debit=(+p.debit||0)+(+x.debit||0);p.balance=x.balance;p.at=x.at}else o.push({...x,_g:1,_day:day,ref:null,label:"عمولات اليوم"})});return o}

function drawStmt(){const box=$("stmt"),d=C.sm;if(!box||!d)return;const f=C.smf||"all",cl=+d.closing||0,canInv=isAdm(me)||can("view_invoices");
  const E=(canInv?(d.entries||[]):stmtGroup(d.entries||[])).filter(x=>f=="all"||(f=="in"?+x.credit>0:+x.debit>0)).slice().reverse().slice(0,200);
  box.innerHTML=`<h2>كشف الحساب</h2><div class="box" style="text-align:center"><div class="m">رصيد الحساب</div><div style="font-size:30px;font-weight:800;color:${cl>=0?"var(--ok)":"var(--red)"}">${fm(cl)}</div><div class="m">أول الفترة ${fm(d.opening)} · داخل +${fm(d.credits)} · خارج −${fm(d.debits)}</div></div><div class="chips" style="margin:8px 0">${[["all","الكل"],["in","داخل"],["out","خارج"]].map(x=>`<button class="chip ${f==x[0]?"sel":""}" onclick="stmtFilter('${x[0]}')">${x[1]}</button>`).join("")}</div>`+
  (E.length?E.map(x=>{const cr=+x.credit>0,click=x.kind=="commission"&&x.ref&&canInv;return `<div class="row"${click?` role="button" style="cursor:pointer" onclick="dsInvOne(${x.ref})"`:""}><div><b>${esc(x.label)}</b><div class="m">${dsT(x.at)} · ${STK[x.kind]||esc(x.kind)}</div></div><div style="text-align:left"><b style="color:${cr?"var(--ok)":"var(--red)"}">${cr?"+"+fm(x.credit):"−"+fm(x.debit)}</b><div class="m">الرصيد ${fm(x.balance)}</div></div></div>`}).join(""):`<p class="m">مفيش حركات في الفترة دي.</p>`)+
  `<div class="m" style="margin-top:6px">أي فلوس تدخل (راتب، يومية، عمولة، إيداع) بتتضاف للرصيد، وأي سحب أو خصم أو صرف بيتخصم منه. الراتب الشهري بيدخل يوم بيوم من يوم فتح الحساب.</div>`}

const ATL={in:"حاضرين دلوقتي",out:"انصرفوا النهارده",none:"لسه ما حضروش",off:"راحة / إجازة"};

const attSt=r=>r.today_open?"in":r.today_out?"out":r.today_off?"off":"none";

V.att=async()=>{C.am=C.am||ymd(new Date()).slice(0,7);const[,b]=monthR(C.am),e=new Date(b);e.setDate(e.getDate()-1);
  const{data,error}=await sb.rpc("attendance_report",{p_from:C.am+"-01",p_to:ymd(e)});
  if(error)return put(`<h1>الحضور والانصراف</h1><p class="m">${esc(error.message)}</p>`);
  C.ar=data;const R=data.rows||[];const tdy=ymd(new Date());let AB={};try{const{data:ab}=await sb.from("staff_absences").select("id,staff_id,kind,amount").eq("day",tdy);(ab||[]).forEach(a=>AB[a.staff_id]=a)}catch(e){}C.ab=AB;const cnt=k=>R.filter(r=>attSt(r)==k).length,sm=f=>R.reduce((a,r)=>a+(+r[f]||0),0);
  const bd=r=>{const s=attSt(r),a=AB[r.id],canAb=isAdm(me)&&C.cfg.att_absence_enabled!==false&&(s=="none"||s=="off"||a);return `<div style="display:flex;gap:6px;align-items:stretch"><button class="row" style="cursor:pointer;flex:1;text-align:right" onclick="openStaff('${r.id}','${esc(r.name)}')"><div><b>${esc(r.name)}</b><div class="m">${RL[r.role]||r.role}${r.today_in?" · حضر "+dsHm(r.today_in):""}${r.today_out&&!r.today_open?" · انصرف "+dsHm(r.today_out):""}${+r.today_late>0?" · تأخير "+r.today_late+" د":""}</div></div><span class="tag" style="${s=="in"?"background:var(--ok);color:#fff":s=="none"?"background:var(--red);color:#fff":""}">${{in:"حاضر",out:"انصرف",off:"راحة",none:"لسه"}[s]}</span></button>${canAb?`<button class="btn s ${a?"":"g"}" style="margin:0" onclick="absOpen('${r.id}','${esc(r.name)}')">${a?"غايب ✓":"غياب"}</button>`:""}</div>`};
  put(`<h1>الحضور والانصراف</h1>${me.role=="owner"?`<button class="btn s g" onclick="lateRules()">⚙️ خصم التأخير</button>`:""}${isAdm(me)?attCodeBox():""}<h2>النهارده</h2><div style="display:grid;grid-template-columns:1fr 1fr;gap:8px">${kc("حاضرين دلوقتي",cnt("in"),"var(--ok)","attList('in')")}${kc("انصرفوا",cnt("out"),"","attList('out')")}${kc("لسه ما حضروش",cnt("none"),cnt("none")?"var(--red)":"","attList('none')")}${kc("راحة / إجازة",cnt("off"),"","attList('off')")}</div>${R.map(bd).join("")}
<h2>تقرير الشهر</h2><div class="chips" style="align-items:center"><input type="month" value="${C.am}" style="width:auto;margin:0" onchange="C.am=this.value||'${C.am}';V.att()"></div>
<div style="display:grid;grid-template-columns:1fr 1fr;gap:8px;margin-top:8px">${kc("أيام غياب",sm("absent_days"),sm("absent_days")?"var(--red)":"","attKpi('absent_days','أيام الغياب','يوم')")}${kc("دقايق تأخير",sm("late_min"),"","attKpi('late_min','دقايق التأخير','دقيقة')")}${kc("ساعات شغل",sm("hours").toFixed(1),"","attKpi('hours','ساعات الشغل','ساعة')")}${kc("نسي الانصراف",sm("missing_out"),sm("missing_out")?"var(--red)":"","attKpi('missing_out','نسيوا الانصراف','مرة')")}</div>
${tbl(["الموظف","حضور","غياب","تأخير","ساعات"],R.map(r=>[`<a href="#" style="color:var(--gold2)" onclick="openStaff('${r.id}','${esc(r.name)}');return false">${esc(r.name)}</a><div class="m">${RL[r.role]||r.role}</div>`,r.present_days,+r.absent_days?`<b style="color:var(--red)">${r.absent_days}</b>`:r.absent_days,+r.late_min?r.late_min+" د":"—",(+r.hours).toFixed(1)]))}
<div class="m" style="margin-top:6px">الغياب بيتحسب من جدول الشيفتات والإجازات (الموظف اللي ملوش شيفت مش بيتحسب له غياب). اضغط على اسم الموظف تشوف يومه بيومه وتسجّل يدوي.</div>`)};

const ABK={excused:"غياب بإذن",unexcused:"غياب بدون إذن",leave:"إجازة"};

async function absOpen(id,name){const a=(C.ab||{})[id],owner=me.role=="owner";let sal=0,fine=0,daily=false;
  if(owner){try{const[{data:sl},{data:cf},{data:pf}]=await Promise.all([sb.rpc("owner_salaries"),sb.from("staff_absence_cfg").select("fine").eq("staff_id",id).maybeSingle(),sb.from("staff_pay_profile").select("pay_mode").eq("staff_id",id).maybeSingle()]);sal=Number(((sl||[]).find(r=>r.id==id)||{}).salary)||0;fine=+(cf&&cf.fine)||0;daily=!!(pf&&pf.pay_mode=="daily_attendance")}catch(e){}}
  const dm=new Date(new Date().getFullYear(),new Date().getMonth()+1,0).getDate(),day=Math.round(sal/dm),
   dd=daily?"مفيش خصم (أجره بالحضور واليوم مش بيتسجل له)":day>0?"يخصم يوم "+fm(day)+" بس":"مفيش راتب مسجّل — مفيش خصم",
   hint={excused:owner?dd:"بيتسجّل من غير خصم",leave:owner?dd:"بيتسجّل من غير خصم",unexcused:owner?(fine>0?"يخصم "+fm(fine)+" (المبلغ المظبوط للموظف)":"لازم تحدد المبلغ الأول من صفحة الموظف"):"بيتسجّل والمالك هو اللي يخصم"};
  const b=k=>`<button class="row" style="cursor:pointer;width:100%;text-align:right" onclick="absSave('${id}','${k}','${esc(name)}')"><div><b>${ABK[k]}</b><div class="m">${hint[k]}</div></div></button>`;
  dsOpen("غياب — "+esc(name)+" ("+ymd(new Date())+")",(a?`<p class="m">مسجّل النهارده: <b>${ABK[a.kind]}</b>${+a.amount>0?" — خصم "+fm(a.amount):""}</p><button class="btn s" onclick="absCancel(${a.id})">إلغاء الغياب</button><h2>أو غيّره</h2>`:"")+b("excused")+b("unexcused")+b("leave")+(owner?"":`<div class="m">الخصم المالي بيتم بواسطة المالك فقط.</div>`))}

async function absSave(id,kind,name){if(C.absBusy)return;C.absBusy=1;try{const{data,error}=await sb.rpc("staff_absence_record",{p_staff:id,p_day:ymd(new Date()),p_kind:kind});
  if(error)return toast(error.message);svcClose();toast(name+" — "+data.label+(data.deducted?" · خصم "+fm(data.amount):data.owner?" · من غير خصم":"")+" ✓");V.att()}finally{C.absBusy=0}}

async function absCancel(id){if(!await askConfirm("نلغي الغياب ده؟ (لو اتخصم مبلغ هيتشال)",{ok:"إلغاء الغياب"}))return;const{error}=await sb.rpc("staff_absence_cancel",{p_id:id});if(error)return toast(error.message);svcClose();toast("اتلغى ✓");V.att()}

function attList(k){const R=((C.ar||{}).rows||[]).filter(r=>attSt(r)==k);dsOpen(ATL[k],R.length?R.map(r=>dsRow(`<b>${esc(r.name)}</b>`,(RL[r.role]||r.role)+(r.today_in?" · حضر "+dsHm(r.today_in):"")+(r.today_out&&!r.today_open?" · انصرف "+dsHm(r.today_out):""),+r.today_late>0?`<span class="tag">تأخير ${r.today_late} د</span>`:"")).join(""):dsEmpty("مفيش حد."))}

function attKpi(f,t,u){const R=((C.ar||{}).rows||[]).filter(r=>+r[f]>0).sort((a,b)=>b[f]-a[f]);dsOpen(t+" — "+mAr(C.am+"-01"),R.length?R.map(r=>`<button class="row" style="cursor:pointer;width:100%;text-align:right" onclick="svcClose();openStaff('${r.id}','${esc(r.name)}')"><div><b>${esc(r.name)}</b><div class="m">${RL[r.role]||r.role}</div></div><b>${f=="hours"?(+r[f]).toFixed(1):r[f]} ${u}</b></button>`).join(""):dsEmpty("مفيش حاجة الشهر ده."))}

/* ===== تسجيل حضور / انصراف بكود الموظف (للمالك والإدارة) — بيدعم يوم سابق ===== */

function attCodeBox(){const td=ymd(new Date());return `<div class="box" style="margin:8px 0"><div class="m" style="margin-bottom:6px">تسجيل بكود الموظف</div><input id="ac_c" type="text" inputmode="numeric" autocomplete="off" placeholder="اكتب كود الموظف (مثلاً 101)"><label class="m">اليوم (سيبه النهارده للتسجيل الحالي)</label><input id="ac_d" type="date" max="${td}" value="${C.acd||td}" onchange="C.acd=this.value||''"><div class="chips" style="align-items:center"><div style="flex:1"><label class="m">وقت الحضور</label>${t24("ac_i","")}</div><div style="flex:1"><label class="m">وقت الانصراف</label>${t24("ac_o","")}</div></div><div class="m" style="margin:4px 0">النهارده: سيب الوقت فاضي = الوقت الحالي. يوم سابق: اكتب الوقت (حضور وانصراف مع بعض، أو واحد منهم).</div><div class="chips"><button class="btn" style="flex:1;background:var(--ok)" onclick="attCode('in')">تسجيل حضور</button><button class="btn g" style="flex:1" onclick="attCode('out')">تسجيل انصراف</button></div></div>`}

async function attCode(kind){if(C.acBusy)return;const c=($("ac_c").value||"").trim();if(!c)return toast("اكتب كود الموظف");
const now=new Date(),td=ymd(now),d=$("ac_d").value||td,ti=$("ac_i").value,to=$("ac_o").value,isT=d==td,hh=x=>x.toTimeString().slice(0,5);
if(d>td)return toast("مينفعش تسجل يوم لسه ماجاش");
if(kind=="in"&&!ti&&!isT)return toast("اكتب وقت الحضور لليوم ده");
if(kind=="out"&&!to&&!isT)return toast("اكتب وقت الانصراف لليوم ده");
C.acBusy=1;try{
const{data:p,error}=await sb.from("profiles").select("id,full_name,role,code").eq("code",c).neq("role","customer").limit(1);
if(error)return toast(error.message);if(!p||!p.length)return toast("مفيش موظف بالكود ده");const st=p[0];
const[{data:dy,error:e0},{data:op,error:e1}]=await Promise.all([
 sb.from("attendance").select("id,check_in,check_out").eq("staff_id",st.id).gte("check_in",new Date(d+"T00:00").toISOString()).lt("check_in",new Date(dfNext(d)+"T00:00").toISOString()).order("check_in",{ascending:false}),
 sb.from("attendance").select("id,check_in").eq("staff_id",st.id).is("check_out",null).order("check_in",{ascending:false}).limit(1)]);
if(e0||e1)return toast((e0||e1).message);
const D=dy||[],open=op&&op.length?op[0]:null;let args,lbl;
if(kind=="in"){
 if(isT&&open)return toast(st.full_name+" حاضر بالفعل من "+hh(new Date(open.check_in)));
 if(D.length)return toast(st.full_name+" عنده تسجيل في اليوم ده قبل كده — استخدم انصراف أو عدّله من صفحته");
 const t=ti||hh(now);args={p_id:null,p_staff:st.id,p_day:d,p_in:t,p_out:to||null,p_late_min:null,p_note:"تسجيل بالكود"};lbl="حضور "+t+(to?" ← انصراف "+to:"")}
else{
 const o=to||hh(now);let row=isT?open:D.find(r=>!r.check_out);
 if(!row){
  if(D.some(r=>r.check_out))return toast("انصراف "+st.full_name+" متسجل بالفعل في اليوم ده");
  if(!ti)return toast(isT?st.full_name+" مش مسجّل حضور دلوقتي":"مفيش حضور مسجّل لـ"+st.full_name+" في اليوم ده — اكتب وقت الحضور كمان");
  args={p_id:null,p_staff:st.id,p_day:d,p_in:ti,p_out:o,p_late_min:null,p_note:"تسجيل بالكود"};lbl="حضور "+ti+" ← انصراف "+o}
 else{const a=new Date(row.check_in);args={p_id:String(row.id),p_staff:st.id,p_day:ymd(a),p_in:hh(a),p_out:o,p_late_min:null,p_note:"تسجيل بالكود"};lbl="انصراف "+o}}
const{data,error:e2}=await sb.rpc("admin_att_save",args);
if(e2)return toast(/duplicate key|unique/i.test(e2.message||"")?st.full_name+" عنده تسجيل في اليوم ده قبل كده":e2.message);
toast(st.full_name+" — "+lbl+(isT?"":" ("+d+")")+" ✓"+(data?.late_min>0&&kind=="in"?" · متأخر "+data.late_min+" د":""));V.att()
}finally{C.acBusy=0}}

/* features/team/late_rules.js — شاشة التحكم في طريقة خصم التأخير لكل موظف (للمالك) */
const LATE_M={flat:"خصم الدقيقة",att:"أجر يوم بالحضور",adj:"تعديل بالساعات",none:"بدون خصم تأخير"};
async function lateRules(){
  const{data,error}=await sb.rpc("late_rules_list");
  if(error)return toast(error.code=="PGRST202"?"شغّل patch_late_deduction.sql في Supabase الأول":error.message);
  const g=data;
  dsOpen("خصم التأخير",`<div class="box" style="display:flex;flex-direction:column;gap:8px">
<label class="m"><input type="checkbox" id="lr_on" ${g.enabled?"checked":""}> تشغيل "خصم الدقيقة"</label>
<label class="m"><input type="checkbox" id="lr_w" ${g.wage_on?"checked":""}> نزّل اليومية أول ما الموظف يسجل حضور (ناقص خصم التأخير)</label>
<label class="m">دقايق السماح</label><input id="lr_g" type="number" inputmode="numeric" value="${+g.grace}">
<label class="m">الخصم لكل دقيقة (جنيه)</label><input id="lr_r" type="number" inputmode="decimal" value="${+g.rate}">
<div class="m">بعد السماح يتخصم من أول دقيقة. مثال: ${+g.grace+1} دقيقة تأخير = ${fm((+g.grace+1)*(+g.rate))}</div>
<button class="btn" onclick="lateGlobal()">حفظ</button></div>
<div class="box" style="display:flex;flex-direction:column;gap:8px"><b>الراتب الثابت بالحضور</b><div class="m">أي موظف (غير المدير والمالك) براتب ثابت: الراتب بيتحسب يومية بتنزل أول ما يسجل حضور بدل ما ينزل كل يوم من التقويم. اليومية = الراتب ÷ 30 (أو اليومية المسجلة). اللي فات قبل النهارده بيفضل زي ما هو.</div><button class="btn" onclick="attPayAll()">حوّل كل أصحاب الراتب الثابت للحضور</button></div>
<h2>طريقة الخصم لكل موظف</h2><div class="m" style="margin-bottom:6px">المالك والمدير مستثنيين. اختيار طريقة بيوقف التانية (من غير ما يمسح إعداداتها).</div>
${(g.staff||[]).map(s=>`<div class="row" style="flex-direction:column;align-items:stretch;gap:6px"><div><b>${esc(s.name)}</b> <span class="m">${RL[s.role]||s.role} · ${+s.wage>0?"يومية "+fm(s.wage):"مفيش يومية محددة"}</span></div>
<select onchange="lateSet('${s.id}',this.value)">${Object.keys(LATE_M).map(k=>`<option value="${k}" ${s.method==k?"selected":""}>${LATE_M[k]}</option>`).join("")}</select></div>`).join("")||`<p class="m">مفيش موظفين.</p>`}`);
}
async function attPayAll(){
  if(!await askConfirm("تحويل كل الموظفين أصحاب الراتب الثابت لنظام الحضور؟ الراتب هيبطل ينزل بالتقويم من النهارده وينزل بتسجيل الحضور."))return;
  const{data,error}=await sb.rpc("att_pay_all");
  if(error)return toast(error.code=="PGRST202"?"شغّل patch_attendance_pay.sql في Supabase الأول":error.message);
  toast((data||[]).length?"اتحوّل "+data.length+" موظف: "+data.map(x=>x.name+" ("+fm(x.daily_wage)+")").join("، "):"مفيش حد محتاج تحويل");lateRules();
}
async function lateGlobal(){
  const{error}=await sb.rpc("set_late_global",{p_enabled:$("lr_on").checked,p_grace:Math.round(+$("lr_g").value),p_rate:+$("lr_r").value,p_wage:$("lr_w").checked});
  error?toast(error.message):(toast("تم الحفظ ✓"),lateRules());
}
async function lateSet(id,m){
  const{error}=await sb.rpc("set_late_method",{p_staff:id,p_method:m});
  error?toast(error.message):toast("تم ✓ — "+LATE_M[m]);
  lateRules();
}
async function setStaffPin(id){const v=await askInput("اكتب PIN الحضور للموظف (4 إلى 6 أرقام) — هيستخدمه على تابلت الصالون مع كوده");if(v===null)return;const pin=String(v).replace(/[٠-٩]/g,d=>"٠١٢٣٤٥٦٧٨٩".indexOf(d)).trim();if(!/^\d{4,6}$/.test(pin))return toast("الـ PIN لازم يكون من 4 إلى 6 أرقام");const{data,error}=await sb.rpc("admin_set_staff_pin",{p_staff:id,p_pin:pin});error?toast(error.message):toast(data||"اتحفظ ✓")}
