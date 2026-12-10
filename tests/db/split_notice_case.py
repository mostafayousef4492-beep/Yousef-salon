#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""split_notice_case.py — فاتورة واحدة بحلاقين: هل كل حلاق بياخد إشعار عمولته لوحده؟

بيشغّل على قاعدة محلية مؤقتة (/tmp/mgr_pg) — مش على بيانات المحل.
"""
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
srv.psql("alter table public.invoices add column if not exists promo text;"
         " alter table public.invoices add column if not exists comm_base numeric(10,2);")
for patch in ["sql/patch_staff_notices.sql", "sql/patch_split_barbers.sql"]:
    r = srv.psql(open("/tmp/salon/" + patch, encoding="utf-8").read()) or ""
    print("patch", patch, "->", ("ERROR " + r[:400]) if "ERROR" in r else "OK")

srv.psql(SEED.format(OWNER=OWNER, BARBER_A=A, BARBER_B=B, ASSIST=ASSIST))
srv.psql("""
insert into business_days(day, opened_at, opened_by) values (biz_today(), now(), '%s') on conflict do nothing;
""" % (OWNER))
print("materials cleanup ->", srv.psql("delete from materials;") or "OK")  # أرقام صافية


def _run(sql, who=OWNER):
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
    print("%-56s = %-20s %s" % (label, got, ok))


def checkout(items, barber=None, pct=0, fx=0, method="cash"):
    return val("select pos_checkout(%s,%s,%s::jsonb,%s,%s,'%s')" %
               ("null", "null" if barber is None else "'%s'" % barber,
                "'%s'" % json.dumps(items), pct, fx, method))


def notices(inv):
    return qj("select coalesce(jsonb_agg(jsonb_build_object('s',staff_id,'a',amount) "
              "order by amount desc),'[]'::jsonb) as v from staff_notices where invoice_id=%s and cancelled_at is null" % inv)["v"]


print("\n=== 1) فاتورة واحدة، حلاقين، كل خدمة على حلاقها (رأس الفاتورة = حلاق أ) ===")
inv1 = checkout([{"type": "service", "id": 9001, "qty": 1, "barber": A},   # 100 × 40%
                 {"type": "service", "id": 9003, "qty": 1, "barber": B}],  # 50  × 35%
                barber=A)
show("invoice no", inv1)
show("total", val("select total from invoices where id=%s" % inv1), 150)
show("header barber = أ", val("select barber_id::text from invoices where id=%s" % inv1) == A, True)
show("item barbers", val("select count(distinct barber_id) from invoice_items where invoice_id=%s" % inv1), 2)
show("invoice_barber_commission rows", val("select count(*) from invoice_barber_commission(%s)" % inv1), 2)
n1 = notices(inv1)
print("   notices:", n1)
show("عدد الإشعارات", len(n1), 2)
show("إشعار أ", [x["a"] for x in n1 if x["s"] == A], [40.00])
show("إشعار ب", [x["a"] for x in n1 if x["s"] == B], [17.50])
show("مجموع الإشعارات", val("select sum(amount) from staff_notices where invoice_id=%s" % inv1), 57.50)
show("= مجموع عمولة بنود الفاتورة", val("select round(sum(comm),2) from inv_line_comm(now()-interval '1 day', now()+interval '1 day') where invoice_id=%s" % inv1), 57.50)

print("\n=== 2) خصم على الفاتورة كلها: بيتوزع على البندين بنفس نسبته ===")
inv2 = checkout([{"type": "service", "id": 9001, "qty": 1, "barber": A},
                 {"type": "service", "id": 9003, "qty": 1, "barber": B}],
                barber=A, fx=30)
show("total بعد الخصم", val("select total from invoices where id=%s" % inv2), 120)
n2 = notices(inv2)
print("   notices:", n2)
show("إشعار أ (80×40%)", [x["a"] for x in n2 if x["s"] == A], [32.00])
show("إشعار ب (40×35%)", [x["a"] for x in n2 if x["s"] == B], [14.00])
show("مجموع", val("select sum(amount) from staff_notices where invoice_id=%s" % inv2), 46.00)

print("\n=== 3) مساعد على بند واحد: نصيبه بيتخصم من حلاق البند بس ===")
inv3 = checkout([{"type": "service", "id": 9001, "qty": 1, "barber": A, "assistant": ASSIST},
                 {"type": "service", "id": 9003, "qty": 1, "barber": B}],
                barber=A)
n3 = notices(inv3)
print("   notices:", n3)
show("إشعار أ ((100−10)×40%)", [x["a"] for x in n3 if x["s"] == A], [36.00])
show("إشعار ب (50×35%)", [x["a"] for x in n3 if x["s"] == B], [17.50])

print("\n=== 4) فاتورة حلاق واحد زي زمان: إشعار واحد بنفس المعادلة القديمة ===")
inv4 = checkout([{"type": "service", "id": 9001, "qty": 1}], barber=A)
n4 = notices(inv4)
print("   notices:", n4)
show("إشعار واحد", len(n4), 1)
show("قيمته 100×40%", [x["a"] for x in n4], [40.00])

print("\n=== 5) الفجوة: رأس الفاتورة من غير حلاق والبنود عليها حلاقين ===")
inv5 = checkout([{"type": "service", "id": 9001, "qty": 1, "barber": A},
                 {"type": "service", "id": 9003, "qty": 1, "barber": B}],
                barber=None)
show("header barber", val("select coalesce(barber_id::text,'null') from invoices where id=%s" % inv5))
show("العمولة محسوبة في الدالة", val("select count(*) from invoice_barber_commission(%s)" % inv5), 2)
show("إشعارات فعليًا (الترigger بيرفض)", val("select count(*) from staff_notices where invoice_id=%s" % inv5), 0)

print("\n=== 6) بعد سطر الإصلاح (patch_notice_split_fix.sql): نفس الفاتورة بتطلع إشعارين ===")
r6 = srv.psql(open("/tmp/salon/sql/patch_notice_split_fix.sql", encoding="utf-8").read()) or ""
print("   patch ->", ("ERROR " + r6[:300]) if "ERROR" in r6 else "OK")
inv6 = checkout([{"type": "service", "id": 9001, "qty": 1, "barber": A},
                 {"type": "service", "id": 9003, "qty": 1, "barber": B}],
                barber=None)
n6 = notices(inv6)
print("   notices:", n6)
show("إشعارات بعد الإصلاح", len(n6), 2)
show("مجموع", val("select sum(amount) from staff_notices where invoice_id=%s" % inv6), 57.50)
show("الفاتورة القديمة (2476-شبه) لسه من غير حلاق = 0", val("select count(*) from staff_notices where invoice_id=%s" % inv5), 0)

print("\n=== 7) العمولة على فاتورة من غير أي حلاق خالص (زي 2476) ===")
inv7 = checkout([{"type": "service", "id": 9001, "qty": 1}, {"type": "service", "id": 9003, "qty": 1}], barber=None)
show("invoice", inv7)
show("total", val("select total from invoices where id=%s" % inv7), 150)
show("إشعارات", val("select count(*) from staff_notices where invoice_id=%s" % inv7), 0)
show("pos_checkout رفض؟", "لأ — الفاتورة اتسجلت", "لأ — الفاتورة اتسجلت")

print("\n=== 8) توزيع الحلاقين على الشاشة: open_invoices.barbers ===")
show("عمود barbers موجود", val("select count(*)>0 from information_schema.columns "
                               "where table_name='open_invoices' and column_name='barbers'"), True)
