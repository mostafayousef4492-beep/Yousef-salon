-- «المجنَّب»: كل يوم السيستم يقولك تجنّب كام للمصاريف الثابتة (إيجار، كهربا...) وعمولات الصنايعية ومرتبات المساعدين،
-- وبضغطة بيتسحب المبلغ من الدرج (حركة سحب بتصنيف «تجنيب») وبيتجمّع تحت بند لكل حاجة لحد ما تصرفه آخر الشهر.
-- المبلغ اليومي للثابت = المبلغ الشهري ÷ عدد أيام الشهر، ونفس الشيء لمرتبات المساعدين (من مرتب كل مساعد في ملفه). العمولة بتتحسب من شغل اليوم وبتتبعت من الشاشة (والضغط تاني بيزوّد الفرق بس).
-- آمن للتشغيل أكتر من مرة. بيتطلب patch_profit_pack.sql (cash_moves.category).
create table if not exists public.setaside_items (
  id bigserial primary key,
  name text not null check (btrim(name) <> ''),
  monthly numeric not null default 0 check (monthly >= 0),
  active boolean not null default true,
  sort int not null default 0
);
create unique index if not exists setaside_items_name_uq on public.setaside_items (lower(btrim(name)));
create table if not exists public.setaside_log (
  id bigserial primary key,
  day date not null,
  kind text not null check (kind in ('fixed', 'commission', 'assistant', 'spend')),
  batch uuid,                                    -- كل ضغطة تجنيب ليها رقم، عشان الإلغاء يشيلها كلها
  bucket text,                                   -- للصنايعية/المساعدين (item_id فاضي): commission | assistant
  item_id bigint references public.setaside_items(id) on delete set null,
  label text not null,
  amount numeric not null check (amount <> 0),   -- موجب = تجنيب، سالب = صرف من المجنَّب
  move_id bigint,
  note text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists setaside_log_day on public.setaside_log (day);
create index if not exists setaside_log_item on public.setaside_log (item_id);
create unique index if not exists setaside_fixed_once on public.setaside_log (day, item_id) where kind = 'fixed';
-- لو الملف اتشغّل قبل كده بنسخته القديمة
alter table public.setaside_log add column if not exists bucket text;
alter table public.setaside_log add column if not exists batch uuid;
alter table public.setaside_log drop constraint if exists setaside_log_kind_check;
alter table public.setaside_log add constraint setaside_log_kind_check check (kind in ('fixed', 'commission', 'assistant', 'spend'));
update public.setaside_log set bucket = 'commission' where item_id is null and bucket is null;
create unique index if not exists setaside_assistant_once on public.setaside_log (day) where kind = 'assistant';
-- إعدادات: تضيف العمولات / مرتبات المساعدين للمجنَّب ولا لأ
create table if not exists public.setaside_cfg (id int primary key default 1 check (id = 1), commission boolean not null default true, assistants boolean not null default true);
insert into public.setaside_cfg(id) values (1) on conflict do nothing;
alter table public.setaside_cfg enable row level security;
alter table public.setaside_items enable row level security;
alter table public.setaside_log enable row level security;   -- مفيش سياسات: الوصول من الدوال بس

alter table public.cash_moves drop constraint if exists cash_moves_category_chk;
alter table public.cash_moves add constraint cash_moves_category_chk
  check (category is null or category in ('owner_draw', 'bank_deposit', 'owner_inject', 'float', 'other', 'setaside'));

-- الحالة: لكل بند (المصاريف الثابتة + العمولات): الشهري، اليومي، اتجنّب النهارده؟، تجنيب وصرف الشهر، والرصيد التراكمي
create or replace function public.setaside_status(p_day date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_dim int := extract(day from (date_trunc('month', p_day) + interval '1 month - 1 day'))::int; v_m0 date := date_trunc('month', p_day)::date; v_m1 date := (date_trunc('month', p_day) + interval '1 month')::date; r jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select jsonb_build_object('days_in_month', v_dim, 'cfg', (select to_jsonb(c) - 'id' from setaside_cfg c where id = 1),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'monthly', i.monthly, 'active', i.active,
        'daily', round(i.monthly / v_dim, 2),
        'missed', (select count(*) from generate_series(v_m0, p_day, interval '1 day') d where not exists (select 1 from setaside_log l where l.item_id = i.id and l.kind = 'fixed' and l.day = d::date)),
        'done_today', exists (select 1 from setaside_log l where l.item_id = i.id and l.kind = 'fixed' and l.day = p_day),
        'month_set', coalesce((select sum(l.amount) from setaside_log l where l.item_id = i.id and l.amount > 0 and l.day >= v_m0 and l.day < v_m1), 0),
        'month_spent', coalesce((select -sum(l.amount) from setaside_log l where l.item_id = i.id and l.amount < 0 and l.day >= v_m0 and l.day < v_m1), 0),
        'balance', coalesce((select sum(l.amount) from setaside_log l where l.item_id = i.id), 0)) order by i.sort, i.id) from setaside_items i), '[]'::jsonb),
    'commission', jsonb_build_object(
        'today_set', coalesce((select sum(l.amount) from setaside_log l where l.kind = 'commission' and l.day = p_day), 0),
        'month_set', coalesce((select sum(l.amount) from setaside_log l where l.bucket = 'commission' and l.amount > 0 and l.day >= v_m0 and l.day < v_m1), 0),
        'month_spent', coalesce((select -sum(l.amount) from setaside_log l where l.bucket = 'commission' and l.amount < 0 and l.day >= v_m0 and l.day < v_m1), 0),
        'balance', coalesce((select sum(l.amount) from setaside_log l where l.bucket = 'commission'), 0)),
    'assistants', jsonb_build_object(
        'monthly', coalesce((select sum(salary) from profiles where role::text = 'assistant' and coalesce(salary, 0) > 0), 0),
        'daily', round(coalesce((select sum(salary) from profiles where role::text = 'assistant' and coalesce(salary, 0) > 0), 0) / v_dim, 2),
        'people', coalesce((select jsonb_agg(jsonb_build_object('name', full_name, 'monthly', salary, 'daily', round(salary / v_dim, 2)) order by full_name) from profiles where role::text = 'assistant' and coalesce(salary, 0) > 0), '[]'::jsonb),
        'missed', (select count(*) from generate_series(v_m0, p_day, interval '1 day') d where not exists (select 1 from setaside_log l where l.kind = 'assistant' and l.day = d::date)),
        'done_today', exists (select 1 from setaside_log l where l.kind = 'assistant' and l.day = p_day),
        'month_set', coalesce((select sum(l.amount) from setaside_log l where l.bucket = 'assistant' and l.amount > 0 and l.day >= v_m0 and l.day < v_m1), 0),
        'month_spent', coalesce((select -sum(l.amount) from setaside_log l where l.bucket = 'assistant' and l.amount < 0 and l.day >= v_m0 and l.day < v_m1), 0),
        'balance', coalesce((select sum(l.amount) from setaside_log l where l.bucket = 'assistant'), 0)),
    'closed', exists (select 1 from cash_closings c where c.day = p_day)) into r;
  return r;
