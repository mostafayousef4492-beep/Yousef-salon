-- rollback_staff_facts.sql — رجوع patch_staff_facts.sql
-- الترتيب: شغّل الملف ده الأول، وبعدين شغّل تاني بالترتيب:
--   patch_staff_tasks.sql  ثم  patch_staff_wheel.sql  ثم  patch_mgr_tasks.sql
-- (دول بيرجّعوا staff_ch_me / staff_ch_claim / staff_ch_spin / mgr_verify / mgr_my / mgr_scan_core لحالتهم قبل التغيير)

-- ١) مهمة الجرد ووظايفها
drop function if exists public.mgr_scan_facts(date);

-- ٢) المسح الأساسي بيرجع لاسمه القديم
do $$
begin
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname = 'mgr_scan_core_base') then
    drop function if exists public.mgr_scan_core(date);
    alter function public.mgr_scan_core_base(date) rename to mgr_scan_core;
  end if;
end $$;

-- ٢ب) مهمة «أصناف تحت الحد الأدنى» للمساعدين
delete from public.staff_ch_defs where cond = 'low_stock';
alter table public.staff_ch_defs drop column if exists cond;

-- ٣) أرقام الحلاقين
drop function if exists public.p_sw_verify(public.staff_ch_defs, uuid, date);
alter table public.staff_ch_defs drop column if exists verify;

-- ٤) سجل الجرد
drop function if exists public.count_run_log(text, int);
drop table if exists public.count_runs;

-- ٥) مفتاح عجلة المساعدين (المفتاح نفسه في app_settings، سايبه زي ما هو عشان مايتلغيش قرار حد)
--    لو عايز ترجّعه للسلوك القديم: delete from app_settings where key = 'staff_wheel_assistant';
