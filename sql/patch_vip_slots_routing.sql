-- ربط خانات VIP والعريس: تمرير p_vip من صفحة الحجز (/book) لحد p14_make_ticket.
-- يتشغّل بعد sql/patch_hourly_slots.sql (اللي بيضيف p_vip لـ p14_make_ticket)، في نفس اللحظة اللي الواجهة بتنزل فيها.
-- نسخة الدوال هنا منسوخة من نسخة المستودع (sql/schema/04_functions.sql) مش من قراءة حية؛ الجارد تحت بيرفض
-- التشغيل لو الدالة الحية مختلفة، عشان ما نكتبش فوق تعديل حد تاني.
-- التراجع: sql/patch_vip_slots_routing_rollback.sql (يتشغّل قبل patch_hourly_slots_rollback.sql)
begin;

do $guard$
declare v_core text; v_v2 text;
begin
  if not exists (
    select 1 from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.proname = 'p14_make_ticket'
       and pg_get_function_identity_arguments(p.oid) = 'bigint, uuid, date, text, bigint[], appt_status, text, boolean'
  ) then
    raise exception 'شغّل sql/patch_hourly_slots.sql الأول — p14_make_ticket لسه من غير p_vip';
  end if;

  select pg_get_functiondef(p.oid) into v_core from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.proname = 'p14_book_core'
     and pg_get_function_identity_arguments(p.oid) = 'text, text, uuid, date, text, bigint[], text';
  if v_core is null then raise exception 'مش لاقي public.p14_book_core بالشكل المتوقع'; end if;
  if position('p14_make_ticket(v_c, p_barber, p_day, p_period, p_services, ''upcoming''::appt_status, p_source)' in v_core) = 0 then
    raise exception 'p14_book_core الحية مختلفة عن اللي اتبنى عليها الـpatch — راجعها قبل التشغيل';
  end if;

  select pg_get_functiondef(p.oid) into v_v2 from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.proname = 'public_book_v2'
     and pg_get_function_identity_arguments(p.oid) = 'text, text, uuid, date, text, bigint[]';
  if v_v2 is null or position('p14_book_core(p_name, p_phone, p_barber, p_day, p_period, p_services, null)' in v_v2) = 0 then
    raise exception 'public_book_v2 الحية مختلفة عن اللي اتبنى عليها الـpatch — راجعها قبل التشغيل';
  end if;
end $guard$;

-- p14_book_core: بقت بتاخد p_vip وتمرّره لـ p14_make_ticket. بنعمل drop للنسخة القديمة عشان
-- ما يبقاش فيه نسختين والنداء بـ7 وسائط يبقى ملتبس (ambiguous).
drop function if exists public.p14_book_core(text, text, uuid, date, text, bigint[], text);

CREATE OR REPLACE FUNCTION public.p14_book_core(p_name text, p_phone text, p_barber uuid, p_day date, p_period text, p_services bigint[], p_source text DEFAULT NULL::text, p_vip boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_n text := btrim(coalesce(p_name,''));
  v_c bigint; v_e time; v_tz text := my_tz(); r jsonb; v_t record;
  v_today date := biz_today();
  v_ahead int := greatest(coalesce((setting('days_ahead','5'::jsonb) #>> '{}')::int, 5), 1);
  v_off int := coalesce((setting('weekly_off','5'::jsonb) #>> '{}')::int, -1);
begin
  if not coalesce((setting('booking_open','true'::jsonb) #>> '{}')::boolean, true) then raise exception 'الحجز متوقف حاليًا'; end if;
  if char_length(v_n) < 2 or char_length(v_n) > 60 then raise exception 'اكتب اسمك'; end if;
  if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح'; end if;

  perform pg_advisory_xact_lock(hashtextextended('p14ph:' || v_ph, 0));

  select c.id into v_c from customers c where (c.phone = v_ph or c.id = public.phone_alias_customer(v_ph));
  if v_c is null then
    insert into customers(name, phone) values (v_n, v_ph) on conflict (phone) where phone is not null do nothing;
    select c.id into v_c from customers c where (c.phone = v_ph or c.id = public.phone_alias_customer(v_ph));
  end if;

  -- حجز نشط موجود؟ اعرضه (قبل أي فحص للتاريخ/الفترة لأن العميل مش هينشئ حجز جديد أصلًا)
  select a.id into v_t from appointments a
   where a.customer_id = v_c and a.status in ('upcoming','checked_in','in_service') order by a.id limit 1;

  if v_t.id is null then
    if p_period is null or p_period not in ('morning','afternoon','evening','night') then raise exception 'اختار الفترة'; end if;
    if p_day is null or p_day < v_today or p_day > v_today + v_ahead - 1 then raise exception 'التاريخ ده مش متاح للحجز'; end if;
    if extract(dow from p_day)::int = v_off then raise exception 'الصالون إجازة في اليوم ده'; end if;
    select r2.e into v_e from period_range(p_period) r2;
    if p_day = v_today and (now() at time zone v_tz)::time >= v_e then raise exception 'الفترة دي خلصت'; end if;
  end if;

  if v_t.id is null then perform p20_guard_late(p_barber, p_day, p_period, p_services); end if;
  r := p14_make_ticket(v_c, p_barber, p_day, p_period, p_services, 'upcoming'::appt_status, p_source, p_vip);

  select a.id, a.ticket_no, a.day, a.period, a.status::text as st, pr.full_name as bn into v_t
    from appointments a left join profiles pr on pr.id = a.barber_id where a.id = (r->>'id')::bigint;
  return jsonb_build_object('ok', true, 'existing', coalesce((r->>'existing')::boolean, false),
    'ticket', jsonb_build_object('id', v_t.id, 'no', v_t.ticket_no, 'day', v_t.day, 'period', v_t.period,
                                 'barber', v_t.bn, 'status', v_t.st));
end $function$
;

revoke all on function public.p14_book_core(text, text, uuid, date, text, bigint[], text, boolean) from public, anon, authenticated;
grant execute on function public.p14_book_core(text, text, uuid, date, text, bigint[], text, boolean) to service_role;

-- public_book_v2: نفس الاسم مع p_vip، بنفس الصلاحيات الحية (anon + authenticated + service_role).
drop function if exists public.public_book_v2(text, text, uuid, date, text, bigint[]);

CREATE OR REPLACE FUNCTION public.public_book_v2(p_name text, p_phone text, p_barber uuid, p_day date, p_period text, p_services bigint[] DEFAULT NULL::bigint[], p_vip boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select public.p14_book_core(p_name, p_phone, p_barber, p_day, p_period, p_services, null, p_vip) $function$
;

revoke all on function public.public_book_v2(text, text, uuid, date, text, bigint[], boolean) from public, anon, authenticated;
grant execute on function public.public_book_v2(text, text, uuid, date, text, bigint[], boolean) to anon;
grant execute on function public.public_book_v2(text, text, uuid, date, text, bigint[], boolean) to authenticated;
grant execute on function public.public_book_v2(text, text, uuid, date, text, bigint[], boolean) to service_role;

commit;
