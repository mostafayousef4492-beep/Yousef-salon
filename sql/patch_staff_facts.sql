-- patch_staff_facts.sql — المهام اللي بقت حقيقة مش كلام
--   ١) سجل جرد: كل مرة حد يحفظ «حفظ الجرد» أو «جرد المحل» بيتكتب سطر، حتى لو الفرق صفر.
--   ٢) مهام الحلاقين الرقمية بتتراجع من الفواتير بدل كلمة الحلاق.
--   ٣) مفتاح عجلة الجوايز للمساعدين لوحده (من غير ما يلمس عجلة الحلاقين).
-- بيشتغل بعد patch_mgr_tasks.sql و patch_staff_tasks.sql. آمن للتشغيل أكتر من مرة.

-- ================================================================ ١) سجل الجرد
create table if not exists public.count_runs (
  id bigserial primary key,
  day date not null,
  kind text not null,
  items int not null default 0,
  gap numeric not null default 0,
  by uuid,
  created_at timestamptz not null default now(),
  constraint count_runs_kind_chk check (kind in ('stock', 'shop'))
);
create index if not exists count_runs_day_idx on public.count_runs(day);
alter table public.count_runs enable row level security;

-- الفرق بيتحسب من حركات اليوم نفسها، مش من اللي الشاشة بتبعته
create or replace function public.count_run_log(p_kind text, p_items int)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v_day date := biz_today(); v_gap numeric;
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if p_kind not in ('stock', 'shop') then raise exception 'نوع الجرد غلط'; end if;
  select coalesce(sum(abs(sm.qty)), 0) into v_gap
    from stock_movements sm
   where sm.reason = 'count' and (sm.created_at at time zone my_tz())::date = v_day;
  v_gap := v_gap + coalesce((select sum(abs(mm.qty)) from material_movements mm
                              where mm.reason in ('count', 'shop_count')
                                and (mm.created_at at time zone my_tz())::date = v_day), 0);
  insert into public.count_runs(day, kind, items, gap, by)
  values (v_day, p_kind, greatest(coalesce(p_items, 0), 0), round(v_gap, 3), auth.uid());
end $$;
revoke all on function public.count_run_log(text, int) from public, anon, authenticated;
grant execute on function public.count_run_log(text, int) to authenticated;

-- ================================================================ ١ب) مهمة المساعدين اللي بتظهر بس لما تكون حقيقية
-- «أصناف تحت الحد الأدنى» مش شيك ليست ثابتة: بتظهر للمساعد بس في اليوم اللي فيه صنف فعلاً تحت الحد،
-- وبتتقفل لما يعلّمها والمسئول يأكّدها (زي باقي مهام المساعدين).
alter table public.staff_ch_defs add column if not exists cond text;

create or replace function public.p_sw_task_ok(d public.staff_ch_defs, p_staff uuid, p_role text, p_day date)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select d.active
     and (case when d.staff_id is not null then d.staff_id = p_staff else (d.role = 'all' or d.role = p_role) end)
     and (d.days is null or cardinality(d.days) = 0 or extract(dow from p_day)::int = any(d.days))
     and (d.cond is null
          or (d.cond = 'low_stock' and exists (select 1 from products p where p.active and not p.archived and p.stock <= p.min_stock))) $$;
revoke all on function public.p_sw_task_ok(public.staff_ch_defs, uuid, text, date) from public, anon, authenticated;

insert into public.staff_ch_defs(title, role, sort, active, cond)
select 'أصناف تحت الحد الأدنى — بلّغ المسئول', 'assistant', 4, true, 'low_stock'
 where not exists (select 1 from public.staff_ch_defs where cond = 'low_stock');

-- ================================================================ ٢) مهام الحلاقين من الفواتير
alter table public.staff_ch_defs add column if not exists verify text;

create or replace function public.p_sw_verify(d public.staff_ch_defs, p_staff uuid, p_day date)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare f timestamptz := (p_day::timestamp at time zone my_tz());
        t timestamptz := ((p_day + 1)::timestamp at time zone my_tz());
        v_have int := 0; v_need int := 0;
