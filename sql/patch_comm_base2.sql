-- ============================================================================
-- أساس عمولة الفاتورة قابل للتحديد لكل فاتورة (invoices.comm_base)
-- الفاتورة اللي comm_base بتاعها فاضي (كل الفواتير الحالية) العمولة بتتحسب على
-- إجمالي الفاتورة زي الأصل بالحرف. لو اتسجل رقم، العمولة بتتحسب عليه هو.
-- مثال: فاتورة اتاخد فيها 200 على خدمات بـ120 وعايزين العمولة على ال120:
--   update invoices set comm_base = 120 where no = 2469;
-- المبيعات والخزنة والدرج ما بيتلمسوش: total زي ما هو.
-- الرجوع: sql/rollback_comm_base2.sql
-- ============================================================================
begin;
set check_function_bodies = off;

alter table public.invoices add column if not exists comm_base numeric(10,2);


-- ---- inv_comm_adj ----
CREATE OR REPLACE FUNCTION public.inv_comm_adj(p_inv bigint, p_barber_pct numeric)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(sum(
    greatest(ii.unit_price*ii.qty - coalesce(ii.assistant_cut,0) - coalesce(ii.mat_cost,0), 0)
    * case when coalesce(i.subtotal,0) > 0 then coalesce(i.comm_base, i.total) / i.subtotal else 1 end
    * (ii.comm_pct - coalesce(p_barber_pct,0)) / 100), 0)
  from invoice_items ii join invoices i on i.id = ii.invoice_id
  where ii.invoice_id = p_inv and ii.comm_pct is not null;
$function$
;


