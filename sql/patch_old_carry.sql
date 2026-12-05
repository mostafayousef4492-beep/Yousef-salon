-- الباقي من الشهر اللي فات بقى بالإشارة: موجب = ليه فلوس (بيتضاف لمستحقه في الشهر الجديد لحد ما تصرفه بـ«صرف الراتب القديم»)،
-- وسالب = عليه فلوس (بيتخصم من مستحقه في الشهر الجديد). الحساب: (صافي الشهر اللي فات − اللي اتصرف عنه).
-- بيتطلب patch_old_salary.sql. آمن للتشغيل أكتر من مرة.
create or replace function public.staff_old_month(p_staff uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_staff uuid := coalesce(p_staff, auth.uid()); v_tz text := my_tz(); v_cur date; v_prev date;
        v_due numeric := 0; v_paid numeric := 0; v_net numeric; v_role user_role;
begin
  if v_staff is null then return null; end if;
  if not (auth.uid() = v_staff or is_mgr()) then raise exception 'غير مصرح'; end if;
  select role into v_role from profiles where id = v_staff;
  if v_role is null or v_role in ('owner','customer') then return null; end if;
  if auth.uid() = v_staff and not is_mgr() and not has_perm('view_own_finance') then return null; end if;
  v_cur := date_trunc('month', biz_today())::date;
  v_prev := (v_cur - interval '1 month')::date;
  select s.net into v_net from staff_summary(v_staff, (v_prev::timestamp at time zone v_tz), (v_cur::timestamp at time zone v_tz)) s limit 1;
  v_due := coalesce(v_net, 0);
  select coalesce(sum(amount), 0) into v_paid from salary_payments where staff_id = v_staff and period = v_prev;
  return jsonb_build_object('period', v_prev, 'due', v_due, 'paid', v_paid, 'rem', v_due - v_paid);
end $$;
notify pgrst, 'reload schema';
