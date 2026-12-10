#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""mgr_case.py — إثبات مهام المدير: التوليد، التكرار، مراجعة النظام لنفسه، ولوحة صاحب المحل."""
import json
import pgserver

DB = "/tmp/mgr_pg"
SRC = open("/tmp/salon/tests/db/parity.py", encoding="utf-8").read()
SHIM = SRC.split('SHIM = """', 1)[1].split('"""', 1)[0]
SEED = SRC.split('SEED = f"""', 1)[1].split('"""', 1)[0]
OWNER = "11111111-1111-1111-1111-111111111111"
A = "22222222-2222-2222-2222-222222222222"
B = "44444444-4444-4444-4444-444444444444"
ASSIST = "33333333-3333-3333-3333-333333333333"

srv = pgserver.get_server(DB)
srv.psql("drop schema if exists public cascade; create schema public;")
srv.psql(open("/tmp/salon/tests/db/pre.sql", encoding="utf-8").read())
srv.psql(SHIM)
for f in ["01_extensions_types", "02_tables", "03_indexes", "04_functions", "05_views_triggers"]:
    r = srv.psql(open("/tmp/salon/sql/schema/%s.sql" % f, encoding="utf-8").read()) or ""
    if "ERROR" in r and "extension" not in r:
        print("schema error", f, r[:200])
srv.psql(open("/tmp/salon/tests/db/grants.sql", encoding="utf-8").read())
for patch in ["sql/patch_staff_notices.sql", "sql/patch_comm_base2.sql", "sql/patch_mgr_tasks.sql", "sql/patch_staff_facts.sql"]:
    r = srv.psql(open("/tmp/salon/" + patch, encoding="utf-8").read()) or ""
    print("patch", patch, "->", ("ERROR " + r[:400]) if "ERROR" in r else "OK")

srv.psql("alter table public.invoices add column if not exists promo text; alter table public.invoices add column if not exists comm_base numeric(10,2);")
srv.psql(SEED.format(OWNER=OWNER, BARBER_A=A, BARBER_B=B, ASSIST=ASSIST))

SETUP = """
insert into business_days(day, opened_at, opened_by) values (biz_today(), now(), '%s') on conflict do nothing;
insert into customers(name, phone) select 'عميل تجربة', '01000000000' where not exists (select 1 from customers);
insert into appointments(customer_id, barber_id, starts_at, status, day, completed_at)
select (select min(id) from customers), '%s', now(), 'done', biz_today(), null;
insert into invoices(customer_id, barber_id, created_at, subtotal, discount, total, payment_method)
values (null, '%s', now(), 100, 0, 100, 'cash');
update products set stock = min_stock where id = (select min(id) from products);
""" % (OWNER, A, A)
r = srv.psql(SETUP) or ""
# خلي ساعة القفل 00:00 عشان مهمة "اقفل اليوم" تتولّد في الاختبار (الافتراضي الحقيقي 20:00)
srv.psql("""insert into app_settings(key, value) values ('close_hour', '0'::jsonb)
            on conflict (key) do update set value = excluded.value;""")
# المسئول (مدير) + مهمة نضافة للمساعدين + عميل بقاله 90 يوم ماجاش
MGR = "55555555-5555-5555-5555-555555555555"
srv.psql("""insert into auth.users(id, email) values ('%s', 'mgr@x') on conflict (id) do nothing;
  insert into profiles(id, full_name, role) values ('%s', 'المسئول', 'manager') on conflict (id) do nothing;
  insert into staff_ch_defs(title, role, sort, active) select 'الأدوات متعقّمة', 'assistant', 1, true
    where not exists (select 1 from staff_ch_defs where role='assistant');
  insert into invoices(customer_id, barber_id, created_at, subtotal, discount, total, payment_method)
    values (9001, '%s', now() - interval '90 days', 100, 0, 100, 'cash');""" % (MGR, MGR, A))
print("setup:", "ERR " + r[:300] if "ERROR" in r else "ok")

def q(sql, who=OWNER):
    a = ("select set_config('request.jwt.claim.sub','%s',false); "
         "select set_config('request.jwt.claim.role','authenticated',false);" % who)
    out = srv.psql(a + "select '<<<'||coalesce(to_jsonb(t)::text,'')||'>>>' from (%s) t" % sql) or ""
    return out.split("<<<", 1)[1].split(">>>", 1)[0] if "<<<" in out else "ERR " + out[:300]

def show(label, val, expect=None):
    ok = "" if expect is None else ("PASS" if val == expect else "FAIL (متوقع %s)" % (expect,))
    print("%-56s = %-24s %s" % (label, val, ok))

