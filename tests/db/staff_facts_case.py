#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""staff_facts_case.py — إثبات إن المهام بقت حقيقة: سجل الجرد، أرقام الحلاق من الفواتير، وعجلة المساعدين لوحدها."""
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
MGR = "55555555-5555-5555-5555-555555555555"

srv = pgserver.get_server(DB)
srv.psql("drop schema if exists public cascade; create schema public;")
srv.psql(open("/tmp/salon/tests/db/pre.sql", encoding="utf-8").read())
srv.psql(SHIM)
for f in ["01_extensions_types", "02_tables", "03_indexes", "04_functions", "05_views_triggers"]:
    r = srv.psql(open("/tmp/salon/sql/schema/%s.sql" % f, encoding="utf-8").read()) or ""
    if "ERROR" in r and "extension" not in r:
        print("schema error", f, r[:200])
srv.psql(open("/tmp/salon/tests/db/grants.sql", encoding="utf-8").read())
for patch in ["sql/patch_staff_notices.sql", "sql/patch_comm_base2.sql",
              "sql/patch_staff_wheel.sql", "sql/patch_staff_tasks.sql", "sql/patch_mgr_tasks.sql"]:
    r = srv.psql(open("/tmp/salon/" + patch, encoding="utf-8").read()) or ""
    print("patch", patch, "->", ("ERROR " + r[:300]) if "ERROR" in r else "OK")

srv.psql("alter table public.invoices add column if not exists promo text; alter table public.invoices add column if not exists comm_base numeric(10,2);")
srv.psql(SEED.format(OWNER=OWNER, BARBER_A=A, BARBER_B=B, ASSIST=ASSIST))

# مستخدمين: مدير (المسئول)، مساعد، وحلاقين، ويوم عمل مفتوح + حضور النهارده
srv.psql("""
insert into auth.users(id, email) values ('%s','mgr@x'), ('%s','a@x') on conflict (id) do nothing;
insert into profiles(id, full_name, role) values ('%s','المسئول','manager'), ('%s','مساعد','assistant') on conflict (id) do nothing;
insert into business_days(day, opened_at, opened_by) values (biz_today(), now(), '%s') on conflict do nothing;
insert into attendance(staff_id, check_in) values ('%s', now()), ('%s', now()) on conflict do nothing;
insert into app_settings(key, value) values ('staff_wheel_on','true'::jsonb) on conflict (key) do update set value = excluded.value;
insert into staff_wheel_slices(label, kind, value, weight, active, sort) select '10 جنيه','cash',10,1,true,1
  where not exists (select 1 from staff_wheel_slices);
""" % (MGR, ASSIST, MGR, ASSIST, OWNER, A, ASSIST))

# تعريفات المهام: تنظيف للمساعدين + مهمتين رقميتين للحلاقين
srv.psql("""
insert into staff_ch_defs(title, role, sort, active) values
  ('الكراسي والمرايا نضيفة قبل أول عميل','assistant',1,true),
  ('٦ عملاء في اليوم من غير كلام جانبي','barber',4,true),
  ('حلق لعشر زباين في اليوم','barber',5,true)
  on conflict do nothing;
""")

r = srv.psql(open("/tmp/salon/sql/patch_staff_facts.sql", encoding="utf-8").read()) or ""
print("patch staff_facts ->", ("ERROR " + r[:500]) if "ERROR" in r else "OK")
r2 = srv.psql(open("/tmp/salon/sql/patch_staff_facts.sql", encoding="utf-8").read()) or ""
print("re-run (idempotent) ->", ("ERROR " + r2[:500]) if "ERROR" in r2 else "OK")


def _run(sql, who):
    a = ("select set_config('request.jwt.claim.sub','%s',false); "
         "select set_config('request.jwt.claim.role','authenticated',false);" % who)
    out = srv.psql(a + "select '<<<'||coalesce(to_jsonb(t)::text,'')||'>>>' from (%s) t" % sql) or ""
    return out.split("<<<", 1)[1].split(">>>", 1)[0] if "<<<" in out else "ERR " + out[:300]


def qj(sql, who=OWNER):
    return json.loads(_run(sql, who))


