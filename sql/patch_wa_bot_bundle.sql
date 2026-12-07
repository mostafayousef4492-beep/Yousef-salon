-- بوت الواتساب: bot_active_ticket يرجّع bundle_id كمان (عشان تغيير الحلاق يرجّع تسجيل الباقة). آمن يتشغّل أكتر من مرة.
create or replace function public.bot_active_ticket(p_key text, p_phone text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_ok boolean; r record;
begin
  select exists(select 1 from bot_secrets where k = 'wa_bot_key' and v = p_key) into v_ok;
  if not v_ok then raise exception 'غير مصرح'; end if;
  if v_ph !~ '^01[0-9]{9}$' then return null; end if;
  select a.id, a.ticket_no, a.status::text st, a.bundle_id into r from appointments a
   where a.customer_id in (select c.id from customers c where c.phone = v_ph or c.id = public.phone_alias_customer(v_ph))
     and a.status in ('upcoming','checked_in','in_service') order by a.id limit 1;
  if r.id is null then return null; end if;
  return jsonb_build_object('id', r.id, 'no', r.ticket_no, 'status', r.st, 'bundle_id', r.bundle_id);
end $function$;