n1 = json.loads(q("select mgr_scan() as n"))["n"]
show("1) أول مسح — عدد المهام اللي اتكتبت", n1, 8)
n2 = json.loads(q("select mgr_scan() as n"))["n"]
show("2) مسح تاني — مفيش تكرار", n2, 0)
kinds = json.loads(q("select jsonb_agg(kind order by kind) k from mgr_tasks"))["k"]
show("3) أنواع المهام", kinds, ["cleanliness", "close_drawer", "low_stock", "no_customer", "no_service", "open_tickets", "stock_recon", "winback"])
mine = json.loads(q("select mgr_my() as j", A))["j"]
show("4) حلاق أ بيشوف مهامه", len(mine["list"]), 3)
tid = json.loads(q("select id from mgr_tasks where kind='no_customer' and staff_id='%s'" % A))["id"]
r1 = json.loads(q("select mgr_done(%s) as j" % tid, A))["j"]
show("5) قال خلّصت والفاتورة لسه من غير عميل", r1["status"], "open")
show("   الدليل اللي رجعله (عدد الفواتير)", r1["evidence"]["invoices"], 1)
srv.psql("update invoices set customer_id = (select min(id) from customers) where barber_id = '%s' and customer_id is null;" % A)
r2 = json.loads(q("select mgr_done(%s) as j" % tid, A))["j"]
show("6) صلّح وبعدين قال خلّصت", r2["status"], "confirmed")
board = json.loads(q("select mgr_board() as j"))["j"]
show("7) لوحة صاحب المحل — مفتوح", board["open"], 7)
show("8) لوحة صاحب المحل — متأخر", board["late"], 0)
show("9) اسم اللي عليه المهمة ظاهر", any(x["who"] not in ("", "الإدارة") for x in board["list"]), True)
def guard(call, who=A):
    """ينادي الدالة كأنه المستخدم ده، ويرجّع رسالة الاستثناء (أو no guard)."""
    sql = ("select set_config('request.jwt.claim.sub','%s',false); "
           "select set_config('request.jwt.claim.role','authenticated',false); "
           "drop table if exists _g; create temp table _g(res text); "
           "do $do$ begin begin perform %s; insert into _g values ('no guard'); "
           "exception when others then insert into _g values (sqlerrm); end; end $do$; "
           "select '<<<'||res||'>>>' from _g;" % (who, call))
    out = srv.psql(sql) or ""
    return out.split("<<<", 1)[1].split(">>>", 1)[0] if "<<<" in out else "ERR " + out[:200]

show("10) حلاق عادي مش بيشوف لوحة الإدارة", guard("mgr_board()"), "غير مصرح")
show("11) حلاق عادي مش بيولّد مهام", guard("mgr_scan()"), "غير مصرح")

priv = srv.psql("""select string_agg(p.proname||':'||r.rolname||'='||has_function_privilege(r.rolname, p.oid, 'EXECUTE')::text, ' ')
  from pg_proc p, pg_roles r where p.pronamespace='public'::regnamespace
   and p.proname in ('mgr_board','mgr_scan','mgr_my','mgr_done') and r.rolname in ('anon','authenticated')""") or ""
print("   الصلاحيات:", priv.strip())
bad = [x for x in priv.split() if x.endswith("=true") and ":anon=" in x]
show("12) مفيش دالة مفتوحة للـ anon", bad, [])

# ---------------- 13) القراءة بتطلق المسح مرة واحدة مش كل فتحة ----------------
before = json.loads(q("select count(*) as n from mgr_tasks"))["n"]
runs1 = json.loads(q("select count(*) as n from mgr_scan_runs where day=biz_today()"))["n"]
q("select mgr_my() as j", A)
q("select mgr_my() as j", A)
after = json.loads(q("select count(*) as n from mgr_tasks"))["n"]
runs2 = json.loads(q("select count(*) as n from mgr_scan_runs where day=biz_today()"))["n"]
show("13) قراءة الشاشة ماكررتش ولا مرة زيادة", [before, after, runs1, runs2], [after, after, 1, 1])

# ---------------- 14) "اقفل اليوم" مش بتظهر قبل ساعة القفل ----------------
srv.psql("update app_settings set value='23'::jsonb where key='close_hour';")
srv.psql("delete from mgr_tasks where day=biz_today() and kind='close_drawer'; delete from mgr_scan_runs where day=biz_today();")
q("select mgr_scan() as n")
n14 = json.loads(q("select count(*) as n from mgr_tasks where day=biz_today() and kind='close_drawer'"))["n"]
show("14) قبل ساعة القفل مفيش مهمة قفل اليوم", n14, 0)

# ---------------- 15) المهام بتتولد لحظة فتح يوم العمل (تريجر) ----------------
# يوم جديد بيتفتح: بنكتبه مقفول عشان مايتعارضش مع "يوم واحد مفتوح"
srv.psql("insert into business_days(day, opened_at, closed_at, opened_by) values (biz_today()+1, now(), now(), '%s') on conflict (day) do nothing;" % OWNER)
n15 = json.loads(q("select count(*) as n from mgr_tasks where day = biz_today()+1 and kind='low_stock'"))["n"]
show("15) فتح يوم جديد ولّد مهامه لوحده", n15, 1)

# ---------------- 16-19) المسئول: النضافة والزباين ----------------
n16 = json.loads(q("select count(*) as n from mgr_tasks where day=biz_today() and staff_id='%s'" % MGR))["n"]
show("16) المسئول عنده ٣ مهام", n16, 3)

cid = json.loads(q("select id from mgr_tasks where day=biz_today() and kind='cleanliness'"))["id"]
r16 = json.loads(q("select mgr_done(%s) as j" % cid, MGR))["j"]
show("17) النضافة بتتأكد بكلامه هو مش بدليل", r16["status"], "done")

wid = json.loads(q("select id from mgr_tasks where day=biz_today() and kind='winback'"))["id"]
r17 = json.loads(q("select mgr_done(%s) as j" % wid, MGR))["j"]
show("18) قال بعتت ومفيش رسالة متسجلة", r17["status"], "open")

srv.psql("insert into winback_log(customer_id, sent_by, days_away) values (9001, '%s', 90);" % MGR)
r18 = json.loads(q("select mgr_done(%s) as j" % wid, MGR))["j"]
show("19) سجّل الرسالة فالنظام أكّدها", r18["status"], "confirmed")