end $$;

-- جنّب النهارده: بيطلّع الثابت اليومي لكل بند لسه ماتجنّبش + فرق العمولة (p_commission = عمولة النهارده لحد دلوقتي)، وبيسجّل سحب واحد من الدرج
drop function if exists public.setaside_do(date, numeric);
drop function if exists public.setaside_do(date, numeric, date, numeric);
-- الأيام الفايتة: سحبتها بتتسجّل «من فلوس أيام فاتت» (prev_day) فمبتدخلش في حركة النهارده وصافي النهارده. وتجنيب النهارده نفسه سحبة عادية.
create or replace function public.setaside_do(p_day date, p_commission numeric default 0, p_from date default null, p_comm_today numeric default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_dim int := extract(day from (date_trunc('month', p_day) + interval '1 month - 1 day'))::int; v_cc boolean := coalesce((select commission from setaside_cfg where id = 1), true); v_ca boolean := coalesce((select assistants from setaside_cfg where id = 1), true);
  v_from date := least(coalesce(p_from, p_day), p_day); d date; v_have numeric; v_today_have numeric; v_comm numeric := 0; v_ct numeric := 0; v_batch uuid := gen_random_uuid(); v_now numeric; v_prev numeric; v_fixed numeric; v_asst numeric; v_cm numeric; v_move bigint; v_pmove bigint; i record;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_day is null then raise exception 'اليوم مطلوب'; end if;
  if exists (select 1 from cash_closings c where c.day = p_day) then raise exception 'اليوم ده اتقفل. أعد فتحه الأول لو عايز تجنّب عليه'; end if;
  if date_trunc('month', v_from) <> date_trunc('month', p_day) then raise exception 'التجنيب من أول الشهر بس'; end if;
  for d in select g::date from generate_series(v_from, p_day, interval '1 day') g loop
    for i in select * from setaside_items where active and monthly > 0 and not exists (select 1 from setaside_log l where l.item_id = setaside_items.id and l.kind = 'fixed' and l.day = d) order by sort, id loop
      insert into setaside_log(day, kind, item_id, label, amount, batch) values (d, 'fixed', i.id, i.name, round(i.monthly / v_dim, 2), v_batch);
    end loop;
  end loop;
  select coalesce(sum(l.amount), 0) into v_have from setaside_log l where l.kind = 'commission' and l.day between v_from and p_day and l.batch is distinct from v_batch;
  v_comm := round(greatest(coalesce(p_commission, 0), 0) - v_have, 2);
  if v_cc and v_comm > 0 then
    -- جزء النهارده من العمولة (لو متبعت) بيتحسب سحبة عادية، والباقي من أيام فاتت
    select coalesce(sum(l.amount), 0) into v_today_have from setaside_log l where l.kind = 'commission' and l.day = p_day;
    v_ct := case when v_from = p_day then v_comm else least(v_comm, greatest(coalesce(p_comm_today, 0) - v_today_have, 0)) end;
    if v_ct > 0 then insert into setaside_log(day, kind, item_id, bucket, label, amount, batch) values (p_day, 'commission', null, 'commission', 'عمولات الصنايعية', round(v_ct, 2), v_batch); end if;
    if v_comm - v_ct > 0 then insert into setaside_log(day, kind, item_id, bucket, label, amount, batch) values (v_from, 'commission', null, 'commission', 'عمولات الصنايعية', round(v_comm - v_ct, 2), v_batch); end if;
  else v_comm := 0; end if;
  for d in select g::date from generate_series(v_from, p_day, interval '1 day') g where v_ca loop
    if not exists (select 1 from setaside_log l where l.kind = 'assistant' and l.day = d) then
      select round(coalesce(sum(salary), 0) / v_dim, 2) into v_have from profiles where role::text = 'assistant' and coalesce(salary, 0) > 0;
      if v_have > 0 then insert into setaside_log(day, kind, item_id, bucket, label, amount, batch) values (d, 'assistant', null, 'assistant', 'مرتبات المساعدين', v_have, v_batch); end if;
    end if;
  end loop;
  select coalesce(sum(amount) filter (where day = p_day), 0), coalesce(sum(amount) filter (where day < p_day), 0), coalesce(sum(amount) filter (where kind = 'fixed'), 0), coalesce(sum(amount) filter (where kind = 'assistant'), 0), coalesce(sum(amount) filter (where kind = 'commission'), 0)
    into v_now, v_prev, v_fixed, v_asst, v_cm from setaside_log where batch = v_batch;
  if v_now + v_prev <= 0 then raise exception 'مفيش جديد يتجنّب'; end if;
  if v_now > 0 then
    insert into cash_moves(day, kind, amount, category, note) values (p_day, 'withdraw', v_now, 'setaside', 'تجنيب النهارده') returning id into v_move;
    update setaside_log set move_id = v_move where batch = v_batch and day = p_day;
  end if;
  if v_prev > 0 then
    insert into cash_moves(day, kind, amount, category, note, prev_day) values (p_day, 'withdraw', v_prev, 'setaside', 'تجنيب أيام فاتت (من ' || v_from || ')', true) returning id into v_pmove;
    update setaside_log set move_id = v_pmove where batch = v_batch and day < p_day;
  end if;
  return jsonb_build_object('fixed', v_fixed, 'commission', v_cm, 'assistants', v_asst, 'total', v_now + v_prev, 'today', v_now, 'prev', v_prev);
end $$;

-- صرف من المجنَّب (آخر الشهر): بيخصم من رصيد البند، ولو البند ثابت وعلّمت «سجّله مصروف» بيتسجّل مصروف من برا الدرج. العمولات بتتصرف من الرواتب/السلف فمبنسجّلش مصروف لها
drop function if exists public.setaside_spend(bigint, numeric, boolean, text, date);
create or replace function public.setaside_spend(p_item bigint, p_amount numeric, p_as_expense boolean default false, p_note text default null, p_day date default null, p_bucket text default 'commission') returns void
language plpgsql security definer set search_path = public as $$
declare v_day date := coalesce(p_day, (now() at time zone coalesce(my_tz(), 'Africa/Cairo'))::date); v_bal numeric; v_name text;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'اكتب مبلغ صحيح'; end if;
  if p_item is null and p_bucket not in ('commission', 'assistant') then raise exception 'نوع غير معروف'; end if;
  if p_item is null then v_name := case when p_bucket = 'assistant' then 'مرتبات المساعدين' else 'عمولات الصنايعية' end;
  else select name into v_name from setaside_items where id = p_item; if not found then raise exception 'البند مش موجود'; end if; end if;
  select coalesce(sum(l.amount), 0) into v_bal from setaside_log l where case when p_item is null then l.bucket = p_bucket else l.item_id = p_item end;
  if p_amount > v_bal then raise exception 'المجنَّب لـ«%» % بس', v_name, v_bal; end if;
  insert into setaside_log(day, kind, item_id, bucket, label, amount, note) values (v_day, 'spend', p_item, case when p_item is null then p_bucket end, v_name, -p_amount, nullif(btrim(coalesce(p_note, '')), ''));
  if p_as_expense and p_item is not null then
    insert into expenses(category, amount, note, spent_on, paid_from) values (v_name, p_amount, coalesce(nullif(btrim(coalesce(p_note, '')), ''), 'من المجنَّب'), v_day, 'other');
  end if;
end $$;

create or replace function public.setaside_cfg_set(p_commission boolean, p_assistants boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  insert into setaside_cfg(id, commission, assistants) values (1, coalesce(p_commission, true), coalesce(p_assistants, true))
  on conflict (id) do update set commission = excluded.commission, assistants = excluded.assistants;
end $$;

create or replace function public.setaside_item_save(p_id bigint, p_name text, p_monthly numeric, p_active boolean default true) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if btrim(coalesce(p_name, '')) = '' then raise exception 'اكتب اسم البند'; end if;
  if p_monthly is null or p_monthly < 0 then raise exception 'المبلغ الشهري غير صحيح'; end if;
  if p_id is null then
    insert into setaside_items(name, monthly, active, sort) values (btrim(p_name), p_monthly, coalesce(p_active, true), coalesce((select max(sort) + 1 from setaside_items), 0)) returning id into v_id;
  else
    update setaside_items set name = btrim(p_name), monthly = p_monthly, active = coalesce(p_active, true) where id = p_id returning id into v_id;
    if v_id is null then raise exception 'البند مش موجود'; end if;
  end if;
  return v_id;
exception when unique_violation then raise exception 'فيه بند بنفس الاسم';
end $$;

-- مسح بند: مسموح بس لو رصيده صفر (غير كده أوقفه)
create or replace function public.setaside_item_delete(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if coalesce((select sum(amount) from setaside_log where item_id = p_id), 0) <> 0 then raise exception 'البند ده فيه رصيد مجنَّب. اصرفه أو أوقف البند بدل ما تمسحه'; end if;
  delete from setaside_items where id = p_id;
end $$;

-- إلغاء تجنيب يوم (لو ضغطت غلط): بيمسح سجل التجنيب وحركة السحب بتاعته. مش مسموح لو اليوم اتقفل
create or replace function public.setaside_undo(p_day date) returns void
language plpgsql security definer set search_path = public as $$
declare v_moves bigint[]; v_batches uuid[];
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if exists (select 1 from cash_closings c where c.day = p_day) then raise exception 'اليوم ده اتقفل'; end if;
  select array_agg(distinct batch) into v_batches from setaside_log where day = p_day and kind in ('fixed', 'commission', 'assistant') and batch is not null;
  select array_agg(distinct move_id) into v_moves from setaside_log
    where kind in ('fixed', 'commission', 'assistant') and move_id is not null and ((day = p_day) or batch = any (coalesce(v_batches, '{}')));
  -- التجنيب «من أول الشهر» بيتشال كله مع بعض (سحبة النهارده وسحبة الأيام الفايتة)
  delete from setaside_log where kind in ('fixed', 'commission', 'assistant') and (day = p_day or batch = any (coalesce(v_batches, '{}')) or move_id = any (coalesce(v_moves, '{}')));
  if v_moves is not null then delete from cash_moves where id = any (v_moves) and category = 'setaside'; end if;
  if exists (select 1 from setaside_log group by item_id, bucket having sum(amount) < 0) then
    raise exception 'مينفعش تلغي: اتصرف من الرصيد ده بعد التجنيب. الغي الصرف الأول';   -- الخطأ بيرجّع كل حاجة زي ما كانت
  end if;
end $$;


-- تصليح التجنيب القديم (اللي اتعمل «من أول الشهر» وكله نزل على النهارده): الجزء الخاص بأيام فاتت يتحوّل لسحبة «من فلوس أيام فاتت»
do $$
declare m record; v_past numeric; v_new bigint;
begin
  for m in select cm.id, cm.day, cm.amount from cash_moves cm where cm.category = 'setaside' and not cm.prev_day
           and exists (select 1 from setaside_log l where l.move_id = cm.id and l.day < cm.day) loop
    select sum(amount) into v_past from setaside_log where move_id = m.id and day < m.day;
    insert into cash_moves(day, kind, amount, category, note, prev_day) values (m.day, 'withdraw', v_past, 'setaside', 'تجنيب أيام فاتت', true) returning id into v_new;
    update setaside_log set move_id = v_new where move_id = m.id and day < m.day;
    if m.amount - v_past > 0 then update cash_moves set amount = m.amount - v_past, note = 'تجنيب النهارده' where id = m.id;
    else delete from cash_moves where id = m.id; end if;
  end loop;
end $$;

revoke all on function public.setaside_status(date), public.setaside_do(date, numeric, date, numeric), public.setaside_spend(bigint, numeric, boolean, text, date, text), public.setaside_item_save(bigint, text, numeric, boolean), public.setaside_item_delete(bigint), public.setaside_undo(date), public.setaside_cfg_set(boolean, boolean) from public, anon;
grant execute on function public.setaside_status(date), public.setaside_do(date, numeric, date, numeric), public.setaside_spend(bigint, numeric, boolean, text, date, text), public.setaside_item_save(bigint, text, numeric, boolean), public.setaside_item_delete(bigint), public.setaside_undo(date), public.setaside_cfg_set(boolean, boolean) to authenticated;
notify pgrst, 'reload schema';
