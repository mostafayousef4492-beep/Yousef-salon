/* features/team/notices.js — إشعارات العمولة */

// الإشعار بيتكتب في القاعدة وقت قفل الفاتورة (staff_notices) وبيوصل بوش على الموبايل.
// هنا بنعرضه في «شاشتي» وبنحط عدّاد على زرار الشاشة.

const NOTN_MAX = 30;

async function noticesUnread() {
  if (!me) return;
  try {
    const { data } = await sb.rpc("my_notices_unread");
    C.notN = Number(data) || 0;
  } catch (e) { C.notN = 0; }
  noticeDot();
}

// عدّاد أحمر على زرار «شاشتي» في القائمة (نفس فكرة عدّاد الإعلانات)
function noticeDot() {
  const b = document.querySelector('nav button[data-v~="me"]');
  const old = document.querySelector("#notdot");
  if (old) old.remove();
  if (!b || !(C.notN > 0) || tab == "me") return;
  const i = document.createElement("i");
  i.id = "notdot";
  i.className = "adot";
  i.textContent = C.notN > 9 ? "9+" : C.notN;
  i.style.cssText = "position:absolute;top:2px;right:10px;background:var(--red);color:#fff;border-radius:10px;font-size:10px;font-style:normal;padding:0 5px;line-height:16px";
  b.style.position = "relative";
  b.appendChild(i);
}

const notWhen = d => {
  const m = Math.floor((Date.now() - new Date(d)) / 60000);
  if (m < 1) return "دلوقتي";
  if (m < 60) return "قبل " + m + " دقيقة";
  const h = Math.floor(m / 60);
  if (h < 24) return "قبل " + h + " ساعة";
  return new Date(d).toLocaleDateString("ar-EG", { day: "numeric", month: "numeric" }) + " · " +
    new Date(d).toLocaleTimeString("ar-EG", { hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
};

async function noticesLoad() {
  const box = $("mynotices");
  if (!box || !me) return;
  let L = [];
  try {
    const { data, error } = await sb.rpc("my_notices", { p_limit: NOTN_MAX });
    if (error) throw error;
    L = Array.isArray(data) ? data : [];
  } catch (e) {
    box.innerHTML = "";
    return;
  }
  if (!L.length) { box.innerHTML = ""; noticesUnread(); return; }
  box.innerHTML = `<h2>إشعاراتي</h2>` + L.map(n => {
    const amt = (Math.round(n.amount * 100) / 100).toLocaleString("ar-EG") + " " + C.cfg.currency;
    const dead = n.cancelled;
    const un = !n.read && !dead;
    return `<div class="box" style="margin-top:8px;${un ? "border-color:var(--gold2);" : ""}${dead ? "opacity:.55;" : ""}">
      <div style="display:flex;justify-content:space-between;gap:8px">
        <div><b>تم إضافة عمولتك من الزبون ${esc(n.customer || "زبون")}</b>
          <div class="m">${n.invoice_no ? "فاتورة #" + n.invoice_no + " · " : ""}${notWhen(n.at)}</div></div>
        <div style="text-align:left"><b style="color:var(--ok)">+ ${amt}</b>${un ? `<div><span class="tag">جديد</span></div>` : ""}${dead ? `<div><span class="tag" style="background:var(--red);color:#fff">الفاتورة اتلغت</span></div>` : ""}</div>
      </div></div>`;
  }).join("");
  noticesUnread();
  if (L.some(n => !n.read)) {
    try { await sb.rpc("mark_notices_read"); } catch (e) {}
    C.notN = 0;
    noticeDot();
  }
}
