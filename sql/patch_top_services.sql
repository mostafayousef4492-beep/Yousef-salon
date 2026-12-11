-- top_services: ranking of services by actual bookings, read from invoice lines.
-- Read-only by nature: SECURITY DEFINER so the customer app can call it without
-- invoice_items RLS getting in the way. No table is written.
create or replace function public.top_services(p_days integer default 90, p_limit integer default 4)
returns table(service_id bigint, bookings bigint)
language sql
stable
security definer
set search_path = public
as $$
  select ii.item_id::bigint as service_id, sum(ii.qty)::bigint as bookings
  from public.invoice_items ii
  join public.invoices i on i.id = ii.invoice_id
  join public.services s on s.id = ii.item_id and s.active
  where ii.item_type = 'service'
    and ii.item_id is not null
    and i.created_at >= now() - make_interval(days => greatest(1, p_days))
  group by 1
  order by 2 desc
  limit greatest(1, p_limit);
$$;

grant execute on function public.top_services(integer, integer) to anon, authenticated;
