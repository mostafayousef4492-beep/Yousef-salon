-- VIP package promo: a percentage off VIP packages for a fixed window, stops by itself.
-- Marked on the invoice separately so it never shows up as a staff discount.
-- Safe to re-run. Rollback: sql/patch_vip_promo_rollback.sql
-- NOT RUN: no database access from here.

begin;

-- the marker: which invoice line got the promo, and why
alter table public.invoices add column if not exists promo text;

insert into public.app_settings(key,value) values
  ('vip_promo_enabled','false'::jsonb),
  ('vip_promo_pct','10'::jsonb),
  ('vip_promo_from','"2026-12-09"'::jsonb),
  ('vip_promo_to','"2026-12-19"'::jsonb)
on conflict (key) do nothing;

-- one place that answers "is the promo on today, and by how much"
create or replace function public.vip_promo_active() returns jsonb
language plpgsql stable security definer set search_path=public as $$
declare v_on boolean; v_pct numeric; v_from date; v_to date; v_today date;
begin
  select coalesce(trim(both '"' from (select value::text from app_settings where key='vip_promo_enabled')),'false')::boolean into v_on;
  v_pct := coalesce((select trim(both '"' from value::text)::numeric from app_settings where key='vip_promo_pct'),0);
  v_from := nullif(trim(both '"' from (select value::text from app_settings where key='vip_promo_from')),'')::date;
  v_to := nullif(trim(both '"' from (select value::text from app_settings where key='vip_promo_to')),'')::date;
  v_today := (now() at time zone my_tz())::date;
  return jsonb_build_object(
    'active', (coalesce(v_on,false) and v_pct > 0
               and (v_from is null or v_today >= v_from)
               and (v_to is null or v_today <= v_to)),
    'pct', v_pct, 'from', v_from, 'to', v_to, 'today', v_today);
end $$;

grant execute on function public.vip_promo_active() to anon, authenticated;

commit;
