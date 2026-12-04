-- إثبات الدفع بصورة التحويل: الزبون يرفق اسكرين فودافون كاش بدل ما يكتب رقم العملية،
-- ودالة verify_pay_proof بتقرا الصورة (Gemini) وبتستخرج رقم العملية والمبلغ والرقم المحوَّل ليه والوقت،
-- والسيستم بيتحقق: المبلغ، رقم المحل، الوقت (آخر ٣٦ ساعة)، ومنع تكرار رقم العملية أو الصورة. الكاشير بيشوف النتيجة والصورة ويقفل الفاتورة.
-- ملحوظة مهمة: السيستم مبيكلّمش فودافون، فالتحقق من «شكل وبيانات الإيصال» مش من وصول الفلوس. الكاشير لسه بيتأكد من موبايل المحل.
-- يتطلب patch_pay_claims.sql. آمن للتشغيل أكتر من مرة.
alter table public.pay_claims
  add column if not exists proof_path text,
  add column if not exists proof_hash text,
  add column if not exists verdict text check (verdict in ('ok', 'review')),
  add column if not exists checks jsonb,
  add column if not exists ocr jsonb;
create unique index if not exists pay_claims_proof_hash_uq on public.pay_claims (proof_hash) where proof_hash is not null and status = 'pending';

create table if not exists public.pay_proof_tries (id bigserial primary key, appointment_id bigint not null, at timestamptz not null default now());
alter table public.pay_proof_tries enable row level security;
create index if not exists pay_proof_tries_appt on public.pay_proof_tries (appointment_id, at);

