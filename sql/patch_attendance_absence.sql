-- زرار "غياب" في الحضور: بإذن / بدون إذن / إجازة
-- بإذن أو إجازة: يخصم يوم من الراتب الشهري (الراتب ÷ أيام الشهر) من غير أي غرامة.
--   (موظف "أجر يوم بالحضور" مفيش خصم له لأن اليوم أصلاً مش بيتسجل له أجر)
-- بدون إذن: يخصم المبلغ اللي المالك ظابطه للموظف (غرامة الغياب) بدل خصم اليوم.
-- الخصم المالي للمالك بس. المدير بيسجل الغياب من غير خصم.
create table if not exists staff_absence_cfg(
  staff_id uuid primary key references profiles(id) on delete cascade,
  fine numeric not null default 0 check (fine>=0),
  updated_at timestamptz default now());
alter table staff_absence_cfg enable row level security;
drop policy if exists sac_mgr on staff_absence_cfg;
create policy sac_mgr on staff_absence_cfg for select to authenticated using (is_mgr());

create table if not exists staff_absences(
  id bigserial primary key,
  staff_id uuid not null references profiles(id) on delete cascade,
  day date not null,
  kind text not null check (kind in ('excused','unexcused','leave')),
  amount numeric not null default 0,
  tx_id bigint, leave_id bigint,
  created_by uuid default auth.uid(), created_at timestamptz default now(),
  unique(staff_id, day));
alter table staff_absences enable row level security;
drop policy if exists sab_mgr on staff_absences;
create policy sab_mgr on staff_absences for select to authenticated using (is_mgr());

create or replace function set_absence_fine(p_staff uuid, p_fine numeric) returns void
language plpgsql security definer set search_path=public as $$
begin
  if not is_owner() then raise exception 'للمالك فقط'; end if;
  if p_fine is null or p_fine<0 then raise exception 'مبلغ غير صحيح'; end if;
  insert into staff_absence_cfg(staff_id,fine) values(p_staff,p_fine)
  on conflict(staff_id) do update set fine=excluded.fine, updated_at=now();
end $$;

create or replace function staff_absence_cancel(p_id bigint) returns void
language plpgsql security definer set search_path=public as $$
declare a staff_absences;
begin
  if not is_mgr() then raise exception 'غير مسموح'; end if;
  select * into a from staff_absences where id=p_id for update;
  if not found then return; end if;
  if a.tx_id is not null then
    if not is_owner() then raise exception 'إلغاء الخصم للمالك فقط'; end if;
    delete from staff_transactions where id=a.tx_id;
  end if;
  if a.leave_id is not null then delete from staff_leaves where id=a.leave_id; end if;
  delete from staff_absences where id=a.id;
end $$;

create or replace function staff_absence_record(p_staff uuid, p_day date, p_kind text) returns jsonb
language plpgsql security definer set search_path=public as $$
declare nm text; sal numeric; dm int; amt numeric:=0; tx bigint; lv bigint; lbl text; daily boolean;
        fine numeric; old staff_absences; note text; tz text:=my_tz();
begin
  if not is_mgr() then raise exception 'غير مسموح'; end if;
  if p_kind not in ('excused','unexcused','leave') then raise exception 'نوع غياب غير صحيح'; end if;
  if p_day is null or p_day>(now() at time zone tz)::date then raise exception 'مينفعش تسجل غياب يوم لسه ماجاش'; end if;
  select full_name, coalesce(salary,0) into nm, sal from profiles where id=p_staff and role::text<>'customer';
  if not found then raise exception 'موظف غير موجود'; end if;
  if exists(select 1 from attendance where staff_id=p_staff
            and (check_in at time zone tz)::date=p_day) then
    raise exception '% له حضور مسجّل في اليوم ده', nm; end if;

  select * into old from staff_absences where staff_id=p_staff and day=p_day for update;
  if found then
    if old.tx_id is not null then delete from staff_transactions where id=old.tx_id; end if;
    if old.leave_id is not null then delete from staff_leaves where id=old.leave_id; end if;
    delete from staff_absences where id=old.id;
  end if;

  lbl:=case p_kind when 'excused' then 'غياب بإذن' when 'unexcused' then 'غياب بدون إذن' else 'إجازة' end;
  daily:=exists(select 1 from staff_pay_profile where staff_id=p_staff and pay_mode='daily_attendance');
  note:=lbl||' '||p_day;

  if is_owner() then
    if p_kind='unexcused' then
      select coalesce(c.fine,0) into fine from staff_absence_cfg c where c.staff_id=p_staff;
      fine:=coalesce(fine,0);
      if fine<=0 then raise exception 'حدّد مبلغ خصم الغياب بدون إذن لـ% الأول (من صفحة الموظف)', nm; end if;
      amt:=fine;
    elsif not daily and sal>0 then
      dm:=extract(day from (date_trunc('month',p_day::timestamp)+interval '1 month'-interval '1 day'));
      amt:=round(sal/dm,2);
    end if;
    if amt>0 then
      insert into staff_transactions(staff_id,kind,amount,note,prev_day)
      values(p_staff,'deduction',amt,note,false) returning id into tx;
    end if;
  end if;

  insert into staff_leaves(staff_id,from_date,to_date,reason) values(p_staff,p_day,p_day,lbl) returning id into lv;
  insert into staff_absences(staff_id,day,kind,amount,tx_id,leave_id) values(p_staff,p_day,p_kind,amt,tx,lv);
  return jsonb_build_object('name',nm,'kind',p_kind,'label',lbl,'amount',amt,'deducted',amt>0,
    'daily_mode',daily,'owner',is_owner());
end $$;

revoke all on function set_absence_fine(uuid,numeric), staff_absence_cancel(bigint), staff_absence_record(uuid,date,text) from public;
grant execute on function set_absence_fine(uuid,numeric), staff_absence_cancel(bigint), staff_absence_record(uuid,date,text) to authenticated;
