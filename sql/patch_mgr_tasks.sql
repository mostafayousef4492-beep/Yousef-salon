-- patch_mgr_tasks.sql — النظام بيكتب مهام الموظفين بنفسه من اللي هو عارفه فعلًا
-- مفيش أي لمس على الفواتير أو الكاشير: جدول جديد + دوال جديدة بس.

create table if not exists public.mgr_tasks (
  id bigserial primary key,
  day date not null,
  staff_id uuid references public.profiles(id) on delete cascade,
  role text,
  kind text not null,
  title text not null,
  detail text,
  ref text,
  status text not null default 'open',
  auto_ok boolean not null default false,
  tries int not null default 0,
  last_evidence jsonb,
  created_at timestamptz not null default now(),
  done_at timestamptz,
  decided_by uuid,
  decided_at timestamptz,
  constraint mgr_tasks_status_chk check (status in ('open','done','confirmed','rejected'))
);
create unique index if not exists mgr_tasks_uq on public.mgr_tasks
  (day, kind, coalesce(ref,''), coalesce(staff_id,'00000000-0000-0000-0000-000000000000'::uuid));
create index if not exists mgr_tasks_staff_idx on public.mgr_tasks(staff_id, day);
alter table public.mgr_tasks enable row level security;

-- ------------------------------------------------------------------ الفحص
-- بيرجّع (خلصت؟، الدليل) لكل نوع. ده اللي بيخلي النظام يراجع بنفسه.
create or replace function public.mgr_verify(p_kind text, p_staff uuid, p_ref text, p_day date)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare tz text := my_tz(); v_bad int := 0; v_ev jsonb; f timestamptz := (p_day::timestamp at time zone tz); t timestamptz := ((p_day+1)::timestamp at time zone tz);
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

-- ------------------------------------------------------------------ توليد المهام
create or replace function public.mgr_scan_core(p_day date default null)
returns int language plpgsql security definer set search_path to 'public' as $$
declare v_day date := coalesce(p_day, biz_today()); v_n int := 0; r record; v_add int; v_sup uuid; v_lapsed int;
begin
  if not p11_cfg_bool('mgr_tasks_on', true) then return 0; end if;
  -- المسئول: المدير اللي فعلاً بيبعت للزباين (آخر واحد بعت)، ولو مفيش حد يبقى أول مدير
  select p.id into v_sup from public.profiles p where p.role::text = 'manager'
   order by (select max(w.sent_at) from public.winback_log w where w.sent_by = p.id) desc nulls last,
            p.created_at nulls last limit 1;

  -- 1) اقفل اليوم بجرد الدرج (لصاحب المحل) — بس لو اليوم مفتوح وفيه شغل
  if exists (select 1 from business_days b where b.day = v_day and b.closed_at is null)
     and (now() at time zone my_tz())::time >= make_time(coalesce((setting('close_hour','20'::jsonb) #>> '{}')::int, 20), 0, 0)
     and exists (select 1 from invoices i where i.created_at >= (v_day::timestamp at time zone my_tz())
                                            and i.created_at < ((v_day+1)::timestamp at time zone my_tz())) then
    insert into public.mgr_tasks(day, staff_id, role, kind, title, detail, ref, auto_ok)
    values (v_day, null, 'owner', 'close_drawer', 'اقفل اليوم بجرد الدرج',
            'اليوم مفتوح وفيه فواتير — اقفله بعد ما تعدّ الدرج', v_day::text, true)
    on conflict do nothing;
    get diagnostics v_add = row_count; v_n := v_n + v_add;
  end if;

  -- 2) تذاكر خلصت ولسه مفتوحة + 3) فواتير من غير عميل + 5) تذكرة من غير خدمة — لكل حلاق
  for r in select p.id, p.full_name from profiles p where p.role::text = 'barber' loop
    if exists (select 1 from appointments a where a.barber_id = r.id and a.day = v_day and a.status = 'done' and a.completed_at is null) then
      insert into public.mgr_tasks(day, staff_id, role, kind, title, detail, ref, auto_ok)
      values (v_day, r.id, 'barber', 'open_tickets', 'اقفل التذاكر اللي خلصت',
              'عندك تذاكر خدمتها خلصت ولسه مفتوحة — اقفلها من الشاشة', v_day::text, true)
      on conflict do nothing;
      get diagnostics v_add = row_count; v_n := v_n + v_add;
    end if;
    if exists (select 1 from invoices i where i.barber_id = r.id and i.customer_id is null
                 and i.created_at >= (v_day::timestamp at time zone my_tz()) and i.created_at < ((v_day+1)::timestamp at time zone my_tz())) then
      insert into public.mgr_tasks(day, staff_id, role, kind, title, detail, ref, auto_ok)
      values (v_day, r.id, 'barber', 'no_customer', 'فاتورة من غير عميل',
              'فيه فواتير النهاردة من غير اسم عميل — اكتب العميل أو بلّغ الكاشير', v_day::text, true)
      on conflict do nothing;
      get diagnostics v_add = row_count; v_n := v_n + v_add;
    end if;
    if exists (select 1 from appointments a where a.barber_id = r.id and a.day = v_day and a.status = 'done'
                 and not exists (select 1 from invoices i join invoice_items ii on ii.invoice_id = i.id
                                  where i.appointment_id = a.id and ii.item_type = 'service')) then
      insert into public.mgr_tasks(day, staff_id, role, kind, title, detail, ref, auto_ok)
      values (v_day, r.id, 'barber', 'no_service', 'تذكرة خلصت من غير خدمة',
              'تذكرة اتقفلت ومفيش خدمة متسجلة عليها — سجّل الخدمة', v_day::text, true)
      on conflict do nothing;
      get diagnostics v_add = row_count; v_n := v_n + v_add;
    end if;
  end loop;

  -- 7) المسئول: النضافة، والزباين اللي بقالهم فترة مجابوش
  if v_sup is not null and exists (select 1 from business_days b where b.day = v_day and b.closed_at is null) then
    if exists (select 1 from staff_ch_defs d where d.active and d.role = 'assistant') then
      insert into public.mgr_tasks(day, staff_id, role, kind, title, detail, ref, auto_ok)
      values (v_day, v_sup, 'manager', 'cleanliness', 'اتأكد إن النضافة اتعملت',
              'مهام النضافة عند المساعدين — اتأكد إنها اتعملت النهاردة', v_day::text, false)
      on conflict do nothing;
      get diagnostics v_add = row_count; v_n := v_n + v_add;
    end if;
    select count(*) into v_lapsed from (select c.id from customers c join invoices i on i.customer_id = c.id
                                          group by c.id having max(i.created_at) < now() - interval '60 days') q;
    if v_lapsed > 0 then
      insert into public.mgr_tasks(day, staff_id, role, kind, title, detail, ref, auto_ok)
      values (v_day, v_sup, 'manager', 'winback', 'ابعت للزباين اللي بقالهم فترة مجابوش',
              v_lapsed::text || ' زبون بقالهم أكتر من 60 يوم — ابعتلهم من صفحة «رجوع العملاء»', v_day::text, true)
      on conflict do nothing;
      get diagnostics v_add = row_count; v_n := v_n + v_add;
    end if;
  end if;

  -- 4) أصناف وصلت للحد الأدنى (لصاحب المحل/المخزون)
  if exists (select 1 from products p where p.active and not p.archived and p.stock <= p.min_stock) then
    insert into public.mgr_tasks(day, staff_id, role, kind, title, detail, ref, auto_ok)
    values (v_day, null, 'owner', 'low_stock', 'أصناف تحت الحد الأدنى',
            'فيه أصناف خلصت أو قربت — راجع المخزون', v_day::text, true)
    on conflict do nothing;
    get diagnostics v_add = row_count; v_n := v_n + v_add;
  end if;

  return v_n;
