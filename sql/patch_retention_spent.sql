-- رجوع العملاء: كل متوقف معاه إجمالي اللي دفعه (الفواتير − غير المدفوع) والقايمة مترتبة من الأكتر دفعًا. آمن يتشغّل أكتر من مرة.
create or replace function public.retention_report(p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp as $$
declare v_days int := least(greatest(coalesce(p_days, 30), 7), 365); v_res jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  with v as (select customer_id, created_at, lag(created_at) over (partition by customer_id order by created_at) prev from invoices where customer_id is not null),
  per as (select customer_id, count(*) n, min(created_at) first_at, max(created_at) last_at from v group by customer_id),
  gaps as (select extract(epoch from (created_at - prev)) / 86400 g from v where prev is not null and created_at - prev >= interval '12 hours'),
  sec2 as (select p.customer_id, p.first_at, (select min(i.created_at) from invoices i where i.customer_id = p.customer_id and i.created_at > p.first_at + interval '12 hours') sec_at from per p),
  top as (select distinct on (i.customer_id) i.customer_id, ii.name from invoices i join invoice_items ii on ii.invoice_id = i.id and ii.item_type = 'service' and ii.item_id <> 0
           where i.customer_id is not null group by i.customer_id, ii.name order by i.customer_id, count(*) desc, ii.name),
  sp as (select customer_id, sum(total - coalesce(unpaid, 0)) spent from invoices where customer_id is not null group by 1),
  lap as (
    select c.id, c.name, c.phone, p.last_at, p.n, floor(extract(epoch from (now() - p.last_at)) / 86400)::int days_away, t.name top_service, coalesce(sp.spent, 0) spent,
           coalesce(cp.marketing_ok, true) marketing_ok,
           (select max(w.sent_at) from winback_log w where w.customer_id = c.id) last_contact,
           exists (select 1 from next_visit_reminders r where r.customer_id = c.id and r.status = 'pending') has_reminder
      from per p join customers c on c.id = p.customer_id left join top t on t.customer_id = c.id left join sp on sp.customer_id = c.id left join customer_prefs cp on cp.customer_id = c.id
     where p.last_at < now() - make_interval(days => v_days))
  select jsonb_build_object(
    'days', v_days,
    'customers', (select count(*) from per),
    'active', (select count(*) from per where last_at >= now() - make_interval(days => v_days)),
    'lapsed', (select count(*) from lap), 'lapsed_60', (select count(*) from per where last_at < now() - interval '60 days'),
    'avg_gap_days', (select round(avg(g)::numeric, 1) from gaps),
    'median_gap_days', (select round((percentile_cont(0.5) within group (order by g))::numeric, 1) from gaps),
    'return30', jsonb_build_object('base', (select count(*) from sec2 where first_at < now() - interval '30 days'),
        'returned', (select count(*) from sec2 where first_at < now() - interval '30 days' and sec_at <= first_at + interval '30 days')),
    'return60', jsonb_build_object('base', (select count(*) from sec2 where first_at < now() - interval '60 days'),
        'returned', (select count(*) from sec2 where first_at < now() - interval '60 days' and sec_at <= first_at + interval '60 days')),
    'winback', jsonb_build_object('sent', (select count(distinct customer_id) from winback_log where sent_at > now() - interval '90 days'),
        'returned', (select count(distinct w.customer_id) from winback_log w where w.sent_at > now() - interval '90 days'
            and exists (select 1 from invoices i where i.customer_id = w.customer_id and i.created_at > w.sent_at and i.created_at < w.sent_at + interval '30 days'))),
    'next_visit', jsonb_build_object('created', (select count(*) from next_visit_reminders), 'sent', (select count(*) from next_visit_reminders where status in ('sent', 'converted')),
        'converted', (select count(*) from next_visit_reminders where status = 'converted')),
    'data_since', (select min(created_at) from invoices where customer_id is not null),
    'list', coalesce((select jsonb_agg(to_jsonb(l) order by l.spent desc, l.last_at desc) from (select * from lap order by spent desc, last_at desc limit 150) l), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $$;