def val(sql, who=OWNER):
    return qj("select (%s) as v" % sql, who)["v"]


def show(label, got, expect=None):
    ok = "" if expect is None else ("PASS" if got == expect else "FAIL (متوقع %s)" % (expect,))
    print("%-58s = %-22s %s" % (label, got, ok))


def guard(call, who=A):
    sql = ("select set_config('request.jwt.claim.sub','%s',false); "
           "select set_config('request.jwt.claim.role','authenticated',false); "
           "drop table if exists _g; create temp table _g(res text); "
           "do $do$ begin begin perform %s; insert into _g values ('no guard'); "
           "exception when others then insert into _g values (sqlerrm); end; end $do$; "
           "select '<<<'||res||'>>>' from _g;" % (who, call))
    out = srv.psql(sql) or ""
    return out.split("<<<", 1)[1].split(">>>", 1)[0] if "<<<" in out else "ERR " + out[:200]


# ---------------- 1-5) سجل الجرد ----------------
show("1) الحلاق مش قادر يسجّل جرد", guard("count_run_log('stock', 5)"), "غير مصرح")
show("2) نوع جرد غلط", guard("count_run_log('x', 5)", OWNER), "نوع الجرد غلط")
_run("select count_run_log('stock', 42)", OWNER)
row = qj("select count(*) n, max(items) items, max(gap) gap from count_runs where day=biz_today()")
show("3) سطر جرد اتكتب والفرق صفر", [row["n"], row["items"], float(row["gap"])], [1, 42, 0.0])
srv.psql("insert into stock_movements(product_id, qty, reason) values ((select min(id) from products), -3, 'count');")
_run("select count_run_log('stock', 42)", OWNER)
row = qj("select count(*) n, max(gap) gap from count_runs where day=biz_today()")
show("4) الفرق بيتحسب من حركة اليوم نفسها", [row["n"], float(row["gap"])], [2, 3.0])
srv.psql("delete from count_runs;")
_run("select mgr_scan()", OWNER)
show("5) المسح اليومي بيشوف مهمة الجرد", val("select count(*) from mgr_tasks where kind='stock_recon'"), 1)
show("   مهمة جرد واحدة للمسئول", val("select count(*) from mgr_tasks where kind='stock_recon' and staff_id='%s'" % MGR), 1)
show("   من غير جرد: النظام مش مثبتها", val("select mgr_verify('stock_recon',null,null,biz_today())->>'ok'"), "false")

# ---------------- 6-7) مهمة الجرد بتتقفل لوحدها أول ما الجرد يتسجّل ----------------
srv.psql("delete from count_runs; delete from mgr_tasks where kind='stock_recon';")
_run("select mgr_scan()", OWNER)
show("6) قبل الجرد: مفتوحة", val("select status from mgr_tasks where kind='stock_recon'"), "open")
_run("select mgr_my()", MGR)
show("   لسه مفتوحة بعد ما فتح شاشته", val("select status from mgr_tasks where kind='stock_recon'"), "open")
_run("select count_run_log('shop', 19)", OWNER)
_run("select mgr_my()", MGR)
show("7) بعد ما سجّل الجرد: اتقفلت لوحدها", val("select status from mgr_tasks where kind='stock_recon'"), "confirmed")

# ---------------- 8-12) أرقام الحلاق من الفواتير ----------------
srv.psql("insert into customers(name, phone) values ('ع1','0101'),('ع2','0102'),('ع3','0103'),('ع4','0104'),('ع5','0105'),('ع6','0106');")
srv.psql("""insert into invoices(customer_id, barber_id, created_at, subtotal, discount, total, payment_method)
  select c.id, '%s', now(), 100, 0, 100, 'cash' from (select id from customers order by id limit 5) c;""" % A)