begin
  if d.verify is null then return jsonb_build_object('ok', true); end if;
  if d.verify = 'cust6' then
    v_need := 6;
    select count(distinct i.customer_id) into v_have from invoices i
     where i.barber_id = p_staff and i.customer_id is not null
       and i.created_at >= f and i.created_at < t;
  elsif d.verify = 'svc10' then
    v_need := 10;
    select count(*) into v_have from invoices i join invoice_items ii on ii.invoice_id = i.id
     where i.barber_id = p_staff and ii.item_type = 'service'
       and i.created_at >= f and i.created_at < t;
  end if;
  return jsonb_build_object('ok', v_have >= v_need, 'have', v_have, 'need', v_need);
end $$;
revoke all on function public.p_sw_verify(public.staff_ch_defs, uuid, date) from public, anon, authenticated;

update public.staff_ch_defs set verify = 'cust6' where title like '%عملاء في اليوم%' and verify is null;
update public.staff_ch_defs set verify = 'svc10' where title like '%حلق لعشر%' and verify is null;

-- المهمة بتتعلّم خلصت بس لو الفواتير قالت كده
create or replace function public.staff_ch_claim(p_def bigint) returns bigint
language plpgsql security definer set search_path to 'public' as $$
declare v_role text; d staff_ch_defs; v_id bigint; v_day date := p_sw_day(); v_chk jsonb;
begin
  if not (p11_cfg_bool('staff_wheel_on', false) or p11_cfg_bool('daily_tasks_on', true)) then raise exception 'المهام اليومية مش شغّالة دلوقتي'; end if;
  select role::text into v_role from profiles where id = auth.uid();
  if v_role is null or v_role = 'customer' then raise exception 'غير مصرح'; end if;
  select * into d from staff_ch_defs where id = p_def;
  if not found or not p_sw_task_ok(d, auth.uid(), v_role, v_day) then raise exception 'المهمة دي مش ليك النهارده'; end if;
  if not exists (select 1 from attendance a where a.staff_id = auth.uid() and (a.check_in at time zone my_tz())::date = v_day) then
    raise exception 'سجّل حضورك الأول'; end if;
  v_chk := public.p_sw_verify(d, auth.uid(), v_day);
  if not (v_chk->>'ok')::boolean then
    raise exception 'لسه ماوصلتش للرقم النهارده — النظام شايف % من %', v_chk->>'have', v_chk->>'need';
  end if;
  insert into staff_ch_log(def_id, staff_id, title, day) values (d.id, auth.uid(), d.title, v_day)
    on conflict (def_id, staff_id, day) do nothing returning id into v_id;
  if v_id is null then raise exception 'سجّلت المهمة دي النهارده قبل كده'; end if;
  return v_id;
end $$;

