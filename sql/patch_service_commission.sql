-- نسبة عمولة لكل خدمة (اختيارية) — تتسجل على بند الفاتورة وقت الإصدار
-- الفواتير القديمة ما بتتغيرش: comm_pct على البنود القديمة NULL = نسبة الحلاق زي ما كانت.
alter table public.services add column if not exists comm_pct numeric check (comm_pct is null or (comm_pct >= 0 and comm_pct <= 100));
alter table public.invoice_items add column if not exists comm_pct numeric check (comm_pct is null or (comm_pct >= 0 and comm_pct <= 100));

-- لقطة النسبة وقت إدخال البند
create or replace function public.trg_item_comm_snap() returns trigger language plpgsql security definer set search_path=public as $f$
begin
  if new.item_type = 'service' and new.comm_pct is null then
    select s.comm_pct into new.comm_pct from services s where s.id = new.item_id;
  end if;
  return new;
end $f$;
drop trigger if exists aa_item_comm_snap on public.invoice_items;
create trigger aa_item_comm_snap before insert on public.invoice_items for each row execute function public.trg_item_comm_snap();

-- فرق العمولة للفاتورة = Σ صافي البند × (نسبة البند − نسبة الحلاق)/100 للبنود اللي ليها نسبة فقط
create or replace function public.inv_comm_adj(p_inv bigint, p_barber_pct numeric) returns numeric
language sql stable security definer set search_path=public as $f$
  select coalesce(sum(
    greatest(ii.unit_price*ii.qty - coalesce(ii.assistant_cut,0) - coalesce(ii.mat_cost,0), 0)
    * case when coalesce(i.subtotal,0) > 0 then i.total / i.subtotal else 1 end
    * (ii.comm_pct - coalesce(p_barber_pct,0)) / 100), 0)
  from invoice_items ii join invoices i on i.id = ii.invoice_id
  where ii.invoice_id = p_inv and ii.comm_pct is not null;
$f$;
revoke all on function public.inv_comm_adj(bigint,numeric) from public, anon;
grant execute on function public.inv_comm_adj(bigint,numeric) to authenticated;

