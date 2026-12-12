-- patch_look_photo_and_code.sql
-- 1) صورة القصة جوه ملف اللوك (عمود واحد على جدول ملف اللوك، زي صورة العميل بالظبط: نص صغير مصغّر من المتصفح)
-- 2) ملف اللوك بيرجّع الصورة مع باقي الحقول
-- 3) أي موظف يقدر يحفظ ملف اللوك ويحط/يشيل صورة القصة (قبل كده الحفظ للمدير بس)
-- 4) كود الزبون (6 حروف/أرقام الموجود أصلاً على كارت العميل) يبقى متاح للموظفين + بحث بكود أو موبايل
--    بيرجّع العميل + ملف اللوك في نداء واحد، وده اللي شاشة التابلت بتستخدمه.
-- آمن للتشغيل أكتر من مرة.

alter table public.customer_looks add column if not exists photo text;
alter table public.customer_looks add column if not exists photo_at timestamp with time zone;

create or replace function public.p_look_json(p_customer bigint)
returns jsonb
language sql
stable security definer
set search_path to 'public'
as $f$
  select coalesce((select jsonb_build_object('last_cut', l.last_cut, 'clipper', l.clipper, 'grade', l.grade,
                        'beard_style', l.beard_style, 'notes', l.notes, 'wish_style', l.wish_style,
                        'photo', l.photo, 'photo_at', l.photo_at, 'updated_at', l.updated_at)
                   from customer_looks l where l.customer_id = p_customer), '{}'::jsonb) $f$;

create or replace function public.look_save_staff(p_customer bigint, p_last_cut text, p_clipper text, p_grade text, p_beard text, p_notes text)
returns void
language plpgsql
security definer
set search_path to 'public'
as $f$
begin
  if not is_staff() then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from customers c where c.id = p_customer) then raise exception 'العميل مش موجود'; end if;
  perform p_look_upsert(p_customer, p_last_cut, p_clipper, p_grade, p_beard, p_notes);
end $f$;

create or replace function public.look_photo_set(p_customer bigint, p_photo text)
returns void
language plpgsql
security definer
set search_path to 'public'
as $f$
declare v text := nullif(btrim(coalesce(p_photo, '')), '');
begin
  if not is_staff() then raise exception 'غير مصرح'; end if;
  if v is not null and length(v) > 500000 then raise exception 'الصورة كبيرة — جرّب صورة أصغر'; end if;
  insert into customer_looks(customer_id, photo, photo_at, updated_by, updated_at)
  values (p_customer, v, case when v is null then null else now() end, auth.uid(), now())
  on conflict (customer_id) do update
    set photo = excluded.photo, photo_at = excluded.photo_at, updated_by = excluded.updated_by, updated_at = now();
end $f$;

create or replace function public.look_by_code(p_key text)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $f$
declare v_id bigint; c customers;
begin
  if not is_staff() then raise exception 'غير مصرح'; end if;
  v_id := p_ref_find(p_key, null);
  if v_id is null then return null; end if;
  select * into c from customers where id = v_id;
  if not found then return null; end if;
  return jsonb_build_object(
    'customer', jsonb_build_object('id', c.id, 'name', c.name, 'phone', c.phone, 'avatar', c.avatar,
                                   'visits', c.visits, 'points', c.points, 'code', p_ref_code(c.id)),
    'look', p_look_json(c.id));
end $f$;

revoke all on function public.look_save_staff(bigint, text, text, text, text, text) from public;
revoke all on function public.look_photo_set(bigint, text) from public;
revoke all on function public.look_by_code(text) from public;
grant execute on function public.look_save_staff(bigint, text, text, text, text, text) to authenticated;
grant execute on function public.look_photo_set(bigint, text) to authenticated;
grant execute on function public.look_by_code(text) to authenticated;
