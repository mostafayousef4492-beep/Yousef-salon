-- المهام اليومية للموظفين: تحدي/مهمة ممكن تتحط لموظف معيّن (staff_id) وأيام محددة من الأسبوع (days).
-- بتظهر للموظف بعد ما يسجّل حضوره النهارده، يدوس «خلّصت»، والمدير أو الكاشير (مش نفس الشخص) يأكّدها،
-- وبعدها يلفّ العجلة لو عجلة الموظفين شغّالة. نفس دورة تحديات الموظفين الموجودة (staff_ch_*) من غير ما حاجة تتغير.
-- مفتاح التشغيل: app_settings.daily_tasks_on (الافتراضي شغّال) — مستقل عن staff_wheel_on.
-- بيتشغّل بعد patch_staff_wheel.sql.
alter table public.staff_ch_defs add column if not exists staff_id uuid references public.profiles(id) on delete cascade;
alter table public.staff_ch_defs add column if not exists days int[];   -- 0=الأحد ... 6=السبت، null = كل يوم

create or replace function public.p_sw_task_ok(d public.staff_ch_defs, p_staff uuid, p_role text, p_day date) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select d.active
     and (case when d.staff_id is not null then d.staff_id = p_staff else (d.role = 'all' or d.role = p_role) end)
     and (d.days is null or cardinality(d.days) = 0 or extract(dow from p_day)::int = any(d.days)) $$;
revoke all on function public.p_sw_task_ok(public.staff_ch_defs, uuid, text, date) from public, anon, authenticated;

create or replace function public.staff_ch_me() returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare v_role text; v_day date := p_sw_day(); v_left int; v_max int := p_ref_cfg('staff_wheel_day_max',2)::int;
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  select role::text into v_role from profiles where id = auth.uid();
  if v_role is null or v_role = 'customer' then raise exception 'غير مصرح'; end if;
  v_left := greatest(0, v_max - (select count(*) from staff_ch_log where staff_id = auth.uid() and day = v_day and status = 'spun'));
  return jsonb_build_object(
    'on', p11_cfg_bool('staff_wheel_on', false), 'tasks_on', p11_cfg_bool('daily_tasks_on', true),
    'role', v_role, 'points', p_sw_pts(auth.uid()), 'spins_left', v_left,
    'checked_in', exists (select 1 from attendance a where a.staff_id = auth.uid() and (a.check_in at time zone my_tz())::date = v_day),
    'list', coalesce((select jsonb_agg(jsonb_build_object('def_id', d.id, 'title', d.title, 'mine', d.staff_id is not null, 'log_id', l.id, 'status', l.status, 'prize', l.prize_label) order by d.sort, d.id)
       from staff_ch_defs d left join staff_ch_log l on l.def_id = d.id and l.staff_id = auth.uid() and l.day = v_day
       where p_sw_task_ok(d, auth.uid(), v_role, v_day)), '[]'::jsonb),
    'rewards', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'label', label, 'cost', cost) order by cost) from staff_rewards where active), '[]'::jsonb),
    'redeems', coalesce((select jsonb_agg(jsonb_build_object('label', label, 'cost', cost, 'status', status) order by id desc) from (select * from staff_redeems where staff_id = auth.uid() order by id desc limit 5) r), '[]'::jsonb),
    'slices', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'label', label, 'kind', kind) order by sort, id) from staff_wheel_slices where active), '[]'::jsonb));
end $$;

create or replace function public.staff_ch_claim(p_def bigint) returns bigint
language plpgsql security definer set search_path to 'public' as $$
declare v_role text; d staff_ch_defs; v_id bigint; v_day date := p_sw_day();
begin
  if not (p11_cfg_bool('staff_wheel_on', false) or p11_cfg_bool('daily_tasks_on', true)) then raise exception 'المهام اليومية مش شغّالة دلوقتي'; end if;
  select role::text into v_role from profiles where id = auth.uid();
  if v_role is null or v_role = 'customer' then raise exception 'غير مصرح'; end if;
  select * into d from staff_ch_defs where id = p_def;
  if not found or not p_sw_task_ok(d, auth.uid(), v_role, v_day) then raise exception 'المهمة دي مش ليك النهارده'; end if;
  if not exists (select 1 from attendance a where a.staff_id = auth.uid() and (a.check_in at time zone my_tz())::date = v_day) then
    raise exception 'سجّل حضورك الأول'; end if;
  insert into staff_ch_log(def_id, staff_id, title, day) values (d.id, auth.uid(), d.title, v_day)
    on conflict (def_id, staff_id, day) do nothing returning id into v_id;
  if v_id is null then raise exception 'سجّلت المهمة دي النهارده قبل كده'; end if;
  return v_id;
end $$;
