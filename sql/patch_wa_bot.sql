-- بوت حجز الواتساب: دالتين محميتين بمفتاح سري (الباقي بيستخدم دوال الصفحة العامة نفسها)
-- شغّله مرة واحدة في Supabase SQL Editor، وفي آخره هيطلعلك المفتاح تحطه في Vercel باسم WA_BOT_KEY.
create table if not exists public.bot_secrets (k text primary key, v text not null);
create table if not exists public.wa_seen (id text primary key, at timestamptz not null default now());
alter table public.bot_secrets enable row level security;
alter table public.wa_seen enable row level security;
revoke all on public.bot_secrets, public.wa_seen from anon, authenticated;
insert into public.bot_secrets(k, v) values ('wa_bot_key', replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')) on conflict (k) do nothing;

-- حجز الزبون النشط (برقم موبايله) — بيتطلب المفتاح السري عشان مفيش حد يسأل عن حجوزات أرقام الناس
create or replace function public.bot_active_ticket(p_key text, p_phone text) returns jsonb
language plpgsql stable security definer set search_path = public as $f$
declare v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_ok boolean; r record;
begin
  select exists(select 1 from bot_secrets where k = 'wa_bot_key' and v = p_key) into v_ok;
  if not v_ok then raise exception 'غير مصرح'; end if;
  if v_ph !~ '^01[0-9]{9}$' then return null; end if;
  select a.id, a.ticket_no, a.status::text st into r from appointments a
   where a.customer_id in (select c.id from customers c where c.phone = v_ph or c.id = public.phone_alias_customer(v_ph))
     and a.status in ('upcoming','checked_in','in_service') order by a.id limit 1;
  if r.id is null then return null; end if;
  return jsonb_build_object('id', r.id, 'no', r.ticket_no, 'status', r.st);
end $f$;

-- أول مرة نشوف الرسالة دي؟ (true) / إعادة تسليم من Meta (false)
create or replace function public.bot_seen(p_key text, p_id text) returns boolean
language plpgsql security definer set search_path = public as $f$
declare n int;
begin
  if not exists(select 1 from bot_secrets where k = 'wa_bot_key' and v = p_key) then raise exception 'غير مصرح'; end if;
  delete from wa_seen where at < now() - interval '7 days';
  insert into wa_seen(id) values (left(coalesce(p_id,''), 200)) on conflict do nothing;
  get diagnostics n = row_count;
  return n > 0;
end $f$;

revoke all on function public.bot_active_ticket(text,text), public.bot_seen(text,text) from public;
grant execute on function public.bot_active_ticket(text,text), public.bot_seen(text,text) to anon, authenticated;

select v as "ضع ده في Vercel باسم WA_BOT_KEY" from public.bot_secrets where k = 'wa_bot_key';