c6 = qj("select (p_sw_verify(d,'%s',biz_today())->>'ok') ok, (p_sw_verify(d,'%s',biz_today())->>'have') have from staff_ch_defs d where title like '٦%%'" % (A, A))
show("8) ٥ عملاء من ٦ — النظام رافض", [c6["ok"], c6["have"]], ["false", "5"])
show("9) «خلّصت» بترفض برسالة فيها الرقم", guard("staff_ch_claim((select id from staff_ch_defs where title like '٦%%' order by id limit 1))", A), "لسه ماوصلتش للرقم النهارده — النظام شايف 5 من 6")
srv.psql("insert into invoices(customer_id, barber_id, created_at, subtotal, discount, total, payment_method) select max(id), '%s', now(), 100,0,100,'cash' from customers;" % A)
show("10) بقوا ٦ — النظام موافق", qj("select (p_sw_verify(d,'%s',biz_today())->>'ok') ok from staff_ch_defs d where title like '٦%%' order by d.id limit 1" % A)["ok"], "true")
show("11) وبقى يقدر يعلّم خلّصت", guard("staff_ch_claim((select id from staff_ch_defs where title like '٦%%' order by id limit 1))", A), "no guard")
srv.psql("""insert into invoices(customer_id, barber_id, created_at, subtotal, discount, total, payment_method) values (null,'%s',now(),50,0,50,'cash');""" % A)
srv.psql("""insert into invoice_items(invoice_id, item_type, item_id, name, qty, unit_price)
  select id,'service',1,'حلاقة',1,50 from invoices where barber_id='%s' and customer_id is null;""" % A)
show("12) خدمة واحدة متسجلة = ١ من ١٠", qj("select (p_sw_verify(d,'%s',biz_today())->>'have') have from staff_ch_defs d where title like 'حلق%%' order by d.id limit 1" % A)["have"], "1")

# ---------------- 13-17) عجلة المساعدين لوحدها ----------------
show("13) المساعد: العجلة مقفولة افتراضيًا", val("select staff_ch_me()->>'on'", ASSIST), "false")
show("14) الحلاق: العجلة زي ما هي شغّالة", val("select staff_ch_me()->>'on'", A), "true")
srv.psql("""insert into staff_ch_log(def_id, staff_id, title, day, status) select id,'%s',title,biz_today(),'confirmed' from staff_ch_defs where role='assistant' limit 1;""" % ASSIST)
show("15) المساعد مش قادر يلفّ العجلة", guard("staff_ch_spin((select id from staff_ch_log where staff_id='%s' limit 1))" % ASSIST, ASSIST), "عجلة الموظفين مش شغّالة دلوقتي")
srv.psql("insert into app_settings(key, value) values ('staff_wheel_assistant','true'::jsonb) on conflict (key) do update set value = excluded.value;")
show("16) المفتاح بيفتحها للمساعد", val("select staff_ch_me()->>'on'", ASSIST), "true")
show("   والحلاق لسه شغّالة", val("select staff_ch_me()->>'on'", A), "true")


# ---------------- 18-19) مهمة المساعد اللي بتظهر لما تكون حقيقية ----------------
srv.psql("update products set stock = min_stock + 10;")
show("18) مفيش صنف ناقص: مهمة المساعد مش ظاهرة", val("select count(*) from jsonb_array_elements(staff_ch_me()->'list') l where l->>'title' like 'أصناف تحت%%'", ASSIST), 0)
srv.psql("update products set stock = min_stock where id = (select min(id) from products);")
show("19) صنف نزل تحت الحد: المهمة ظهرت", val("select count(*) from jsonb_array_elements(staff_ch_me()->'list') l where l->>'title' like 'أصناف تحت%%'", ASSIST), 1)
show("   والحلاق مش شايفها", val("select count(*) from jsonb_array_elements(staff_ch_me()->'list') l where l->>'title' like 'أصناف تحت%%'", A), 0)

priv = srv.psql("""select string_agg(p.proname||':'||r.rolname||'='||has_function_privilege(r.rolname, p.oid, 'EXECUTE')::text, ' ')
  from pg_proc p, pg_roles r where p.pronamespace='public'::regnamespace
   and p.proname in ('count_run_log','p_sw_verify','staff_ch_claim') and r.rolname in ('anon','authenticated')""") or ""
print("   الصلاحيات:", priv.strip())
show("17) مفيش دالة جرد مفتوحة للـ anon", [x for x in priv.split() if x.endswith("=true") and ":anon=" in x], [])
