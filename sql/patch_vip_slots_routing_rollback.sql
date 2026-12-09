-- تراجع ربط خانات VIP: بترجّع p14_book_core و public_book_v2 لشكلهم القديم (من غير p_vip).
-- لازم يتشغّل قبل sql/patch_hourly_slots_rollback.sql، لأن النسخة القديمة دي بتنادي p14_make_ticket بـ7 وسائط.
begin;

drop function if exists public.public_book_v2(text, text, uuid, date, text, bigint[], boolean);
drop function if exists public.p14_book_core(text, text, uuid, date, text, bigint[], text, boolean);

CREATE OR REPLACE FUNCTION public.p14_book_core(p_name text, p_phone text, p_barber uuid, p_day date, p_period text, p_services bigint[], p_source text DEFAULT NULL::text)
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
  r := p14_make_ticket(v_c, p_barber, p_day, p_period, p_services, 'upcoming'::appt_status, p_source);

  select a.id, a.ticket_no, a.day, a.period, a.status::text as st, pr.full_name as bn into v_t
    from appointments a left join profiles pr on pr.id = a.barber_id where a.id = (r->>'id')::bigint;
  return jsonb_build_object('ok', true, 'existing', coalesce((r->>'existing')::boolean, false),
    'ticket', jsonb_build_object('id', v_t.id, 'no', v_t.ticket_no, 'day', v_t.day, 'period', v_t.period,
                                 'barber', v_t.bn, 'status', v_t.st));
end $function$
;

revoke all on function public.p14_book_core(text, text, uuid, date, text, bigint[], text) from public, anon, authenticated;
grant execute on function public.p14_book_core(text, text, uuid, date, text, bigint[], text) to service_role;

CREATE OR REPLACE FUNCTION public.public_book_v2(p_name text, p_phone text, p_barber uuid, p_day date, p_period text, p_services bigint[] DEFAULT NULL::bigint[])
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select public.p14_book_core(p_name, p_phone, p_barber, p_day, p_period, p_services, null) $function$
;

revoke all on function public.public_book_v2(text, text, uuid, date, text, bigint[]) from public, anon, authenticated;
grant execute on function public.public_book_v2(text, text, uuid, date, text, bigint[]) to anon;
grant execute on function public.public_book_v2(text, text, uuid, date, text, bigint[]) to authenticated;
grant execute on function public.public_book_v2(text, text, uuid, date, text, bigint[]) to service_role;

commit;
