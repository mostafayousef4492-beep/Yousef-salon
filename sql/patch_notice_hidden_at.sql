-- ============================================================================
-- إخفاء إشعار واحد بعينه من شاشة الموظف (staff_notices.hidden_at)
-- السبب: فاتورة #2469 اترفعت لـ200 والمالك طلب إن مفيش إشعار يوصل لحلاقها.
-- الإشعار كان اتكتب أوتوماتيك وقت الرفع، فبيتخفي هو بس — مش كل الإشعارات الملغية.
--
-- السلوك:
--   • الإشعار الملغي (cancelled_at) بيفضل ظاهر زي الأول بتاج "الفاتورة اتلغت"،
--     لأن الحلاق محتاج يشوفه عشان يطابق حسابه.
--   • الإشعار اللي hidden_at بتاعه متسجل مش بيظهر خالص: لا في my_notices ولا
--     بالقراءة المباشرة من الجدول (الـ policy بتستثنيه).
--   • الصف نفسه بيفضل موجود (ملغي + مخفي) عشان الفهرس الفريد
--     (invoice_id, staff_id) يمنع التريجر إنه يكتب إشعار جديد ويبعت بوش
--     لو الفاتورة اتعدلت تاني.
--   • my_notices_unread كان أصلاً بيستثني الملغي، فمفيش تغيير فيه.
--
-- الرجوع: شيل شرط hidden_at من my_notices والـ policy (الأجسام القديمة في
-- sql/patch_staff_notices.sql)، ثم:
--   alter table public.staff_notices drop column if exists hidden_at;
-- ============================================================================
begin;
set check_function_bodies = off;

alter table public.staff_notices add column if not exists hidden_at timestamp with time zone;

create or replace function public.my_notices(p_limit integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $f$
declare v uuid := auth.uid();
begin
  if v is null then raise exception 'غير مصرح'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', n.id, 'invoice_no', n.invoice_no, 'customer', n.customer_name,
             'amount', n.amount, 'at', n.created_at,
             'read', n.read_at is not null, 'cancelled', n.cancelled_at is not null)
           order by n.created_at desc)
      from (select * from staff_notices
             where staff_id = v and hidden_at is null
             order by created_at desc
             limit greatest(coalesce(p_limit, 30), 1)) n), '[]'::jsonb);
end $f$;

revoke all on function public.my_notices(integer) from public, anon;
grant execute on function public.my_notices(integer) to authenticated;

drop policy if exists staff_notices_read on public.staff_notices;
create policy staff_notices_read on public.staff_notices for select to authenticated
  using ((staff_id = auth.uid() or public.is_mgr()) and hidden_at is null);

-- #2469 فقط
update public.staff_notices set hidden_at = now()
 where invoice_id = 1469 and hidden_at is null;

commit;