-- ---- staff_summary ----
CREATE OR REPLACE FUNCTION public.staff_summary(p_staff uuid, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS TABLE(sales numeric, cuts bigint, commission numeric, bonuses numeric, advances numeric, deductions numeric, net numeric, assistant_cuts numeric, salary numeric, who text, assisted bigint)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_s numeric; v_n bigint; v_p numeric; v_b numeric; v_a numeric; v_d numeric; v_c numeric; v_self boolean;
        v_role user_role; v_w numeric := 0; v_sal numeric; v_salp numeric; v_ac numeric; v_as bigint; v_created timestamptz; v_sb numeric;
begin
  if not (auth.uid() = p_staff or is_mgr()) then raise exception 'غير مصرح'; end if;
  v_self := auth.uid() = p_staff and not is_mgr();
  select pr.role, pr.commission_pct, pr.salary, pr.created_at into v_role, v_p, v_sal, v_created from profiles pr where pr.id = p_staff;
  select coalesce(sum(t.amount) filter (where t.kind='bonus' and coalesce(t.note,'') not like 'أجر يوم%'),0), coalesce(sum(t.amount) filter (where t.kind='advance'),0),
         coalesce(sum(t.amount) filter (where t.kind='deduction'),0), coalesce(sum(t.amount) filter (where t.kind='bonus' and coalesce(t.note,'') like 'أجر يوم%'),0) into v_b, v_a, v_d, v_w
    from staff_transactions t where t.staff_id = p_staff and t.created_at >= p_from and t.created_at < p_to;
  v_salp := case when v_role = 'assistant' then 0 else salary_part_for(p_staff, v_sal, greatest(p_from, v_created), p_to) end; /* p22_wage */
  v_salp := v_salp + v_w;
  if v_role = 'assistant' then
    select count(*) into v_as from invoice_items ii join invoices i on i.id = ii.invoice_id
      where ii.assistant_id = p_staff and i.created_at >= p_from and i.created_at < p_to;
    return query select null::numeric, null::bigint, null::numeric,
      case when v_self and not has_perm('view_own_finance') then null else v_b end,
      case when v_self and not has_perm('view_own_finance') then null else v_a end,
      case when v_self and not has_perm('view_own_finance') then null else v_d end,
      case when v_self and not has_perm('view_own_finance') then null else v_salp + v_b - v_a - v_d end,
      null::numeric,
      case when v_self and not has_perm('view_own_finance') then null else v_salp end,
      'assistant'::text, v_as;
    return;
  end if;
  select coalesce(sum(i.total),0), count(*) into v_s, v_n from invoices i
    where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to;
  -- أساس العمولة: comm_base لو متسجل للفاتورة، وإلا إجمالي الفاتورة
  select coalesce(sum(coalesce(i.comm_base, i.total)),0) into v_sb from invoices i
    where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to;
  select coalesce(sum(ii.assistant_cut),0) into v_ac from invoice_items ii join invoices i on i.id = ii.invoice_id
    where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to;
  v_c := (v_sb - v_ac - coalesce((select sum(ii.unit_price * ii.qty) from invoice_items ii join invoices i on i.id = ii.invoice_id
        where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to and ii.item_type = 'service' and ii.item_id = 0 and ii.name = 'خدمة خارج المحل'), 0) - coalesce((select sum(ii.mat_cost) from invoice_items ii join invoices i on i.id = ii.invoice_id where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to), 0)) * coalesce(v_p,0) / 100 + coalesce((select sum(inv_comm_adj(i.id, coalesce(v_p,0))) from invoices i where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to), 0);
  return query select
    case when v_self and not has_perm('view_own_sales') then null else v_s end,
    case when v_self and not has_perm('view_own_sales') then null else v_n end,
    case when v_self and not has_perm('view_own_commission') then null else v_c end,
    case when v_self and not has_perm('view_own_finance') then null else v_b end,
    case when v_self and not has_perm('view_own_finance') then null else v_a end,
    case when v_self and not has_perm('view_own_finance') then null else v_d end,
    case when v_self and not (has_perm('view_own_finance') and has_perm('view_own_commission')) then null else v_c + v_salp + v_b - v_a - v_d end,
    case when v_self and not has_perm('view_own_commission') then null else v_ac end,
    case when v_self and not has_perm('view_own_finance') then null else v_salp end, v_role::text, null::bigint;
end $function$
;


-- ---- staff_statement ----
CREATE OR REPLACE FUNCTION public.staff_statement(p_staff uuid, p_from timestamp with time zone DEFAULT NULL::timestamp with time zone, p_to timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  tz text := my_tz(); pr record;
  v_to timestamptz := coalesce(p_to, now());
  v_from timestamptz := coalesce(p_from, '-infinity'::timestamptz);
  v_start date; v_end date;
  v_open numeric; v_cr numeric; v_db numeric; v_close numeric; v_rows jsonb;
begin
  if not (auth.uid() = p_staff or is_mgr()) then raise exception 'غير مصرح'; end if;
  if auth.uid() = p_staff and not is_mgr() and not has_perm('view_own_finance') then raise exception 'غير مصرح'; end if;
  select id, full_name, role, commission_pct, salary, created_at into pr from profiles where id = p_staff;
  if not found then raise exception 'الموظف غير موجود'; end if;
  v_start := (pr.created_at at time zone tz)::date;
  v_end := ((least(v_to, now())) at time zone tz)::date - 1;   -- نفس منطق الحساب الحالي: اليوم الجاري بيتحسب بكرة

  with e0 as (
    select (g.d at time zone tz) as ts, 'salary'::text as kind,
           ('راتب يوم ' || to_char(g.d, 'YYYY-MM-DD'))::text as label,
           round(coalesce(pr.salary, 0) / extract(day from (date_trunc('month', g.d) + interval '1 month' - interval '1 day')), 2) as credit,
           0::numeric as debit, null::bigint as ref
      from generate_series(v_start::timestamp, v_end::timestamp, interval '1 day') g(d)
     where coalesce(pr.salary, 0) > 0 and (g.d at time zone tz) < v_to /* p19_att_skip */
       and not exists (select 1 from staff_transactions w where w.staff_id = p_staff and w.kind::text = 'bonus' and w.note = 'أجر يوم ' || to_char(g.d, 'YYYY-MM-DD')) /* p24_dedupe */
       and not exists (select 1 from staff_pay_profile pp where pp.staff_id = p_staff and pp.att_from is not null and g.d::date >= pp.att_from and (pp.att_to is null or g.d::date < pp.att_to))
    union all
    select i.created_at, 'commission', 'عمولة فاتورة #' || i.no,
           round((coalesce(i.comm_base, i.total) - coalesce((select sum(ii.assistant_cut) from invoice_items ii where ii.invoice_id = i.id), 0) - coalesce((select sum(ii.mat_cost) from invoice_items ii where ii.invoice_id = i.id), 0)) * coalesce(pr.commission_pct, 0) / 100 + inv_comm_adj(i.id, coalesce(pr.commission_pct, 0)), 2),
           0::numeric, i.id
      from invoices i
     where i.barber_id = p_staff and pr.role::text <> 'assistant' and i.created_at < v_to
    union all
    select t.created_at,
           case when t.note like 'أجر يوم%' then 'wage'
                when t.note like 'تسوية ساعات%' or t.note like 'تسوية حضور%' then 'adj'
                when t.kind = 'bonus' then 'deposit'
                when t.kind = 'advance' then 'withdraw' else 'deduction' end,
           coalesce(nullif(t.note, ''), case t.kind when 'bonus' then 'إيداع / مكافأة' when 'advance' then 'سحب' else 'خصم' end),
           case when t.kind = 'bonus' then t.amount else 0::numeric end,
           case when t.kind = 'bonus' then 0::numeric else t.amount end, t.id
      from staff_transactions t where t.staff_id = p_staff and t.amount > 0 and t.created_at < v_to
    union all
    select sp.created_at, 'payout', 'صرف راتب' || coalesce(' — ' || nullif(sp.note, ''), ''), 0::numeric, sp.amount, sp.id
      from salary_payments sp where sp.staff_id = p_staff and sp.created_at < v_to
    union all
    select ss.created_at, 'settle', 'تسوية حساب — ' || ss.reason, 0::numeric, ss.amount, ss.id
      from staff_settlements ss where ss.staff_id = p_staff and ss.salary_payment_id is null and ss.created_at < v_to
  ),
  e as (select e0.*, row_number() over (order by e0.ts, e0.kind, e0.ref) as ord from e0),
  s as (select e.*, sum(e.credit - e.debit) over (order by e.ts, e.ord) as bal from e)
  select coalesce(sum(credit - debit) filter (where ts < v_from), 0),
         coalesce(sum(credit) filter (where ts >= v_from), 0),
         coalesce(sum(debit) filter (where ts >= v_from), 0),
         coalesce(sum(credit - debit), 0),
         coalesce(jsonb_agg(jsonb_build_object('at', ts, 'kind', kind, 'label', label, 'credit', credit, 'debit', debit, 'balance', bal, 'ref', ref)
                            order by ts, ord) filter (where ts >= v_from), '[]'::jsonb)
    into v_open, v_cr, v_db, v_close, v_rows
    from s;

  return jsonb_build_object('staff', jsonb_build_object('id', pr.id, 'name', pr.full_name, 'role', pr.role::text),
    'from', p_from, 'to', v_to, 'opening', v_open, 'credits', v_cr, 'debits', v_db, 'closing', v_close, 'entries', v_rows);
end $function$
;


-- ---- staff_cuts_list ----
CREATE OR REPLACE FUNCTION public.staff_cuts_list(p_staff uuid, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS TABLE(invoice_id bigint, at timestamp with time zone, customer text, services text, total numeric, commission numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_pct numeric; v_self boolean;
begin
  if not (auth.uid() = p_staff or is_mgr()) then raise exception 'غير مصرح'; end if;
  v_self := auth.uid() = p_staff and not is_mgr();
  select coalesce(pr.commission_pct, 0) into v_pct from profiles pr where pr.id = p_staff;
  return query
    select i.id, i.created_at, coalesce(c.name, 'عميل عابر')::text,
           coalesce((select string_agg(ii.name, ' + ' order by ii.id) from invoice_items ii where ii.invoice_id = i.id and ii.item_type = 'service'), '')::text,
           case when v_self and not has_perm('view_own_sales') then null else i.total end,
           case when v_self and not has_perm('view_own_commission') then null
                else (coalesce(i.comm_base, i.total) - coalesce((select sum(ii.assistant_cut) from invoice_items ii where ii.invoice_id = i.id), 0)
                              - coalesce((select sum(ii.unit_price * ii.qty) from invoice_items ii where ii.invoice_id = i.id and ii.item_type = 'service' and ii.item_id = 0 and ii.name = 'خدمة خارج المحل'), 0) - coalesce((select sum(ii.mat_cost) from invoice_items ii where ii.invoice_id = i.id), 0)) * v_pct / 100 + inv_comm_adj(i.id, v_pct) end
      from invoices i left join customers c on c.id = i.customer_id
     where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to
     order by i.created_at desc limit 300;
end $function$
;


-- ---- staff_performance ----
CREATE OR REPLACE FUNCTION public.staff_performance(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); v_from timestamptz; v_to timestamptz; r jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then raise exception 'الفترة غير صحيحة'; end if;
  v_from := (p_from::timestamp) at time zone v_tz;
  v_to   := ((p_to + 1)::timestamp) at time zone v_tz;
  with inv as (
    select i.id, i.barber_id, i.customer_id, i.subtotal, coalesce(i.discount, 0) as discount, i.total, i.comm_base,
           coalesce((select sum(ii.assistant_cut) from invoice_items ii where ii.invoice_id = i.id), 0) as acut,
           coalesce((select sum(ii.mat_cost) from invoice_items ii where ii.invoice_id = i.id), 0) as mc,
           coalesce(ic.pct, pr.commission_pct, 0) as pct, inv_comm_adj(i.id, coalesce(ic.pct, pr.commission_pct, 0)) as adj
      from invoices i
      left join invoice_commissions ic on ic.invoice_id = i.id
      left join profiles pr on pr.id = i.barber_id
     where i.created_at >= v_from and i.created_at < v_to and i.barber_id is not null
  ), per as (
    select barber_id, count(*) as invoices, count(distinct customer_id) as customers,
           sum(total) as collected, sum(subtotal) as gross, sum(discount) as discounts,
           sum(greatest(coalesce(comm_base, total) - acut - mc, 0) * pct / 100 + adj) as commission
      from inv group by barber_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'staff_id', per.barber_id, 'name', coalesce(p.full_name, 'محذوف'), 'invoices', per.invoices, 'customers', per.customers,
           'collected', round(per.collected, 2), 'gross', round(per.gross, 2), 'discounts', round(per.discounts, 2),
           'discount_pct', case when per.gross > 0 then round(per.discounts / per.gross * 100, 1) else 0 end,
           'avg_invoice', case when per.invoices > 0 then round(per.collected / per.invoices, 2) else 0 end,
           'commission', round(per.commission, 2)) order by per.collected desc), '[]'::jsonb)
    into r from per left join profiles p on p.id = per.barber_id;
  return jsonb_build_object('from', p_from, 'to', p_to, 'rows', r);
end $function$
;


-- ---- owner_dashboard ----
CREATE OR REPLACE FUNCTION public.owner_dashboard(p_from date DEFAULT NULL::date, p_to date DEFAULT NULL::date, p_group text DEFAULT 'day'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tz text := my_tz();
  v_today date := biz_today();
  v_from date := coalesce(p_from, biz_today());
  v_to date := coalesce(p_to, coalesce(p_from, biz_today()));
  v_s timestamptz; v_e timestamptz;
  v_inactive int := coalesce((setting('inactive_days','45'::jsonb))::text::int, 45);
  v_vip int := (setting('tier_vip','3000'::jsonb))::text::int;
  v_sum jsonb; v_bk jsonb; v_series jsonb; v_services jsonb; v_products jsonb; v_barbers jsonb; v_seg jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_group is null or p_group not in ('day','week','month') then raise exception 'تجميع غير صحيح'; end if;
  if v_to < v_from then raise exception 'التاريخ غير صحيح'; end if;
  if v_to - v_from > 366 then raise exception 'الفترة أطول من سنة'; end if;
  v_s := v_from::timestamp at time zone v_tz;
  v_e := (v_to + 1)::timestamp at time zone v_tz;

  -- الملخص (المبيعات = إجمالي الفواتير بعد الخصم. صافي الإيراد = المبيعات − العمولات، قبل المصروفات وتكلفة المنتجات)
  with inv as (
    select i.total, i.comm_base, i.subtotal, i.discount, i.customer_id, coalesce((select sum(mx.mat_cost) from invoice_items mx where mx.invoice_id = i.id), 0) as mc,
           case when i.barber_id is null then 0 else coalesce(ic.pct, p.commission_pct, 0) end as pct, case when i.barber_id is null then 0 else inv_comm_adj(i.id, coalesce(ic.pct, p.commission_pct, 0)) end as adj
    from invoices i
    left join invoice_commissions ic on ic.invoice_id = i.id
    left join profiles p on p.id = i.barber_id
    where i.created_at >= v_s and i.created_at < v_e)
  select jsonb_build_object(
    'sales', coalesce(sum(total),0), 'gross', coalesce(sum(subtotal),0), 'discounts', coalesce(sum(discount),0),
    'invoices', count(*), 'customers', count(distinct customer_id),
    'avg_invoice', case when count(*) > 0 then round(sum(total) / count(*), 2) else null end,
    'commissions', coalesce(round(sum((coalesce(comm_base, total) - mc) * pct / 100 + adj), 2), 0),
    'net_revenue', coalesce(sum(total),0) - coalesce(round(sum((coalesce(comm_base, total) - mc) * pct / 100 + adj), 2), 0))
  into v_sum from inv;

  select jsonb_build_object(
    'bookings', count(*),
    'attended', count(*) filter (where a.status::text in ('checked_in','in_service','done')),
    'cancelled', count(*) filter (where a.status::text = 'cancelled'),
    'no_show', count(*) filter (where a.status::text = 'no_show'),
    'pending', count(*) filter (where a.status::text = 'upcoming'))
  into v_bk from appointments a
  where coalesce(a.day, (a.starts_at at time zone v_tz)::date) between v_from and v_to;
  v_sum := v_sum || v_bk;

  -- الرسم البياني (يومي/أسبوعي/شهري) مع ملء الفترات الفاضية
  select coalesce(jsonb_agg(jsonb_build_object('d', to_char(g.d, 'YYYY-MM-DD'), 'sales', coalesce(s.sales,0), 'invoices', coalesce(s.n,0),
           'customers', coalesce(s.c,0), 'bookings', coalesce(bk.n,0)) order by g.d), '[]'::jsonb)
  into v_series
  from generate_series(dash_bucket(v_from::timestamp, p_group), v_to::timestamp,
         case p_group when 'day' then interval '1 day' when 'week' then interval '7 days' else interval '1 month' end) as g(d)
  left join (select dash_bucket(i.created_at at time zone v_tz, p_group) as d, sum(i.total) as sales, count(*) as n, count(distinct i.customer_id) as c
             from invoices i where i.created_at >= v_s and i.created_at < v_e group by 1) s on s.d = g.d
  left join (select dash_bucket(coalesce(a.day, (a.starts_at at time zone v_tz)::date)::timestamp, p_group) as d, count(*) as n
             from appointments a where coalesce(a.day, (a.starts_at at time zone v_tz)::date) between v_from and v_to group by 1) bk on bk.d = g.d;

  -- الأكتر مبيعًا (قبل خصم الفاتورة)
  select coalesce(jsonb_agg(t order by t.revenue desc), '[]'::jsonb) into v_services from (
    select ii.name, sum(ii.qty)::int as qty, sum(ii.qty * ii.unit_price) as revenue
    from invoice_items ii join invoices i on i.id = ii.invoice_id
    where i.created_at >= v_s and i.created_at < v_e and ii.item_type = 'service'
    group by ii.item_id, ii.name order by revenue desc limit 5) t;
  select coalesce(jsonb_agg(t order by t.revenue desc), '[]'::jsonb) into v_products from (
    select ii.name, sum(ii.qty)::int as qty, sum(ii.qty * ii.unit_price) as revenue
    from invoice_items ii join invoices i on i.id = ii.invoice_id
    where i.created_at >= v_s and i.created_at < v_e and ii.item_type = 'product'
    group by ii.item_id, ii.name order by revenue desc limit 5) t;

  -- أداء الحلاقين
  select coalesce(jsonb_agg(b order by b.sales desc, b.name), '[]'::jsonb) into v_barbers from (
    select p.id, p.full_name as name,
      (select coalesce(sum(i.total),0) from invoices i where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as sales,
      (select count(*) from invoices i where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as invoices,
      (select count(distinct i.customer_id) from invoices i where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as customers,
      (select coalesce(sum(ii.qty),0) from invoice_items ii join invoices i on i.id = ii.invoice_id
         where i.barber_id = p.id and ii.item_type = 'service' and i.created_at >= v_s and i.created_at < v_e) as services,
      (select coalesce(round(sum((coalesce(i.comm_base, i.total) - coalesce((select sum(mx.mat_cost) from invoice_items mx where mx.invoice_id = i.id), 0)) * coalesce(ic.pct, p.commission_pct, 0) / 100 + inv_comm_adj(i.id, coalesce(ic.pct, p.commission_pct, 0))), 2), 0)
         from invoices i left join invoice_commissions ic on ic.invoice_id = i.id
         where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as commission,
      (select case when count(*) > 0 then round(sum(i.total) / count(*), 2) end from invoices i
         where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as avg_invoice,
      (select round(avg(r.rating), 2) from reviews r where r.barber_id = p.id and r.created_at >= v_s and r.created_at < v_e) as rating,
      (select count(*) from appointments a where a.barber_id = p.id
         and coalesce(a.day, (a.starts_at at time zone v_tz)::date) between v_from and v_to) as bookings
    from profiles p where p.role = 'barber') b;

  -- شرائح العملاء: جدد/عائدون حسب الفترة. VIP وغير النشطين حاليًا (مش مرتبطين بالفترة)
  with fv as (select i.customer_id, min(i.created_at) as first_at, max(i.created_at) as last_at
              from invoices i where i.customer_id is not null group by 1),
       act as (select distinct i.customer_id from invoices i
               where i.customer_id is not null and i.created_at >= v_s and i.created_at < v_e)
  select jsonb_build_object(
    'total', (select count(*) from customers),
    'new', (select count(*) from fv where fv.first_at >= v_s and fv.first_at < v_e),
    'returning', (select count(*) from act join fv on fv.customer_id = act.customer_id where fv.first_at < v_s),
    'vip', (select count(*) from customers c where c.lifetime_points >= v_vip),
    'inactive', (select count(*) from fv where fv.last_at < now() - make_interval(days => v_inactive)
                   and not exists (select 1 from appointments a where a.customer_id = fv.customer_id
                                   and a.status::text in ('upcoming','checked_in','in_service'))),
    'inactive_days', v_inactive)
  into v_seg;

  return jsonb_build_object(
    'range', jsonb_build_object('from', v_from, 'to', v_to, 'group', p_group, 'tz', v_tz),
    'summary', v_sum, 'series', v_series, 'top_services', v_services, 'top_products', v_products,
    'barbers', v_barbers, 'segments', v_seg);
end $function$
;


-- ---- report_data_base ----
CREATE OR REPLACE FUNCTION public.report_data_base(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); v_n int; v_rev numeric; v_disc numeric; v_cogs numeric; v_comm numeric; v_bon numeric; v_ded numeric; v_adv numeric; v_exp numeric;
        d1 date; d2 date; v_sal numeric; v_acut numeric;
begin
  if not (is_mgr() or has_perm('view_reports')) then raise exception 'غير مصرح'; end if;
  d1 := (p_from at time zone tz)::date; d2 := (p_to at time zone tz)::date;
  select count(*), coalesce(sum(total),0), coalesce(sum(discount),0) into v_n, v_rev, v_disc from invoices where created_at >= p_from and created_at < p_to;
  select coalesce(sum(p.cost * ii.qty),0) into v_cogs from invoice_items ii join invoices i on i.id = ii.invoice_id join products p on p.id = ii.item_id
    where ii.item_type = 'product' and i.created_at >= p_from and i.created_at < p_to;
  select coalesce(sum(s.sales * coalesce(pr.commission_pct,0) / 100),0) + coalesce((select sum(inv_comm_adj(i2.id, coalesce(p2.commission_pct,0))) from invoices i2 join profiles p2 on p2.id = i2.barber_id where i2.created_at >= p_from and i2.created_at < p_to), 0) into v_comm
    from (select barber_id, sum(coalesce(comm_base, total) - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = invoices.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = invoices.id), 0))) sales from invoices where created_at >= p_from and created_at < p_to and barber_id is not null group by barber_id) s join profiles pr on pr.id = s.barber_id;
  select coalesce(sum(salary_part_for(pr.id, pr.salary, p_from, p_to)),0) into v_sal from profiles pr where pr.role <> 'owner' and pr.salary > 0; /* p22_wage */
  v_sal := v_sal + coalesce((select sum(w.amount) from staff_transactions w where w.kind = 'bonus' and coalesce(w.note,'') like 'أجر يوم%' and w.created_at >= p_from and w.created_at < p_to), 0);
  select coalesce(sum(ii.assistant_cut),0) into v_acut from invoice_items ii join invoices i on i.id = ii.invoice_id where i.created_at >= p_from and i.created_at < p_to;
  select coalesce(sum(amount) filter (where kind='bonus' and coalesce(note,'') not like 'أجر يوم%'),0), coalesce(sum(amount) filter (where kind='deduction'),0), coalesce(sum(amount) filter (where kind='advance'),0)
    into v_bon, v_ded, v_adv from staff_transactions where created_at >= p_from and created_at < p_to;
  select coalesce(sum(amount),0) into v_exp from expenses where spent_on >= d1 and spent_on < d2;
  return jsonb_build_object(
   'totals', jsonb_build_object('revenue',v_rev,'invoices',v_n,'avg',case when v_n > 0 then v_rev / v_n else 0 end,'discounts',v_disc,'cogs',v_cogs,
        'commissions',v_comm,'salaries',v_sal,'assistant_cuts',v_acut,'bonuses',v_bon,'deductions',v_ded,'advances',v_adv,'expenses',v_exp,'profit', v_rev - v_cogs - (v_comm + v_bon - v_ded) - v_exp - v_sal),
   'by_pay', (select coalesce(jsonb_agg(jsonb_build_object('m',payment_method,'n',n,'t',t)),'[]'::jsonb) from (select payment_method, count(*) n, sum(total) t from invoices where created_at >= p_from and created_at < p_to group by 1 order by 3 desc) x),
   'by_day', (select coalesce(jsonb_agg(jsonb_build_object('d',d,'n',n,'t',t)),'[]'::jsonb) from (select (created_at at time zone tz)::date d, count(*) n, sum(total) t from invoices where created_at >= p_from and created_at < p_to group by 1 order by 1) x),
   'by_hour', (select coalesce(jsonb_agg(jsonb_build_object('h',h,'n',n,'t',t)),'[]'::jsonb) from (select extract(hour from (created_at at time zone tz))::int h, count(*) n, sum(total) t from invoices where created_at >= p_from and created_at < p_to group by 1 order by 1) x),
   'services', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'q',q,'t',t)),'[]'::jsonb) from (select ii.name n, sum(ii.qty) q, sum(ii.qty * ii.unit_price) t from invoice_items ii join invoices i on i.id = ii.invoice_id where ii.item_type = 'service' and i.created_at >= p_from and i.created_at < p_to group by ii.name order by 3 desc limit 30) x),
   'products', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'q',q,'t',t,'p',pf)),'[]'::jsonb) from (select ii.name n, sum(ii.qty) q, sum(ii.qty * ii.unit_price) t, sum(ii.qty * (ii.unit_price - coalesce(p.cost,0))) pf from invoice_items ii join invoices i on i.id = ii.invoice_id left join products p on p.id = ii.item_id where ii.item_type = 'product' and i.created_at >= p_from and i.created_at < p_to group by ii.name order by 3 desc limit 30) x),
   'barbers', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'cuts',cuts,'sales',sales,'comm',comm,'rating',rating)),'[]'::jsonb) from (
        select pr.full_name n, count(i.id) cuts, sum(i.total) sales, sum(coalesce(i.comm_base, i.total) - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(pr.commission_pct,0) / 100 + coalesce((select sum(inv_comm_adj(i3.id, coalesce(pr.commission_pct,0))) from invoices i3 where i3.barber_id = pr.id and i3.created_at >= p_from and i3.created_at < p_to), 0) comm,
               (select round(avg(r.rating),2) from reviews r where r.barber_id = pr.id and r.created_at >= p_from and r.created_at < p_to) rating
        from invoices i join profiles pr on pr.id = i.barber_id where i.created_at >= p_from and i.created_at < p_to group by pr.id, pr.full_name, pr.commission_pct order by 3 desc) x),
   'assistants', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'svc',svc,'val',val,'cut',cut,'sal',sal)),'[]'::jsonb) from (
        select pr.full_name n, count(ii.id) svc, coalesce(sum(ii.unit_price * ii.qty),0) val, coalesce(sum(ii.assistant_cut),0) cut, (salary_part_for(pr.id, pr.salary, p_from, p_to) + coalesce((select sum(w.amount) from staff_transactions w where w.staff_id = pr.id and w.kind = 'bonus' and coalesce(w.note,'') like 'أجر يوم%' and w.created_at >= p_from and w.created_at < p_to), 0)) sal
        from profiles pr left join invoice_items ii on ii.assistant_id = pr.id and ii.invoice_id in (select id from invoices where created_at >= p_from and created_at < p_to)
        where pr.role = 'assistant' group by pr.id, pr.full_name, pr.salary order by pr.full_name) x),
   'attendance', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'days',days,'hrs',hrs,'late',late)),'[]'::jsonb) from (
        select pr.full_name n, count(*) days, round(sum(extract(epoch from coalesce(a.check_out, now()) - a.check_in)) / 3600, 1) hrs, sum(a.late_min) late
        from attendance a join profiles pr on pr.id = a.staff_id where a.check_in >= p_from and a.check_in < p_to group by pr.id, pr.full_name) x),
   'customers', jsonb_build_object(
        'total', (select count(*) from customers), 'new', (select count(*) from customers where created_at >= p_from and created_at < p_to),
        'active', (select count(distinct customer_id) from invoices where created_at >= p_from and created_at < p_to and customer_id is not null),
        'top', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'ph',ph,'v',v,'t',t)),'[]'::jsonb) from (select c.name n, c.phone ph, count(i.id) v, sum(i.total) t from invoices i join customers c on c.id = i.customer_id where i.created_at >= p_from and i.created_at < p_to group by c.id, c.name, c.phone order by 4 desc limit 10) x)),
   'tickets', (select coalesce(jsonb_agg(jsonb_build_object('s',s,'n',n)),'[]'::jsonb) from (select status::text s, count(*) n from appointments where created_at >= p_from and created_at < p_to group by 1) x),
   'periods', (select coalesce(jsonb_agg(jsonb_build_object('p',p,'n',n)),'[]'::jsonb) from (select period p, count(*) n from appointments where created_at >= p_from and created_at < p_to and period is not null and status <> 'cancelled' group by 1) x),
   'ratings', (select jsonb_build_object('n',count(*),'barber',round(avg(rating),2),'service',round(avg(service_rating),2),'place',round(avg(place_rating),2)) from reviews where created_at >= p_from and created_at < p_to),
   'loyalty', jsonb_build_object(
        'issued', (select coalesce(sum(points),0) from loyalty_ledger where points > 0 and created_at >= p_from and created_at < p_to),
        'redeemed', (select coalesce(-sum(points),0) from loyalty_ledger where reason = 'redeem' and created_at >= p_from and created_at < p_to),
        'active', (select count(*) from loyalty_redemptions where status = 'active'),
        'used', (select count(*) from loyalty_redemptions where status = 'used' and used_at >= p_from and used_at < p_to)),
   'stock', jsonb_build_object('cost_value',(select coalesce(sum(stock * cost),0) from products),'retail_value',(select coalesce(sum(stock * price),0) from products),
        'low', (select coalesce(jsonb_agg(jsonb_build_object('n',name,'q',stock,'min',min_stock)),'[]'::jsonb) from products where active and stock <= min_stock)),
   'expenses', (select coalesce(jsonb_agg(jsonb_build_object('c',c,'t',t)),'[]'::jsonb) from (select category c, sum(amount) t from expenses where spent_on >= d1 and spent_on < d2 group by 1 order by 2 desc) x)
  );