-- ================================================================ ٣) عجلة المساعدين لوحدها
-- الشاشة بقت بتعرف لكل واحد: هل العجلة متاحة له ولا لأ (المساعد بيتحكم فيها مفتاح مستقل)
create or replace function public.staff_ch_me() returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare v_role text; v_day date := p_sw_day(); v_left int; v_max int := p_ref_cfg('staff_wheel_day_max',2)::int; v_wheel boolean;
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  select role::text into v_role from profiles where id = auth.uid();
  if v_role is null or v_role = 'customer' then raise exception 'غير مصرح'; end if;
  v_wheel := p11_cfg_bool('staff_wheel_on', false)
             and (v_role <> 'assistant' or p11_cfg_bool('staff_wheel_assistant', false));
  v_left := greatest(0, v_max - (select count(*) from staff_ch_log where staff_id = auth.uid() and day = v_day and status = 'spun'));
  return jsonb_build_object(
    'on', v_wheel, 'tasks_on', p11_cfg_bool('daily_tasks_on', true),
    'role', v_role, 'points', p_sw_pts(auth.uid()), 'spins_left', v_left,
    'checked_in', exists (select 1 from attendance a where a.staff_id = auth.uid() and (a.check_in at time zone my_tz())::date = v_day),
    'list', coalesce((select jsonb_agg(jsonb_build_object('def_id', d.id, 'title', d.title, 'mine', d.staff_id is not null, 'log_id', l.id, 'status', l.status, 'prize', l.prize_label, 'verify', public.p_sw_verify(d, auth.uid(), v_day)) order by d.sort, d.id)
       from staff_ch_defs d left join staff_ch_log l on l.def_id = d.id and l.staff_id = auth.uid() and l.day = v_day
       where p_sw_task_ok(d, auth.uid(), v_role, v_day)), '[]'::jsonb),
    'rewards', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'label', label, 'cost', cost) order by cost) from staff_rewards where active), '[]'::jsonb),
    'redeems', coalesce((select jsonb_agg(jsonb_build_object('label', label, 'cost', cost, 'status', status) order by id desc) from (select * from staff_redeems where staff_id = auth.uid() order by id desc limit 5) r), '[]'::jsonb),
    'slices', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'label', label, 'kind', kind) order by sort, id) from staff_wheel_slices where active), '[]'::jsonb));
end $$;

create or replace function public.staff_ch_spin(p_log bigint) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare l staff_ch_log; s staff_wheel_slices; v_tot int; v_pick int; v_acc int := 0; v_day date := p_sw_day();
        v_max int := p_ref_cfg('staff_wheel_day_max',2)::int; v_cap numeric := p_ref_cfg('staff_wheel_cash_month',500);
        v_month numeric; v_label text; v_kind text; v_val numeric; v_sid bigint; v_role text;
begin
  select role::text into v_role from profiles where id = auth.uid();
  if not (p11_cfg_bool('staff_wheel_on', false)
          and (v_role is distinct from 'assistant' or p11_cfg_bool('staff_wheel_assistant', false))) then
    raise exception 'عجلة الموظفين مش شغّالة دلوقتي';
  end if;
  select * into l from staff_ch_log where id = p_log for update;
  if not found or l.staff_id <> auth.uid() then raise exception 'غير مصرح'; end if;
  if l.status <> 'confirmed' then raise exception 'لازم المدير أو الكاشير يأكّد التحدي الأول'; end if;
  if (select count(*) from staff_ch_log where staff_id = auth.uid() and day = v_day and status = 'spun') >= v_max then raise exception 'خلّصت لفات النهارده'; end if;
  select coalesce(sum(weight),0) into v_tot from staff_wheel_slices where active and weight > 0;
  if v_tot <= 0 then raise exception 'العجلة مفيهاش جوايز، كلّم المدير'; end if;
  v_pick := floor(random() * v_tot)::int;
  for s in select * from staff_wheel_slices where active and weight > 0 order by sort, id loop
    v_acc := v_acc + s.weight;
    if v_pick < v_acc then exit; end if;
  end loop;
  v_label := s.label; v_kind := s.kind; v_val := s.value; v_sid := s.id;
  if v_kind = 'cash' then
    select coalesce(sum(prize_value),0) into v_month from staff_ch_log where prize_kind = 'cash' and spun_at >= date_trunc('month', now() at time zone my_tz()) at time zone my_tz();
    if v_val <= 0 or v_month + v_val > v_cap then v_kind := 'none'; v_val := 0; v_label := 'حظ أوفر'; v_sid := coalesce((select id from staff_wheel_slices where active and kind = 'none' order by sort, id limit 1), s.id); end if;
  end if;
  if v_kind = 'cash' then
    insert into staff_transactions(staff_id, kind, amount, note, created_by) values (auth.uid(), 'bonus', round(v_val,2), 'جايزة عجلة تحديات الموظفين: ' || l.title, auth.uid());
  elsif v_kind = 'points' and v_val > 0 then
    insert into staff_points_ledger(staff_id, pts, reason) values (auth.uid(), v_val::int, 'عجلة التحديات: ' || l.title);
  end if;
  update staff_ch_log set status = 'spun', prize_label = v_label, prize_kind = v_kind, prize_value = v_val, spun_at = now() where id = l.id;
  return jsonb_build_object('label', v_label, 'kind', v_kind, 'value', v_val, 'points', p_sw_pts(auth.uid()), 'slice_id', v_sid);