-- تعديل دوال التقارير والتسويات (استبدال نصي بحراسة: يفشل لو الدالة اتغيرت)
do $do$
declare r record; d text; c int; k int;
begin
  for r in select * from (values
    ($a$staff_summary(uuid,timestamptz,timestamptz)$a$,$a$coalesce(v_p,0) / 100;$a$,$a$coalesce(v_p,0) / 100 + coalesce((select sum(inv_comm_adj(i.id, coalesce(v_p,0))) from invoices i where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to), 0);$a$,1),
    ($a$staff_statement(uuid,timestamptz,timestamptz)$a$,$a$* coalesce(pr.commission_pct, 0) / 100, 2),$a$,$a$* coalesce(pr.commission_pct, 0) / 100 + inv_comm_adj(i.id, coalesce(pr.commission_pct, 0)), 2),$a$,1),
    ($a$staff_cuts_list(uuid,timestamptz,timestamptz)$a$,$a$* v_pct / 100 end$a$,$a$* v_pct / 100 + inv_comm_adj(i.id, v_pct) end$a$,1),
    ($a$report_data_base(timestamptz,timestamptz)$a$,$a$select coalesce(sum(s.sales * coalesce(pr.commission_pct,0) / 100),0) into v_comm$a$,$a$select coalesce(sum(s.sales * coalesce(pr.commission_pct,0) / 100),0) + coalesce((select sum(inv_comm_adj(i2.id, coalesce(p2.commission_pct,0))) from invoices i2 join profiles p2 on p2.id = i2.barber_id where i2.created_at >= p_from and i2.created_at < p_to), 0) into v_comm$a$,1),
    ($a$report_data_base(timestamptz,timestamptz)$a$,$a$* coalesce(pr.commission_pct,0) / 100 comm,$a$,$a$* coalesce(pr.commission_pct,0) / 100 + coalesce((select sum(inv_comm_adj(i3.id, coalesce(pr.commission_pct,0))) from invoices i3 where i3.barber_id = pr.id and i3.created_at >= p_from and i3.created_at < p_to), 0) comm,$a$,1),
    ($a$full_report_base(timestamptz,timestamptz)$a$,$a$round(coalesce(sales.net,0) * coalesce(pr.commission_pct,0) / 100, 2) end comm,$a$,$a$round(coalesce(sales.net,0) * coalesce(pr.commission_pct,0) / 100 + coalesce((select sum(inv_comm_adj(i4.id, coalesce(pr.commission_pct,0))) from invoices i4 where i4.barber_id = pr.id and i4.created_at >= p_from and i4.created_at < p_to), 0), 2) end comm,$a$,1),
    ($a$owner_dashboard(date,date,text)$a$,$a$end as pct$a$,$a$end as pct, case when i.barber_id is null then 0 else inv_comm_adj(i.id, coalesce(ic.pct, p.commission_pct, 0)) end as adj$a$,1),
    ($a$owner_dashboard(date,date,text)$a$,$a$coalesce(round(sum((total - mc) * pct / 100), 2), 0)$a$,$a$coalesce(round(sum((total - mc) * pct / 100 + adj), 2), 0)$a$,2),
    ($a$owner_dashboard(date,date,text)$a$,$a$* coalesce(ic.pct, p.commission_pct, 0) / 100), 2), 0)$a$,$a$* coalesce(ic.pct, p.commission_pct, 0) / 100 + inv_comm_adj(i.id, coalesce(ic.pct, p.commission_pct, 0))), 2), 0)$a$,1),
    ($a$service_profit(date,date)$a$,$a$ii.unit_price * ii.qty as gross, i.subtotal, i.discount,$a$,$a$ii.unit_price * ii.qty as gross, ii.comm_pct as cpct, i.subtotal, i.discount,$a$,1),
    ($a$service_profit(date,date)$a$,$a$* c.pct / 100) as commission$a$,$a$* coalesce(c.cpct, c.pct) / 100) as commission$a$,1),
    ($a$staff_performance(date,date)$a$,$a$coalesce(ic.pct, pr.commission_pct, 0) as pct$a$,$a$coalesce(ic.pct, pr.commission_pct, 0) as pct, inv_comm_adj(i.id, coalesce(ic.pct, pr.commission_pct, 0)) as adj$a$,1),
    ($a$staff_performance(date,date)$a$,$a$sum(greatest(total - acut - mc, 0) * pct / 100) as commission$a$,$a$sum(greatest(total - acut - mc, 0) * pct / 100 + adj) as commission$a$,1),
    ($a$export_report(text,date,date)$a$,$a$else round((i.total - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(b.commission_pct, 0) / 100, 2) end$a$,$a$else round((i.total - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(b.commission_pct, 0) / 100 + inv_comm_adj(i.id, coalesce(b.commission_pct, 0)), 2) end$a$,1),
    ($a$export_report(text,date,date)$a$,$a$else round(sum(i.total - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(b.commission_pct, 0) / 100, 2) end$a$,$a$else round(sum(i.total - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(b.commission_pct, 0) / 100 + coalesce(sum(inv_comm_adj(i.id, coalesce(b.commission_pct, 0))), 0), 2) end$a$,1)
  ) v(sig,o,n,k) loop
    d := pg_get_functiondef(r.sig::regprocedure);
    if position('inv_comm_adj' in r.n) > 0 and position(r.n in d) > 0 then continue; end if; -- مطبق قبل كده
    c := (length(d)-length(replace(d,r.o,'')))/length(r.o);
    if c <> r.k then raise exception 'anchor mismatch in %: found % expected %', r.sig, c, r.k; end if;
    d := replace(d, r.o, r.n);
    execute d;
  end loop;
end $do$;

-- 20% للخدمات المطلوبة
update public.services set comm_pct = 20 where id in (15,27,50,51,52, 21, 23, 20);
