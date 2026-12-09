-- Undo patch_vip_perk.sql
begin;
drop function if exists public.claim_vip_perk(bigint);
drop function if exists public.vip_perk_state();
delete from public.loyalty_redemptions where source = 'vip_perk';
drop index if exists public.loyalty_redemptions_vip_perk_month;
alter table public.loyalty_redemptions drop column if exists period;
alter table public.loyalty_redemptions drop column if exists source;
delete from public.app_settings where key in ('vip_perk_enabled','vip_perk_visits','vip_perk_per_month','vip_perk_rewards');
commit;
