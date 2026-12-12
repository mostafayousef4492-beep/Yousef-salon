-- ============================================================================
-- patch_rating_prompt.sql — طلب تقييم بعد الحلاقة
--   شاشة التقييم موجودة في تطبيق العميل (نجوم للحلاق والخدمة والمكان + ملاحظات + نقاط).
--   الناقص إن حد يطلبها: الدالة دي بتبعت إشعار في تطبيق العميل لحسابه هو بس،
--   مربوط بالفاتورة نفسها، ومبتبعتش أي لينك ولا رسالة واتساب.
--   الطريقة:
--     • زرار «اطلب تقييم» على شاشة الفاتورة بينادي rating_prompt(رقم الفاتورة).
--     • ولو عايز تلقائي: الإعداد rating_prompt_enabled (مقفول افتراضيًا) بيشغّل
--       تريجر على الفواتير الجديدة. تقدر تفتحه وتقفله من شاشة الإعدادات من غير أي تعديل كود.
-- ============================================================================

insert into public.app_settings(key, value) values ('rating_prompt_enabled', 'false'::jsonb)
  on conflict (key) do nothing;

-- إرسال طلب تقييم لفاتورة واحدة. بترجع:
--   'sent'        الإشعار اتبعت
--   'reviewed'    الفاتورة دي اتقيّمت خلاص
--   'no_app'      العميل مش مسجّل على التطبيق، فمفيش مكان يوصله فيه الإشعار
--   'no_customer' الفاتورة مش مربوطة بعميل
create or replace function public.rating_prompt(p_invoice bigint)
returns text language plpgsql security definer set search_path to 'public' as $fn$
declare v_cust bigint; v_uid uuid; v_barber text; v_pts text;
begin
  if not public.is_staff() then raise exception 'غير مصرح'; end if;
  select i.customer_id, c.user_id, (select split_part(p.full_name,' ',1) from profiles p where p.id = i.barber_id)
    into v_cust, v_uid, v_barber
    from invoices i left join customers c on c.id = i.customer_id
   where i.id = p_invoice;
  if v_cust is null then return 'no_customer'; end if;
  if exists (select 1 from reviews r where r.invoice_id = p_invoice) then return 'reviewed'; end if;
  if v_uid is null then return 'no_app'; end if;
  v_pts := coalesce((select value from app_settings where key = 'review_bonus')::text, '10');
  insert into customer_notifications(customer_id, kind, title, body)
    values (v_cust, 'rating', 'قيّم زيارتك ⭐',
            'خلصت قصتك' || coalesce(' مع ' || v_barber, '') || '؟ قيّمها في تطبيقك واكسب ' || v_pts || ' نقطة');
  begin
    perform push_send(array[v_uid], 'قيّم زيارتك ⭐', 'خلصت قصتك؟ قيّمها واكسب ' || v_pts || ' نقطة', 'rate', 'rating', false);
  exception when others then null;
  end;
  return 'sent';
end $fn$;
revoke all on function public.rating_prompt(bigint) from public, anon;
grant execute on function public.rating_prompt(bigint) to authenticated;

-- تلقائي (مقفول لحد ما rating_prompt_enabled يبقى true): أول ما الفاتورة تتحفظ
create or replace function public.trg_invoice_rating_prompt()
returns trigger language plpgsql security definer set search_path to 'public' as $fn$
declare v_uid uuid; v_barber text; v_pts text;
begin
  if coalesce((select value from app_settings where key = 'rating_prompt_enabled')::text, 'false') not in ('true','1','on') then
    return new;
  end if;
  if new.customer_id is null then return new; end if;
  select c.user_id into v_uid from customers c where c.id = new.customer_id;
  if v_uid is null then return new; end if;
  if exists (select 1 from reviews r where r.invoice_id = new.id) then return new; end if;
  select split_part(p.full_name,' ',1) into v_barber from profiles p where p.id = new.barber_id;
  v_pts := coalesce((select value from app_settings where key = 'review_bonus')::text, '10');
  insert into customer_notifications(customer_id, kind, title, body)
    values (new.customer_id, 'rating', 'قيّم زيارتك ⭐',
            'خلصت قصتك' || coalesce(' مع ' || v_barber, '') || '؟ قيّمها في تطبيقك واكسب ' || v_pts || ' نقطة');
  begin
    perform push_send(array[v_uid], 'قيّم زيارتك ⭐', 'خلصت قصتك؟ قيّمها واكسب ' || v_pts || ' نقطة', 'rate', 'rating', false);
  exception when others then null;
  end;
  return new;
end $fn$;

drop trigger if exists invoices_rating_prompt on public.invoices;
create trigger invoices_rating_prompt after insert on public.invoices
  for each row execute function public.trg_invoice_rating_prompt();

notify pgrst, 'reload schema';

-- ============================ rollback ====================================
-- drop trigger if exists invoices_rating_prompt on public.invoices;
-- drop function if exists public.trg_invoice_rating_prompt();
-- drop function if exists public.rating_prompt(bigint);
-- delete from public.app_settings where key = 'rating_prompt_enabled';
-- ==========================================================================