end $$;

-- ================================================================ ٤) المسئول: جرد النهارده
-- (الدالة دي كانت في patch_mgr_tasks.sql؛ هنا بنفسها + مهمة الجرد)
create or replace function public.mgr_verify(p_kind text, p_staff uuid, p_ref text, p_day date)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare tz text := my_tz(); v_bad int := 0; f timestamptz := (p_day::timestamp at time zone tz); t timestamptz := ((p_day+1)::timestamp at time zone tz);
begin
  if p_kind = 'close_drawer' then
    return jsonb_build_object('ok', exists (select 1 from business_days b where b.day = p_day and b.closed_at is not null),
                              'evidence', jsonb_build_object('closed_at', (select b.closed_at from business_days b where b.day = p_day)));

  elsif p_kind = 'open_tickets' then
    select count(*) into v_bad from appointments a
     where a.barber_id = p_staff and a.day = p_day and a.status = 'done' and a.completed_at is null;
    return jsonb_build_object('ok', v_bad = 0, 'evidence', jsonb_build_object('tickets', v_bad,
      'ids', coalesce((select jsonb_agg(a.id order by a.id) from appointments a where a.barber_id = p_staff and a.day = p_day and a.status = 'done' and a.completed_at is null), '[]'::jsonb)));

  elsif p_kind = 'no_customer' then
    select count(*) into v_bad from invoices i
     where i.barber_id = p_staff and i.created_at >= f and i.created_at < t and i.customer_id is null;
    return jsonb_build_object('ok', v_bad = 0, 'evidence', jsonb_build_object('invoices', v_bad,
      'nos', coalesce((select jsonb_agg(i.no order by i.no) from invoices i where i.barber_id = p_staff and i.created_at >= f and i.created_at < t and i.customer_id is null), '[]'::jsonb)));

  elsif p_kind = 'winback' then
    select count(*) into v_bad from winback_log w where (w.sent_at at time zone tz)::date = p_day;
    return jsonb_build_object('ok', v_bad > 0, 'evidence', jsonb_build_object('sent', v_bad));

  elsif p_kind = 'cleanliness' then
    return jsonb_build_object('ok', true, 'evidence', jsonb_build_object('by', 'المسئول'));

  elsif p_kind = 'stock_recon' then
    return jsonb_build_object('ok', exists (select 1 from count_runs c where c.day = p_day),
      'evidence', jsonb_build_object(
        'runs', coalesce((select jsonb_agg(jsonb_build_object('kind', c.kind, 'items', c.items, 'gap', c.gap) order by c.id) from count_runs c where c.day = p_day), '[]'::jsonb),
        'gap', coalesce((select sum(c.gap) from count_runs c where c.day = p_day), 0),
        'items', coalesce((select max(c.items) from count_runs c where c.day = p_day), 0)));

  elsif p_kind = 'low_stock' then
    select count(*) into v_bad from products p where p.active and not p.archived and p.stock <= p.min_stock;
    return jsonb_build_object('ok', v_bad = 0, 'evidence', jsonb_build_object('items', v_bad,
      'names', coalesce((select jsonb_agg(p.name order by p.name) from products p where p.active and not p.archived and p.stock <= p.min_stock), '[]'::jsonb)));

  elsif p_kind = 'no_service' then
    select count(*) into v_bad from appointments a
     where a.barber_id = p_staff and a.day = p_day and a.status = 'done'
       and not exists (select 1 from invoices i join invoice_items ii on ii.invoice_id = i.id
                        where i.appointment_id = a.id and ii.item_type = 'service');
    return jsonb_build_object('ok', v_bad = 0, 'evidence', jsonb_build_object('tickets', v_bad,
      'ids', coalesce((select jsonb_agg(a.id order by a.id) from appointments a
                        where a.barber_id = p_staff and a.day = p_day and a.status = 'done'
                          and not exists (select 1 from invoices i join invoice_items ii on ii.invoice_id = i.id
                                           where i.appointment_id = a.id and ii.item_type = 'service')), '[]'::jsonb)));
  end if;
  return jsonb_build_object('ok', true, 'evidence', '{}'::jsonb);
