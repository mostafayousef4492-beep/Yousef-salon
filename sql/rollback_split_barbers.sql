-- rollback_split_barbers.sql — رجوع فاتورة الحلاقين المتعددين
-- بيرجّع الدوال من النسخة اللي اتخدت لحظة التركيب (جدول _rb_split_barbers)،
-- يعني بيرجّع اللي كان شغال فعلًا على القاعدة، مش نسخة من الريبو.
-- ملاحظة: أي بند اتحدد له حلاق بعد التركيب هيفقد الحلاق لما العمود يتمسح.
do $rb$
declare r record;
begin
  if to_regclass('public._rb_split_barbers') is null then
    raise exception 'مفيش نسخة احتياطية (_rb_split_barbers) — مش هينفع الرجوع من غيرها';
  end if;
  for r in select def from public._rb_split_barbers order by ord loop
    execute r.def;
  end loop;
end $rb$;

drop function if exists public.inv_line_comm(timestamp with time zone, timestamp with time zone);
drop function if exists public.inv_barber_comm(bigint, uuid);
drop function if exists public.inv_comm_invoice(bigint);
drop function if exists public.inv_comm_by_barber(timestamp with time zone, timestamp with time zone);
alter table public.invoice_items drop column if exists barber_id;
alter table public.open_invoices drop column if exists barbers;