end $$;

-- ------------------------------------------------------------------ تشغيل المسح
-- جدول صغير يعرف آخر مرة المسح اشتغل فيها النهاردة (عشان القراءة تطلقه من غير ما يتكرر على كل فتحة شاشة)
create table if not exists public.mgr_scan_runs (
  day date primary key,
  ran_at timestamptz not null default now(),
  n int not null default 0
);
alter table public.mgr_scan_runs enable row level security;

-- النسخة اللي الشاشات بتستخدمها: مسح لو لسه ما اشتغلش النهاردة، أو بقاله أكتر من 5 دقايق
create or replace function public.mgr_scan_today()
returns int language plpgsql security definer set search_path to 'public' as $$
declare v_day date := biz_today(); v_last timestamptz; v_n int := 0;
begin
  select ran_at into v_last from public.mgr_scan_runs where day = v_day;
  if v_last is not null and v_last > now() - interval '5 minutes' then return 0; end if;
  v_n := public.mgr_scan_core(v_day);
  insert into public.mgr_scan_runs(day, ran_at, n) values (v_day, now(), v_n)
    on conflict (day) do update set ran_at = now(), n = public.mgr_scan_runs.n + excluded.n;
  return v_n;
end $$;

-- النسخة العامة: للمدير بس
create or replace function public.mgr_scan(p_day date default null)
returns int language plpgsql security definer set search_path to 'public' as $$
begin
  if not p11_is_manager() then raise exception 'غير مصرح'; end if;
  return public.mgr_scan_core(p_day);
end $$;

-- المهام بتتولد لحظة ما يوم العمل يفتح
create or replace function public.mgr_on_day_open()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  if tg_op = 'INSERT' then
    if new.opened_at is null then return new; end if;
  elsif not (old.opened_at is null and new.opened_at is not null) then
    return new;
  end if;
  begin
    perform public.mgr_scan_core(new.day);
  exception when others then
    raise warning 'mgr scan on day open: %', sqlerrm;
  end;
  return new;