end $$;

-- المهام اللي النظام بيثبتها لوحده: بتتقفل أول ما الدليل يبقى موجود، من غير ما حد يدوس
create or replace function public.mgr_my(p_day date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_day date := coalesce(p_day, biz_today()); v_me uuid := auth.uid(); v_out jsonb;
begin
  if v_me is null then raise exception 'غير مصرح'; end if;
  begin perform public.mgr_scan_today(); exception when others then null; end;
  begin
    update public.mgr_tasks t
       set status = 'confirmed', done_at = now(),
           last_evidence = (public.mgr_verify(t.kind, t.staff_id, t.ref, t.day))->'evidence'
     where t.day = v_day and t.status = 'open' and t.auto_ok and t.staff_id = v_me
       and ((public.mgr_verify(t.kind, t.staff_id, t.ref, t.day))->>'ok')::boolean;
  exception when others then null; end;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', t.id, 'kind', t.kind, 'title', t.title, 'detail', t.detail,
           'status', t.status, 'tries', t.tries, 'evidence', t.last_evidence,
           'late', (t.status = 'open' and t.day < v_day))
         order by (t.status = 'open') desc, t.id), '[]'::jsonb) into v_out
    from public.mgr_tasks t where t.staff_id = v_me and t.day = v_day;
  return jsonb_build_object('day', v_day, 'list', v_out);
end $$;

-- ================================================================ ٥) مهمة الجرد في المسح اليومي
create or replace function public.mgr_scan_facts(p_day date default null)
returns int language plpgsql security definer set search_path to 'public' as $$
declare v_day date := coalesce(p_day, biz_today()); v_sup uuid; v_add int := 0; v_gap numeric;
begin
  select p.id into v_sup from public.profiles p where p.role::text = 'manager'
   order by (select max(w.sent_at) from public.winback_log w where w.sent_by = p.id) desc nulls last,
            p.created_at nulls last limit 1;
  if v_sup is null then return 0; end if;
  if not exists (select 1 from public.count_runs c where c.day = v_day) then
    insert into public.mgr_tasks(day, staff_id, role, kind, title, detail, ref, auto_ok)
    values (v_day, v_sup, 'manager', 'stock_recon', 'راجع الجرد: المخزون وبضاعة المحل',
            'لسه مفيش جرد النهارده — اعدّ اللي على الرف والمخزن وقارنه بالسيستم', v_day::text, true)
    on conflict do nothing;
    get diagnostics v_add = row_count;
  end if;
  return v_add;
end $$;
revoke all on function public.mgr_scan_facts(date) from public, anon, authenticated;

-- بنشغّلها من نفس نقطة المسح (بعد ما المسح الأساسي يخلص)
do $$
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'mgr_scan_core_base')
     and exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'mgr_scan_core') then
    alter function public.mgr_scan_core(date) rename to mgr_scan_core_base;
  end if;
end $$;

create or replace function public.mgr_scan_core(p_day date default null)
returns int language plpgsql security definer set search_path to 'public' as $$
declare v_n int;
begin
  v_n := public.mgr_scan_core_base(p_day);
  begin
    v_n := v_n + public.mgr_scan_facts(p_day);
  exception when others then
    raise warning 'mgr scan facts: %', sqlerrm;
  end;
  return v_n;
end $$;