end $function$
;


-- ---- full_report_base ----
CREATE OR REPLACE FUNCTION public.full_report_base(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); d1 date; d2 date; v_rev numeric; v_n int; v_cogs numeric; v_exp numeric; v_staff jsonb; v_cost numeric; v_comm numeric; v_sal numeric; v_bon numeric; v_ded numeric;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to <= p_from then raise exception 'الفترة غير صحيحة'; end if;
  d1 := (p_from at time zone tz)::date; d2 := (p_to at time zone tz)::date;
  select coalesce(sum(total),0), count(*) into v_rev, v_n from invoices where created_at >= p_from and created_at < p_to;
  select coalesce(sum(p.cost * ii.qty),0) into v_cogs from invoice_items ii join invoices i on i.id = ii.invoice_id join products p on p.id = ii.item_id
    where ii.item_type = 'product' and i.created_at >= p_from and i.created_at < p_to;
  select coalesce(sum(amount),0) into v_exp from expenses where spent_on >= d1 and spent_on < d2;

  with s as (
    select pr.id, pr.full_name n, pr.role::text r,
      coalesce(sales.sales,0) sales, coalesce(sales.cuts,0) cuts,
      case when pr.role = 'assistant' then 0 else round(coalesce(sales.net,0) * coalesce(pr.commission_pct,0) / 100 + coalesce((select sum(inv_comm_adj(i4.id, coalesce(pr.commission_pct,0))) from invoices i4 where i4.barber_id = pr.id and i4.created_at >= p_from and i4.created_at < p_to), 0), 2) end comm,
      (case when pr.salary > 0 then round(salary_part_for(pr.id, pr.salary, p_from, p_to), 2) else 0 end) + coalesce(t.wg,0) sal, /* p22_wage */
      coalesce(t.bon,0) bon, coalesce(t.ded,0) ded, coalesce(t.adv,0) adv,
      coalesce((select sum(sp.amount) from salary_payments sp where sp.staff_id = pr.id and sp.created_at >= p_from and sp.created_at < p_to),0) paid,
      coalesce((select (staff_statement(pr.id, null, now())->>'closing')::numeric),0) balance
    from profiles pr
    left join lateral (select sum(i.total) sales, count(*) cuts, sum(coalesce(i.comm_base, i.total) - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) net
                         from invoices i where i.barber_id = pr.id and i.created_at >= p_from and i.created_at < p_to) sales on true
    left join lateral (select sum(amount) filter (where kind='bonus' and coalesce(note,'') not like 'أجر يوم%') bon, sum(amount) filter (where kind='bonus' and coalesce(note,'') like 'أجر يوم%') wg, sum(amount) filter (where kind='deduction') ded, sum(amount) filter (where kind='advance') adv
                         from staff_transactions where staff_id = pr.id and created_at >= p_from and created_at < p_to) t on true
    where pr.role <> 'owner'
  )
  select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',n,'role',r,'sales',sales,'cuts',cuts,'commission',comm,'salary',sal,'bonus',bon,'deduction',ded,
           'advance',adv,'paid',paid,'balance',balance,'cost',comm + sal + bon - ded) order by sales desc, n),'[]'::jsonb),
         coalesce(sum(comm),0), coalesce(sum(sal),0), coalesce(sum(bon),0), coalesce(sum(ded),0), coalesce(sum(comm + sal + bon - ded),0)
    into v_staff, v_comm, v_sal, v_bon, v_ded, v_cost from s where sales > 0 or comm <> 0 or sal <> 0 or bon <> 0 or ded <> 0 or adv > 0 or paid > 0 or balance <> 0;

  return jsonb_build_object('revenue',v_rev,'invoices',v_n,'cogs',v_cogs,'expenses',v_exp,'staff_cost',v_cost,
    'commissions',v_comm,'salaries',v_sal,'bonuses',v_bon,'deductions',v_ded,
    'profit', v_rev - v_cogs - v_exp - v_cost, 'staff', v_staff,
    'expense_cats', (select coalesce(jsonb_agg(jsonb_build_object('c',c,'t',t,'n',n) order by t desc),'[]'::jsonb) from (select category c, sum(amount) t, count(*) n from expenses where spent_on >= d1 and spent_on < d2 group by 1) x),
    'by_pay', (select coalesce(jsonb_agg(jsonb_build_object('m',payment_method,'n',n,'t',t) order by t desc),'[]'::jsonb) from (select payment_method, count(*) n, sum(total) t from invoices where created_at >= p_from and created_at < p_to group by 1) x));
