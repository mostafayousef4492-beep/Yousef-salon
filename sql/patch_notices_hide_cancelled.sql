-- ============================================================================
-- إشعارات العمولة: الإشعار الملغي ما يظهرش في شاشة الموظف خالص
-- كان my_notices بيرجّع الإشعارات الملغية معلّمة cancelled، والتطبيق بيرسمها
-- رمادية بتاج أحمر "الفاتورة اتلغت" — يعني الموظف لسه شايفها.
-- بعد التعديل: الملغي بيتشال من القايمة. العدّاد (my_notices_unread) كان
-- أصلاً بيستثنيه، فمفيش تغيير فيه.
--
-- السبب المباشر: فاتورة #2469 اترفعت لـ200 والمالك طلب إن مفيش إشعار يوصل
-- للحلاق عنها. الصف سايب في staff_notices (ملغي) عشان يمنع التريجر إنه
-- يكتب إشعار جديد ويبعت بوش لو الفاتورة اتعدلت تاني.
--
-- الرجوع: نفس جسم الدالة القديم من sql/patch_staff_notices.sql
-- ============================================================================
begin;
set check_function_bodies = off;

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
             where staff_id = v and cancelled_at is null
             order by created_at desc
             limit greatest(coalesce(p_limit, 30), 1)) n), '[]'::jsonb);
end $f$;

revoke all on function public.my_notices(integer) from public, anon;
grant execute on function public.my_notices(integer) to authenticated;

commit;
