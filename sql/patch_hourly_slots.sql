-- أدوار بالساعة: خانة واحدة لكل حلاق في الساعة، وكل خانة تالتة (held_slot_every) محجوزة لـVIP/العريس لحد ما ساعتها تبدأ.
-- مبني على الدالة الحية في الإنتاج (اتقرت 2026-12-09) مش على patch_queue_v2: بيحافظ على max_queue_per_period وترتيب
-- «أي حلاق» بمين وصل (barber_arrived) والصلاحيات (service_role بس). p_vip افتراضيه false فكل المنادين الحاليين زي ما هم.
-- slot_minutes موجود أصلًا (60) فمش بنلمسه. الـrollback: sql/patch_hourly_slots_rollback.sql
-- قبل التشغيل في الإنتاج: اتأكد إن الدالة الحية لسه زي ما اتقارنت (select pg_get_functiondef('public.p14_make_ticket(bigint,uuid,date,text,bigint[],appt_status,text)'::regprocedure)).
begin;
insert into public.app_settings(key,value) values ('held_slot_every','3'::jsonb) on conflict (key) do nothing;
insert into public.app_settings(key,value) values ('slot_minutes','60'::jsonb) on conflict (key) do nothing;
drop function if exists public.p14_make_ticket(bigint,uuid,date,text,bigint[],appt_status,text);

CREATE OR REPLACE FUNCTION public.p14_make_ticket(p_c bigint, p_b uuid, p_day date, p_period text, p_services bigint[], p_status appt_status, p_source text DEFAULT NULL::text, p_vip boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_b uuid := p_b; v_no int; v_id bigint; v_tz text := my_tz();
  v_max int := coalesce((setting('max_queue_per_period','12'::jsonb) #>> '{}')::int, 12);
  v_slot int := coalesce((select trim(both '"' from value::text)::int from app_settings where key='slot_minutes'),60);
  v_every int := coalesce((select trim(both '"' from value::text)::int from app_settings where key='held_slot_every'),3);
  v_ps time; v_pe time; v_ns int; v_at timestamptz; v_pick timestamptz; v_held boolean; v_i int;
  v_cnt int; v_ex record; v_cn text; v_qn int; v_code text;
  v_n int := coalesce(array_length(p_services,1), 0); v_pass int;
begin
  perform pg_advisory_xact_lock(hashtextextended('p14c:' || p_c::text, 0));

  select a.id, a.ticket_no, a.status::text as st into v_ex
    from appointments a
   where a.customer_id = p_c and a.status in ('upcoming','checked_in','in_service')
   order by a.id limit 1;
  if v_ex.id is not null then
    return jsonb_build_object('existing', true, 'id', v_ex.id, 'no', v_ex.ticket_no, 'status', v_ex.st);
  end if;

  if v_n > 10 then raise exception 'عدد الخدمات كبير'; end if;
  if v_n > 0 and (select count(*) from services s where s.id = any(p_services) and s.active)
               <> (select count(distinct x) from unnest(p_services) x) then
    raise exception 'في خدمة مش متاحة، حدّث الصفحة وجرّب تاني';
  end if;

  if v_b is null then
    select ab.id into v_b from available_barbers(p_day, p_period) ab
     order by (not coalesce(barber_arrived(ab.id), false)), ab.waiting, ab.est_min, ab.id limit 1;
  elsif not exists (select 1 from available_barbers(p_day, p_period) ab where ab.id = v_b) then
    raise exception 'الحلاق مش متاح في الفترة دي';
  end if;
  if v_b is null then raise exception 'مفيش حلاق متاح في الفترة دي'; end if;

  perform pg_advisory_xact_lock(hashtextextended('p14q:' || v_b::text || ':' || p_day::text || ':' || p_period, 0));

  perform pg_advisory_xact_lock(hashtextextended('p15d:' || v_b::text || ':' || p_day::text, 0));
  v_code := barber_letter(v_b);

  -- خانات الساعة: كل حلاق خانة لكل ساعة، وكل خانة رقم v_every محجوزة لـVIP/العريس لحد ما ساعتها تبدأ.
  select r.s, r.e into v_ps, v_pe from period_range(p_period) r;
  v_ns := greatest(floor(extract(epoch from (v_pe - v_ps)) / 60 / v_slot), 1);
  for v_pass in 1..2 loop
    for v_i in 1..v_ns loop
      v_at := (p_day + v_ps + (v_i - 1) * v_slot * interval '1 minute') at time zone v_tz;
      continue when v_at + v_slot * interval '1 minute' <= now();   -- الساعة خلصت
      continue when exists (select 1 from appointments a where a.barber_id = v_b and a.day = p_day
                              and a.status::text <> 'cancelled' and a.starts_at = v_at);
      v_held := (v_every > 0 and v_i % v_every = 0);
      if v_pass = 1 then
        if p_vip then continue when not (v_held and v_at > now()); else continue when v_held; end if;
      else
        continue when v_held and v_at > now();      -- الباس التاني: VIP ياخد عادية، والمحجوزة بتتفتح لما ساعتها تبدأ
      end if;
      v_pick := v_at; exit;
    end loop;
    exit when v_pick is not null;
  end loop;
  if v_pick is null then raise exception 'الفترة دي اكتملت، اختار فترة تانية'; end if;

  for i in 1..5 loop
    select count(*) filter (where a.status::text <> 'cancelled'), coalesce(max(a.ticket_no),0) + 1
      into v_cnt, v_no
      from appointments a where a.barber_id = v_b and a.day = p_day and a.period = p_period;
    select coalesce(max(a.queue_no),0) + 1 into v_qn from appointments a where a.barber_id = v_b and a.day = p_day;
    if v_cnt >= v_max then raise exception 'الفترة دي اكتملت، اختار فترة تانية'; end if;
    begin
      insert into appointments(customer_id, barber_id, starts_at, status, day, period, ticket_no, queue_no, ticket_code, booking_source)
      values (p_c, v_b, v_pick,
              p_status, p_day, p_period, v_no, v_qn, v_code || '-' || lpad(v_qn::text, 3, '0'), p_source)
      returning id into v_id;
      exit;
    exception when unique_violation then
      get stacked diagnostics v_cn = constraint_name;
      if v_cn = 'one_active_appt_per_customer' then
        select a.id, a.ticket_no, a.status::text as st into v_ex
          from appointments a
         where a.customer_id = p_c and a.status in ('upcoming','checked_in','in_service')
         order by a.id limit 1;
        return jsonb_build_object('existing', true, 'id', v_ex.id, 'no', v_ex.ticket_no, 'status', v_ex.st);
      end if;
      if i = 5 then raise exception 'الدور زحمة دلوقتي، جرّب تاني'; end if;
    end;
  end loop;

  insert into appointment_services(appointment_id, service_id)
    select v_id, s.id from services s where s.id = any(p_services) and s.active;
  return jsonb_build_object('existing', false, 'id', v_id, 'no', v_no, 'code', v_code || '-' || lpad(v_qn::text, 3, '0'), 'status', p_status::text, 'slot', v_pick);
end $function$;

revoke all on function public.p14_make_ticket(bigint,uuid,date,text,bigint[],appt_status,text,boolean) from public, anon, authenticated;
grant execute on function public.p14_make_ticket(bigint,uuid,date,text,bigint[],appt_status,text,boolean) to service_role;
commit;