end $function$
;


-- ---- export_report ----
CREATE OR REPLACE FUNCTION public.export_report(p_token text, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  tz text := my_tz(); cap constant int := 1000;
  tf timestamptz; tt timestamptz;
  v_sales jsonb; v_bar jsonb; v_att jsonb; v_inv jsonb; v_svc jsonb; v_cash jsonb;
  n_sales int; n_bar int; n_att int; n_inv int; n_svc int; n_cash int;
  h text;
begin
  if is_owner() then null;
  else
    if p_token is null or p_token = '' then raise exception 'غير مصرح'; end if;
    h := encode(extensions.digest(p_token, 'sha256'), 'hex');
    update export_tokens set last_used_at = now() where token_hash = h and revoked_at is null;
    if not found then raise exception 'غير مصرح'; end if;
  end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'الفترة غير صحيحة'; end if;
  if p_to - p_from > 366 then raise exception 'الفترة أطول من سنة'; end if;
  tf := p_from::timestamp at time zone tz; tt := (p_to + 1)::timestamp at time zone tz;

  -- المبيعات والأرباح: [رقم, تاريخ, عميل, حلاق, حالة, دفع, مبيعات, تكلفة منتجات, مصروفات, عمولات, رواتب/مكافآت, ملاحظات]
  -- نفس معادلة الربح في "التقرير الشامل": مبيعات − تكلفة منتجات − مصروفات − عمولات − (راتب ثابت + مكافآت − خصومات)
  with r as (
    select 1 g, i.created_at ts,
      jsonb_build_array(i.no, to_char(i.created_at at time zone tz, 'YYYY-MM-DD HH24:MI'), coalesce(c.name, 'عميل عابر'), b.full_name, 'مدفوعة', case i.payment_method when 'cash' then 'كاش' when 'card' then 'كارت' when 'wallet' then 'محفظة' else i.payment_method end, i.total,
        coalesce((select sum(p.cost * ii.qty) from invoice_items ii join products p on p.id = ii.item_id where ii.invoice_id = i.id and ii.item_type = 'product'), 0),
        null,
        case when b.role::text = 'assistant' then 0 else round((coalesce(i.comm_base, i.total) - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(b.commission_pct, 0) / 100 + inv_comm_adj(i.id, coalesce(b.commission_pct, 0)), 2) end,
        null, null) j
      from invoices i left join customers c on c.id = i.customer_id left join profiles b on b.id = i.barber_id
     where i.created_at >= tf and i.created_at < tt
    union all
    select 2, e.spent_on::timestamp at time zone tz,
      jsonb_build_array(null, e.spent_on::text, null, null, 'مصروف', null, null, null, e.amount, null, null, e.category || coalesce(' — ' || nullif(e.note,''), ''))
      from expenses e where e.spent_on >= p_from and e.spent_on <= p_to
    union all
    select 3, tt - interval '1 second',
      jsonb_build_array(null, p_to::text, null, pr.full_name, 'راتب ثابت (استحقاق الفترة)', null, null, null, null, null, round(salary_part_for(pr.id, pr.salary, tf, tt), 2), null)
      from profiles pr where pr.role::text <> 'owner' and coalesce(pr.salary, 0) > 0 and round(salary_part_for(pr.id, pr.salary, tf, tt), 2) > 0
    union all
    select 4, t.created_at,
      jsonb_build_array(null, to_char(t.created_at at time zone tz, 'YYYY-MM-DD HH24:MI'), null, pr.full_name, case when t.kind = 'bonus' and coalesce(t.note,'') like 'أجر يوم%' then 'أجر يوم' when t.kind = 'bonus' then 'مكافأة' else 'خصم' end, null, null, null, null, null,
        case t.kind when 'bonus' then t.amount else -t.amount end, t.note)
      from staff_transactions t join profiles pr on pr.id = t.staff_id
     where t.kind in ('bonus','deduction') and t.created_at >= tf and t.created_at < tt and pr.role::text <> 'owner'
  ), o as (select j, row_number() over (order by ts, g) rn from r)
  select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_sales, n_sales from o;

  -- حسابات الحلاقين: [تاريخ, معرّف, اسم, إيراد خدمات, عمولة, راتب/مكافأة, سلفة/سحب, خصم, (معادلة), نوع, مرجع, ملاحظات]
  with r as (
    select 1 g, i.created_at::date d0, i.barber_id sid,
      jsonb_build_array((i.created_at at time zone tz)::date::text, i.barber_id::text, b.full_name, sum(i.total),
        case when b.role::text = 'assistant' then 0 else round(sum(coalesce(i.comm_base, i.total) - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(b.commission_pct, 0) / 100 + coalesce(sum(inv_comm_adj(i.id, coalesce(b.commission_pct, 0))), 0), 2) end,
        null, null, null, null, 'خدمات', count(*)::text || ' فاتورة', null) j,
      (i.created_at at time zone tz)::date d
      from invoices i join profiles b on b.id = i.barber_id
     where i.created_at >= tf and i.created_at < tt group by (i.created_at at time zone tz)::date, i.barber_id, b.full_name, b.role, b.commission_pct, i.created_at::date
    union all
    select 2, null, pr.id,
      jsonb_build_array(p_to::text, pr.id::text, pr.full_name, null, null, round(salary_part_for(pr.id, pr.salary, tf, tt), 2), null, null, null, 'راتب ثابت (استحقاق الفترة)', null, null), p_to
      from profiles pr where pr.role::text <> 'owner' and coalesce(pr.salary, 0) > 0 and round(salary_part_for(pr.id, pr.salary, tf, tt), 2) > 0
    union all
    select 3, null, t.staff_id,
      jsonb_build_array((t.created_at at time zone tz)::date::text, t.staff_id::text, pr.full_name,
        null, null, case when t.kind = 'bonus' then t.amount end, case when t.kind = 'advance' then t.amount end, case when t.kind = 'deduction' then t.amount end, null,
        case when t.kind = 'bonus' and coalesce(t.note,'') like 'أجر يوم%' then 'أجر يوم' when t.kind = 'bonus' then 'مكافأة' when t.kind = 'advance' then 'سلفة' else 'خصم' end, t.id::text, t.note), (t.created_at at time zone tz)::date
      from staff_transactions t join profiles pr on pr.id = t.staff_id
     where t.created_at >= tf and t.created_at < tt and pr.role::text <> 'owner'
    union all
    select 4, null, s.staff_id,
      jsonb_build_array(s.paid_on::text, s.staff_id::text, pr.full_name, null, null, null, s.amount, null, null, 'مرتب مدفوع', s.id::text, s.note), s.paid_on
      from salary_payments s join profiles pr on pr.id = s.staff_id where s.paid_on >= p_from and s.paid_on <= p_to
  ), o as (select j, row_number() over (order by d, g) rn from r)
  select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_bar, n_bar from o;

  -- الحضور: [تاريخ, معرّف, اسم, وردية من, وردية إلى, حضور, انصراف, دقائق تأخير, حالة, ملاحظات]
  with o as (
    select jsonb_build_array((a.check_in at time zone tz)::date::text, a.staff_id::text, pr.full_name,
        to_char(sh.start_time, 'HH24:MI'), to_char(sh.end_time, 'HH24:MI'),
        to_char(a.check_in at time zone tz, 'HH24:MI'), to_char(a.check_out at time zone tz, 'HH24:MI'),
        coalesce(a.late_min, 0), case when a.check_out is null then 'لم يسجل انصراف' else 'حاضر' end, a.note) j,
      row_number() over (order by a.check_in) rn
      from attendance a join profiles pr on pr.id = a.staff_id
      left join staff_shifts sh on sh.staff_id = a.staff_id and sh.weekday = extract(dow from (a.check_in at time zone tz))::int and not coalesce(sh.is_off, false)
     where a.check_in >= tf and a.check_in < tt
  ) select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_att, n_att from o;

  -- المخزون: [تاريخ, كود, اسم, نوع حركة, وارد, منصرف, (معادلة), تكلفة وحدة, (معادلة), مرجع, ملاحظات]
  with o as (
    select jsonb_build_array(to_char(m.created_at at time zone tz, 'YYYY-MM-DD HH24:MI'), m.product_id::text, p.name, m.reason,
        case when m.qty > 0 then m.qty end, case when m.qty < 0 then -m.qty end, null, p.cost, null, m.id::text, null) j,
      row_number() over (order by m.created_at, m.id) rn
      from stock_movements m join products p on p.id = m.product_id
     where m.created_at >= tf and m.created_at < tt
  ) select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_inv, n_inv from o;

  -- العملاء والخدمات: [رقم فاتورة, تاريخ, معرّف عميل, خدمة, حلاق, كمية, إيراد, حالة, ملاحظات]
  with o as (
    select jsonb_build_array(i.no, to_char(i.created_at at time zone tz, 'YYYY-MM-DD HH24:MI'), i.customer_id::text, ii.name, b.full_name, ii.qty, ii.qty * ii.unit_price, 'مدفوعة', null) j,
      row_number() over (order by i.created_at, ii.id) rn
      from invoice_items ii join invoices i on i.id = ii.invoice_id left join profiles b on b.id = i.barber_id
     where ii.item_type = 'service' and i.created_at >= tf and i.created_at < tt
  ) select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_svc, n_svc from o;

  -- الخزنة: [تاريخ, نقدي متوقع, نقدي فعلي, إضافات, سحوبات, (فرق), كارت, محافظ, تحويلات, ملاحظات]
  with d as (select gs::date as day from generate_series(p_from, p_to, interval '1 day') gs),
  f as (
    select d.day, day_figures(d.day) fg, cc.expected_cash, cc.counted_cash, cc.note, cc.opening cl_open,
           exists (select 1 from business_days b where b.day = d.day and b.closed_at is null) is_open
      from d left join cash_closings cc on cc.day = d.day
  ), o as (
    select jsonb_build_array(f.day::text,
        coalesce(f.expected_cash, expected_cash_of(f.fg, (f.fg->>'opening')::numeric)),
        f.counted_cash, (f.fg->>'moves_in')::numeric, (f.fg->>'moves_out')::numeric, null,
        (f.fg->>'card_sales')::numeric, (f.fg->>'wallet_sales')::numeric, null,
        case when f.counted_cash is not null then coalesce(f.note, 'مقفول بجرد') when f.is_open then 'اليوم مفتوح (لسه ما اتجردش)' else 'لم يُجرد' end) j,
      row_number() over (order by f.day) rn
      from f where f.counted_cash is not null or f.is_open or (f.fg->>'invoices')::int > 0 or (f.fg->>'moves_in')::numeric > 0 or (f.fg->>'moves_out')::numeric > 0
              or (f.fg->>'exp_cash')::numeric > 0 or (f.fg->>'adv_cash')::numeric > 0
  ) select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_cash, n_cash from o;

  return jsonb_build_object(
    'meta', jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
      'counts', jsonb_build_object('sales', n_sales, 'barbers', n_bar, 'attendance', n_att, 'inventory', n_inv, 'services', n_svc, 'cash', n_cash),
      'truncated', (greatest(n_sales, n_bar, n_att, n_inv, n_svc, n_cash) > cap)),
    'sales', v_sales, 'barbers', v_bar, 'attendance', v_att, 'inventory', v_inv, 'services', v_svc, 'cash', v_cash);
end $function$
;


-- ---- invoice_barber_commission (إشعار العمولة) ----
create or replace function public.invoice_barber_commission(p_inv bigint)
returns table(staff_id uuid, amount numeric)
language sql
stable
security definer
set search_path to 'public'
as $f$
  select i.barber_id,
         round((
           coalesce(i.comm_base, i.total)
           - coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0)
           - coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0)
           - coalesce((select sum(x.unit_price * x.qty) from invoice_items x
                        where x.invoice_id = i.id and x.item_type = 'service'
                          and x.item_id = 0 and x.name = 'خدمة خارج المحل'), 0)
         ) * coalesce(pr.commission_pct, 0) / 100
         + coalesce(inv_comm_adj(i.id, coalesce(pr.commission_pct, 0)), 0), 2)
    from invoices i
    join profiles pr on pr.id = i.barber_id
   where i.id = p_inv and pr.role::text in ('barber', 'owner', 'manager');
$f$;

revoke all on function public.invoice_barber_commission(bigint) from public, anon;
grant execute on function public.invoice_barber_commission(bigint) to authenticated;

commit;
