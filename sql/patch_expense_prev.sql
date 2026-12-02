-- مصروف "من فلوس أيام فاتت": زي سحب/سلف/راتب «من أيام فاتت». بيتخصم من الدرج الفعلي في التقارير وقفل اليوم،
-- لكن مبيتحسبش في «حركة الدرج اليوم» في الرئيسية. آمن للتكرار، مفيش بيانات بتتمسح.
alter table public.expenses add column if not exists prev_day boolean not null default false;

create or replace function public.day_prev_out(p_day date)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare s timestamptz; e timestamptz; m numeric; a numeric; sl numeric; x numeric;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  s := coalesce(p24b_start(p_day), p_day::timestamptz);
  select coalesce(closed_at, now()) into e from business_days where day = p_day;
  if e is null then e := now(); end if;
  select coalesce(sum(amount),0) into m from cash_moves where day = p_day and kind = 'withdraw' and prev_day;
  select coalesce(sum(amount),0) into a from staff_transactions where kind = 'advance' and prev_day and created_at >= s and created_at <= e;
  select coalesce(sum(prev_amount),0) into sl from salary_payments where paid_on = p_day and paid_from = 'drawer';
  select coalesce(sum(amount),0) into x from expenses where spent_on = p_day and paid_from = 'drawer' and prev_day and purchase_id is null;
  return jsonb_build_object('moves', m, 'adv', a, 'sal', sl, 'exp', x);
end $$;
