-- patch_chair_register.sql
-- تسجيل الزبون بنفسه من باركود الكرسي (/chairs → /?chair=N).
-- الزبون بيكتب اسمه ورقمه ويختار الخدمات، والطلب بيتحفظ كفاتورة «مستنية تأكيد» على نفس رقم الكرسي
-- (open_invoices.status = 'pending'). الكاشير بيشوفها على الكرسي في شاشته ويأكدها بضغطة،
-- فتبقى فاتورة مفتوحة عادية (status = 'open') بنفس الاسم والخدمات — من غير كتابة تانية.
--
-- مفيش جدول جديد ومفيش عمود جديد: نفس جدول open_invoices اللي الكاشير شغال بيه.
-- الدالة بس هي اللي بتسمح للصفحة العامة (anon) تحجز على كرسي، بفحص كامل جواها.
-- آمن للتشغيل أكتر من مرة.

create or replace function public.chair_register(p_chair integer, p_name text, p_phone text, p_services bigint[])
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $f$
declare
  v_ph    text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  v_name  text := btrim(coalesce(p_name, ''));
  v_max   integer;
  v_c     bigint;
  v_old   open_invoices;
  v_tot   numeric;
begin
  select least(greatest(coalesce(nullif(regexp_replace(coalesce(value #>> '{}', ''), '\D', '', 'g'), '')::int, 4), 1), 12)
    into v_max from app_settings where key = 'chairs';
  v_max := coalesce(v_max, 12);

  if p_chair is null or p_chair < 1 or p_chair > v_max then raise exception 'رقم الكرسي غلط'; end if;
  if char_length(v_name) < 2 or char_length(v_name) > 60 then raise exception 'اكتب اسمك (من حرفين لـ 60 حرف)'; end if;
  if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل لازم 11 رقم ويبدأ بـ 01'; end if;
  if coalesce(array_length(p_services, 1), 0) = 0 then raise exception 'اختار الخدمة اللي عايزها'; end if;
  if exists (select 1 from services s where s.id = any(p_services) and not coalesce(s.active, true)) then
    raise exception 'فيه خدمة مش متاحة دلوقتي، حدّث الصفحة وجرّب تاني';
  end if;

  -- الكرسي: لو فيه تسجيل مستني من نفس الرقم بنحدّثه، ولو مشغول بحد تاني بنرفض
  select * into v_old from open_invoices where chair = p_chair for update;
  if found then
    if v_old.status = 'pending' and v_old.customer_id is not null and exists (
         select 1 from customers c
          where c.id = v_old.customer_id
            and regexp_replace(coalesce(c.phone, ''), '\D', '', 'g') = v_ph) then
      update open_invoices
         set services = to_jsonb(p_services), updated_at = now()
       where chair = p_chair and status = 'pending';
      select coalesce(sum(price), 0) into v_tot from services where id = any(p_services);
      return jsonb_build_object('ok', true, 'chair', p_chair, 'again', true, 'total', v_tot);
    end if;
    raise exception 'الكرسي ده مشغول دلوقتي — كلّم الكاشير';
  end if;

  -- العميل: بنفس الرقم لو موجود (أو رقم تاني متسجل لنفس العميل)، وإلا بنسجّله
  select c.id into v_c from customers c
   where regexp_replace(coalesce(c.phone, ''), '\D', '', 'g') = v_ph
   order by c.id limit 1;
  if v_c is null then
    select cp.customer_id into v_c from customer_phones cp
     where regexp_replace(coalesce(cp.phone, ''), '\D', '', 'g') = v_ph
     order by cp.customer_id limit 1;
  end if;
  if v_c is null then
    insert into customers(name, phone) values (v_name, v_ph) returning id into v_c;
  end if;

  insert into open_invoices(chair, status, customer_id, services)
  values (p_chair, 'pending', v_c, to_jsonb(p_services));

  select coalesce(sum(price), 0) into v_tot from services where id = any(p_services);
  return jsonb_build_object('ok', true, 'chair', p_chair, 'customer', v_c, 'total', v_tot);
end $f$;

revoke all on function public.chair_register(integer, text, text, bigint[]) from public;
grant execute on function public.chair_register(integer, text, text, bigint[]) to anon, authenticated;
