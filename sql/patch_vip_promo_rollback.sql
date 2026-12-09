-- Undo patch_vip_promo.sql
-- NOTE: dropping invoices.promo loses which past invoices carried the promo. Export it first
-- (select id,no,promo from invoices where promo is not null) if that history matters.
begin;
drop function if exists public.vip_promo_active();
delete from public.app_settings where key in ('vip_promo_enabled','vip_promo_pct','vip_promo_from','vip_promo_to');
alter table public.invoices drop column if exists promo;
commit;