-- ١) فحص مبدئي بصلاحية الزبون نفسه (قبل ما نصرف على قراءة الصورة): التذكرة بتاعته، متدفعتش، والمبلغ المطلوب + رقم المحل. حد: ٦ محاولات في اليوم للتذكرة
create or replace function public.pay_proof_precheck(p_appt bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a appointments; b jsonb; v_amt numeric; v_vf text;
begin
  if auth.uid() is null then raise exception 'سجّل دخول الأول'; end if;
  select * into a from appointments where id = p_appt;
  if not found or not exists (select 1 from customers c where c.id = a.customer_id and c.user_id = auth.uid()) then raise exception 'التذكرة مش بتاعتك'; end if;
  if a.status::text not in ('checked_in', 'in_service', 'done') then raise exception 'الدفع بعد بدء الخدمة'; end if;
  if exists (select 1 from invoices where appointment_id = p_appt) then raise exception 'التذكرة دي اتدفعت بالفعل'; end if;
  b := ticket_bill(p_appt); v_amt := coalesce((b->>'total')::numeric, 0);
  if v_amt <= 0 then raise exception 'مفيش مبلغ مطلوب على التذكرة'; end if;
  v_vf := nullif(btrim(coalesce((select value #>> '{}' from app_settings where key = 'vodafone_cash_number'), '')), '');
  if v_vf is null then raise exception 'رقم فودافون كاش للمحل مش متضاف'; end if;
  if (select count(*) from pay_proof_tries where appointment_id = p_appt and at > now() - interval '1 day') >= 6 then
    raise exception 'جرّبت كتير النهارده، ادفع كاش للكاشير أو كلّمه'; end if;
  insert into pay_proof_tries(appointment_id) values (p_appt);
  return jsonb_build_object('total', v_amt, 'vf', v_vf, 'customer_id', a.customer_id);
end $$;

-- ٢) تسجيل الطلب بعد قراءة الصورة (service_role بس، فالزبون ميقدرش يبعت بيانات مزوّرة مباشرة)
create or replace function public.submit_pay_proof(p_appt bigint, p_customer bigint, p_total numeric, p_vf text,
    p_ref text, p_amount numeric, p_to text, p_paid_at timestamptz, p_receipt_ok boolean, p_path text, p_hash text, p_ocr jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r text := nullif(btrim(coalesce(p_ref, '')), ''); v_checks jsonb; v_verdict text; v_d1 text := right(regexp_replace(coalesce(p_to, ''), '\D', '', 'g'), 9); v_d2 text := right(regexp_replace(coalesce(p_vf, ''), '\D', '', 'g'), 9);
begin
  if r is null or char_length(r) < 4 or char_length(r) > 40 then raise exception 'مقدرناش نقرا رقم العملية من الصورة، صوّر الإيصال بوضوح'; end if;
  if exists (select 1 from invoices where pay_channel = 'vodafone_cash' and lower(btrim(pay_ref)) = lower(r)) then raise exception 'رقم العملية ده اتسجّل قبل كده'; end if;
  if exists (select 1 from pay_claims where appointment_id <> p_appt and lower(btrim(ref)) = lower(r) and status = 'pending') then raise exception 'رقم العملية ده مبلّغ عنه قبل كده'; end if;
  v_checks := jsonb_build_object(
    'receipt', coalesce(p_receipt_ok, false),
    'amount',  p_amount is not null and p_amount >= p_total - 0.5,
    'to',      length(v_d1) >= 9 and v_d1 = v_d2,
    'time',    p_paid_at is not null and p_paid_at between now() - interval '36 hours' and now() + interval '15 minutes');
  v_verdict := case when not exists (select 1 from jsonb_each(v_checks) e where e.value = 'false'::jsonb) then 'ok' else 'review' end;
  delete from pay_claims where appointment_id = p_appt and status = 'rejected';
  begin
    insert into pay_claims(appointment_id, customer_id, amount, ref, proof_path, proof_hash, verdict, checks, ocr)
      values (p_appt, p_customer, p_total, r, p_path, p_hash, v_verdict, v_checks, p_ocr)
    on conflict (appointment_id) where status = 'pending' do update set ref = excluded.ref, amount = excluded.amount, proof_path = excluded.proof_path,
      proof_hash = excluded.proof_hash, verdict = excluded.verdict, checks = excluded.checks, ocr = excluded.ocr, created_at = now();
  exception when unique_violation then
    raise exception 'الصورة أو رقم العملية دي مبلّغ عنها قبل كده';
  end;
  return jsonb_build_object('status', 'pending', 'ref', r, 'amount', p_total, 'verdict', v_verdict, 'checks', v_checks);
end $$;

-- ٣) شاشة الكاشير: نفس الدالة القديمة + نتيجة التحقق ومسار الصورة
create or replace function public.pay_claim_for(p_appt bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare c pay_claims;
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  select * into c from pay_claims where appointment_id = p_appt and status = 'pending'
    and not exists (select 1 from invoices i where i.appointment_id = p_appt) limit 1;
  if not found then return null; end if;
  return jsonb_build_object('id', c.id, 'ref', c.ref, 'amount', c.amount, 'at', c.created_at,
    'verdict', c.verdict, 'checks', c.checks, 'proof', c.proof_path, 'ocr', c.ocr);
end $$;

revoke all on function public.pay_proof_precheck(bigint) from public, anon;
grant execute on function public.pay_proof_precheck(bigint) to authenticated;
revoke all on function public.submit_pay_proof(bigint, bigint, numeric, text, text, numeric, text, timestamptz, boolean, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.submit_pay_proof(bigint, bigint, numeric, text, text, numeric, text, timestamptz, boolean, text, text, jsonb) to service_role;
revoke all on function public.pay_claim_for(bigint) from public, anon;
grant execute on function public.pay_claim_for(bigint) to authenticated;

-- ٤) تخزين خاص للصور: الكتابة من الدالة بس (service_role)، والقراءة للكاشير والمدير
do $$
begin
  if to_regclass('storage.buckets') is not null then
    insert into storage.buckets(id, name, public) values ('pay-proofs', 'pay-proofs', false) on conflict (id) do update set public = false;
    drop policy if exists pay_proofs_staff_read on storage.objects;
    create policy pay_proofs_staff_read on storage.objects for select to authenticated using (bucket_id = 'pay-proofs' and (public.is_mgr() or public.can_use_pos()));
  end if;
end $$;
notify pgrst, 'reload schema';
