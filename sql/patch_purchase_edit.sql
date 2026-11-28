-- تعديل فاتورة مشتريات (المالك بس): بيرجّع أثر الفاتورة القديمة (مخزون/خامات/مصروف) ويسجّل الفاتورة بالبيانات الجديدة في خطوة واحدة.
-- لو التسجيل الجديد فشل لأي سبب، الفاتورة القديمة بترجع زي ما كانت (كله أو لا شيء).
-- الفاتورة بتاخد رقم جديد، والبنود والمدفوع والتاريخ والمورد والملاحظة كلها قابلة للتعديل.
-- بيحتاج patch_purchase_all_types.sql (record_purchase_v2 و void_purchase). آمن لو اتشغّل أكتر من مرة.
create or replace function public.purchase_edit(p_id bigint, p_supplier bigint, p_date date, p_items jsonb, p_paid numeric, p_paid_from text,
                                                p_note text, p_update_cost boolean default false)
returns bigint language plpgsql security definer set search_path = public, pg_temp as $$
declare v_new bigint;
begin
  if not is_owner() then raise exception 'تعديل الفاتورة للمالك بس'; end if;
  if not exists (select 1 from purchases where id = p_id) then raise exception 'فاتورة الشراء مش موجودة'; end if;
  perform void_purchase(p_id);
  v_new := record_purchase_v2(p_supplier, p_date, p_items, p_paid, p_paid_from, coalesce(nullif(btrim(coalesce(p_note, '')), ''), null), p_update_cost);
  return v_new;
end $$;
revoke all on function public.purchase_edit(bigint, bigint, date, jsonb, numeric, text, text, boolean) from public, anon;
grant execute on function public.purchase_edit(bigint, bigint, date, jsonb, numeric, text, text, boolean) to authenticated;
notify pgrst, 'reload schema';