end $$;
drop trigger if exists mgr_on_day_open on public.business_days;
create trigger mgr_on_day_open after insert or update of opened_at on public.business_days
  for each row execute function public.mgr_on_day_open();

-- ------------------------------------------------------------------ للموظف
create or replace function public.mgr_my(p_day date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_day date := coalesce(p_day, biz_today()); v_me uuid := auth.uid(); v_out jsonb;
begin
  if v_me is null then raise exception 'غير مصرح'; end if;
  begin perform public.mgr_scan_today(); exception when others then null; end;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', t.id, 'kind', t.kind, 'title', t.title, 'detail', t.detail,
           'status', t.status, 'tries', t.tries, 'evidence', t.last_evidence,
           'late', (t.status = 'open' and t.day < v_day))
         order by (t.status = 'open') desc, t.id), '[]'::jsonb) into v_out
    from public.mgr_tasks t where t.staff_id = v_me and t.day = v_day;
  return jsonb_build_object('day', v_day, 'list', v_out);
end $$;

-- الموظف بيقول خلّصت — النظام بيراجع بنفسه فورًا
create or replace function public.mgr_done(p_id bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare t public.mgr_tasks; v_chk jsonb; v_me uuid := auth.uid();
begin
  select * into t from public.mgr_tasks where id = p_id for update;
  if t.id is null then raise exception 'المهمة مش موجودة'; end if;
  if not (t.staff_id = v_me or p11_is_manager()) then raise exception 'غير مصرح'; end if;
  if t.status in ('confirmed','rejected') then return jsonb_build_object('status', t.status, 'evidence', t.last_evidence); end if;

  v_chk := public.mgr_verify(t.kind, t.staff_id, t.ref, t.day);
  if t.auto_ok and (v_chk->>'ok')::boolean then
    update public.mgr_tasks set status = 'confirmed', done_at = now(), decided_by = v_me, decided_at = now(),
           tries = tries + 1, last_evidence = v_chk->'evidence' where id = t.id;
    return jsonb_build_object('status','confirmed','evidence', v_chk->'evidence');
  elsif t.auto_ok then
    update public.mgr_tasks set status = 'open', done_at = null, tries = tries + 1, last_evidence = v_chk->'evidence' where id = t.id;
    return jsonb_build_object('status','open','still', true, 'evidence', v_chk->'evidence');
  else
    update public.mgr_tasks set status = 'done', done_at = now(), tries = tries + 1 where id = t.id;
    return jsonb_build_object('status','done','evidence', '{}'::jsonb);
  end if;
end $$;

-- ------------------------------------------------------------------ لصاحب المحل
create or replace function public.mgr_board(p_day date default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_day date := coalesce(p_day, biz_today()); v_out jsonb;
begin
  if not p11_is_manager() then raise exception 'غير مصرح'; end if;
  begin perform public.mgr_scan_today(); exception when others then null; end;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', t.id, 'kind', t.kind, 'title', t.title, 'detail', t.detail,
           'status', t.status, 'tries', t.tries, 'evidence', t.last_evidence,
           'who', coalesce(pr.full_name, 'الإدارة'), 'role', t.role,
           'late', (t.status = 'open' and (t.day < v_day or t.created_at < now() - interval '6 hours')),
           'hours_open', round(extract(epoch from (now() - t.created_at)) / 3600.0, 1))
         order by (t.status = 'open') desc, t.day, t.id), '[]'::jsonb) into v_out
    from public.mgr_tasks t left join public.profiles pr on pr.id = t.staff_id
   where t.day >= v_day - 7 and t.day <= v_day;
  return jsonb_build_object('day', v_day,
    'open', (select count(*) from public.mgr_tasks t where t.day >= v_day - 7 and t.status = 'open'),
    'late', (select count(*) from public.mgr_tasks t where t.day >= v_day - 7 and t.status = 'open'
               and (t.day < v_day or t.created_at < now() - interval '6 hours')),
    'list', v_out);
end $$;

-- ------------------------------------------------------------------ الصلاحيات
revoke all on function public.mgr_verify(text, uuid, text, date) from public, anon, authenticated;
revoke all on function public.mgr_scan_core(date) from public, anon, authenticated;
revoke all on function public.mgr_scan_today() from public, anon, authenticated;
revoke all on function public.mgr_on_day_open() from public, anon, authenticated;
revoke all on function public.mgr_scan(date) from public, anon;
revoke all on function public.mgr_my(date) from public, anon;
revoke all on function public.mgr_done(bigint) from public, anon;
revoke all on function public.mgr_board(date) from public, anon;
grant execute on function public.mgr_scan(date) to authenticated;
grant execute on function public.mgr_my(date) to authenticated;
grant execute on function public.mgr_done(bigint) to authenticated;
grant execute on function public.mgr_board(date) to authenticated;

drop policy if exists mgr_tasks_own_read on public.mgr_tasks;
create policy mgr_tasks_own_read on public.mgr_tasks for select to authenticated
  using (staff_id = auth.uid() or p11_is_manager());
