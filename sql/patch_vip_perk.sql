-- VIP perk: one free service per calendar month, unlocked after N visits in that month.
-- Free perk service pays the barber no commission (owner's decision).
-- Safe to re-run. Rollback: sql/patch_vip_perk_rollback.sql
-- مراجَع ومصحَّح على جداول الإنتاج (loyalty_rewards) وجُرّب محليًا. السماح للخدمة المجانية مفيش خصم نقاط (بقرار المالك).

begin;

-- 1) the month marker + who issued it, on the table every free reward already uses
alter table public.loyalty_redemptions add column if not exists period text;
alter table public.loyalty_redemptions add column if not exists source text;

-- one VIP perk per customer per month, enforced by the database itself
create unique index if not exists loyalty_redemptions_vip_perk_month
  on public.loyalty_redemptions (customer_id, period)
  where source = 'vip_perk';

-- 2) settings (app_settings is key/value, value is jsonb)
insert into public.app_settings(key,value) values
  ('vip_perk_enabled','true'::jsonb),
  ('vip_perk_visits','2'::jsonb),
  ('vip_perk_per_month','1'::jsonb),
  ('vip_perk_rewards','[]'::jsonb)
on conflict (key) do nothing;

-- 3) what the customer app asks: can this customer claim, and what may he pick
create or replace function public.vip_perk_state() returns jsonb
language plpgsql security definer set search_path=public as $$
declare
  v_cust bigint; v_thr int; v_visits int; v_used boolean; v_on boolean;
  v_rw jsonb; v_m text; v_tz text := my_tz();
begin
  select coalesce(trim(both '"' from (select value::text from app_settings where key='vip_perk_enabled')),'true')::boolean into v_on;
  v_thr := coalesce((select trim(both '"' from value::text)::int from app_settings where key='vip_perk_visits'),2);
  v_rw  := coalesce((select value from app_settings where key='vip_perk_rewards'),'[]'::jsonb);
  v_m := to_char(now() at time zone v_tz, 'YYYY-MM');

  select c.id into v_cust from public.customers c where c.user_id = auth.uid() limit 1;
  if v_cust is null then
    return jsonb_build_object('eligible',false,'reason','no_customer','visits',0,'threshold',v_thr,'used',false,'rewards',v_rw);
  end if;

  select count(*) into v_visits from public.invoices i
   where i.customer_id = v_cust
     and i.created_at >= date_trunc('month', now() at time zone v_tz) at time zone v_tz
     and i.created_at <  (date_trunc('month', now() at time zone v_tz) + interval '1 month') at time zone v_tz;

  select exists(select 1 from public.loyalty_redemptions r
                 where r.customer_id = v_cust and r.source='vip_perk' and r.period = v_m) into v_used;

  return jsonb_build_object(
    'eligible', (coalesce(v_on,true) and not v_used and v_visits >= v_thr),
    'visits', v_visits, 'threshold', v_thr, 'used', v_used, 'month', v_m,
    'rewards', v_rw);
end $$;

-- 4) the customer picks one of the two services: a voucher code, the same shape
--    the cashier already accepts at checkout
create or replace function public.claim_vip_perk(p_reward bigint) returns text
language plpgsql security definer set search_path=public as $$
declare v_cust bigint; v_st jsonb; v_code text; v_m text := to_char(now() at time zone my_tz(),'YYYY-MM');
begin
  select c.id into v_cust from public.customers c where c.user_id = auth.uid() limit 1;
  if v_cust is null then raise exception 'مفيش حساب عميل مرتبط'; end if;
  v_st := public.vip_perk_state();
  if not coalesce((v_st->>'eligible')::boolean,false) then raise exception 'المكافأة مش متاحة دلوقتي'; end if;
  -- الجدول الحقيقي loyalty_rewards (مش rewards). والـids ممكن تتخزّن أرقام أو نص في الـjsonb
  if not exists (select 1 from public.loyalty_rewards r
                  where r.id = p_reward and coalesce(r.active,false)
                    and ((v_st->'rewards') @> to_jsonb(r.id) or (v_st->'rewards') @> to_jsonb(r.id::text))) then
    raise exception 'المكافأة دي مش من اختيارات الشهر';
  end if;
  v_code := 'VP-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,6));
  insert into public.loyalty_redemptions(customer_id,reward_id,code,period,source)
    values (v_cust,p_reward,v_code,v_m,'vip_perk');
  return v_code;
exception when unique_violation then raise exception 'خدت مكافأة الشهر خلاص';
end $$;

grant execute on function public.vip_perk_state(), public.claim_vip_perk(bigint) to authenticated;

commit;
