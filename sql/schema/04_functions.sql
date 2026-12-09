-- 04_functions.sql: all public functions (pg_get_functiondef), CREATE OR REPLACE
-- check_function_bodies=off so functions can reference tables/functions defined later
SET check_function_bodies = off;
SET search_path = public, extensions;

CREATE OR REPLACE FUNCTION public.accounting_alerts(p_days integer DEFAULT 14)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); v_today date := (now() at time zone v_tz)::date; v_from date; r jsonb := '[]'::jsonb; n int; x numeric; s text;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  p_days := greatest(least(coalesce(p_days, 14), 60), 1);
  v_from := v_today - p_days;

  select count(*), string_agg(to_char(b.day, 'MM-DD'), '، ' order by b.day) into n, s
    from business_days b where b.day >= v_from and b.day < v_today and not exists (select 1 from cash_closings c where c.day = b.day);
  if n > 0 then r := r || jsonb_build_array(jsonb_build_object('level', 'high', 'text', n || ' يوم فات من غير قفل خزنة (' || s || ')')); end if;

  select count(*), coalesce(max(greatest(abs(coalesce(c.diff_cash, 0)), abs(coalesce(c.diff_card, 0)), abs(coalesce(c.diff_wallet, 0)))), 0) into n, x
    from cash_closings c
   where c.day >= v_from and (abs(coalesce(c.diff_cash, 0)) >= 1 or abs(coalesce(c.diff_card, 0)) >= 1 or abs(coalesce(c.diff_wallet, 0)) >= 1) and coalesce(btrim(c.note), '') = '';
  if n > 0 then r := r || jsonb_build_array(jsonb_build_object('level', 'warn', 'text', 'فرق جرد من غير سبب مكتوب في ' || n || ' يوم (أكبر فرق ' || round(x) || ')')); end if;

  select count(*), coalesce(max(abs((e->>'changed')::numeric)), 0) into n, x from jsonb_array_elements(drawer_audit(p_days)) e;
  if n > 0 then r := r || jsonb_build_array(jsonb_build_object('level', 'high', 'text', n || ' يوم اتقفل وبعدها حركاته اتغيّرت (أكبر تغيير ' || round(x) || ')')); end if;

  select count(*) into n from cash_moves m where m.day >= v_from and m.category is null and coalesce(btrim(m.note), '') = '';
  if n > 0 then r := r || jsonb_build_array(jsonb_build_object('level', 'warn', 'text', n || ' حركة درج من غير تصنيف ولا ملاحظة')); end if;

  select count(*), coalesce(sum(e.amount), 0) into n, x from expenses e
   where e.spent_on >= v_from and e.category = 'أخرى' and e.purchase_id is null and coalesce(btrim(e.note), '') = '';
  if n > 0 then r := r || jsonb_build_array(jsonb_build_object('level', 'warn', 'text', n || ' مصروف «أخرى» من غير ملاحظة (إجمالي ' || round(x) || ')')); end if;

  return r;
end $function$
;

CREATE OR REPLACE FUNCTION public.add_customer(p_name text, p_phone text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_n text := btrim(coalesce(p_name,'')); v_id bigint;
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  if char_length(v_n) < 2 or char_length(v_n) > 60 then raise exception 'اكتب اسم العميل (من حرفين لـ 60 حرف)'; end if;
  if v_ph = '' then
    insert into customers(name, phone) values (v_n, null) returning id into v_id; return v_id;
  end if;
  if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح (11 رقم ويبدأ بـ 01)'; end if;
  if exists (select 1 from customers c where (c.phone = v_ph or c.id = public.phone_alias_customer(v_ph))) then raise exception 'الرقم ده مسجل قبل كده'; end if;
  insert into customers(name, phone) values (v_n, v_ph) returning id into v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.add_dependent(p_name text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_g bigint; v_n text := btrim(coalesce(p_name, '')); v_id bigint;
begin
  select c.id into v_g from customers c where c.user_id = auth.uid() and c.guardian_id is null;
  if v_g is null then raise exception 'سجّل بياناتك الأول'; end if;
  if char_length(v_n) < 2 or char_length(v_n) > 60 then raise exception 'اكتب اسمه'; end if;
  if (select count(*) from customers where guardian_id = v_g) >= 8 then raise exception 'وصلت الحد الأقصى للأشخاص التابعين (8)'; end if;
  select id into v_id from customers where guardian_id = v_g and lower(name) = lower(v_n);
  if v_id is not null then return v_id; end if;
  insert into customers(name, guardian_id) values (v_n, v_g) returning id into v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.add_points(p_c bigint, p_pts integer, p_reason text, p_inv bigint DEFAULT NULL::bigint, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  insert into loyalty_ledger(customer_id,points,reason,invoice_id,note) values (p_c,p_pts,p_reason,p_inv,p_note);
  update customers set points = points + p_pts, lifetime_points = lifetime_points + greatest(p_pts,0) where id = p_c;
end $function$
;

CREATE OR REPLACE FUNCTION public.adjust_points(p_customer bigint, p_pts integer, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'للمالك فقط'; end if;
  perform add_points(p_customer, p_pts, 'adjust', null, p_note);
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_att_delete(p_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_old attendance%rowtype; v_day date; v_pay boolean;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if; /* p20_mgr */
  select * into v_old from attendance where id::text = p_id;
  if not found then raise exception 'التسجيل مش موجود'; end if;
  v_day := (v_old.check_in at time zone my_tz())::date;

  insert into attendance_log(att_id, staff_id, action, old_row) values (p_id, v_old.staff_id, 'delete', to_jsonb(v_old));
  delete from attendance where id::text = p_id;

  v_pay := att_recalc_pay(v_old.staff_id, v_day);
  -- لو اتحذف آخر تسجيل في اليوم، الأجر اليومي ما بيتعاد حسابه تلقائي (عشان ما يتخصمش يوم كامل بالغلط)
  return jsonb_build_object('deleted', true, 'pay_recalculated', v_pay, 'day', v_day);
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_att_save(p_id text, p_staff uuid, p_day date, p_in time without time zone, p_out time without time zone, p_late_min integer, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tz text := my_tz();
  v_in timestamptz; v_out timestamptz; v_late int;
  v_staff uuid := p_staff; v_role text;
  v_old attendance%rowtype; v_new attendance%rowtype;
  v_pay boolean := false; v_pay_old boolean := false;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;

  if p_id is not null then
    select * into v_old from attendance where id::text = p_id;
    if not found then raise exception 'التسجيل مش موجود'; end if;
    v_staff := v_old.staff_id;
  end if;

  select role::text into v_role from profiles where id = v_staff;
  if v_role is null or v_role = 'customer' then raise exception 'الموظف غير صحيح'; end if;

  if p_day is null or p_in is null then raise exception 'التاريخ ووقت الحضور مطلوبين'; end if;
  v_in := (p_day + p_in) at time zone v_tz;
  if p_out is not null then
    v_out := (p_day + p_out) at time zone v_tz;
    if v_out <= v_in then v_out := ((p_day + 1) + p_out) at time zone v_tz; end if;
    if v_out - v_in > interval '20 hours' then raise exception 'مدة الشغل أكتر من 20 ساعة، راجع الأوقات'; end if;
  end if;
  if v_in > now() then raise exception 'مينفعش تسجل حضور في المستقبل'; end if;
  if v_out is not null and v_out > now() then raise exception 'وقت الانصراف لسه ما جاش'; end if;

  if exists (select 1 from attendance a
              where a.staff_id = v_staff and (p_id is null or a.id::text <> p_id)
                and tstzrange(a.check_in, coalesce(a.check_out, 'infinity'::timestamptz), '[)')
                    && tstzrange(v_in, coalesce(v_out, 'infinity'::timestamptz), '[)')) then
    raise exception 'فيه تسجيل تاني للموظف بيتقاطع مع الوقت ده (أو فيه تسجيل مفتوح لازم يتقفل الأول)';
  end if;

  v_late := coalesce(p_late_min, att_calc_late(v_staff, v_in));
  if v_late < 0 or v_late > 1440 then raise exception 'دقايق التأخير غير صحيحة'; end if;

  if p_id is null then
    insert into attendance(staff_id, check_in, check_out, late_min, note, source, edited_by, edited_at)
    values (v_staff, v_in, v_out, v_late, nullif(trim(coalesce(p_note, '')), ''), 'admin', auth.uid(), now())
    returning * into v_new;
  else
    update attendance
       set check_in = v_in, check_out = v_out, late_min = v_late,
           note = nullif(trim(coalesce(p_note, '')), ''),
           source = coalesce(source, 'self'), edited_by = auth.uid(), edited_at = now()
     where id::text = p_id
     returning * into v_new;
  end if;

  insert into attendance_log(att_id, staff_id, action, old_row, new_row)
  values (v_new.id::text, v_staff, case when p_id is null then 'add' else 'edit' end,
          case when p_id is null then null else to_jsonb(v_old) end, to_jsonb(v_new));

  v_pay := att_recalc_pay(v_staff, (v_in at time zone v_tz)::date);
  if p_id is not null and (v_old.check_in at time zone v_tz)::date <> (v_in at time zone v_tz)::date then
    v_pay_old := att_recalc_pay(v_staff, (v_old.check_in at time zone v_tz)::date);
  end if;

  return jsonb_build_object('id', v_new.id::text, 'late_min', v_late, 'open', v_out is null,
                            'pay_recalculated', v_pay or v_pay_old,
                            'msg', case when p_id is null then 'اتسجل ✓' else 'اتعدّل ✓' end);
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_backfill_invoices(p_day date, p_invoices jsonb, p_force boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  inv jsonb; v_id bigint; v_no bigint; v_t numeric; v_time text;
  v_ids bigint[] := '{}'; v_nos bigint[] := '{}'; v_total numeric := 0;
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  if p_day is null then raise exception 'اختار اليوم'; end if;
  if p_day > (now() at time zone my_tz())::date then raise exception 'مينفعش تسجل يوم لسه ماجاش'; end if;
  if p_invoices is null or jsonb_typeof(p_invoices) <> 'array' or jsonb_array_length(p_invoices) = 0 then
    raise exception 'مفيش فواتير للتسجيل';
  end if;
  if jsonb_array_length(p_invoices) > 300 then raise exception 'أقصى عدد 300 فاتورة في المرة'; end if;

  if exists (select 1 from cash_closings c where c.day = p_day) and not p_force then
    return jsonb_build_object('saved', false, 'needs_force', true, 'day', p_day);
  end if;

  for inv in select * from jsonb_array_elements(p_invoices) loop
    if jsonb_array_length(coalesce(inv->'items','[]'::jsonb)) = 0 then raise exception 'فيه فاتورة فاضية'; end if;
    v_time := coalesce(nullif(inv->>'time',''), '12:00');
    if v_time !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then raise exception 'وقت غير صحيح: %', v_time; end if;

    v_id := pos_checkout(
      nullif(inv->>'customer','')::bigint,
      nullif(inv->>'barber','')::uuid,
      inv->'items',
      coalesce((inv->>'discount_pct')::numeric, 0),
      coalesce((inv->>'discount_fixed')::numeric, 0),
      coalesce(nullif(inv->>'method',''), 'cash')
    );

    update invoices
       set created_at = ((p_day::text || ' ' || v_time)::timestamp at time zone my_tz())
     where id = v_id
     returning no, total into v_no, v_t;

    v_ids := v_ids || v_id; v_nos := v_nos || v_no; v_total := v_total + coalesce(v_t, 0);
  end loop;

  return jsonb_build_object('saved', true, 'day', p_day, 'count', coalesce(array_length(v_ids,1),0),
                            'total', v_total, 'ids', to_jsonb(v_ids), 'nos', to_jsonb(v_nos));
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_book_dependent(p_phone text, p_dep_name text, p_barber uuid, p_day date, p_period text, p_services bigint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_n text := btrim(coalesce(p_dep_name,''));
  v_g bigint; v_d bigint; v_e time; v_tz text := my_tz(); r jsonb; v_t record; v_old bigint;
  v_today date := biz_today();
  v_ahead int := greatest(coalesce((setting('days_ahead','5'::jsonb) #>> '{}')::int, 5), 1);
  v_off int := coalesce((setting('weekly_off','5'::jsonb) #>> '{}')::int, -1);
begin
  if not (p11_is_manager() or p11_perm('manage_appts')) then raise exception 'غير مصرح'; end if;
  if char_length(v_n) < 2 or char_length(v_n) > 60 then raise exception 'اكتب اسم التابع'; end if;
  select c.id into v_g from customers c where c.phone = v_ph and c.guardian_id is null;
  if v_g is null then raise exception 'مفيش عميل بالرقم ده، سجّله الأول'; end if;
  select id into v_d from customers where guardian_id = v_g and lower(name) = lower(v_n);
  if v_d is null then
    if (select count(*) from customers where guardian_id = v_g) >= 8 then raise exception 'وصل الحد الأقصى للأشخاص التابعين (8)'; end if;
    insert into customers(name, guardian_id) values (v_n, v_g) returning id into v_d;
  end if;
  select a.id into v_old from appointments a where a.customer_id = v_d and a.status in ('upcoming','checked_in','in_service') order by a.id limit 1;
  if v_old is null then
    if p_period is null or p_period not in ('morning','afternoon','evening','night') then raise exception 'اختار الفترة'; end if;
    if p_day is null or p_day < v_today or p_day > v_today + v_ahead - 1 then raise exception 'التاريخ ده مش متاح للحجز'; end if;
    if extract(dow from p_day)::int = v_off then raise exception 'الصالون إجازة في اليوم ده'; end if;
    select r2.e into v_e from period_range(p_period) r2;
    if p_day = v_today and (now() at time zone v_tz)::time >= v_e then raise exception 'الفترة دي خلصت'; end if;
    perform p20_guard_late(p_barber, p_day, p_period, p_services);
  end if;
  r := p14_make_ticket(v_d, p_barber, p_day, p_period, p_services, 'upcoming'::appt_status, null);
  select a.id, a.ticket_no, a.day, a.period, a.status::text as st, pr.full_name as bn into v_t
    from appointments a left join profiles pr on pr.id = a.barber_id where a.id = (r->>'id')::bigint;
  return jsonb_build_object('ok', true, 'existing', coalesce((r->>'existing')::boolean, false), 'dependent_id', v_d,
    'ticket', jsonb_build_object('id', v_t.id, 'no', v_t.ticket_no, 'day', v_t.day, 'period', v_t.period, 'barber', v_t.bn, 'status', v_t.st));
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_book_ticket(p_name text, p_phone text, p_barber uuid, p_day date, p_period text, p_services bigint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare j jsonb;
begin
  if not (p11_is_manager() or p11_perm('manage_appts')) then raise exception 'غير مصرح'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'اسم العميل مطلوب'; end if;
  j := p14_book_core(p_name, p_phone, p_barber, p_day, p_period, p_services, null);
  return jsonb_build_object('ok', true, 'existing', (j->>'existing')::boolean, 'ticket', j->'ticket',
    'result', '(' || (j->'ticket'->>'id') || ',' || (j->'ticket'->>'no') || ',' || (j->'ticket'->>'day') || ','
              || (j->'ticket'->>'period') || ',' || coalesce(j->'ticket'->>'barber','') || ')');
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_create_kiosk(p_name text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_tok text;
begin
  if auth.uid() is not null and coalesce((select role::text from profiles where id = auth.uid()), '') <> 'owner' then
    raise exception 'للمالك فقط'; end if;
  v_tok := encode(gen_random_bytes(16), 'hex');
  insert into kiosk_devices(name, token_hash)
  values (coalesce(nullif(trim(p_name), ''), 'تابلت'), encode(digest(v_tok, 'sha256'), 'hex'));
  return v_tok;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_decide_social(p_id bigint, p_ok boolean)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s social_follow_claims; v_pts int;
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  select * into s from social_follow_claims where id = p_id for update;
  if s.id is null then raise exception 'الطلب مش موجود'; end if;
  if s.status <> 'pending' then raise exception 'الطلب ده اتقرر قبل كده'; end if;
  if not p_ok then
    update social_follow_claims set status = 'rejected', decided_by = auth.uid(), decided_at = now() where id = p_id;
    return 0;
  end if;
  v_pts := coalesce((select nullif(value #>> '{}','')::numeric from app_settings where key = 'social_follow_points' and jsonb_typeof(value) = 'number'), 5)::int;
  update social_follow_claims set status = 'approved', decided_by = auth.uid(), decided_at = now() where id = p_id;
  if v_pts > 0 then perform add_points(s.customer_id, v_pts, 'social', null, 'مكافأة متابعة ' || s.platform); end if;
  return v_pts;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_delete_appointment(p_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_a appointments%rowtype; v_svc jsonb := null;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if; /* p20_mgr */
  select * into v_a from appointments where id::text = p_id;
  if not found then raise exception 'الحجز مش موجود'; end if;

  begin
    select jsonb_agg(to_jsonb(s)) into v_svc from appointment_services s where s.appointment_id = v_a.id;
  exception when others then v_svc := null; end;

  insert into deletion_log(table_name, row_id, row_data, extra)
  values ('appointments', p_id, to_jsonb(v_a), jsonb_build_object('services', v_svc));

  update invoices set appointment_id = null where appointment_id = v_a.id;
  delete from reviews where appointment_id = v_a.id;
  begin
    delete from appointments where id = v_a.id;
  exception when foreign_key_violation then
    raise exception 'مينفعش يتحذف الحجز: مرتبط بسجلات تانية (%). ابعتلي الرسالة دي', sqlerrm;
  end;
  return jsonb_build_object('deleted', true, 'ticket', v_a.ticket_no);
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_delete_bundle(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  delete from bundles where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_delete_record(p_table text, p_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_row jsonb;
begin
  if not (is_owner() or (is_mgr() and p_table = 'staff_transactions')) then raise exception 'غير مصرح'; end if; /* p20_mgr */
  if p_table not in ('reviews', 'supplier_payments', 'cash_moves', 'staff_transactions', 'expenses', 'salary_payments') then
    raise exception 'نوع السجل غير مدعوم';
  end if;
  execute format('select to_jsonb(t) from %I t where id::text = $1', p_table) into v_row using p_id;
  if v_row is null then raise exception 'السجل مش موجود'; end if;
  if p_table = 'expenses' and (v_row ->> 'purchase_id') is not null then
    raise exception 'المصروف ده مرتبط بفاتورة شراء. الغي فاتورة الشراء بدل ما تحذفه لوحده';
  end if;

  insert into deletion_log(table_name, row_id, row_data) values (p_table, p_id, v_row);
  begin
    execute format('delete from %I where id::text = $1', p_table) using p_id;
  exception when foreign_key_violation then
    raise exception 'مينفعش يتحذف: مرتبط بسجلات تانية. (%)', sqlerrm;
  end;
  return jsonb_build_object('deleted', true);
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_delete_staff(p_staff uuid, p_force boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_p profiles%rowtype; r record; v_n bigint; v_hist jsonb := '{}'::jsonb; v_active bigint;
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  if p_staff = auth.uid() then raise exception 'مينفعش تحذف حسابك'; end if;

  select * into v_p from profiles where id = p_staff;
  if not found then raise exception 'الموظف مش موجود'; end if;
  if v_p.role::text in ('owner', 'customer') then
    raise exception 'الحذف ده للموظفين بس (حلاق / مساعد / كاشير)';
  end if;

  select count(*) into v_active from appointments
   where barber_id = p_staff and status::text in ('upcoming', 'checked_in', 'in_service');
  if v_active > 0 then
    raise exception 'عنده % حجز شغال. حوّلهم لحلاق تاني أو الغيهم الأول', v_active;
  end if;

  -- عدّ السجلات المرتبطة بالموظف في كل الجداول (ماعدا جداول الإعدادات الشخصية)
  for r in
    select c.conrelid::regclass::text as tbl, a.attname::text as col
      from pg_constraint c
      join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
     where c.contype = 'f' and c.confrelid = 'public.profiles'::regclass and array_length(c.conkey, 1) = 1
  loop
    continue when r.tbl in ('staff_shifts', 'staff_leaves', 'staff_pay_profile', 'announcement_reads');
    execute format('select count(*) from %s where %I = $1', r.tbl, r.col) into v_n using p_staff;
    if v_n > 0 then
      v_hist := v_hist || jsonb_build_object(r.tbl, coalesce((v_hist ->> r.tbl)::bigint, 0) + v_n);
    end if;
  end loop;

  if v_hist <> '{}'::jsonb and not p_force then
    return jsonb_build_object('deleted', false, 'needs_force', true, 'history', v_hist);
  end if;

  insert into deleted_staff_log(staff_id, full_name, role, code, history)
  values (p_staff, v_p.full_name, v_p.role::text, v_p.code, v_hist);

  begin
    delete from profiles where id = p_staff;
  exception when foreign_key_violation then
    raise exception 'مينفعش يتحذف نهائي: ليه سجلات مرتبطة بيه (زي فواتير أو حجوزات قديمة) ومش بتتمسح معاه. (%)', sqlerrm;
  end;
  delete from auth.users where id = p_staff;   -- بيمنع دخوله نهائيًا

  return jsonb_build_object('deleted', true, 'name', v_p.full_name, 'history', v_hist);
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_save_bundle(p_id bigint, p_name text, p_desc text, p_price numeric, p_active boolean, p_services bigint[], p_groups text[] DEFAULT '{}'::text[], p_bases jsonb DEFAULT '{}'::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint := p_id; v_full numeric; v_n int; v_ids bigint[]; v_gs text[]; g text; v_b bigint; v_bp numeric; v_bm jsonb := '{}'::jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select array_agg(distinct x) into v_ids from unnest(coalesce(p_services, '{}')) x;
  select array_agg(distinct btrim(x)) into v_gs from unnest(coalesce(p_groups, '{}')) x where btrim(coalesce(x, '')) <> '';
  v_n := coalesce(array_length(v_ids, 1), 0) + coalesce(array_length(v_gs, 1), 0);
  if v_n < 2 then raise exception 'الباقة لازم فيها خدمتين على الأقل'; end if;
  if char_length(btrim(coalesce(p_name, ''))) < 2 then raise exception 'اكتب اسم الباقة'; end if;
  v_full := 0;
  if coalesce(array_length(v_ids, 1), 0) > 0 then
    select coalesce(sum(price), 0), count(*) into v_full, v_n from services where id = any(v_ids) and active;
    if v_n <> array_length(v_ids, 1) then raise exception 'فيه خدمة مش موجودة أو موقوفة'; end if;
  end if;
  foreach g in array coalesce(v_gs, '{}') loop
    v_b := nullif(coalesce(p_bases, '{}'::jsonb) ->> g, '')::bigint;
    if v_b is null then select id into v_b from services where group_name = g and active order by price, id limit 1; end if;
    select price into v_bp from services where id = v_b and group_name = g and active;
    if v_bp is null then raise exception 'مجموعة «%» مفيهاش اختيارات شغّالة (أو الخيار الأساسي غلط)', g; end if;
    v_full := v_full + v_bp; v_bm := v_bm || jsonb_build_object(g, v_b);
  end loop;
  if p_price is null or p_price < 0 then raise exception 'سعر غير صحيح'; end if;
  if p_price >= v_full then raise exception 'سعر الباقة لازم يبقى أقل من مجموع الخدمات (%)', v_full; end if;
  if v_id is null then
    insert into bundles(name, description, price, active) values (btrim(p_name), nullif(btrim(coalesce(p_desc, '')), ''), p_price, coalesce(p_active, true)) returning id into v_id;
  else
    update bundles set name = btrim(p_name), description = nullif(btrim(coalesce(p_desc, '')), ''), price = p_price, active = coalesce(p_active, true) where id = v_id;
    if not found then raise exception 'الباقة مش موجودة'; end if;
    delete from bundle_items where bundle_id = v_id;
    delete from bundle_slots where bundle_id = v_id;
  end if;
  if v_ids is not null then insert into bundle_items(bundle_id, service_id) select v_id, unnest(v_ids); end if;
  if v_gs is not null then insert into bundle_slots(bundle_id, group_name, base_service_id) select v_id, x, (v_bm ->> x)::bigint from unnest(v_gs) x; end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_set_customer_birthday(p_customer bigint, p_birthday date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_birthday is not null and (p_birthday < date '1930-01-01' or p_birthday > current_date - 5 * 365) then raise exception 'تاريخ الميلاد غير صحيح'; end if;
  update customers set birthday = p_birthday where id = p_customer;
  if not found then raise exception 'العميل مش موجود'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_set_customer_name(p_customer bigint, p_name text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_n text := btrim(coalesce(p_name, ''));
begin
  if not (is_mgr() or has_perm('use_pos') or has_perm('manage_appts')) then raise exception 'غير مصرح'; end if;
  if char_length(v_n) < 2 or char_length(v_n) > 60 then raise exception 'اكتب اسم العميل (من حرفين لـ 60 حرف)'; end if;
  update customers set name = v_n where id = p_customer;
  if not found then raise exception 'العميل مش موجود'; end if;
  return v_n;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_set_customer_phone(p_customer bigint, p_phone text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ph text := regexp_replace(translate(coalesce(p_phone, ''), '٠١٢٣٤٥٦٧٨٩', '0123456789'), '\D', '', 'g'); s customers; t customers;
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح (11 رقم ويبدأ بـ 01)'; end if;
  select * into s from customers where id = p_customer for update;
  if s.id is null then raise exception 'العميل مش موجود'; end if;
  if s.phone is not distinct from v_ph then return v_ph; end if;
  select * into t from customers where phone = v_ph and id <> s.id;
  if t.id is not null then raise exception 'الرقم ده مسجل لعميل تاني (%). مينفعش يتكرر.', t.name; end if;
  update customers set phone = v_ph where id = s.id;
  return v_ph;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_set_date(p_kind text, p_id text, p_ts timestamp with time zone, p_force boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tbl text; v_col text; v_is_ts boolean; v_old date; v_new date; v_closed date; v_no text;
begin
  if not exists (select 1 from profiles where id = auth.uid() and role = 'owner') then raise exception 'للمالك فقط'; end if;
  if p_ts is null then raise exception 'اكتب تاريخ صحيح'; end if;
  select t, c, ts into v_tbl, v_col, v_is_ts from (values
    ('invoice','invoices','created_at',true), ('expense','expenses','spent_on',false),
    ('staff_tx','staff_transactions','created_at',true), ('salary','salary_payments','paid_on',false),
    ('purchase','purchases','bought_on',false)) as m(k, t, c, ts) where m.k = p_kind;
  if v_tbl is null then raise exception 'النوع ده مش مدعوم'; end if;

  execute format(case when v_is_ts then 'select (%I at time zone my_tz())::date from %I where id::text = %L'
                      else 'select %I::date from %I where id::text = %L' end, v_col, v_tbl, p_id) into v_old;
  if v_old is null then raise exception 'السجل مش موجود'; end if;
  v_new := (p_ts at time zone my_tz())::date;
  if v_new > p16_today() then raise exception 'مينفعش تاريخ في المستقبل'; end if;

  -- لو اليوم القديم أو الجديد مقفول في الخزنة: اطلب تأكيد
  select min(day) into v_closed from cash_closings where day in (v_old, v_new);
  if v_closed is not null and not p_force then return jsonb_build_object('needs_force', true, 'day', v_closed); end if;

  if v_is_ts then execute format('update %I set %I = %L where id::text = %L', v_tbl, v_col, p_ts, p_id);
  else execute format('update %I set %I = %L where id::text = %L', v_tbl, v_col, v_new, p_id); end if;

  /* cafe_corner_date */ if p_kind = 'invoice' then update cafe_sales set created_at = p_ts where invoice_id::text = p_id; end if;
  -- بنود الفاتورة لو ليها تاريخ خاص بيها
  if p_kind = 'invoice' and exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'invoice_items' and column_name = 'created_at') then
    update invoice_items set created_at = p_ts where invoice_id::text = p_id;
  end if;
  return jsonb_build_object('ok', true, 'from', v_old, 'to', v_new);
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_set_staff_pin(p_staff uuid, p_pin text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_role text; v_tr text;
begin
  select role::text into v_role from profiles where id = auth.uid();
  if auth.uid() is not null and coalesce(v_role, '') not in ('owner', 'manager') then raise exception 'غير مصرح'; end if;
  if p_pin is null or p_pin !~ '^\d{4,6}$' then raise exception 'الـ PIN لازم يكون من 4 إلى 6 أرقام'; end if;
  select role::text into v_tr from profiles where id = p_staff;
  if v_tr is null or v_tr in ('owner', 'customer') then raise exception 'موظف غير صالح'; end if;
  if v_tr = 'manager' and v_role is distinct from 'owner' and auth.uid() is not null then raise exception 'للمالك فقط'; end if;
  insert into staff_pins(staff_id, pin_hash) values (p_staff, crypt(p_pin, gen_salt('bf')))
  on conflict (staff_id) do update set pin_hash = excluded.pin_hash, updated_at = now();
  return 'اتحفظ الـ PIN ✓';
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_social_claims()
 RETURNS TABLE(id bigint, platform text, created_at timestamp with time zone, customer_id bigint, name text, phone text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  return query select s.id, s.platform, s.created_at, c.id, c.name, c.phone
    from social_follow_claims s join customers c on c.id = s.customer_id where s.status = 'pending' order by s.id;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_undo_settlement(p_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s staff_settlements%rowtype; v_pay jsonb := null;
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  select * into s from staff_settlements where id::text = p_id;
  if not found then raise exception 'التسوية مش موجودة'; end if;

  if s.salary_payment_id is not null then
    select to_jsonb(p) into v_pay from salary_payments p where p.id = s.salary_payment_id;
  end if;
  insert into deletion_log(table_name, row_id, row_data, extra)
  values ('staff_settlements', p_id, to_jsonb(s), jsonb_build_object('salary_payment', v_pay));

  delete from staff_settlements where id = s.id;
  if s.salary_payment_id is not null then
    delete from salary_payments where id = s.salary_payment_id;
  end if;
  return jsonb_build_object('deleted', true, 'payment_removed', s.salary_payment_id is not null);
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_urgent_ticket(p_name text, p_phone text, p_barber uuid, p_services bigint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare j jsonb; v_id bigint; v_day date := biz_today(); a appointments;
begin
  if not is_mgr() then raise exception 'المستعجل للإدارة بس'; end if;
  if not p11_cfg_bool('urgent_enabled', true) then raise exception 'الحجز المستعجل متوقف دلوقتي'; end if;
  if coalesce(array_length(p_services, 1), 0) = 0 then raise exception 'اختار خدمة واحدة على الأقل'; end if;
  j := p14_book_core(p_name, p_phone, p_barber, v_day, current_period(), p_services, 'urgent');
  v_id := (j->'ticket'->>'id')::bigint;
  select * into a from appointments where id = v_id;
  if a.day <> v_day then raise exception 'للزبون ده حجز في يوم تاني'; end if;
  if a.status::text not in ('upcoming', 'checked_in') then raise exception 'التذكرة دي مبقتش في الانتظار'; end if;
  perform p17_urgent_place(v_id);
  if a.status::text = 'upcoming' then update appointments set status = 'checked_in' where id = v_id; end if;
  return jsonb_build_object('ok', true, 'ticket', j->'ticket', 'existing', coalesce((j->>'existing')::boolean, false));
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_void_invoice(p_id text, p_force boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_inv invoices%rowtype; v_day date; v_closed boolean; v_items jsonb; v_ledger jsonb;
  v_restored int := 0; v_pts int := 0; v_earn int := 0;
begin
  if not (is_owner() or coalesce(current_setting('app.autopilot', true), '') = '1') then raise exception 'غير مصرح'; end if;
  select * into v_inv from invoices where id::text = p_id;
  if not found then raise exception 'الفاتورة مش موجودة'; end if;

  v_day := (v_inv.created_at at time zone my_tz())::date;
  v_closed := exists (select 1 from cash_closings c where c.day = v_day);
  if v_closed and not p_force then
    return jsonb_build_object('deleted', false, 'needs_force', true, 'day', v_day);
  end if;

  select jsonb_agg(to_jsonb(i)) into v_items from invoice_items i where i.invoice_id = v_inv.id;
  select jsonb_agg(to_jsonb(l)), coalesce(sum(l.points), 0), coalesce(sum(l.points) filter (where l.points > 0), 0)
    into v_ledger, v_pts, v_earn from loyalty_ledger l where l.invoice_id = v_inv.id;

  -- رجّع المخزون للمنتجات
  update products p set stock = p.stock + x.q
    from (select item_id, sum(qty) q from invoice_items
           where invoice_id = v_inv.id and item_type = 'product' group by item_id) x
   where p.id = x.item_id;
  get diagnostics v_restored = row_count;
  -- سجّل حركة مخزون عكسية (لو جدول الحركات قبل القيمة دي، بنكمّل من غيرها)
  begin
    insert into stock_movements(product_id, qty, reason)
    select item_id, sum(qty), 'void' from invoice_items
     where invoice_id = v_inv.id and item_type = 'product' group by item_id;
  exception when others then null;
  end;

  /* cafe_corner_void */
  update cafe_products cp set stock = cp.stock + x.q from (select i.product_id, sum(i.qty) q from cafe_sale_items i join cafe_sales s on s.id = i.sale_id
    where s.invoice_id = v_inv.id and s.status = 'paid' group by i.product_id) x where cp.id = x.product_id and cp.track_stock;
  insert into cafe_stock_movements(product_id, qty, reason, created_by)
    select i.product_id, i.qty, 'void', auth.uid() from cafe_sale_items i join cafe_sales s on s.id = i.sale_id
     join cafe_products cp on cp.id = i.product_id and cp.track_stock where s.invoice_id = v_inv.id and s.status = 'paid';
  insert into deletion_log(table_name, row_id, row_data, extra)
    select 'cafe_sales', s.id::text, to_jsonb(s), jsonb_build_object('items', (select jsonb_agg(to_jsonb(i)) from cafe_sale_items i where i.sale_id = s.id), 'invoice_no', v_inv.no)
      from cafe_sales s where s.invoice_id = v_inv.id;
  insert into deletion_log(table_name, row_id, row_data, extra)
  values ('invoices', p_id, to_jsonb(v_inv),
          jsonb_build_object('items', v_items, 'loyalty_ledger', v_ledger, 'points_reversed', v_pts,
                             'stock_rows_restored', v_restored, 'day_was_closed', v_closed));

  -- اعكس نقاط الولاء والزيارة، وامسح قيود الولاء بتاعت الفاتورة
  if v_inv.customer_id is not null then
    update customers
       set points = greatest(points - v_pts, 0),
           lifetime_points = greatest(lifetime_points - v_earn, 0),
           visits = greatest(visits - 1, 0)
     where id = v_inv.customer_id;
  end if;
  delete from loyalty_ledger where invoice_id = v_inv.id;

  update loyalty_redemptions set status = 'active', used_at = null, invoice_id = null where invoice_id = v_inv.id and status::text <> 'active';
  update loyalty_redemptions set invoice_id = null where invoice_id = v_inv.id;
  update reviews set invoice_id = null where invoice_id = v_inv.id;
  begin
    delete from invoices where id = v_inv.id;
  exception when foreign_key_violation then
    raise exception 'مينفعش تتحذف الفاتورة: مرتبطة بسجلات تانية (%). ابعتلي الرسالة دي', sqlerrm;
  end;

  return jsonb_build_object('deleted', true, 'no', v_inv.no, 'stock_rows_restored', v_restored,
                            'points_reversed', v_pts, 'day_was_closed', v_closed);
end $function$
;

CREATE OR REPLACE FUNCTION public.adw_sync(p_staff uuid, p_day date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  pf staff_pay_profile%rowtype; r assistant_day_wage%rowtype; tz text := my_tz();
  v_n int; v_c int; v_h numeric := 0; v_rate numeric; v_ded numeric := 0; v_bon numeric := 0;
  v_amt numeric; v_kind text; v_tx bigint; v_id bigint;
begin
  if not exists (select 1 from profiles where id = p_staff and role = 'assistant') then return; end if;

  select count(*),
         count(*) filter (where check_out is not null),
         coalesce(sum(extract(epoch from (check_out - check_in)) / 3600.0) filter (where check_out is not null), 0)
    into v_n, v_c, v_h
    from attendance
   where staff_id = p_staff and (check_in at time zone tz)::date = p_day;

  select * into r from assistant_day_wage where staff_id = p_staff and day = p_day for update;

  if v_n = 0 then
    if found then
      delete from staff_transactions where id in (r.wage_tx, r.adj_tx);
      delete from assistant_day_wage where staff_id = p_staff and day = p_day;
    end if;
    return;
  end if;

  select * into pf from staff_pay_profile where staff_id = p_staff;
  if pf.staff_id is null or coalesce(pf.daily_wage, 0) <= 0 then return; end if;

  if r.staff_id is null then
    insert into staff_transactions(staff_id, kind, amount, note)
    values (p_staff, 'bonus', pf.daily_wage, 'أجر يوم ' || p_day) returning id into v_id;
    insert into assistant_day_wage(staff_id, day, wage, wage_tx) values (p_staff, p_day, pf.daily_wage, v_id);
    select * into r from assistant_day_wage where staff_id = p_staff and day = p_day;
  end if;

  if v_c = 0 or v_c <> v_n then return; end if;
  if coalesce(pf.standard_hours, 0) <= 0 then return; end if;
  /* p31: تسوية الساعات اتوقفت — اليومية بتنزل كاملة والتأخير بالدقيقة بس */
  return;

  v_h := round(v_h, 2);
  v_rate := r.wage / pf.standard_hours;
  if v_h < pf.standard_hours then
    v_ded := least(round((pf.standard_hours - v_h) * v_rate * coalesce(pf.deduct_rate, 100) / 100, 2), r.wage);
  elsif v_h > pf.standard_hours and coalesce(pf.bonus_rate, 0) > 0 then
    v_bon := round((v_h - pf.standard_hours) * v_rate * pf.bonus_rate / 100, 2);
  end if;

  v_amt := abs(v_bon - v_ded);
  v_kind := case when v_bon > v_ded then 'bonus' else 'deduction' end;
  v_tx := null;
  if v_amt > 0 then
    if r.adj_tx is not null then
      update staff_transactions
         set kind = v_kind, amount = v_amt,
             note = 'تسوية ساعات الشغل ' || p_day || ' (' || v_h || ' من ' || pf.standard_hours || ' ساعة)'
       where id = r.adj_tx returning id into v_tx;
    end if;
    if v_tx is null then
      insert into staff_transactions(staff_id, kind, amount, note)
      values (p_staff, v_kind, v_amt,
              'تسوية ساعات الشغل ' || p_day || ' (' || v_h || ' من ' || pf.standard_hours || ' ساعة)')
      returning id into v_tx;
    end if;
  elsif r.adj_tx is not null then
    delete from staff_transactions where id = r.adj_tx;
  end if;

  update assistant_day_wage
     set hours = v_h, bonus = v_bon, deduction = v_ded, adj_tx = v_tx, updated_at = now()
   where staff_id = p_staff and day = p_day;
end $function$
;

CREATE OR REPLACE FUNCTION public.ai__chk(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS void
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
begin
  if not ai_admin_ok() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to <= p_from then raise exception 'الفترة غير صحيحة'; end if;
  if p_to - p_from > interval '400 days' then raise exception 'الفترة أطول من 400 يوم'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.ai__chk_mgr()
 RETURNS void
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
begin if not ai_mgr_ok() then raise exception 'غير مصرح'; end if; end $function$
;

CREATE OR REPLACE FUNCTION public.ai_admin_ok()
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_set text;
begin
  if not coalesce((select p.role::text = 'owner' from profiles p where p.id = auth.uid()), false) then return false; end if;
  select trim(both '"' from value::text) into v_set from app_settings where key = 'assistant_analytics_enabled';
  return coalesce(v_set, 'true') not in ('false', '0', 'off');
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_appointments(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); d1 date; d2 date; v_tot int; v_ns int;
begin
  perform ai__chk(p_from, p_to);
  d1 := (p_from at time zone tz)::date; d2 := (p_to at time zone tz)::date;
  select count(*), count(*) filter (where status::text = 'no_show' or no_show_at is not null) into v_tot, v_ns from appointments where day >= d1 and day < d2;
  return jsonb_build_object('total', v_tot, 'no_show', v_ns,
    'no_show_pct', case when v_tot > 0 then round(v_ns * 100.0 / v_tot, 1) else null end,
    'by_status', (select coalesce(jsonb_agg(jsonb_build_object('status', s, 'count', n) order by n desc), '[]'::jsonb)
                    from (select status::text s, count(*) n from appointments where day >= d1 and day < d2 group by 1) x),
    'by_source', (select coalesce(jsonb_agg(jsonb_build_object('source', s, 'count', n) order by n desc), '[]'::jsonb)
                    from (select coalesce(booking_source, 'غير محدد') s, count(*) n from appointments where day >= d1 and day < d2 group by 1) y),
    'by_period', (select coalesce(jsonb_agg(jsonb_build_object('period', s, 'count', n) order by n desc), '[]'::jsonb)
                    from (select coalesce(period, 'غير محدد') s, count(*) n from appointments where day >= d1 and day < d2 group by 1) z));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_attendance(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz();
begin
  perform ai__chk(p_from, p_to);
  return jsonb_build_object('staff', (select coalesce(jsonb_agg(jsonb_build_object('name', n, 'role', r, 'days', d, 'hours', h, 'late_minutes', l) order by l desc, n), '[]'::jsonb)
    from (select pr.full_name n, pr.role::text r, count(distinct (a.check_in at time zone tz)::date) d,
                 round(coalesce(sum(extract(epoch from (a.check_out - a.check_in)) / 3600.0) filter (where a.check_out is not null), 0)::numeric, 1) h,
                 coalesce(sum(a.late_min), 0) l
            from attendance a join profiles pr on pr.id = a.staff_id
           where a.check_in >= p_from and a.check_in < p_to group by pr.id, pr.full_name, pr.role) x));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_customer_find(p_q text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare q text := nullif(trim(coalesce(p_q, '')), ''); d text := regexp_replace(coalesce(p_q, ''), '\D', '', 'g');
begin
  perform ai__chk_mgr();
  if q is null or length(q) < 2 then raise exception 'اكتب حرفين على الأقل من اسم العميل أو رقمه'; end if;
  return jsonb_build_object('customers', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'visits', visits, 'points', points) order by name), '[]'::jsonb)
    from (select * from customers where name ilike '%' || q || '%' or (length(d) >= 4 and phone like '%' || d || '%') order by name limit 6) x));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_customer_info(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); c customers;
begin
  perform ai__chk_mgr();
  select * into c from customers where id = p_id;
  if not found then raise exception 'عميل غير موجود'; end if;
  return jsonb_build_object('id', c.id, 'name', c.name, 'points', c.points, 'lifetime_points', c.lifetime_points, 'visits', c.visits,
    'joined', to_char(c.created_at at time zone tz, 'YYYY-MM-DD'), 'has_app_account', c.user_id is not null, 'has_phone', c.phone is not null,
    'invoices_count', (select count(*) from invoices where customer_id = c.id and settles_invoice is null),
    'total_spent', (select coalesce(sum(total), 0) from invoices where customer_id = c.id),
    'last_visit', (select to_char(max(created_at) at time zone tz, 'YYYY-MM-DD') from invoices where customer_id = c.id and settles_invoice is null),
    'debt_remaining', (select coalesce(sum(remaining), 0) from debts_list(c.id)),
    'recent_invoices', (select coalesce(jsonb_agg(jsonb_build_object('no', no, 'at', to_char(created_at at time zone tz, 'YYYY-MM-DD HH24:MI'), 'total', total, 'unpaid', unpaid, 'barber', (select full_name from profiles where id = barber_id),
                          'items', (select coalesce(jsonb_agg(name || ' ×' || qty), '[]'::jsonb) from invoice_items x where x.invoice_id = i.id)) order by created_at desc), '[]'::jsonb)
                          from (select * from invoices where customer_id = c.id order by created_at desc limit 6) i),
    'recent_appointments', (select coalesce(jsonb_agg(jsonb_build_object('day', day, 'period', period, 'status', status::text) order by day desc, id desc), '[]'::jsonb)
                          from (select * from appointments where customer_id = c.id order by day desc, id desc limit 5) a));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_customers(p_from timestamp with time zone, p_to timestamp with time zone, p_names boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform ai__chk(p_from, p_to);
  return jsonb_build_object(
    'customers_total', (select count(*) from customers),
    'new_in_range', (select count(*) from customers where created_at >= p_from and created_at < p_to),
    'active_in_range', (select count(distinct customer_id) from invoices where customer_id is not null and created_at >= p_from and created_at < p_to),
    'repeat_in_range', (select count(*) from (select customer_id from invoices where customer_id is not null and created_at >= p_from and created_at < p_to group by 1 having count(*) >= 2) z),
    'anonymous_invoices', (select count(*) from invoices where customer_id is null and created_at >= p_from and created_at < p_to),
    'top_spenders', (select coalesce(jsonb_agg(jsonb_build_object('customer_id', cid, 'spent', s, 'invoices', n)
                       || case when p_names then jsonb_build_object('name', (select name from customers c where c.id = cid)) else '{}'::jsonb end order by s desc), '[]'::jsonb)
                       from (select customer_id cid, sum(total) s, count(*) n from invoices
                              where customer_id is not null and created_at >= p_from and created_at < p_to
                              group by 1 order by 2 desc limit 5) x));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_daily_series(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); r jsonb;
begin
  perform ai__chk(p_from, p_to);
  select coalesce(jsonb_agg(jsonb_build_object('day', d, 'revenue', rv, 'invoices', n) order by d), '[]'::jsonb) into r
    from (select (created_at at time zone tz)::date d, sum(total) rv, count(*) n
            from invoices where created_at >= p_from and created_at < p_to group by 1) x;
  return jsonb_build_object('days', r);
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_expenses(p_from timestamp with time zone, p_to timestamp with time zone, p_names boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); d1 date; d2 date;
begin
  perform ai__chk(p_from, p_to);
  d1 := (p_from at time zone tz)::date; d2 := (p_to at time zone tz)::date;
  return jsonb_build_object(
    'total', (select coalesce(sum(amount), 0) from expenses where spent_on >= d1 and spent_on < d2),
    'by_category', (select coalesce(jsonb_agg(jsonb_build_object('category', c, 'total', t, 'count', n) order by t desc), '[]'::jsonb)
                      from (select category c, sum(amount) t, count(*) n from expenses where spent_on >= d1 and spent_on < d2 group by 1) x),
    'largest', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'date', spent_on, 'category', category, 'amount', amount, 'purchase_id', purchase_id)
                  || case when p_names then jsonb_build_object('note', note) else '{}'::jsonb end order by amount desc), '[]'::jsonb)
                  from (select * from expenses where spent_on >= d1 and spent_on < d2 order by amount desc limit 15) y));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_find_staff(p_q text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare q text := nullif(trim(coalesce(p_q, '')), '');
begin
  perform ai__chk_mgr();
  if q is null or length(q) < 1 then raise exception 'اكتب اسم الموظف'; end if;
  return jsonb_build_object('staff', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', full_name, 'role', role::text, 'code', code) order by full_name), '[]'::jsonb)
    from (select * from profiles where role::text <> 'customer' and (full_name ilike '%' || q || '%' or code = q) order by full_name limit 8) x));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_invoices(p_from timestamp with time zone, p_to timestamp with time zone, p_barber uuid DEFAULT NULL::uuid, p_service text DEFAULT NULL::text, p_method text DEFAULT NULL::text, p_limit integer DEFAULT 30, p_names boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); v_lim int := least(greatest(coalesce(p_limit, 30), 1), 100); v_n int; v_sum numeric;
begin
  perform ai__chk(p_from, p_to);
  select count(*), coalesce(sum(i.total), 0) into v_n, v_sum from invoices i
   where i.created_at >= p_from and i.created_at < p_to and (p_barber is null or i.barber_id = p_barber)
     and (p_method is null or i.payment_method = p_method)
     and (p_service is null or exists (select 1 from invoice_items x where x.invoice_id = i.id and x.name = p_service));
  return jsonb_build_object('matching', v_n, 'matching_total', v_sum, 'shown', least(v_n, v_lim),
    'invoices', (select coalesce(jsonb_agg(row order by ts desc), '[]'::jsonb) from (
       select i.created_at ts, jsonb_build_object('id', i.id, 'no', i.no, 'at', to_char(i.created_at at time zone tz, 'YYYY-MM-DD HH24:MI'),
                'total', i.total, 'discount', i.discount, 'unpaid', i.unpaid, 'method', i.payment_method,
                'barber', (select full_name from profiles where id = i.barber_id),
                'items', (select coalesce(jsonb_agg(x.name || ' ×' || x.qty), '[]'::jsonb) from invoice_items x where x.invoice_id = i.id))
              || case when p_names then jsonb_build_object('customer', (select name from customers c where c.id = i.customer_id)) else '{}'::jsonb end row
         from invoices i
        where i.created_at >= p_from and i.created_at < p_to and (p_barber is null or i.barber_id = p_barber)
          and (p_method is null or i.payment_method = p_method)
          and (p_service is null or exists (select 1 from invoice_items x where x.invoice_id = i.id and x.name = p_service))
        order by i.created_at desc limit v_lim) q));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_items_rank(p_from timestamp with time zone, p_to timestamp with time zone, p_type text DEFAULT 'service'::text, p_limit integer DEFAULT 10)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb;
begin
  perform ai__chk(p_from, p_to);
  if p_type not in ('service', 'product') then raise exception 'النوع service أو product'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('name', n, 'qty', q, 'revenue', rv) order by q desc, rv desc), '[]'::jsonb) into r
    from (select ii.name n, sum(ii.qty) q, sum(ii.qty * ii.unit_price) rv
            from invoice_items ii join invoices i on i.id = ii.invoice_id
           where ii.item_type = p_type and i.created_at >= p_from and i.created_at < p_to
           group by ii.name order by sum(ii.qty) desc, sum(ii.qty * ii.unit_price) desc
           limit least(greatest(coalesce(p_limit, 10), 1), 50)) x;
  return jsonb_build_object('type', p_type, 'items', r,
    'total_qty', (select coalesce(sum(ii.qty), 0) from invoice_items ii join invoices i on i.id = ii.invoice_id where ii.item_type = p_type and i.created_at >= p_from and i.created_at < p_to));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_mgr_ok()
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_role text; v_set text;
begin
  select p.role::text into v_role from profiles p where p.id = auth.uid();
  if v_role = 'owner' then return true; end if;
  if v_role = 'manager' then
    select trim(both '"' from value::text) into v_set from app_settings where key = 'assistant_manager_enabled';
    return coalesce(v_set, 'true') not in ('false', '0', 'off');
  end if;
  return false;
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_mode()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case when ai_admin_ok() then 'owner' when ai_mgr_ok() then 'manager' else null end $function$
;

CREATE OR REPLACE FUNCTION public.ai_notify_customer(p_customer bigint, p_title text, p_body text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; v_uid uuid; t text := nullif(trim(coalesce(p_title, '')), ''); b text := nullif(trim(coalesce(p_body, '')), '');
begin
  if not ai_mgr_ok() then raise exception 'غير مصرح'; end if;
  if t is null then raise exception 'اكتب عنوان الرسالة'; end if;
  if length(t) > 80 then raise exception 'العنوان أطول من 80 حرف'; end if;
  if b is not null and length(b) > 300 then raise exception 'الرسالة أطول من 300 حرف'; end if;
  select user_id into v_uid from customers where id = p_customer;
  if not found then raise exception 'العميل غير موجود'; end if;
  insert into customer_notifications(customer_id, kind, title, body) values (p_customer, 'staff_message', t, b) returning id into v_id;
  if v_uid is not null then
    begin perform push_send(array[v_uid], t, coalesce(b, ''), null, 'staff_msg', false); exception when others then null; end;
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_overview(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare f jsonb; v_unpaid numeric; v_debt numeric; v_settle numeric; v_n int; v_rev numeric;
begin
  perform ai__chk(p_from, p_to);
  f := full_report(p_from, p_to);
  v_rev := (f->>'revenue')::numeric; v_n := (f->>'invoices')::int;
  select coalesce(sum(unpaid), 0) into v_unpaid from invoices where created_at >= p_from and created_at < p_to;
  select coalesce(sum(unpaid), 0) into v_debt from invoices where unpaid > 0;
  return f || jsonb_build_object(
    'avg_invoice', case when v_n > 0 then round(v_rev / v_n, 2) else null end,
    'unpaid_created_in_range', v_unpaid,
    'outstanding_debt_total_now', v_debt);
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_purchases(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); d1 date; d2 date;
begin
  perform ai__chk(p_from, p_to);
  d1 := (p_from at time zone tz)::date; d2 := (p_to at time zone tz)::date;
  return jsonb_build_object(
    'count', (select count(*) from purchases where bought_on >= d1 and bought_on < d2),
    'total', (select coalesce(sum(total), 0) from purchases where bought_on >= d1 and bought_on < d2),
    'paid', (select coalesce(sum(paid), 0) from purchases where bought_on >= d1 and bought_on < d2),
    'unpaid', (select coalesce(sum(total - paid), 0) from purchases where bought_on >= d1 and bought_on < d2),
    'by_kind', (select coalesce(jsonb_agg(jsonb_build_object('kind', k, 'total', t, 'count', n) order by t desc), '[]'::jsonb)
                  from (select kind k, sum(total) t, count(*) n from purchases where bought_on >= d1 and bought_on < d2 group by 1) x),
    'by_supplier', (select coalesce(jsonb_agg(jsonb_build_object('supplier', s, 'total', t, 'unpaid', u) order by t desc), '[]'::jsonb)
                  from (select coalesce(su.name, 'بدون مورد') s, sum(p.total) t, sum(p.total - p.paid) u
                          from purchases p left join suppliers su on su.id = p.supplier_id
                         where p.bought_on >= d1 and p.bought_on < d2 group by 1 order by 2 desc limit 15) y));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_staff_attendance(p_staff uuid, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); pr profiles;
begin
  perform ai__chk_mgr();
  if p_from is null or p_to is null or p_to <= p_from then raise exception 'الفترة غير صحيحة'; end if;
  if p_to - p_from > interval '400 days' then raise exception 'الفترة أطول من 400 يوم'; end if;
  select * into pr from profiles where id = p_staff and role::text <> 'customer';
  if not found then raise exception 'موظف غير موجود'; end if;
  return jsonb_build_object('name', pr.full_name,
    'days_present', (select count(distinct (check_in at time zone tz)::date) from attendance where staff_id = p_staff and check_in >= p_from and check_in < p_to),
    'total_hours', (select round(coalesce(sum(extract(epoch from (check_out - check_in)) / 3600.0) filter (where check_out is not null), 0)::numeric, 1) from attendance where staff_id = p_staff and check_in >= p_from and check_in < p_to),
    'total_late_minutes', (select coalesce(sum(late_min), 0) from attendance where staff_id = p_staff and check_in >= p_from and check_in < p_to),
    'records', (select coalesce(jsonb_agg(jsonb_build_object('in', to_char(check_in at time zone tz, 'YYYY-MM-DD HH24:MI'), 'out', case when check_out is null then null else to_char(check_out at time zone tz, 'YYYY-MM-DD HH24:MI') end, 'late_min', late_min) order by check_in desc), '[]'::jsonb)
                  from (select * from attendance where staff_id = p_staff and check_in >= p_from and check_in < p_to order by check_in desc limit 31) a));
end $function$
;

CREATE OR REPLACE FUNCTION public.ai_staff_money(p_staff uuid, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s jsonb; st jsonb; pr profiles;
begin
  perform ai__chk_mgr();
  if p_from is null or p_to is null or p_to <= p_from then raise exception 'الفترة غير صحيحة'; end if;
  if p_to - p_from > interval '400 days' then raise exception 'الفترة أطول من 400 يوم'; end if;
  select * into pr from profiles where id = p_staff and role::text <> 'customer';
  if not found then raise exception 'موظف غير موجود'; end if;
  select to_jsonb(x) into s from staff_summary(p_staff, p_from, p_to) x;
  begin st := staff_statement(p_staff, null, now()); exception when others then st := null; end;
  return jsonb_build_object('name', pr.full_name, 'role', pr.role::text, 'commission_pct', pr.commission_pct, 'monthly_salary', pr.salary,
    'summary', s,
    'transactions', (select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'amount', amount, 'note', note, 'at', created_at) order by created_at desc), '[]'::jsonb)
                       from (select * from staff_transactions where staff_id = p_staff and created_at >= p_from and created_at < p_to order by created_at desc limit 50) t),
    'salary_paid_in_range', (select coalesce(sum(amount), 0) from salary_payments where staff_id = p_staff and created_at >= p_from and created_at < p_to),
    'balance_now', case when st is null then null else (st->>'closing')::numeric end);
end $function$
;

CREATE OR REPLACE FUNCTION public.app_kpis(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_days int := least(greatest(coalesce(p_days, 30), 7), 365); v_from timestamptz := now() - make_interval(days => v_days); v_res jsonb;
begin
  if not (is_mgr() or has_perm('view_reports')) then raise exception 'غير مصرح'; end if;
  with ap as (select a.*, c.user_id is not null as is_app from appointments a left join customers c on c.id = a.customer_id where a.created_at >= v_from),
  inv as (select i.total, c.user_id is not null as is_app from invoices i join customers c on c.id = i.customer_id where i.created_at >= v_from)
  select jsonb_build_object(
    'days', v_days,
    'users', jsonb_build_object('total', (select count(*) from customers where user_id is not null),
        'new', (select count(*) from customers where user_id is not null and created_at >= v_from),
        'active', (select count(distinct customer_id) from ap where is_app),
        'all_customers', (select count(*) from customers)),
    'conversion', jsonb_build_object('app_users', (select count(*) from customers where user_id is not null),
        'with_invoice', (select count(*) from customers c where c.user_id is not null and exists (select 1 from invoices i where i.customer_id = c.id))),
    'bookings', jsonb_build_object('total', (select count(*) from ap),
        'by_source', coalesce((select jsonb_object_agg(s, n) from (select coalesce(booking_source, '؟') s, count(*) n from ap group by 1) x), '{}'::jsonb),
        'done', (select count(*) from ap where status::text = 'done'), 'no_show', (select count(*) from ap where status::text = 'no_show'),
        'cancelled', (select count(*) from ap where status::text = 'cancelled'), 'upcoming', (select count(*) from ap where status::text = 'upcoming'),
        'app_done', (select count(*) from ap where booking_source = 'app' and status::text = 'done'),
        'app_no_show', (select count(*) from ap where booking_source = 'app' and status::text = 'no_show'),
        'app_cancelled', (select count(*) from ap where booking_source = 'app' and status::text = 'cancelled')),
    'spend', jsonb_build_object('app_avg', (select round(avg(total), 1) from inv where is_app), 'app_n', (select count(*) from inv where is_app),
        'other_avg', (select round(avg(total), 1) from inv where not is_app), 'other_n', (select count(*) from inv where not is_app)),
    'loyalty', jsonb_build_object('redeemed', (select count(*) from loyalty_redemptions where created_at >= v_from),
        'used', (select count(*) from loyalty_redemptions where created_at >= v_from and status::text = 'used'),
        'customers', (select count(distinct customer_id) from loyalty_redemptions where created_at >= v_from)),
    'tryon', jsonb_build_object('total', (select count(*) from tryon_log where created_at >= v_from), 'ok', (select count(*) from tryon_log where created_at >= v_from and ok),
        'customers', (select count(distinct customer_id) from tryon_log where created_at >= v_from)),
    'reviews', jsonb_build_object('n', (select count(*) from reviews where created_at >= v_from), 'avg', (select round(avg(rating), 2) from reviews where created_at >= v_from),
        'avg_service', (select round(avg(service_rating), 2) from reviews where created_at >= v_from), 'avg_place', (select round(avg(place_rating), 2) from reviews where created_at >= v_from)),
    'feedback', jsonb_build_object('total', (select count(*) from customer_feedback where created_at >= v_from),
        'complaints', (select count(*) from customer_feedback where created_at >= v_from and kind = 'complaint'),
        'complaints_open', (select count(*) from customer_feedback where created_at >= v_from and kind = 'complaint' and coalesce(status, 'new') <> 'done'),
        'replied', (select count(*) from customer_feedback where created_at >= v_from and reply is not null)),
    'data_since', (select min(created_at) from appointments)
  ) into v_res;
  return v_res;
end $function$
;

CREATE OR REPLACE FUNCTION public.apply_day_salary_adjustment(p_staff uuid, p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return p11_apply_day_adj(p_staff, p_day);
end $function$
;

CREATE OR REPLACE FUNCTION public.apply_referral(p_key text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; v_r bigint; v_n text;
begin
  if not p_ref_on() then raise exception 'برنامج الدعوات متوقف دلوقتي'; end if;
  select * into c from customers where user_id = auth.uid() for update;
  if c.id is null then raise exception 'مفيش حساب عميل'; end if;
  if c.referred_by is not null then raise exception 'انت مسجّل إنك جاي عن طريق حد قبل كده'; end if;
  if c.visits > 0 or exists (select 1 from invoices i where i.customer_id = c.id) then raise exception 'الدعوة متاحة للعملاء الجداد بس (قبل أول زيارة)'; end if;
  v_r := p_ref_find(p_key, c.id);
  if v_r is null then raise exception 'الكود أو الرقم ده مش صحيح'; end if;
  if exists (select 1 from customers r where r.id = v_r and r.referred_by = c.id) then raise exception 'مينفعش'; end if;
  update customers set referred_by = v_r where id = c.id;
  select name into v_n from customers where id = v_r;
  return v_n;
end $function$
;

CREATE OR REPLACE FUNCTION public.approval_cancel(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  update approval_requests set status = 'cancelled', decided_at = now() where id = p_id and requested_by = auth.uid() and status = 'pending';
  if not found then raise exception 'الطلب مش موجود أو اتقفل'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.approval_decide(p_id bigint, p_ok boolean, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare r approval_requests; v_res jsonb := null;
begin
  if not is_owner() then raise exception 'القرار للمالك بس'; end if;
  select * into r from approval_requests where id = p_id for update;
  if not found or r.status <> 'pending' then raise exception 'الطلب اتقفل أو مش موجود'; end if;
  if p_ok and r.kind = 'void_invoice' then
    v_res := admin_void_invoice(r.ref, false);
    if coalesce((v_res->>'needs_force')::boolean, false) then
      raise exception 'يوم الفاتورة مقفول (%). افتح اليوم أو الغي من شاشة الفواتير بتأكيد القفل', v_res->>'day';
    end if;
  elsif p_ok and r.kind = 'barber_sale' then
    v_res := barber_sale_execute(r);
  end if;
  update approval_requests set status = case when p_ok then 'approved' else 'rejected' end, decided_by = auth.uid(),
    decided_at = now(), decision_note = left(nullif(trim(coalesce(p_note, '')), ''), 300), result = v_res where id = p_id;
  begin
    perform push_send(array[r.requested_by], case when p_ok then 'اتوافق على طلبك ✓' else 'طلبك اترفض' end, r.title, 'apr', 'apr_' || p_id, false);
  exception when others then null;
  end;
  return jsonb_build_object('ok', true, 'result', v_res);
end $function$
;

CREATE OR REPLACE FUNCTION public.approval_request(p_kind text, p_ref text, p_title text, p_reason text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_id bigint; v_title text := left(trim(coalesce(p_title, '')), 160); v_inv record; v_auto boolean := false;
begin
  if auth.uid() is null or not (can_use_pos() or is_mgr()) then raise exception 'غير مصرح'; end if;
  if p_kind not in ('void_invoice', 'custom') then raise exception 'نوع الطلب غير مدعوم'; end if;
  if length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'اكتب السبب'; end if;
  if p_kind = 'void_invoice' then
    select no, total into v_inv from invoices where id::text = p_ref;
    if not found then raise exception 'الفاتورة مش موجودة'; end if;
    v_title := 'إلغاء فاتورة رقم ' || v_inv.no || ' (' || v_inv.total || ' ج)';
  elsif v_title = '' then raise exception 'اكتب عنوان الطلب'; end if;
  begin
    insert into approval_requests(kind, ref, title, reason, requested_by)
      values (p_kind, nullif(p_ref, ''), v_title, left(trim(p_reason), 400), auth.uid()) returning id into v_id;
  exception when unique_violation then raise exception 'فيه طلب مفتوح بالفعل للفاتورة دي';
  end;
  if p_kind = 'void_invoice' then
    begin v_auto := autopilot_try_void(v_id);
    exception when others then insert into autopilot_log(kind, ref, decision, detail) values ('void', v_id::text, 'error', jsonb_build_object('err', sqlerrm));
    end;
  end if;
  if not v_auto then
    begin
      perform push_send(push_staff_ids(array['owner'], null, null), 'طلب موافقة جديد', v_title, 'apr', 'apr_' || v_id, false);
    exception when others then null;
    end;
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.approvals_inbox()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_owner boolean := is_owner(); v_disc boolean := can_approve_disc();
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  return jsonb_build_object(
    'owner', v_owner,
    'discounts', case when v_disc then coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'chair', d.chair, 'pct', d.pct, 'subtotal', d.subtotal,
        'reason', d.reason, 'by', p.full_name, 'at', d.created_at) order by d.created_at)
        from discount_requests d left join profiles p on p.id = d.requested_by where d.status = 'pending'), '[]'::jsonb) else '[]'::jsonb end,
    'requests', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'kind', a.kind, 'ref', a.ref, 'title', a.title, 'reason', a.reason,
        'by', p.full_name, 'at', a.created_at, 'mine', a.requested_by = auth.uid()) order by a.created_at)
        from approval_requests a left join profiles p on p.id = a.requested_by
        where a.status = 'pending' and (v_owner or a.requested_by = auth.uid())), '[]'::jsonb),
    'recent', coalesce((select jsonb_agg(x order by x->>'at' desc) from (
        select jsonb_build_object('src', 'req', 'title', a.title, 'status', a.status, 'by', p.full_name, 'note', a.decision_note, 'at', a.decided_at) x
          from approval_requests a left join profiles p on p.id = a.requested_by
         where a.status <> 'pending' and (v_owner or a.requested_by = auth.uid()) order by a.decided_at desc nulls last limit 20) t), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.approve_claim(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r claim_requests;
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  select * into r from claim_requests where id = p_id;
  if r.id is null then raise exception 'الطلب مش موجود'; end if;
  if exists (select 1 from customers where user_id = r.user_id) then raise exception 'الحساب ده مربوط بعميل تاني'; end if;
  update customers set user_id = r.user_id where id = r.customer_id and user_id is null;
  if not found then raise exception 'السجل ده مربوط بحساب تاني'; end if;
  delete from claim_requests where customer_id = r.customer_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.assist_log(p_staff uuid, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS TABLE(inv_no bigint, created timestamp with time zone, barber_name text, assistant_name text, service_name text, price numeric, cut numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_role user_role;
begin
  if not (is_mgr() or (auth.uid() = p_staff and (has_perm('view_own_commission') or has_perm('view_own_finance')))) then raise exception 'غير مصرح'; end if;
  select pr.role into v_role from profiles pr where pr.id = p_staff;
  return query
    select i.no, i.created_at, b.full_name, a.full_name, ii.name, ii.unit_price * ii.qty, ii.assistant_cut
    from invoice_items ii join invoices i on i.id = ii.invoice_id join profiles a on a.id = ii.assistant_id left join profiles b on b.id = i.barber_id
    where ii.assistant_id is not null and i.created_at >= p_from and i.created_at < p_to
      and (case when v_role = 'assistant' then ii.assistant_id = p_staff else i.barber_id = p_staff end)
    order by i.created_at desc limit 100;
end $function$
;

CREATE OR REPLACE FUNCTION public.assistant_hit()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid(); v_role text; v_staff boolean; v_lim int; v_n int; v_on text; v_day date; v_key text;
  v_tz text := coalesce(nullif(trim(both '"' from (select value::text from app_settings where key = 'timezone')), ''), 'Africa/Cairo');
begin
  if v_uid is null then raise exception 'سجّل دخولك الأول'; end if;
  select coalesce(trim(both '"' from (select value::text from app_settings where key = 'assistant_enabled')), 'true') into v_on;
  if v_on in ('false', '0', 'off') then return jsonb_build_object('ok', false, 'reason', 'off'); end if;
  select p.role::text into v_role from profiles p where p.id = v_uid;
  v_staff := v_role in ('owner', 'manager', 'cashier', 'barber', 'assistant');
  v_day := (now() at time zone v_tz)::date;
  if v_role in ('owner', 'manager') then
    insert into assistant_usage(user_id, day, n) values (v_uid, v_day, 1)
      on conflict (user_id, day) do update set n = assistant_usage.n + 1;
    return jsonb_build_object('ok', true, 'left', null, 'role', v_role);
  end if;
  v_key := case when v_staff then 'assistant_limit_staff' else 'assistant_limit_customer' end;
  v_lim := coalesce(nullif(trim(both '"' from (select value::text from app_settings where key = v_key)), '')::int, case when v_staff then 40 else 20 end);
  insert into assistant_usage(user_id, day, n) values (v_uid, v_day, 1)
    on conflict (user_id, day) do update set n = assistant_usage.n + 1
    returning n into v_n;
  if v_n > v_lim then
    update assistant_usage set n = v_lim where user_id = v_uid and day = v_day;
    return jsonb_build_object('ok', false, 'reason', 'limit', 'limit', v_lim);
  end if;
  return jsonb_build_object('ok', true, 'left', v_lim - v_n, 'role', coalesce(v_role, 'customer'));
end $function$
;

CREATE OR REPLACE FUNCTION public.assistant_log_action(p_action text, p_params jsonb, p_status text, p_result jsonb DEFAULT NULL::jsonb, p_error text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; v_role text;
begin
  if not ai_mgr_ok() then raise exception 'غير مصرح'; end if;
  if p_status not in ('done', 'failed') then raise exception 'حالة غير صحيحة'; end if;
  select role::text into v_role from profiles where id = auth.uid();
  insert into assistant_actions(user_id, role, action, params, status, result, error)
    values (auth.uid(), v_role, left(coalesce(p_action, '?'), 60), coalesce(p_params, '{}'::jsonb) - 'password' - 'pw', p_status, p_result, left(p_error, 500))
    returning id into v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.att_calc_late(p_staff uuid, p_in timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_loc timestamp := p_in at time zone my_tz();
  sh staff_shifts%rowtype;
  v_grace int := 0;
begin
  select * into sh from staff_shifts
   where staff_id = p_staff and weekday = extract(dow from v_loc)::int limit 1;
  if not found or sh.is_off then return 0; end if;
  if to_regclass('public.staff_pay_profile') is not null then
    select coalesce(nullif(to_jsonb(pf)->>'late_grace_min', '')::numeric, 0)::int into v_grace
      from staff_pay_profile pf where pf.staff_id = p_staff;
  end if;
  return greatest(floor(extract(epoch from (v_loc::time - sh.start_time)) / 60)::int - (case when coalesce(v_grace, 0) >= 600 then 0 else coalesce(v_grace, 0) end /* p19_grace */), 0);
end $function$
;

CREATE OR REPLACE FUNCTION public.att_pay_all()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; w numeric; out jsonb := '[]'::jsonb;
begin
  if not is_owner() then raise exception 'للمالك فقط'; end if;
  for r in select p.id, p.full_name, p.salary, coalesce(pf.daily_wage,0) dw, coalesce(pf.standard_hours,12) hrs
             from profiles p left join staff_pay_profile pf on pf.staff_id = p.id
            where p.role::text in ('assistant','barber','cashier') and coalesce(p.salary,0) > 0
              and coalesce(pf.pay_mode,'monthly') <> 'daily_attendance' order by p.full_name loop
    w := case when r.dw > 0 then r.dw else round(r.salary / 30, 2) end;
    perform set_daily_pay(r.id, w, r.hrs, 600, true);
    insert into late_rule(staff_id, method, updated_at) values (r.id, 'flat', now())
      on conflict (staff_id) do update set method = 'flat', updated_at = now();
    out := out || jsonb_build_object('id', r.id, 'name', r.full_name, 'daily_wage', w);
  end loop;
  return out;
end $function$
;

CREATE OR REPLACE FUNCTION public.att_recalc_pay(p_staff uuid, p_day date)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); v_has boolean;
begin
  select exists (select 1 from attendance t
                  where t.staff_id = p_staff and t.check_out is not null
                    and (t.check_in at time zone v_tz)::date = p_day) into v_has;
  if not v_has then return false; end if;
  if to_regprocedure('p11_apply_day_adj(uuid,date)') is not null then
    begin perform p11_apply_day_adj(p_staff, p_day);
    exception when others then raise warning 'att recalc (adj): %', sqlerrm; end;
  end if;
  if to_regprocedure('recalc_day_pay(uuid,date)') is not null then
    begin perform recalc_day_pay(p_staff, p_day);
    exception when others then raise warning 'att recalc (day pay): %', sqlerrm; end;
  end if;
  return true;
end $function$
;

CREATE OR REPLACE FUNCTION public.attach_customer_phone(p_customer bigint, p_phone text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); s customers; t customers;
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح (11 رقم ويبدأ بـ 01)'; end if;
  select * into s from customers where id = p_customer for update;
  if s.id is null then raise exception 'العميل مش موجود'; end if;
  if coalesce(s.phone,'') <> '' then raise exception 'العميل ده عنده رقم بالفعل'; end if;
  select * into t from customers where phone = v_ph for update;
  if t.id is null then
    update customers set phone = v_ph where id = s.id;
    return s.id;
  end if;
  if s.user_id is not null and t.user_id is not null then raise exception 'الاتنين عندهم حسابات مختلفة - مينفعش دمج'; end if;
  update appointments set customer_id = t.id where customer_id = s.id;
  update invoices set customer_id = t.id where customer_id = s.id;
  update reviews set customer_id = t.id where customer_id = s.id;
  update loyalty_redemptions set customer_id = t.id where customer_id = s.id;
  update open_invoices set customer_id = t.id where customer_id = s.id;
  update loyalty_ledger set customer_id = t.id where customer_id = s.id;
  update customer_notifications set customer_id = t.id where customer_id = s.id;
  delete from claim_requests where customer_id = s.id;
  update customers set referred_by = t.id where referred_by = s.id and t.id <> id;
  update customers set referred_by = null where id = t.id and referred_by = s.id;
  update customers set points = points + s.points, lifetime_points = lifetime_points + s.lifetime_points,
         visits = visits + s.visits, user_id = coalesce(user_id, s.user_id),
         referred_by = coalesce(referred_by, s.referred_by),
         referral_rewarded_at = coalesce(referral_rewarded_at, s.referral_rewarded_at) where id = t.id;
  delete from customers where id = s.id;
  return t.id;
end $function$
;

CREATE OR REPLACE FUNCTION public.attendance_report(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); v_today date := (now() at time zone tz)::date; v_res jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_to < p_from then raise exception 'الفترة غلط'; end if;
  with st as (select id, full_name, role::text as role from profiles where role::text in ('barber', 'assistant', 'cashier', 'manager')),
  days as (select g.d::date as day from generate_series(p_from::timestamp, least(p_to, v_today)::timestamp, interval '1 day') g(d)),
  att as (select a.staff_id, (a.check_in at time zone tz)::date as day, a.check_in, a.check_out, a.late_min
            from attendance a where (a.check_in at time zone tz)::date between p_from and p_to),
  exp as (select st.id as staff_id, days.day from st cross join days
           where days.day < v_today
             and exists (select 1 from staff_shifts sh where sh.staff_id = st.id)
             and not coalesce((select sh.is_off from staff_shifts sh where sh.staff_id = st.id and sh.weekday = extract(dow from days.day)::int), true)
             and not exists (select 1 from staff_leaves l where l.staff_id = st.id and days.day between l.from_date and l.to_date))
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', s.id, 'name', s.full_name, 'role', s.role,
      'present_days', (select count(distinct a.day) from att a where a.staff_id = s.id),
      'expected_days', (select count(*) from exp x where x.staff_id = s.id),
      'absent_days', (select count(*) from exp x where x.staff_id = s.id and not exists (select 1 from att a where a.staff_id = s.id and a.day = x.day)),
      'leave_days', (select count(*) from days d where exists (select 1 from staff_leaves l where l.staff_id = s.id and d.day between l.from_date and l.to_date)),
      'hours', (select round(coalesce(sum(case when a.check_out is not null then extract(epoch from (a.check_out - a.check_in)) / 3600.0
                                                when a.day = v_today then extract(epoch from (now() - a.check_in)) / 3600.0 else 0 end), 0)::numeric, 1) from att a where a.staff_id = s.id),
      'late_min', (select coalesce(sum(a.late_min), 0) from att a where a.staff_id = s.id),
      'late_days', (select count(*) from att a where a.staff_id = s.id and a.late_min > 0),
      'missing_out', (select count(*) from att a where a.staff_id = s.id and a.check_out is null and a.day < v_today),
      'today_in', (select min(a.check_in) from attendance a where a.staff_id = s.id and (a.check_in at time zone tz)::date = v_today),
      'today_out', (select max(a.check_out) from attendance a where a.staff_id = s.id and (a.check_in at time zone tz)::date = v_today),
      'today_open', exists (select 1 from attendance a where a.staff_id = s.id and a.check_out is null and (a.check_in at time zone tz)::date = v_today),
      'today_late', (select coalesce(sum(a.late_min), 0) from attendance a where a.staff_id = s.id and (a.check_in at time zone tz)::date = v_today),
      'today_off', coalesce((select sh.is_off from staff_shifts sh where sh.staff_id = s.id and sh.weekday = extract(dow from v_today)::int), false)
               or exists (select 1 from staff_leaves l where l.staff_id = s.id and v_today between l.from_date and l.to_date)
    ) order by case s.role when 'manager' then 0 when 'barber' then 1 when 'cashier' then 2 else 3 end, s.full_name), '[]'::jsonb)
    into v_res from st s;
  return jsonb_build_object('from', p_from, 'to', p_to, 'today', v_today, 'rows', v_res);
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_get()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return jsonb_build_object('policy', (select to_jsonb(p) - 'updated_by' from autopilot_policy p where id = 1), 'owner', is_owner(),
    'log', coalesce((select jsonb_agg(to_jsonb(l) order by l.at desc) from (select at, kind, ref, decision, detail from autopilot_log where kind <> 'nudge' order by at desc limit 40) l), '[]'::jsonb),
    'suggestions', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at desc) from (select id, area, kind, title, body, tab, created_at from autopilot_suggestions where status = 'open' order by created_at desc limit 60) s), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_manager_run()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare pol autopilot_policy; v_tz text := my_tz(); v_today date; v_hr int; n int := 0; q int; r record; v_code text;
begin
  select * into pol from autopilot_policy where id = 1;
  if not found or not pol.enabled or not pol.mgr_on then return 0; end if;
  v_today := (now() at time zone v_tz)::date;
  v_hr := extract(hour from (now() at time zone v_tz))::int;

  -- 1) استبدال نقاط العملاء
  if pol.mgr_redeem then
    select pol.mgr_redeem_daily_max - count(*) into q from autopilot_log
     where kind = 'mgr_redeem' and decision = 'approved' and (at at time zone v_tz)::date = v_today;
    for r in select id, customer_id, reward_id from redeem_requests
              where status = 'pending' and created_at < now() - interval '5 minutes'
                and not exists (select 1 from autopilot_log l where l.kind = 'mgr_redeem' and l.decision = 'error' and l.ref = redeem_requests.id::text)
              order by created_at limit greatest(q, 0) loop
      begin
        v_code := p17_core_redeem(r.customer_id, r.reward_id);
        update redeem_requests set status = 'approved', code = v_code, decided_at = now(), decided_by = null where id = r.id and status = 'pending';
        insert into autopilot_log(kind, ref, decision, detail) values ('mgr_redeem', r.id::text, 'approved', jsonb_build_object('customer', r.customer_id, 'reward', r.reward_id, 'code', v_code));
        n := n + 1;
      exception when others then
        insert into autopilot_log(kind, ref, decision, detail) values ('mgr_redeem', r.id::text, 'error', jsonb_build_object('err', sqlerrm));
      end;
    end loop;
  end if;

  -- 2) تحديات الموظفين
  if pol.mgr_ch then
    select pol.mgr_ch_daily_max - count(*) into q from autopilot_log
     where kind = 'mgr_ch' and decision = 'approved' and (at at time zone v_tz)::date = v_today;
    for r in select id, staff_id, title from staff_ch_log where status = 'claimed' and created_at < now() - interval '10 minutes' order by created_at limit greatest(q, 0) loop
      update staff_ch_log set status = 'confirmed', decided_by = null, decided_at = now() where id = r.id and status = 'claimed';
      insert into autopilot_log(kind, ref, decision, detail) values ('mgr_ch', r.id::text, 'approved', jsonb_build_object('staff', r.staff_id, 'title', r.title));
      n := n + 1;
    end loop;
  end if;

  -- 3) استبدال نقاط الموظفين
  if pol.mgr_sredeem then
    select pol.mgr_sredeem_daily_max - count(*) into q from autopilot_log
     where kind = 'mgr_sredeem' and decision = 'approved' and (at at time zone v_tz)::date = v_today;
    for r in select id, staff_id, label, cost from staff_redeems where status = 'pending' and cost <= pol.mgr_sredeem_max_cost and created_at < now() - interval '10 minutes' order by created_at limit greatest(q, 0) loop
      update staff_redeems set status = 'done', resolved_by = null, resolved_at = now() where id = r.id and status = 'pending';
      insert into autopilot_log(kind, ref, decision, detail) values ('mgr_sredeem', r.id::text, 'approved', jsonb_build_object('staff', r.staff_id, 'label', r.label, 'cost', r.cost));
      n := n + 1;
    end loop;
  end if;

  -- 4) فتح يوم العمل
  if pol.mgr_openday and v_hr >= pol.mgr_open_hour
     and not exists (select 1 from business_days where closed_at is null)
     and not exists (select 1 from autopilot_log l where l.kind = 'mgr_openday' and l.ref = v_today::text) then
    begin
      perform set_config('app.autopilot', '1', true);
      perform open_business_day(null);
      perform set_config('app.autopilot', '0', true);
      insert into autopilot_log(kind, ref, decision, detail) values ('mgr_openday', v_today::text, 'approved', jsonb_build_object('day', v_today));
      n := n + 1;
    exception when others then
      perform set_config('app.autopilot', '0', true);
      insert into autopilot_log(kind, ref, decision, detail) values ('mgr_openday', v_today::text, 'escalated', jsonb_build_object('why', left(sqlerrm, 200)));
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('cash', 'open_day_failed', v_today::text, 'السيستم مقدرش يفتح اليوم', left(sqlerrm, 200), 'cash')
        on conflict (kind, ref) do nothing;
      n := n + 1;
    end;
  end if;

  if n > 0 then
    begin
      perform push_send(push_staff_ids(array['owner'], null, null), 'التشغيل الذاتي (دور المدير)', 'نفّذ ' || n || ' قرار. شوف السجل في «التشغيل الذاتي».', 'auto',
                        'ap_mgr_' || to_char(now() at time zone v_tz, 'YYYYMMDDHH24MI'), false);
    exception when others then null;
    end;
  end if;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_nudge()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare n int := 0; r record;
begin
  for r in select 'd' k, d.id, 'خصم ' || d.pct || '% كرسي ' || coalesce(d.chair::text, '-') t from discount_requests d
            where d.status = 'pending' and d.created_at < now() - interval '20 minutes'
              and not exists (select 1 from autopilot_log l where l.kind = 'nudge' and l.ref = 'd' || d.id)
           union all
           select 'a', a.id, a.title from approval_requests a
            where a.status = 'pending' and a.created_at < now() - interval '20 minutes'
              and not exists (select 1 from autopilot_log l where l.kind = 'nudge' and l.ref = 'a' || a.id)
  loop
    insert into autopilot_log(kind, ref, decision) values ('nudge', r.k || r.id, 'sent');
    begin perform push_send(push_staff_ids(array['owner', 'manager'], null, null), 'طلب مستني قرار من 20 دقيقة', r.t, 'apr', 'nudge_' || r.k || r.id, false);
    exception when others then null;
    end;
    n := n + 1;
  end loop;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_save(p_policy jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_owner() then raise exception 'السياسة للمالك بس'; end if;
  update autopilot_policy set
    enabled = coalesce((p_policy->>'enabled')::boolean, enabled),
    disc_auto = coalesce((p_policy->>'disc_auto')::boolean, disc_auto),
    disc_auto_max_pct = coalesce((p_policy->>'disc_auto_max_pct')::numeric, disc_auto_max_pct),
    disc_auto_daily_total = coalesce((p_policy->>'disc_auto_daily_total')::numeric, disc_auto_daily_total),
    void_auto = coalesce((p_policy->>'void_auto')::boolean, void_auto),
    void_auto_minutes = coalesce((p_policy->>'void_auto_minutes')::int, void_auto_minutes),
    void_auto_max_total = coalesce((p_policy->>'void_auto_max_total')::numeric, void_auto_max_total),
    void_auto_daily_max = coalesce((p_policy->>'void_auto_daily_max')::int, void_auto_daily_max),
    book_on = coalesce((p_policy->>'book_on')::boolean, book_on),
    book_late_min = coalesce((p_policy->>'book_late_min')::int, book_late_min),
    members_on = coalesce((p_policy->>'members_on')::boolean, members_on),
    mem_expiry_days = coalesce((p_policy->>'mem_expiry_days')::int, mem_expiry_days),
    reserve_days = coalesce((p_policy->>'reserve_days')::int, reserve_days),
    stock_on = coalesce((p_policy->>'stock_on')::boolean, stock_on),
    cash_on = coalesce((p_policy->>'cash_on')::boolean, cash_on),
    cash_close_hour = coalesce((p_policy->>'cash_close_hour')::int, cash_close_hour),
    cash_diff_limit = coalesce((p_policy->>'cash_diff_limit')::numeric, cash_diff_limit),
    team_on = coalesce((p_policy->>'team_on')::boolean, team_on),
    team_open_hours = coalesce((p_policy->>'team_open_hours')::int, team_open_hours),
    cust_on = coalesce((p_policy->>'cust_on')::boolean, cust_on),
    debt_on = coalesce((p_policy->>'debt_on')::boolean, debt_on),
    debt_days = coalesce((p_policy->>'debt_days')::int, debt_days),
    cafe_on = coalesce((p_policy->>'cafe_on')::boolean, cafe_on),
    sec_on = coalesce((p_policy->>'sec_on')::boolean, sec_on),
    updated_by = auth.uid(), updated_at = now()
   where id = 1;
  insert into autopilot_log(kind, ref, decision, detail) values ('policy', null, 'changed', p_policy);
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_save_mgr(p_policy jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_owner() then raise exception 'السياسة للمالك بس'; end if;
  update autopilot_policy set
    mgr_on = coalesce((p_policy->>'mgr_on')::boolean, mgr_on),
    mgr_redeem = coalesce((p_policy->>'mgr_redeem')::boolean, mgr_redeem),
    mgr_redeem_daily_max = coalesce((p_policy->>'mgr_redeem_daily_max')::int, mgr_redeem_daily_max),
    mgr_ch = coalesce((p_policy->>'mgr_ch')::boolean, mgr_ch),
    mgr_ch_daily_max = coalesce((p_policy->>'mgr_ch_daily_max')::int, mgr_ch_daily_max),
    mgr_sredeem = coalesce((p_policy->>'mgr_sredeem')::boolean, mgr_sredeem),
    mgr_sredeem_max_cost = coalesce((p_policy->>'mgr_sredeem_max_cost')::int, mgr_sredeem_max_cost),
    mgr_sredeem_daily_max = coalesce((p_policy->>'mgr_sredeem_daily_max')::int, mgr_sredeem_daily_max),
    mgr_openday = coalesce((p_policy->>'mgr_openday')::boolean, mgr_openday),
    mgr_open_hour = coalesce((p_policy->>'mgr_open_hour')::int, mgr_open_hour),
    updated_by = auth.uid(), updated_at = now()
   where id = 1;
  insert into autopilot_log(kind, ref, decision, detail) values ('policy', null, 'changed', p_policy);
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_save_plus(p_policy jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_owner() then raise exception 'السياسة للمالك بس'; end if;
  update autopilot_policy set
    tasks_on = coalesce((p_policy->>'tasks_on')::boolean, tasks_on),
    tasks_late_hour = coalesce((p_policy->>'tasks_late_hour')::int, tasks_late_hour),
    tasks_confirm_min = coalesce((p_policy->>'tasks_confirm_min')::int, tasks_confirm_min),
    purch_on = coalesce((p_policy->>'purch_on')::boolean, purch_on),
    purch_cover = coalesce((p_policy->>'purch_cover')::numeric, purch_cover),
    att_on = coalesce((p_policy->>'att_on')::boolean, att_on),
    att_absent_min = coalesce((p_policy->>'att_absent_min')::int, att_absent_min),
    att_late_min = coalesce((p_policy->>'att_late_min')::int, att_late_min),
    prep_on = coalesce((p_policy->>'prep_on')::boolean, prep_on),
    prep_hour = coalesce((p_policy->>'prep_hour')::int, prep_hour),
    rep_on = coalesce((p_policy->>'rep_on')::boolean, rep_on),
    rep_morning_hour = coalesce((p_policy->>'rep_morning_hour')::int, rep_morning_hour),
    rep_evening_hour = coalesce((p_policy->>'rep_evening_hour')::int, rep_evening_hour),
    ret_on = coalesce((p_policy->>'ret_on')::boolean, ret_on),
    ret_days = coalesce((p_policy->>'ret_days')::int, ret_days),
    anom_on = coalesce((p_policy->>'anom_on')::boolean, anom_on),
    anom_disc_n = coalesce((p_policy->>'anom_disc_n')::int, anom_disc_n),
    anom_exp_mult = coalesce((p_policy->>'anom_exp_mult')::numeric, anom_exp_mult),
    anom_exp_min = coalesce((p_policy->>'anom_exp_min')::numeric, anom_exp_min),
    updated_by = auth.uid(), updated_at = now()
   where id = 1;
  insert into autopilot_log(kind, ref, decision, detail) values ('policy', null, 'changed', p_policy);
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_scan()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare pol autopilot_policy; v_tz text := my_tz(); v_today date; v_hr int; n int := 0; k int; r record;
begin
  select * into pol from autopilot_policy where id = 1;
  if not found or not pol.enabled then return 0; end if;
  v_today := (now() at time zone v_tz)::date;
  v_hr := extract(hour from (now() at time zone v_tz))::int;

  if pol.book_on then
    for r in select a.id, coalesce(a.ticket_code, a.id::text) tk, c.name cn, a.starts_at
               from appointments a left join customers c on c.id = a.customer_id
              where a.status = 'upcoming' and a.day = v_today and a.arrived_at is null and a.present_at is null
                and a.starts_at < now() - make_interval(mins => pol.book_late_min)
              order by a.starts_at limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('book', 'late_booking', r.id::text || ':' || v_today, 'حجز متأخر عن ميعاده: ' || coalesce(r.cn, 'عميل') || ' (' || r.tk || ')',
                'الميعاد كان ' || to_char(r.starts_at at time zone v_tz, 'HH24:MI') || ' والعميل لسه ماوصلش. اتصل بيه أو حرّر الميعاد.', 'queue')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  if pol.members_on then
    for r in select m.id, c.name cn, m.plan_name, m.expires_on
               from member_accounts m left join customers c on c.id = m.customer_id
              where m.status = 'active' and m.expires_on between v_today and v_today + pol.mem_expiry_days
              order by m.expires_on limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('members', 'member_expiring', r.id::text || ':' || r.expires_on, 'اشتراك قرّب يخلص: ' || coalesce(r.cn, 'عضو'),
                coalesce(r.plan_name, 'اشتراك') || ' بينتهي ' || r.expires_on || '. كلّمه للتجديد.', 'members')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
    for r in select pr.id, c.name cn, p.name pn, pr.qty, pr.status
               from product_reserves pr left join customers c on c.id = pr.customer_id left join products p on p.id = pr.product_id
              where pr.status in ('pending', 'ready') and pr.created_at < now() - make_interval(days => pol.reserve_days)
              order by pr.created_at limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('members', 'reserve_old', r.id::text || ':' || v_today, 'حجز منتج قديم: ' || coalesce(r.pn, 'منتج') || ' × ' || r.qty,
                coalesce(r.cn, 'عميل') || ' · الحالة ' || case r.status when 'ready' then 'جاهز للاستلام' else 'مستني' end || '. جهّزه أو كلّم العميل أو ألغيه.', 'members')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  if pol.stock_on then
    for r in select m.id, m.name, m.stock, m.min_stock, m.unit from materials m
              where coalesce(m.active, true) and not coalesce(m.archived, false) and m.min_stock > 0 and m.stock <= m.min_stock
              order by m.stock - m.min_stock limit 30 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('stock', 'low_stock', r.id::text || ':' || v_today, 'خامة قاربت تخلص: ' || r.name,
                'الرصيد ' || r.stock || ' ' || coalesce(r.unit, '') || ' والحد الأدنى ' || r.min_stock || '. اطلبها من المورد.', 'materials')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  if pol.cash_on then
    if v_hr >= pol.cash_close_hour and exists (select 1 from invoices i where (i.created_at at time zone v_tz)::date = v_today)
       and not is_day_closed(v_today) then
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('cash', 'day_not_closed', v_today::text, 'اليوم لسه ماتقفلش', 'فيه فواتير النهارده والخزنة مش مقفولة. اعمل قفل اليوم.', 'money')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end if;
    for r in select cc.id, cc.day, cc.diff_cash from cash_closings cc
              where cc.day >= v_today - 2 and abs(coalesce(cc.diff_cash, 0)) > pol.cash_diff_limit loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('cash', 'cash_diff', r.id::text, 'فرق في الدُرج يوم ' || r.day,
                'الفرق ' || r.diff_cash || ' جنيه وده أكبر من الحد (' || pol.cash_diff_limit || '). راجع حركات اليوم.', 'money')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  if pol.team_on then
    for r in select a.id, p.full_name nm, a.check_in from attendance a left join profiles p on p.id = a.staff_id
              where a.check_out is null and a.check_in < now() - make_interval(hours => pol.team_open_hours) order by a.check_in limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('team', 'open_attendance', r.id::text, 'حضور مفتوح من أكتر من ' || pol.team_open_hours || ' ساعة: ' || coalesce(r.nm, 'موظف'),
                'دخل ' || to_char(r.check_in at time zone v_tz, 'DD/MM HH24:MI') || ' ومسجّلش انصراف. صحّح الحضور.', 'att')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
    for r in select l.id, p.full_name nm, l.title from staff_ch_log l left join profiles p on p.id = l.staff_id
              where l.status = 'claimed' and l.created_at < now() - interval '1 day' order by l.created_at limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('team', 'challenge_claim', r.id::text, 'تحدي مستني تأكيد: ' || coalesce(r.nm, 'موظف'), r.title || ' · مستني من أكتر من يوم. أكّده أو ارفضه.', 'chw')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
    for r in select x.id, p.full_name nm, x.label from staff_redeems x left join profiles p on p.id = x.staff_id
              where x.status = 'pending' and x.created_at < now() - interval '1 day' order by x.created_at limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('team', 'staff_redeem', r.id::text, 'طلب استبدال نقاط مستني: ' || coalesce(r.nm, 'موظف'), r.label || ' · مستني من أكتر من يوم.', 'chw')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  if pol.cust_on then
    for r in select q.id, c.name cn from redeem_requests q left join customers c on c.id = q.customer_id
              where q.status = 'pending' and q.created_at < now() - interval '1 day' order by q.created_at limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('cust', 'redeem_pending', r.id::text, 'طلب استبدال نقاط عميل مستني: ' || coalesce(r.cn, 'عميل'), 'مستني من أكتر من يوم. وافق أو ارفض.', 'cust')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
    for r in select pc.id, c.name cn, pc.amount from pay_claims pc left join customers c on c.id = pc.customer_id
              where pc.status = 'pending' and pc.created_at < now() - interval '2 hours' order by pc.created_at limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('cust', 'pay_claim', r.id::text, 'عميل قال إنه دفع: ' || coalesce(r.cn, 'عميل'), 'المبلغ ' || r.amount || ' جنيه ومحدش راجعه. اتأكد من التحويل.', 'cust')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  if pol.debt_on then
    for r in select i.id, i.no, coalesce(i.debtor_name, c.name) dn, i.unpaid from invoices i left join customers c on c.id = i.customer_id
              where i.unpaid > 0 and i.created_at < now() - make_interval(days => pol.debt_days)
                and not exists (select 1 from invoices s where s.settles_invoice = i.id)
              order by i.created_at limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('debt', 'old_debt', r.id::text || ':' || v_today, 'دين قديم: ' || coalesce(r.dn, 'عميل') || ' · ' || r.unpaid || ' جنيه',
                'فاتورة ' || r.no || ' ليها أكتر من ' || pol.debt_days || ' يوم من غير سداد. كلّمه.', 'debt')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  if pol.cafe_on then
    for r in select cp.id, cp.name, cp.stock, cp.min_stock from cafe_products cp
              where cp.active and cp.track_stock and cp.min_stock > 0 and cp.stock <= cp.min_stock order by cp.stock limit 30 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('cafe', 'cafe_low', r.id::text || ':' || v_today, 'منتج كوفي قارب يخلص: ' || r.name, 'الرصيد ' || r.stock || ' والحد الأدنى ' || r.min_stock || '. اشتريه.', 'cafe_prods')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  if pol.sec_on and to_regclass('public.audit_log') is not null then
    for r in select a.id, a.table_name tn, a.actor_name an, a.at, left(coalesce(a.summary, ''), 140) sm from audit_log a
              where a.at > now() - interval '24 hours' and coalesce(a.actor_role, '') <> 'owner'
                and (a.table_name in ('app_settings', 'rule_defs', 'autopilot_policy')
                     or (a.table_name = 'profiles' and a.changed && array['role', 'perms', 'commission_pct', 'salary']::text[]))
              order by a.at desc limit 20 loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('sec', 'sensitive_change', r.id::text,
                case when r.tn = 'profiles' then 'تعديل في صلاحيات أو مرتب أو عمولة' else 'تعديل في الإعدادات أو القواعد' end || ' بواسطة ' || coalesce(r.an, 'مجهول'),
                to_char(r.at at time zone v_tz, 'DD/MM HH24:MI') || ' · ' || r.sm || ' · راجعه في سجل الرقابة.', 'ctl_rules')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  if n > 0 then
    begin
      perform push_send(push_staff_ids(array['owner', 'manager'], null, null), 'التشغيل الذاتي: ' || n || ' اقتراح جديد', 'افتح «التشغيل الذاتي» وشوف الاقتراحات.', 'auto', 'ap_scan_' || to_char(now() at time zone v_tz, 'YYYYMMDDHH24'), false);
    exception when others then null;
    end;
  end if;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_scan_plus()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare pol autopilot_policy; v_tz text := my_tz(); v_today date; v_hr int; v_min int; n int := 0; k int; r record; f jsonb;
        v_open int; v_off int; v_txt text; v_sales numeric; v_cnt int; v_exp numeric; v_done int; v_tot int; v_new int;
begin
  select * into pol from autopilot_policy where id = 1;
  if not found or not pol.enabled then return 0; end if;
  v_today := (now() at time zone v_tz)::date;
  v_hr := extract(hour from (now() at time zone v_tz))::int;
  v_min := v_hr * 60 + extract(minute from (now() at time zone v_tz))::int;
  v_open := coalesce(p11_cfg_num('open_hour', 10), 10)::int;
  v_off := coalesce(p11_cfg_num('weekly_off', -1), -1)::int;

  -- ١) متابعة المهام اليومية
  if pol.tasks_on and p11_cfg_bool('daily_tasks_on', true) then
    if v_hr >= pol.tasks_late_hour then
      for r in select p.id, p.full_name, count(*) tot, count(*) filter (where l.id is null) todo
                 from profiles p
                 join attendance a on a.staff_id = p.id and (a.check_in at time zone v_tz)::date = v_today
                 join staff_ch_defs d on p_sw_task_ok(d, p.id, p.role::text, v_today)
                 left join staff_ch_log l on l.def_id = d.id and l.staff_id = p.id and l.day = v_today
                group by p.id, p.full_name
               having count(*) filter (where l.id is null) > 0 loop
        insert into autopilot_suggestions(area, kind, ref, title, body, tab)
          values ('tasks', 'tasks_late', r.id::text || ':' || v_today, 'مهام ناقصة: ' || coalesce(r.full_name, 'موظف'),
                  'لسه ماسجّلش ' || r.todo || ' من ' || r.tot || ' مهمة النهارده (بعد الساعة ' || pol.tasks_late_hour || ':00).', 'tkm')
          on conflict (kind, ref) do nothing;
        get diagnostics k = row_count; n := n + k;
      end loop;
    end if;
    if not (pol.mgr_on and pol.mgr_ch) then
      for r in select l.staff_id, p.full_name, count(*) c from staff_ch_log l left join profiles p on p.id = l.staff_id
                where l.status = 'claimed' and l.day = v_today and l.created_at < now() - make_interval(mins => pol.tasks_confirm_min)
                group by l.staff_id, p.full_name loop
        insert into autopilot_suggestions(area, kind, ref, title, body, tab)
          values ('tasks', 'tasks_unconfirmed', r.staff_id::text || ':' || v_today, 'مهام مستنية تأكيدك: ' || coalesce(r.full_name, 'موظف'),
                  r.c || ' مهمة اتسجّلت من أكتر من ' || pol.tasks_confirm_min || ' دقيقة ولسه محدش أكّدها.', 'swh')
          on conflict (kind, ref) do nothing;
        get diagnostics k = row_count; n := n + k;
      end loop;
    end if;
  end if;

  -- ٢) أوامر شراء جاهزة للخامات اللي وصلت للحد الأدنى، متجمّعة على آخر مورد اشترينا منه
  if pol.purch_on then
    for r in
      with m as (
        select mt.id, mt.name, mt.unit, mt.stock, mt.min_stock,
               greatest(ceil(mt.min_stock * pol.purch_cover - mt.stock), 1) need,
               (select pu.supplier_id from purchase_items pi join purchases pu on pu.id = pi.purchase_id
                 where pi.material_id = mt.id and pu.supplier_id is not null order by pu.bought_on desc, pu.id desc limit 1) sup
          from materials mt
         where coalesce(mt.active, true) and not coalesce(mt.archived, false) and mt.min_stock > 0 and mt.stock <= mt.min_stock)
      select coalesce(s.id, 0) sid, coalesce(s.name, 'مورد غير محدد') sname, s.phone, count(*) c,
             string_agg(m.name || ' × ' || m.need || ' ' || coalesce(m.unit, '') || ' (الرصيد ' || m.stock || ')', E'\n' order by m.name) lines
        from m left join suppliers s on s.id = m.sup
       group by s.id, s.name, s.phone loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('purchase', 'purchase_order', r.sid || ':' || v_today, 'أمر شراء جاهز من ' || r.sname || ' (' || r.c || ' صنف)',
                r.lines || coalesce(E'\nتليفون المورد: ' || r.phone, '') || E'\nراجع الكميات وسجّل الشراء من «المشتريات».', 'fin')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  -- ٣) غياب وتأخير الموظفين (تنبيه بس: الخصم أو تسجيل الغياب بقرارك)
  if pol.att_on then
    v_new := 0;
    if v_min >= v_open * 60 + pol.att_absent_min and extract(dow from v_today)::int <> v_off then
      for r in select p.id, p.full_name from profiles p
                where p.role::text in ('barber', 'assistant', 'cashier')
                  and exists (select 1 from attendance a where a.staff_id = p.id and a.check_in > now() - interval '14 days' and (a.check_in at time zone v_tz)::date < v_today)
                  and not exists (select 1 from attendance a where a.staff_id = p.id and (a.check_in at time zone v_tz)::date = v_today)
                  and not exists (select 1 from staff_leaves sl where sl.staff_id = p.id and v_today between sl.from_date and sl.to_date) loop
        insert into autopilot_suggestions(area, kind, ref, title, body, tab)
          values ('attend', 'staff_absent', r.id::text || ':' || v_today, 'ماسجّلش حضور: ' || coalesce(r.full_name, 'موظف'),
                  'عدّى ' || pol.att_absent_min || ' دقيقة على فتح الصالون (' || v_open || ':00). لو غايب سجّله «غياب» من الحضور، ولو في إجازة سجّلها.', 'att')
          on conflict (kind, ref) do nothing;
        get diagnostics k = row_count; n := n + k; v_new := v_new + k;
      end loop;
    end if;
    for r in select a.id, p.full_name, a.late_min from attendance a join profiles p on p.id = a.staff_id
              where (a.check_in at time zone v_tz)::date = v_today and coalesce(a.late_min, 0) >= pol.att_late_min loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('attend', 'staff_late', r.id::text, 'اتأخر: ' || coalesce(r.full_name, 'موظف'), 'حضر متأخر ' || r.late_min || ' دقيقة النهارده.', 'att')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k; v_new := v_new + k;
    end loop;
    if v_new > 0 then
      begin perform push_send(push_staff_ids(array['owner', 'manager'], null, null), 'حضور الموظفين', 'فيه ' || v_new || ' تنبيه غياب أو تأخير. شوف «التشغيل الذاتي».',
                              'ap_att_' || to_char(now() at time zone v_tz, 'YYYYMMDDHH24'), false);
      exception when others then null; end;
    end if;
  end if;

  -- ٤) تحضير قفل اليوم: المتوقع في الدرج وكل اللي لسه معلّق، وإنت تدخل الجرد الفعلي بس
  if pol.prep_on and v_hr >= pol.prep_hour and not exists (select 1 from cash_closings c where c.day = v_today) then
    begin
      f := day_figures(v_today);
      select count(*) into v_cnt from invoices i where (i.created_at at time zone v_tz)::date = v_today and coalesce(i.unpaid, false);
      select count(*) into v_tot from appointments ap where ap.day = v_today and ap.status in ('upcoming', 'checked_in', 'in_service');
      v_txt := 'المتوقع في الدرج (كاش): ' || round(expected_cash_of(f, (f->>'opening')::numeric)) || ' ج'
        || E'\nرصيد أول اليوم: ' || round((f->>'opening')::numeric) || ' · مبيعات كاش: ' || round((f->>'cash_sales')::numeric)
        || ' · كارت: ' || round(coalesce((f->>'card_sales')::numeric, 0)) || ' · محفظة: ' || round(coalesce((f->>'wallet_sales')::numeric, 0))
        || E'\nمصروفات من الدرج: ' || round((f->>'exp_cash')::numeric) || ' · مشتريات كاش: ' || round((f->>'pur_cash')::numeric)
        || E'\nفواتير آجلة النهارده: ' || v_cnt || ' · تذاكر لسه مفتوحة: ' || v_tot
        || E'\nعدّ الدرج واكتب الجرد وقفّل اليوم.';
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('close', 'close_prep', v_today::text, 'جاهز لقفل اليوم', v_txt, 'cash')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    exception when others then null;
    end;
  end if;

  -- ٥) تقرير الصبح والمساء
  if pol.rep_on then
    if v_hr >= pol.rep_morning_hour and v_hr < pol.rep_evening_hour and not exists (select 1 from autopilot_reports where day = v_today and kind = 'morning') then
      select coalesce(sum(i.total) filter (where not coalesce(i.unpaid, false)), 0), count(*) into v_sales, v_cnt from invoices i where (i.created_at at time zone v_tz)::date = v_today - 1;
      select coalesce(sum(e.amount), 0) into v_exp from expenses e where e.spent_on = v_today - 1 and not coalesce(e.prev_day, false);
      select count(*) into v_tot from appointments ap where ap.day = v_today and ap.status in ('upcoming', 'checked_in', 'in_service', 'done');
      select count(*) into v_done from materials mt where coalesce(mt.active, true) and not coalesce(mt.archived, false) and mt.min_stock > 0 and mt.stock <= mt.min_stock;
      v_txt := 'امبارح: مبيعات ' || round(v_sales) || ' ج من ' || v_cnt || ' فاتورة · مصروفات ' || round(v_exp) || ' ج · الصافي ' || round(v_sales - v_exp) || ' ج'
        || E'\nالنهارده: ' || v_tot || ' حجز'
        || E'\nخامات على الحد الأدنى: ' || v_done
        || E'\nاقتراحات مفتوحة محتاجة قرارك: ' || (select count(*) from autopilot_suggestions where status = 'open');
      insert into autopilot_reports(day, kind, body) values (v_today, 'morning', v_txt) on conflict do nothing;
      get diagnostics k = row_count;
      if k > 0 then
        insert into autopilot_suggestions(area, kind, ref, title, body, tab) values ('report', 'daily_report', 'morning:' || v_today, 'تقرير الصبح', v_txt, 'day') on conflict (kind, ref) do nothing;
        begin perform push_send(push_staff_ids(array['owner'], null, null), 'تقرير الصبح', left(v_txt, 140), 'ap_rep_m_' || v_today, false); exception when others then null; end;
        n := n + 1;
      end if;
    end if;
    if v_hr >= pol.rep_evening_hour and not exists (select 1 from autopilot_reports where day = v_today and kind = 'evening') then
      select coalesce(sum(i.total) filter (where not coalesce(i.unpaid, false)), 0), count(*) into v_sales, v_cnt from invoices i where (i.created_at at time zone v_tz)::date = v_today;
      select coalesce(sum(e.amount), 0) into v_exp from expenses e where e.spent_on = v_today and not coalesce(e.prev_day, false);
      select count(*) filter (where l.status in ('confirmed', 'spun')), count(*) into v_done, v_tot from staff_ch_log l where l.day = v_today;
      v_txt := 'النهارده: مبيعات ' || round(v_sales) || ' ج من ' || v_cnt || ' فاتورة · مصروفات ' || round(v_exp) || ' ج · الصافي ' || round(v_sales - v_exp) || ' ج'
        || E'\nالحضور: ' || (select count(distinct a.staff_id) from attendance a where (a.check_in at time zone v_tz)::date = v_today) || ' موظف'
        || ' · غياب متنبَّه له: ' || (select count(*) from autopilot_suggestions where kind = 'staff_absent' and ref like '%:' || v_today)
        || E'\nالمهام: ' || v_done || ' اتأكّدت من ' || v_tot || ' اتسجّلت'
        || E'\nالقفل: ' || case when exists (select 1 from cash_closings c where c.day = v_today) then 'اتقفل ✓' else 'لسه ماتقفلش' end;
      insert into autopilot_reports(day, kind, body) values (v_today, 'evening', v_txt) on conflict do nothing;
      get diagnostics k = row_count;
      if k > 0 then
        insert into autopilot_suggestions(area, kind, ref, title, body, tab) values ('report', 'daily_report', 'evening:' || v_today, 'تقرير المساء', v_txt, 'day') on conflict (kind, ref) do nothing;
        begin perform push_send(push_staff_ids(array['owner'], null, null), 'تقرير المساء', left(v_txt, 140), 'ap_rep_e_' || v_today, false); exception when others then null; end;
        n := n + 1;
      end if;
    end if;
  end if;

  -- ٦) تذكير بالعملاء اللي اختفوا (مرة في الأسبوع، أحدث ١٠)
  if pol.ret_on then
    select count(*), string_agg(x.line, E'\n' order by x.last_v desc) into v_cnt, v_txt from (
      select c.name || coalesce(' · ' || c.phone, '') || ' · آخر زيارة ' || to_char(max(i.created_at) at time zone v_tz, 'YYYY-MM-DD') line, max(i.created_at) last_v
        from customers c join invoices i on i.customer_id = c.id
       group by c.id, c.name, c.phone
      having count(*) >= 2 and max(i.created_at) < now() - make_interval(days => pol.ret_days) and max(i.created_at) >= now() - make_interval(days => pol.ret_days * 4)
       order by max(i.created_at) desc limit 10) x;
    if v_cnt > 0 then
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('retain', 'customers_away', to_char(v_today, 'IYYY-IW'), 'عملاء ماجوش من ' || pol.ret_days || ' يوم', v_txt || E'\nكلّمهم أو ابعتلهم عرض.', 'ret')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end if;
  end if;

  -- ٧) كشف الحاجات الغريبة
  if pol.anom_on then
    for r in select i.cashier_id, p.full_name, count(*) c, sum(i.discount) tot from invoices i left join profiles p on p.id = i.cashier_id
              where (i.created_at at time zone v_tz)::date = v_today and coalesce(i.discount, 0) > 0 and i.cashier_id is not null
              group by i.cashier_id, p.full_name having count(*) >= pol.anom_disc_n loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('anomaly', 'many_discounts', r.cashier_id::text || ':' || v_today, 'خصومات كتير: ' || coalesce(r.full_name, 'موظف'),
                r.c || ' فاتورة بخصم النهارده بإجمالي ' || round(r.tot) || ' ج. راجعها.', 'inv')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
    for r in select e.id, e.category, e.amount, e.note,
                    (select avg(x.amount) from expenses x where x.category = e.category and x.id <> e.id and x.spent_on >= v_today - 60 and x.spent_on < v_today) av,
                    (select count(*) from expenses x where x.category = e.category and x.id <> e.id and x.spent_on >= v_today - 60 and x.spent_on < v_today) cn
               from expenses e where e.spent_on = v_today and e.purchase_id is null and e.amount >= pol.anom_exp_min loop
      if r.cn >= 3 and r.amount >= pol.anom_exp_mult * r.av then
        insert into autopilot_suggestions(area, kind, ref, title, body, tab)
          values ('anomaly', 'big_expense', r.id::text, 'مصروف أكبر من العادة: ' || r.category,
                  round(r.amount) || ' ج وده ' || round(r.amount / nullif(r.av, 0), 1) || ' ضعف متوسط البند (' || round(r.av) || ' ج).' || coalesce(' ملاحظة: ' || nullif(r.note, ''), ''), 'rep')
          on conflict (kind, ref) do nothing;
        get diagnostics k = row_count; n := n + k;
      end if;
    end loop;
  end if;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_suggestion_decide(p_id bigint, p_done boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  update autopilot_suggestions set status = case when p_done then 'done' else 'dismissed' end, decided_by = auth.uid(), decided_at = now()
   where id = p_id and status = 'open';
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_try_discount(p_id bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare pol autopilot_policy; r discount_requests; v_used numeric; v_amt numeric; v_tz text := my_tz();
begin
  select * into pol from autopilot_policy where id = 1;
  if not pol.enabled or not pol.disc_auto then return false; end if;
  select * into r from discount_requests where id = p_id for update;
  if not found or r.status <> 'pending' then return false; end if;
  v_amt := round(coalesce(r.subtotal, 0) * r.pct / 100, 2);
  select coalesce(sum(round(coalesce(subtotal, 0) * pct / 100, 2)), 0) into v_used from discount_requests d
   where d.status in ('approved', 'used') and d.decided_by is null and (d.decided_at at time zone v_tz)::date = (now() at time zone v_tz)::date;
  if r.pct > pol.disc_auto_max_pct or v_used + v_amt > pol.disc_auto_daily_total then
    insert into autopilot_log(kind, ref, decision, detail) values ('discount', p_id::text, 'escalated',
      jsonb_build_object('pct', r.pct, 'amount', v_amt, 'used_today', v_used, 'why', case when r.pct > pol.disc_auto_max_pct then 'النسبة فوق حد السياسة' else 'السقف اليومي للخصومات التلقائية' end));
    return false;
  end if;
  update discount_requests set status = 'approved', decided_by = null, decided_at = now() where id = p_id;
  insert into autopilot_log(kind, ref, decision, detail) values ('discount', p_id::text, 'approved', jsonb_build_object('pct', r.pct, 'amount', v_amt, 'chair', r.chair, 'reason', r.reason));
  begin
    perform push_send(push_staff_ids(array['owner'], null, null), 'خصم اتوافق عليه تلقائي', r.pct || '% (' || v_amt || ' ج) كرسي ' || coalesce(r.chair::text, '-'), 'auto', 'auto_d' || p_id, false);
  exception when others then null;
  end;
  return true;
end $function$
;

CREATE OR REPLACE FUNCTION public.autopilot_try_void(p_id bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare pol autopilot_policy; a approval_requests; i invoices; v_n int; v_res jsonb; v_tz text := my_tz();
begin
  select * into pol from autopilot_policy where id = 1;
  if not pol.enabled or not pol.void_auto then return false; end if;
  select * into a from approval_requests where id = p_id for update;
  if not found or a.status <> 'pending' or a.kind <> 'void_invoice' then return false; end if;
  select * into i from invoices where id::text = a.ref;
  if not found then return false; end if;
  select count(*) into v_n from approval_requests x
   where x.kind = 'void_invoice' and x.status = 'approved' and x.decided_by is null and (x.decided_at at time zone v_tz)::date = (now() at time zone v_tz)::date;
  if i.cashier_id is distinct from a.requested_by or i.created_at < now() - make_interval(mins => pol.void_auto_minutes)
     or i.total > pol.void_auto_max_total or v_n >= pol.void_auto_daily_max
     or exists (select 1 from cash_closings c where c.day = (i.created_at at time zone v_tz)::date) then
    insert into autopilot_log(kind, ref, decision, detail) values ('void', p_id::text, 'escalated',
      jsonb_build_object('invoice_no', i.no, 'total', i.total, 'why', case
        when i.cashier_id is distinct from a.requested_by then 'الفاتورة مش بتاعة طالب الإلغاء'
        when i.created_at < now() - make_interval(mins => pol.void_auto_minutes) then 'الفاتورة أقدم من حد السياسة'
        when i.total > pol.void_auto_max_total then 'قيمة الفاتورة فوق الحد'
        when v_n >= pol.void_auto_daily_max then 'وصلنا للحد اليومي للإلغاء التلقائي'
        else 'يوم الفاتورة مقفول' end));
    return false;
  end if;
  perform set_config('app.autopilot', '1', true);
  v_res := admin_void_invoice(a.ref, false);
  perform set_config('app.autopilot', '', true);
  if coalesce((v_res->>'deleted')::boolean, false) is not true then return false; end if;
  update approval_requests set status = 'approved', decided_by = null, decided_at = now(), decision_note = 'تلقائي حسب السياسة', result = v_res where id = p_id;
  insert into autopilot_log(kind, ref, decision, detail) values ('void', p_id::text, 'approved', jsonb_build_object('invoice_no', i.no, 'total', i.total, 'reason', a.reason, 'by', a.requested_by));
  begin
    perform push_send(push_staff_ids(array['owner'], null, null), 'فاتورة اتلغت تلقائي', a.title || ' — ' || a.reason, 'auto', 'auto_v' || p_id, false);
    perform push_send(array[a.requested_by], 'اتلغت الفاتورة ✓', a.title, 'apr', 'apr_' || p_id, false);
  exception when others then null;
  end;
  return true;
end $function$
;

CREATE OR REPLACE FUNCTION public.available_barbers(p_day date, p_period text)
 RETURNS TABLE(id uuid, full_name text, waiting bigint, est_min bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select b.barber_id, p.full_name,
    (select count(*) from appointments a where a.barber_id = b.barber_id and a.day = p_day and a.status in ('upcoming','checked_in','in_service')),
    coalesce((select sum(sv.duration_min) from appointments a join appointment_services x on x.appointment_id = a.id join services sv on sv.id = x.service_id
      where a.barber_id = b.barber_id and a.day = p_day and a.status in ('upcoming','checked_in','in_service')), 0)
  from barber_hours(p_day) b join profiles p on p.id = b.barber_id
       left join barber_spill(p_day) sp on sp.barber_id = b.barber_id, period_range(p_period) r
  where p19_present(b.barber_id, p_day) and ((not b.is_off and b.start_time < r.e and b.end_time > r.s)
     or (sp.spill_end is not null and sp.spill_end > r.s and '00:00'::time < r.e))
  order by 4 $function$
;

CREATE OR REPLACE FUNCTION public.barber_arrival_json(j jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case
    when j is null then null
    when (j->>'day')::date = biz_today()
         and (j->>'status') in ('upcoming','checked_in')
         and nullif(j->>'barber_id','') is not null
      then j || jsonb_build_object('barber_arrived', barber_arrived((j->>'barber_id')::uuid))
    else j || jsonb_build_object('barber_arrived', null::boolean)
  end;
$function$
;

CREATE OR REPLACE FUNCTION public.barber_arrived(p_barber uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from attendance a
     where a.staff_id = p_barber
       and a.check_out is null
       and a.check_in > now() - interval '20 hours'
  );
$function$
;

CREATE OR REPLACE FUNCTION public.barber_challenges()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_hours int := p_ref_cfg('challenge_expire_hours',6)::int;
begin
  if not exists (select 1 from profiles where id = auth.uid() and role::text = 'barber') then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'customer', c.name, 'title', s.title, 'rarity', s.rarity, 'points', s.points) order by s.accepted_at)
    from challenge_spins s join customers c on c.id = s.customer_id
   where s.status = 'accepted' and s.accepted_at > now() - make_interval(hours => v_hours)
     and exists (select 1 from appointments a where a.customer_id = s.customer_id and p_challenge_can(a.id))), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.barber_hints()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c customers; v_usual jsonb; v_top jsonb;
begin
  select * into c from customers where user_id = auth.uid() limit 1;
  if not found then raise exception 'غير مصرح'; end if;
  select jsonb_build_object('id', p.id, 'name', p.full_name, 'visits', x.n) into v_usual
    from (select barber_id, count(*) n from appointments where customer_id = c.id and status::text = 'done' and barber_id is not null group by 1 having count(*) >= 2 order by 2 desc limit 1) x
    join profiles p on p.id = x.barber_id where p.role::text = 'barber';
  select jsonb_build_object('id', p.id, 'name', p.full_name, 'rating', x.r, 'n', x.n) into v_top
    from (select barber_id, round(avg(rating), 2) r, count(*) n from reviews where barber_id is not null group by 1 having count(*) >= 3 order by 2 desc, 3 desc limit 1) x
    join profiles p on p.id = x.barber_id where p.role::text = 'barber';
  return jsonb_build_object('usual', v_usual, 'top', v_top);
end $function$
;

CREATE OR REPLACE FUNCTION public.barber_hours(p_day date)
 RETURNS TABLE(barber_id uuid, is_off boolean, start_time time without time zone, end_time time without time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select p.id,
    coalesce(s.is_off, false) or exists (select 1 from staff_leaves l where l.staff_id = p.id and p_day between l.from_date and l.to_date),
    coalesce(s.start_time, '00:00'::time),
    case when s.end_time is not null and s.end_time <= s.start_time then '23:59:59.999'::time
         else coalesce(s.end_time, '23:59'::time) end
  from profiles p left join staff_shifts s on s.staff_id = p.id and s.weekday = extract(dow from p_day)::int
  where p.role = 'barber' $function$
;

CREATE OR REPLACE FUNCTION public.barber_leaderboard(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := p11_tz(); w jsonb; v_amt boolean; v_to date; res jsonb;
begin
  if not p11_is_staff() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'نطاق التاريخ غير صحيح'; end if;
  v_to := least(p_to, (now() at time zone tz)::date);
  w := coalesce(p11_cfg('leaderboard_weights'), '{"sales":40,"services":20,"rating":20,"attendance":20}'::jsonb);
  v_amt := p11_is_manager() or p11_cfg_bool('leaderboard_show_amounts_to_barbers', false);

  res := (
    with b as (select id, full_name from profiles where role::text = 'barber'),
    inv as (select i.barber_id, count(*) cuts, coalesce(sum(i.total), 0) sales, count(distinct i.customer_id) customers
              from invoices i
             where i.barber_id is not null and (i.created_at at time zone tz)::date between p_from and p_to
             group by 1),
    rv as (select r.barber_id, avg(r.rating)::numeric avg_r, count(*) n
             from reviews r
            where r.barber_id is not null and (r.created_at at time zone tz)::date between p_from and p_to
            group by 1),
    expd as (select b.id staff_id, count(*) n
               from b, generate_series(p_from::timestamp, v_to::timestamp, interval '1 day') g(d)
              where not exists (select 1 from staff_shifts s where s.staff_id = b.id
                                   and s.weekday = extract(dow from g.d)::int and s.is_off)
                and not exists (select 1 from staff_leaves l where l.staff_id = b.id and g.d::date between l.from_date and l.to_date)
                and not (extract(dow from g.d)::int = p11_cfg_num('weekly_off', -1)::int
                         and not exists (select 1 from staff_shifts s where s.staff_id = b.id and s.weekday = extract(dow from g.d)::int))
              group by 1),
    att as (select t.staff_id, (t.check_in at time zone tz)::date d, bool_and(t.late_min = 0) ontime
              from attendance t
             where (t.check_in at time zone tz)::date between p_from and v_to
             group by 1, 2),
    attg as (select staff_id, count(*) days_att, count(*) filter (where ontime) days_ontime from att group by 1),
    calc as (
      select b.id, b.full_name,
             coalesce(inv.cuts, 0) cuts, coalesce(inv.sales, 0) sales, coalesce(inv.customers, 0) customers,
             rv.avg_r, coalesce(rv.n, 0) rn,
             coalesce(expd.n, 0) exp_days, coalesce(attg.days_att, 0) days_att,
             case when coalesce(expd.n, 0) > 0 then least(1, coalesce(attg.days_att, 0)::numeric / expd.n) end att_rate,
             case when coalesce(attg.days_att, 0) > 0 then attg.days_ontime::numeric / attg.days_att end punct
        from b left join inv on inv.barber_id = b.id left join rv on rv.barber_id = b.id
               left join expd on expd.staff_id = b.id left join attg on attg.staff_id = b.id),
    mx as (select max(sales) ms, max(cuts) mc from calc),
    sc as (
      select c.*,
             round(100 * (
               coalesce((w->>'sales')::numeric, 0)      * case when mx.ms > 0 then c.sales / mx.ms else 0 end
             + coalesce((w->>'services')::numeric, 0)   * case when mx.mc > 0 then c.cuts::numeric / mx.mc else 0 end
             + coalesce((w->>'rating')::numeric, 0)     * coalesce(c.avg_r / 5, 0)
             + coalesce((w->>'attendance')::numeric, 0) * ((coalesce(c.att_rate, 0) + coalesce(c.punct, 0)) / 2)
             ) / nullif(coalesce((w->>'sales')::numeric, 0) + coalesce((w->>'services')::numeric, 0)
                      + coalesce((w->>'rating')::numeric, 0) + coalesce((w->>'attendance')::numeric, 0), 0), 1) score
        from calc c cross join mx),
    rk as (select sc.*, rank() over (order by score desc nulls last) rnk from sc)
    select jsonb_build_object(
      'from', p_from, 'to', p_to, 'weights', w, 'show_amounts', v_amt,
      'explain', jsonb_build_array(
        'المبيعات: إجمالي فواتير الحلاق مقارنة بأعلى حلاق',
        'الخدمات: عدد الفواتير المكتملة مقارنة بأعلى حلاق',
        'التقييم: متوسط تقييمات العملاء من 5',
        'الحضور: متوسط (نسبة أيام الحضور من أيام الشغل المتوقعة) و(نسبة الأيام بدون تأخير)',
        'الدرجة = مجموع (الوزن × المؤشر) ÷ مجموع الأوزان × 100'),
      'rows', coalesce(jsonb_agg(jsonb_build_object(
        'rank', rnk, 'barber_id', id, 'name', full_name, 'score', score,
        'cuts', cuts, 'customers', customers,
        'sales', case when v_amt or id = auth.uid() then sales end,
        'avg_rating', round(avg_r, 2), 'reviews', rn,
        'attendance_days', days_att, 'expected_days', exp_days,
        'attendance_rate', round(att_rate * 100), 'punctuality', round(punct * 100))
        order by rnk, full_name), '[]'::jsonb))
    from rk);
  return res;
end $function$
;

CREATE OR REPLACE FUNCTION public.barber_letter(p_barber uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v text; l text;
begin
  select queue_letter into v from profiles where id = p_barber;
  if v is not null then return v; end if;
  perform pg_advisory_xact_lock(hashtextextended('p15letters', 0));
  select queue_letter into v from profiles where id = p_barber;
  if v is not null then return v; end if;
  select x into l from unnest(string_to_array('A B C D E F G H I J K L M N O P Q R S T U V W X Y Z', ' ')) x
   where not exists (select 1 from profiles p where p.queue_letter = x) order by x limit 1;
  if l is null then raise exception 'مفيش حروف متاحة لطوابير الحلاقين'; end if;
  update profiles set queue_letter = l where id = p_barber;
  return l;
end $function$
;

CREATE OR REPLACE FUNCTION public.barber_sale_execute(r approval_requests)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare a appointments; v_items jsonb; v_inv bigint;
begin
  select * into a from appointments where id=r.ref::bigint for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if exists(select 1 from invoices where appointment_id=a.id) then raise exception 'التذكرة دي اتحاسبت بالفعل من الكاشير'; end if;
  select jsonb_agg(jsonb_build_object('type','service','id',s.service_id,'qty',1)) into v_items from appointment_services s where s.appointment_id=a.id;
  if v_items is null then raise exception 'مفيش خدمات على التذكرة'; end if;
  v_inv:=pos_checkout(null,a.barber_id,v_items,0,0,r.payload->>'method',a.id,null,null)::bigint;
  return jsonb_build_object('invoice',v_inv,'total',(select total from invoices where id=v_inv));
end $function$
;

CREATE OR REPLACE FUNCTION public.barber_sale_submit(p_appt bigint, p_method text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare a appointments; me profiles; v_total numeric; v_svc text; v_cust text; v_id bigint; v_title text;
begin
  select * into me from profiles where id=auth.uid();
  if not found or me.role::text<>'barber' then raise exception 'للصنايعية بس'; end if;
  if not p11_cfg_bool('barber_self_sale',true) then raise exception 'تسجيل الصنايعي للدفع متوقف'; end if;
  if p_method not in ('cash','card') then raise exception 'اختار كاش أو كارت'; end if;
  if p_method='card' and not p11_cfg_bool('pay_card_enabled',true) then raise exception 'الدفع بالكارت متوقف'; end if;
  select * into a from appointments where id=p_appt for update;
  if not found or a.barber_id is distinct from auth.uid() then raise exception 'التذكرة دي مش بتاعتك'; end if;
  if a.status::text<>'done' then raise exception 'اضغط «خلّصت» الأول'; end if;
  if exists(select 1 from invoices where appointment_id=p_appt) then raise exception 'التذكرة دي اتحاسبت بالفعل'; end if;
  if not exists(select 1 from appointment_services where appointment_id=p_appt) then raise exception 'مفيش خدمات على التذكرة'; end if;
  v_total:=bs_total(p_appt);
  select coalesce(string_agg(sv.name,' + '),'') into v_svc from appointment_services s join services sv on sv.id=s.service_id where s.appointment_id=p_appt;
  select name into v_cust from customers where id=a.customer_id;
  v_title:='تسجيل شغل — '||me.full_name||' · '||coalesce(v_cust,'عميل')||' · '||v_svc||' · '||v_total||' ج ('||case p_method when 'cash' then 'كاش' else 'كارت' end||')';
  begin
    insert into approval_requests(kind,ref,title,reason,requested_by,payload)
    values('barber_sale',p_appt::text,left(v_title,160),'الكاشير مش موجود — الصنايعي بيسجّل شغله',auth.uid(),
           jsonb_build_object('method',p_method,'total',v_total,'appointment',p_appt)) returning id into v_id;
  exception when unique_violation then raise exception 'فيه طلب مستني موافقة للتذكرة دي';
  end;
  begin perform push_send(push_staff_ids(array['owner'],null,null),'طلب تسجيل شغل جديد',left(v_title,160),'apr','apr_'||v_id,false);
  exception when others then null; end;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.barber_spill(p_day date)
 RETURNS TABLE(barber_id uuid, spill_end time without time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select s.staff_id, s.end_time
  from staff_shifts s
  where s.weekday = extract(dow from (p_day - 1))::int
    and not s.is_off and s.end_time <= s.start_time and s.end_time > '00:00'::time
    and not exists (select 1 from staff_leaves l where l.staff_id = s.staff_id and (p_day - 1) between l.from_date and l.to_date) $function$
;

CREATE OR REPLACE FUNCTION public.barber_unpaid_tickets()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null or not exists(select 1 from profiles where id=auth.uid() and role::text='barber') then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(x order by (x->>'finished_at') desc) from (
    select jsonb_build_object('id',a.id,'code',coalesce(a.ticket_code,'#'||a.ticket_no),'customer',c.name,
      'services',coalesce((select string_agg(sv.name,' + ') from appointment_services s join services sv on sv.id=s.service_id where s.appointment_id=a.id),''),
      'total',bs_total(a.id),'finished_at',a.finished_at,
      'req',(select r.status from approval_requests r where r.kind='barber_sale' and r.ref=a.id::text order by r.id desc limit 1)) x
    from appointments a left join customers c on c.id=a.customer_id
    where a.barber_id=auth.uid() and a.status::text='done' and a.day>=biz_today()-1
      and not exists(select 1 from invoices i where i.appointment_id=a.id)) t),'[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.barber_walk_in(p_name text, p_phone text, p_services bigint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_me uuid := auth.uid(); v_c bigint; v_ph text := regexp_replace(coalesce(p_phone,''),'\D','','g');
        v_n text := nullif(btrim(coalesce(p_name,'')),''); r jsonb;
begin
  if v_me is null or not exists(select 1 from profiles where id=v_me and role::text='barber') then raise exception 'للصنايعية بس'; end if;
  if not p11_cfg_bool('barber_can_register',true) then raise exception 'تسجيل الصنايعي للزبائن متوقف'; end if;
  if v_n is null or char_length(v_n)<2 or char_length(v_n)>60 then raise exception 'اكتب اسم الزبون (من حرفين لـ 60 حرف)'; end if;
  if coalesce(array_length(p_services,1),0)=0 then raise exception 'اختار الخدمة'; end if;
  if v_ph<>'' then
    if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح (11 رقم ويبدأ بـ 01)'; end if;
    perform pg_advisory_xact_lock(hashtextextended('p14ph:'||v_ph,0));
    select c.id into v_c from customers c where (c.phone=v_ph or c.id=public.phone_alias_customer(v_ph));
    if v_c is null then
      insert into customers(name,phone) values (v_n,v_ph) on conflict (phone) where phone is not null do nothing;
      select c.id into v_c from customers c where (c.phone=v_ph or c.id=public.phone_alias_customer(v_ph));
    end if;
  end if;
  if v_c is null then insert into customers(name) values (v_n) returning id into v_c; end if;
  r := p14_make_ticket(v_c, v_me, biz_today(), current_period(), p_services, 'checked_in'::appt_status, 'walk_in');
  return jsonb_build_object('ok',true,'existing',coalesce((r->>'existing')::boolean,false),'id',(r->>'id')::bigint,
                            'no',r->>'no','code',r->>'code');
end $function$
;

CREATE OR REPLACE FUNCTION public.barbers_arrival(p_day date)
 RETURNS TABLE(barber_id uuid, arrived boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select b.barber_id,
         case when p_day = biz_today() then barber_arrived(b.barber_id) else null end
    from barber_hours(p_day) b
   where not b.is_off;
$function$
;

CREATE OR REPLACE FUNCTION public.barbers_on_leave(p_day date)
 RETURNS TABLE(id uuid, full_name text, kind text, back_on date)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select p.id, p.full_name,
         case when exists (select 1 from staff_leaves l where l.staff_id = p.id and p_day between l.from_date and l.to_date) then 'leave' else 'off' end,
         (select max(l.to_date) + 1 from staff_leaves l where l.staff_id = p.id and p_day between l.from_date and l.to_date)
    from barber_hours(p_day) b join profiles p on p.id = b.barber_id
   where b.is_off
   order by p.full_name
$function$
;

CREATE OR REPLACE FUNCTION public.biz_natural_day()
 RETURNS date
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$ select ((now() at time zone my_tz()) - interval '6 hours')::date $function$
;

CREATE OR REPLACE FUNCTION public.biz_shift_days()
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select case when b.opened_at <= (b.day::timestamp at time zone my_tz())
                               then least(0, b.day - biz_natural_day()) else 0 end
                     from business_days b where b.closed_at is null limit 1), 0) $function$
;

CREATE OR REPLACE FUNCTION public.biz_stamp(ts timestamp with time zone)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select case when biz_shift_days() = 0 then ts
              else ((ts at time zone my_tz()) + biz_shift_days() * interval '1 day') at time zone my_tz() end $function$
;

CREATE OR REPLACE FUNCTION public.biz_today()
 RETURNS date
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select day from business_days where closed_at is null), (now() at time zone my_tz())::date)
$function$
;

CREATE OR REPLACE FUNCTION public.book_ticket(p_barber uuid, p_day date, p_period text, p_services bigint[], p_for bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_c bigint; v_e time; v_tz text := my_tz();
begin
  if not coalesce((setting('booking_open','true'::jsonb))::text::boolean, true) then raise exception 'الحجز متوقف حاليًا'; end if;
  select c.id into v_c from customers c where c.user_id = auth.uid();
  if v_c is null then raise exception 'سجّل بياناتك الأول'; end if;
  if p_for is not null then
    if not exists (select 1 from customers d where d.id = p_for and d.guardian_id = v_c) then raise exception 'الشخص ده مش تابع ليك'; end if;
    v_c := p_for;
  end if;
  if p_day < (now() at time zone v_tz)::date then raise exception 'التاريخ قديم'; end if;
  select r.e into v_e from period_range(p_period) r;
  if p_day = (now() at time zone v_tz)::date and (now() at time zone v_tz)::time >= v_e then raise exception 'الفترة دي خلصت'; end if;
  if exists (select 1 from appointments a where a.customer_id = v_c and a.day = p_day and a.status in ('upcoming','checked_in','in_service')) then
    raise exception 'عنده حجز نشط في اليوم ده'; end if;
  if (select count(*) from appointments a where a.customer_id = v_c and a.status::text = 'no_show' and a.day >= (now() at time zone v_tz)::date - 30) >= 2 then
    raise exception 'الحجز الأونلاين موقوف بسبب غياب متكرر. كلّم الصالون'; end if;
  perform p20_guard_late(p_barber, p_day, p_period, p_services);
  return make_ticket(v_c, p_barber, p_day, p_period, p_services, 'upcoming'::appt_status);
end $function$
;

CREATE OR REPLACE FUNCTION public.book_ticket_offline(p_request_id uuid, p_barber uuid, p_day date, p_period text, p_services bigint[], p_for bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; v_old booking_receipts;
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  if p_request_id is null then raise exception 'معرّف العملية ناقص'; end if;
  perform pg_advisory_xact_lock(hashtext('bko' || p_request_id::text));
  select * into v_old from booking_receipts where request_id = p_request_id;
  if found then
    if v_old.user_id <> auth.uid() then raise exception 'معرّف العملية مستخدم بحساب آخر'; end if;
    return v_old.appointment_id;
  end if;
  v_id := book_ticket(p_barber, p_day, p_period, p_services, p_for);
  insert into booking_receipts(request_id, user_id, appointment_id) values (p_request_id, auth.uid(), v_id);
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.booking_report(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_days int := least(greatest(coalesce(p_days, 30), 7), 365); v_from timestamptz := now() - make_interval(days => v_days); v_tz text := my_tz(); v_res jsonb;
begin
  if not (is_mgr() or has_perm('view_reports')) then raise exception 'غير مصرح'; end if;
  with a as (
    select x.*, coalesce(x.arrived_at, x.present_at) arr,
           extract(epoch from (x.service_started_at - coalesce(x.arrived_at, x.present_at))) / 60 wait_min,
           extract(epoch from (coalesce(x.completed_at, x.finished_at) - x.service_started_at)) / 60 svc_min
      from appointments x where x.created_at >= v_from)
  select jsonb_build_object(
    'days', v_days,
    'status', coalesce((select jsonb_object_agg(s, n) from (select status::text s, count(*) n from a group by 1) q), '{}'::jsonb),
    'no_show_rate', (select round(100.0 * count(*) filter (where status::text = 'no_show') / nullif(count(*) filter (where status::text in ('done', 'no_show')), 0), 1) from a),
    'wait', jsonb_build_object('avg', (select round(avg(wait_min)::numeric, 1) from a where status::text = 'done' and wait_min > 0 and wait_min < 300),
        'n', (select count(*) from a where status::text = 'done' and wait_min > 0 and wait_min < 300),
        'over30', (select count(*) from a where status::text = 'done' and wait_min >= 30 and wait_min < 300)),
    'service_min', (select round(avg(svc_min)::numeric, 1) from a where status::text = 'done' and svc_min > 0 and svc_min < 300),
    'by_hour', coalesce((select jsonb_object_agg(h, n) from (select extract(hour from arr at time zone v_tz)::int h, count(*) n from a where arr is not null and status::text = 'done' group by 1) q), '{}'::jsonb),
    'by_weekday', coalesce((select jsonb_object_agg(d, n) from (select extract(dow from arr at time zone v_tz)::int d, count(*) n from a where arr is not null and status::text = 'done' group by 1) q), '{}'::jsonb),
    'barbers', coalesce((select jsonb_agg(jsonb_build_object('name', p.full_name, 'done', q.done, 'no_show', q.ns, 'wait', q.w, 'svc', q.sv) order by q.done desc)
        from (select barber_id, count(*) filter (where status::text = 'done') done, count(*) filter (where status::text = 'no_show') ns,
                     round((avg(wait_min) filter (where status::text = 'done' and wait_min > 0 and wait_min < 300))::numeric, 1) w,
                     round((avg(svc_min) filter (where status::text = 'done' and svc_min > 0 and svc_min < 300))::numeric, 1) sv
                from a where barber_id is not null group by 1) q join profiles p on p.id = q.barber_id), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_active_ticket(p_key text, p_phone text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.bot_seen(p_key text, p_id text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare n int;
begin
  if not exists(select 1 from bot_secrets where k = 'wa_bot_key' and v = p_key) then raise exception 'غير مصرح'; end if;
  delete from wa_seen where at < now() - interval '7 days';
  insert into wa_seen(id) values (left(coalesce(p_id,''), 200)) on conflict do nothing;
  get diagnostics n = row_count;
  return n > 0;
end $function$
;

CREATE OR REPLACE FUNCTION public.bs_total(p_appt bigint)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; v_sum numeric; v_save numeric:=0; v_fee numeric:=0; v_mult numeric:=p11_cfg_num('urgent_multiplier',2);
begin
  select * into a from appointments where id=p_appt; if not found then return null; end if;
  select coalesce(sum(sv.price),0) into v_sum from appointment_services s join services sv on sv.id=s.service_id where s.appointment_id=p_appt;
  if a.bundle_id is not null then v_save:=coalesce(bundle_saving(a.bundle_id),0); end if;
  if a.is_urgent and a.urgent_state='approved' then v_fee:=v_sum*(v_mult-1); end if;
  return greatest(v_sum+v_fee-v_save,0);
end $function$
;

CREATE OR REPLACE FUNCTION public.bundle_eff(p_bundle bigint, p_ids bigint[])
 RETURNS TABLE(service_id bigint, base numeric)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with ids as (select coalesce(p_ids, '{}'::bigint[]) a),
  fx as (select bi.service_id sid, sv.price pr from bundle_items bi join services sv on sv.id = bi.service_id where bi.bundle_id = p_bundle),
  sr as (
    select c.id sid, b.base
      from bundle_slots bs
      cross join lateral (select bundle_slot_base(bs.bundle_id, bs.group_name) as bid) bb
      cross join lateral (select sv.price as base from services sv where sv.id = bb.bid) b
      left join lateral (select sv.id from services sv, ids where sv.group_name = bs.group_name and sv.active and sv.id = any(ids.a)
                          order by (sv.id = bb.bid) desc, sv.price, sv.id limit 1) c on true
     where bs.bundle_id = p_bundle),
  miss as (select fx.sid, fx.pr, row_number() over (partition by fx.pr order by fx.sid) rn from fx, ids where not (fx.sid = any(ids.a))),
  ext as (
    select sv.id sid, sv.price pr, row_number() over (partition by sv.price order by sv.id) rn
      from services sv, ids
     where sv.active and sv.id = any(ids.a)
       and sv.id not in (select sid from fx)
       and sv.id not in (select sid from sr where sid is not null)
       and (sv.group_name is null or sv.group_name not in (select bs.group_name from bundle_slots bs where bs.bundle_id = p_bundle)))
  select fx.sid, null::numeric from fx, ids where fx.sid = any(ids.a)
  union all select e.sid, null::numeric from miss m join ext e on e.pr = m.pr and e.rn = m.rn
  union all select m.sid, null::numeric from miss m where not exists (select 1 from ext e where e.pr = m.pr and e.rn = m.rn)
  union all select sid, base from sr
$function$
;

CREATE OR REPLACE FUNCTION public.bundle_saving(p_bundle bigint)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select greatest(coalesce((select sum(sv.price) from bundle_items bi join services sv on sv.id = bi.service_id where bi.bundle_id = b.id), 0)
                + coalesce((select sum(x.base) from bundle_eff(b.id, '{}') x where x.base is not null), 0) - b.price, 0)
    from bundles b where b.id = p_bundle
$function$
;

CREATE OR REPLACE FUNCTION public.bundle_slot_base(p_bundle bigint, p_group text)
 RETURNS bigint
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(
    (select sv.id from bundle_slots bs join services sv on sv.id = bs.base_service_id
      where bs.bundle_id = p_bundle and bs.group_name = p_group and sv.group_name = p_group and sv.active),
    (select sv.id from services sv where sv.group_name = p_group and sv.active order by sv.price, sv.id limit 1))
$function$
;

CREATE OR REPLACE FUNCTION public.bundles_list(p_all boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(jsonb_agg(x order by x.sort, x.id), '[]'::jsonb) from (
    select b.id, b.name, b.description, b.price, b.active, b.sort,
           (f.full + sl.base_sum) as full, greatest(f.full + sl.base_sum - b.price, 0) as saving,
           (f.dur + sl.dur_sum) as dur, f.items as services, sl.slots
      from bundles b
      cross join lateral (
        select coalesce(sum(sv.price), 0) as full, coalesce(sum(sv.duration_min), 0) as dur,
               coalesce(jsonb_agg(jsonb_build_object('id', sv.id, 'name', sv.name, 'price', sv.price) order by sv.id), '[]'::jsonb) as items,
               coalesce(bool_and(sv.active), true) as all_active
          from bundle_items bi join services sv on sv.id = bi.service_id where bi.bundle_id = b.id) f
      cross join lateral (
        select coalesce(sum(g.base), 0) as base_sum, coalesce(sum(g.dur), 0) as dur_sum,
               coalesce(jsonb_agg(jsonb_build_object('group', g.gname, 'base', g.bid, 'options', g.opts) order by g.gname), '[]'::jsonb) as slots,
               coalesce(bool_and(g.n > 0), true) as all_ok
          from (
            select bs.group_name as gname, bundle_slot_base(bs.bundle_id, bs.group_name) as bid,
                   (select coalesce(sv.price, 0) from services sv where sv.id = bundle_slot_base(bs.bundle_id, bs.group_name)) as base,
                   (select coalesce(sv.duration_min, 0) from services sv where sv.id = bundle_slot_base(bs.bundle_id, bs.group_name)) as dur,
                   (select count(*) from services sv where sv.group_name = bs.group_name and sv.active) as n,
                   (select coalesce(jsonb_agg(jsonb_build_object('id', sv.id, 'name', coalesce(sv.option_label, sv.name), 'price', sv.price, 'dur', sv.duration_min) order by sv.price, sv.id), '[]'::jsonb)
                      from services sv where sv.group_name = bs.group_name and sv.active) as opts
              from bundle_slots bs where bs.bundle_id = b.id) g) sl
     where (p_all and is_mgr()) or (b.active and f.all_active and sl.all_ok)
  ) x
$function$
;

CREATE OR REPLACE FUNCTION public.business_day_state()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case when b.day is null
    then jsonb_build_object('open', false, 'day', (now() at time zone my_tz())::date, 'calendar', (now() at time zone my_tz())::date, 'natural', biz_natural_day(), 'backdated', false)
    else jsonb_build_object('open', true, 'day', b.day, 'opened_at', b.opened_at, 'window_from', p24b_start(b.day),
                            'calendar', (now() at time zone my_tz())::date, 'natural', biz_natural_day(),
                            'backdated', b.opened_at <= (b.day::timestamp at time zone my_tz()) and b.day < biz_natural_day())
  end
  from (select 1) x left join business_days b on b.closed_at is null $function$
;

CREATE OR REPLACE FUNCTION public.business_days_list()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case when is_mgr() or has_perm('use_pos') then
    coalesce((select jsonb_agg(jsonb_build_object('day', b.day, 'opened_at', b.opened_at, 'closed_at', b.closed_at) order by b.day)
              from business_days b where b.day >= current_date - 400), '[]'::jsonb)
  else '[]'::jsonb end
$function$
;

CREATE OR REPLACE FUNCTION public.cafe_add_expense(p_date date, p_category text, p_amount numeric, p_note text DEFAULT NULL::text, p_paid_from text DEFAULT 'drawer'::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; v_mgr boolean := is_mgr(); v_day date;
begin
  if not (v_mgr or can_use_cafe()) then raise exception 'غير مصرح'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'اكتب مبلغ أكبر من صفر'; end if;
  if p_amount > 10000000 then raise exception 'المبلغ غير صحيح'; end if;
  if btrim(coalesce(p_category,'')) = '' or char_length(btrim(p_category)) > 60 then raise exception 'اختار التصنيف'; end if;
  if p_paid_from not in ('drawer','other') then raise exception 'مصدر الدفع غير صحيح'; end if;
  if v_mgr then
    v_day := coalesce(p_date, (now() at time zone my_tz())::date);
  else
    v_day := biz_today();
    if p_paid_from <> 'drawer' then raise exception 'مصروف الموظف بيتسجّل من الدرج بس'; end if;
    if p_amount > 100000 then raise exception 'المبلغ كبير. كلّم المالك'; end if;
    if exists (select 1 from cash_closings c where c.day = v_day) then raise exception 'اليوم اتقفل — مينفعش تسجل عمليات جديدة'; end if;
  end if;
  insert into cafe_expenses(spent_on, category, amount, note, paid_from, created_by)
    values (v_day, btrim(p_category), round(p_amount,2), nullif(btrim(coalesce(p_note,'')),''), p_paid_from, auth.uid()) returning id into v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_add_withdrawal(p_kind text, p_amount numeric, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_day date := biz_today(); v_amt numeric := round(coalesce(p_amount, 0), 2); v_note text := nullif(btrim(coalesce(p_note,'')), '');
        v_name text; v_ref bigint; v_tab text; v_lbl text; v_id bigint;
begin
  if not can_use_cafe() then raise exception 'غير مصرح'; end if;
  if p_kind is null or p_kind not in ('owner','bank','advance','other') then raise exception 'اختار نوع السحب'; end if;
  if v_amt <= 0 or v_amt > 10000000 then raise exception 'المبلغ غير صحيح'; end if;
  if not is_mgr() and v_amt > 100000 then raise exception 'المبلغ كبير. كلّم المالك'; end if;
  if p_kind = 'other' and v_note is null then raise exception 'اكتب سبب السحب'; end if;
  if exists (select 1 from cash_closings c where c.day = v_day) then raise exception 'اليوم اتقفل — مينفعش تسجل عمليات جديدة'; end if;
  select full_name into v_name from profiles where id = auth.uid();
  if p_kind = 'advance' then
    if not exists (select 1 from profiles p where p.id = auth.uid() and p.role::text in ('barber','assistant','cashier','manager')) then
      raise exception 'السلفة للموظفين بس'; end if;
    insert into staff_transactions(staff_id, kind, amount, note) values (auth.uid(), 'advance', v_amt, coalesce(v_note, 'سلفة من الكوفي')) returning id into v_ref;
    v_tab := 'staff_transactions';
  else
    v_lbl := case p_kind when 'owner' then 'سحب للمالك' when 'bank' then 'إيداع بنك/محفظة' else 'سحب' end;
    insert into cash_moves(day, kind, amount, note)
      values (v_day, 'withdraw', v_amt, '[كوفي] ' || v_lbl || coalesce(' — ' || v_note, '') || coalesce(' (' || v_name || ')', '')) returning id into v_ref;
    v_tab := 'cash_moves';
  end if;
  insert into cafe_withdrawals(kind, amount, note, ref_table, ref_id, created_by) values (p_kind, v_amt, v_note, v_tab, v_ref, auth.uid()) returning id into v_id;
  return jsonb_build_object('id', v_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_adjust_stock(p_id bigint, p_delta integer, p_reason text DEFAULT NULL::text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r cafe_products;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_delta is null or p_delta = 0 then raise exception 'اكتب كمية'; end if;
  select * into r from cafe_products where id = p_id for update;
  if not found then raise exception 'المنتج مش موجود'; end if;
  if not r.track_stock then raise exception 'فعّل تتبع المخزون للمنتج الأول'; end if;
  if r.stock + p_delta < 0 then raise exception 'المخزون مينفعش يبقى بالسالب'; end if;
  update cafe_products set stock = stock + p_delta where id = r.id;
  insert into cafe_stock_movements(product_id, qty, reason, created_by) values (r.id, p_delta, 'adjust:' || coalesce(nullif(btrim(p_reason),''),'تسوية'), auth.uid());
  return r.stock + p_delta;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_admin_lists(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then raise exception 'الفترة غير صحيحة'; end if;
  return jsonb_build_object(
    'products', coalesce((select jsonb_agg(to_jsonb(p) order by p.sort, p.id) from cafe_products p), '[]'::jsonb),
    'purchases', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'bought_on', x.bought_on, 'kind', x.kind, 'supplier', x.supplier_name, 'total', x.total,
                  'paid_from', x.paid_from, 'note', x.note, 'items', (select coalesce(jsonb_agg(jsonb_build_object('name', i.name, 'qty', i.qty, 'unit_cost', i.unit_cost) order by i.id), '[]'::jsonb) from cafe_purchase_items i where i.purchase_id = x.id)) order by x.bought_on desc, x.id desc)
                  from cafe_purchases x where x.bought_on between p_from and p_to), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'spent_on', e.spent_on, 'category', e.category, 'amount', e.amount, 'note', e.note,
                  'paid_from', e.paid_from, 'purchase_id', e.purchase_id) order by e.spent_on desc, e.id desc)
                  from cafe_expenses e where e.spent_on between p_from and p_to), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_collect_debt(p_debtor bigint, p_amount numeric, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_name text; v_bal numeric; v_id bigint; v_mv bigint; v_day date := biz_today(); v_amt numeric := round(coalesce(p_amount, 0), 2);
begin
  if not can_use_cafe() then raise exception 'غير مصرح'; end if;
  if v_amt <= 0 or v_amt > 10000000 then raise exception 'المبلغ غير صحيح'; end if;
  select name into v_name from cafe_customers where id = p_debtor for update;
  if not found then raise exception 'العميل مش موجود'; end if;
  if exists (select 1 from cash_closings c where c.day = v_day) then raise exception 'اليوم اتقفل — مينفعش تسجل عمليات جديدة'; end if;
  v_bal := cafe_debtor_balance(p_debtor);
  if v_amt > v_bal then raise exception 'المبلغ أكبر من المتبقي على العميل (%)', v_bal; end if;
  insert into cafe_debt_payments(debtor_id, amount, note, created_by) values (p_debtor, v_amt, nullif(btrim(coalesce(p_note,'')),''), auth.uid()) returning id into v_id;
  insert into cash_moves(day, kind, amount, note) values (v_day, 'deposit', v_amt, '[كوفي] تحصيل آجل — ' || v_name) returning id into v_mv;
  update cafe_debt_payments set cash_move_id = v_mv where id = v_id;
  return jsonb_build_object('id', v_id, 'balance', v_bal - v_amt);
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_debtor_balance(p_id bigint)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select sum(total) from cafe_sales where debtor_id = p_id and status = 'paid'), 0)
       - coalesce((select sum(amount) from cafe_debt_payments where debtor_id = p_id and status = 'paid'), 0) $function$
;

CREATE OR REPLACE FUNCTION public.cafe_debtor_ledger(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_mgr boolean := is_mgr(); v_me uuid := auth.uid(); c cafe_customers;
begin
  if not can_use_cafe() then raise exception 'غير مصرح'; end if;
  select * into c from cafe_customers where id = p_id;
  if not found then raise exception 'العميل مش موجود'; end if;
  return jsonb_build_object('id', c.id, 'name', c.name, 'phone', case when v_mgr then c.phone end, 'balance', cafe_debtor_balance(c.id),
    'entries', coalesce((select jsonb_agg(u.e order by u.ts desc) from (
        select z.ts, z.e from (
          select s.created_at ts, jsonb_build_object('type', 'sale', 'id', s.id, 'at', s.created_at, 'amount', s.total, 'status', s.status, 'note', s.note,
                   'can_void', s.status = 'paid' and (v_mgr or (s.created_by = v_me and s.created_at > now() - interval '30 minutes')),
                   'items', coalesce((select jsonb_agg(jsonb_build_object('name', it.name, 'qty', it.qty) order by it.id) from cafe_sale_items it where it.sale_id = s.id), '[]'::jsonb)) e
            from cafe_sales s where s.debtor_id = c.id
          union all
          select p.created_at, jsonb_build_object('type', 'pay', 'id', p.id, 'at', p.created_at, 'amount', p.amount, 'status', p.status, 'note', p.note,
                   'can_void', p.status = 'paid' and (is_owner() or (p.created_by = v_me and p.created_at > now() - interval '30 minutes')))
            from cafe_debt_payments p where p.debtor_id = c.id) z
         order by z.ts desc limit 100) u), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_debtor_save(p_name text, p_phone text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_name text := btrim(coalesce(p_name,'')); v_phone text := nullif(regexp_replace(translate(coalesce(p_phone,''), '٠١٢٣٤٥٦٧٨٩', '0123456789'), '[^0-9+]', '', 'g'), ''); v_id bigint;
begin
  if not can_use_cafe() then raise exception 'غير مصرح'; end if;
  if v_name = '' or char_length(v_name) > 60 then raise exception 'اكتب اسم العميل'; end if;
  if v_phone is not null and v_phone !~ '^\+?[0-9]{6,15}$' then raise exception 'رقم الموبايل غير صحيح'; end if;
  select id into v_id from cafe_customers where lower(btrim(name)) = lower(v_name) for update;
  if found then
    update cafe_customers set active = true, phone = coalesce(phone, v_phone) where id = v_id;
  else
    insert into cafe_customers(name, phone, created_by) values (v_name, v_phone, auth.uid()) returning id into v_id;
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_debtors()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_mgr boolean := is_mgr();
begin
  if not can_use_cafe() then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name, 'phone', case when v_mgr then q.phone end,
                     'balance', q.bal, 'last_at', q.last_at) order by q.bal desc, q.name)
     from (select c.id, c.name, c.phone, cafe_debtor_balance(c.id) bal,
                  greatest((select max(s.created_at) from cafe_sales s where s.debtor_id = c.id),
                           (select max(p.created_at) from cafe_debt_payments p where p.debtor_id = c.id)) last_at
             from cafe_customers c where c.active) q), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_delete_expense(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare e cafe_expenses;
begin
  select * into e from cafe_expenses where id = p_id for update;
  if not found then raise exception 'المصروف مش موجود'; end if;
  if not (is_owner() or (can_use_cafe() and e.created_by = auth.uid() and e.created_at > now() - interval '30 minutes'
                         and not exists (select 1 from cash_closings c where c.day = e.spent_on))) then
    raise exception 'غير مصرح'; end if;
  if e.purchase_id is not null then raise exception 'المصروف ده تابع لفاتورة شراء مستلزمات. الغي فاتورة الشراء بدل ما تمسحه'; end if;
  insert into deletion_log(table_name, row_id, row_data, extra, deleted_by) values ('cafe_expenses', e.id::text, to_jsonb(e), null, auth.uid());
  delete from cafe_expenses where id = e.id;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_menu()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not can_use_cafe() then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.name, 'price', p.price,
            'track', p.track_stock, 'stock', case when p.track_stock then p.stock end) order by p.sort, p.id)
          from cafe_products p where p.active), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_pay_ok(p_method text)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_method is null or p_method not in ('cash','card','wallet') then raise exception 'طريقة دفع غير مدعومة'; end if;
  if p_method = 'card' and not p11_cfg_bool('pay_card_enabled', true) then raise exception 'الدفع بالكارت متوقف'; end if;
  if p_method = 'wallet' and not p11_cfg_bool('pay_wallet_enabled', true) then raise exception 'الدفع بالمحفظة متوقف'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_recent_sales(p_limit integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_mgr boolean := is_mgr(); v_from timestamptz; v_to timestamptz; v_open boolean;
begin
  if not can_use_cafe() then raise exception 'غير مصرح'; end if;
  if not v_mgr then select * into v_from, v_to, v_open from p34_my_shift(); end if;
  return coalesce((select jsonb_agg(q.x order by q.at desc) from (
    select jsonb_build_object('id', s.id, 'at', s.created_at, 'kind', case when s.invoice_id is null then 'street' else 'salon' end,
      'invoice_no', i.no, 'method', s.payment_method, 'total', s.total, 'status', s.status, 'note', s.note, 'void_reason', s.void_reason,
      'debtor', c.name,
      'can_void', s.status = 'paid' and (v_mgr or (s.created_by = auth.uid() and s.invoice_id is null and s.created_at > now() - interval '30 minutes')),
      'items', coalesce((select jsonb_agg(jsonb_build_object('name', it.name, 'qty', it.qty, 'price', it.unit_price) order by it.id)
                           from cafe_sale_items it where it.sale_id = s.id), '[]'::jsonb)) x, s.created_at at
      from cafe_sales s left join invoices i on i.id = s.invoice_id left join cafe_customers c on c.id = s.debtor_id
     where v_mgr or (s.created_by = auth.uid() and s.created_at between v_from and v_to)
     order by s.created_at desc limit greatest(least(coalesce(p_limit, 30), 200), 1)) q), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_record_purchase(p_date date, p_kind text, p_items jsonb, p_supplier text, p_paid_from text, p_note text, p_update_cost boolean DEFAULT false)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; it jsonb; v_total numeric := 0; v_qty numeric; v_cost numeric; v_name text; v_pid bigint; pr cafe_products;
        v_day date := coalesce(p_date, (now() at time zone my_tz())::date);
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_kind not in ('stock','supplies') then raise exception 'نوع الشراء غير صحيح'; end if;
  if p_paid_from not in ('drawer','other') then raise exception 'مصدر الدفع غير صحيح'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'ضيف بند واحد على الأقل'; end if;
  insert into cafe_purchases(bought_on, kind, supplier_name, total, paid_from, note, created_by)
    values (v_day, p_kind, nullif(btrim(coalesce(p_supplier,'')),''), 1, p_paid_from, nullif(btrim(coalesce(p_note,'')),''), auth.uid()) returning id into v_id;
  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := (it->>'qty')::numeric; v_cost := (it->>'unit_cost')::numeric; v_pid := nullif(it->>'product_id','')::bigint; v_name := btrim(coalesce(it->>'name',''));
    if v_qty is null or v_qty <= 0 or v_cost is null or v_cost < 0 then raise exception 'الكمية والسعر لازم أرقام صحيحة'; end if;
    if p_kind = 'stock' and v_pid is not null then
      select * into pr from cafe_products where id = v_pid for update;
      if not found then raise exception 'منتج غير موجود'; end if;
      v_name := pr.name;
      if pr.track_stock then
        if v_qty <> trunc(v_qty) then raise exception 'كمية المنتج المتتبّع لازم تكون رقم صحيح'; end if;
        update cafe_products set stock = stock + v_qty::int where id = pr.id;
        insert into cafe_stock_movements(product_id, qty, reason, created_by) values (pr.id, v_qty::int, 'restock', auth.uid());
      end if;
      if p_update_cost then update cafe_products set cost = v_cost where id = pr.id; end if;
    else
      v_pid := null;
      if v_name = '' then raise exception 'اكتب اسم كل بند'; end if;
    end if;
    insert into cafe_purchase_items(purchase_id, product_id, name, qty, unit_cost) values (v_id, v_pid, v_name, v_qty, v_cost);
    v_total := v_total + round(v_qty * v_cost, 2);
  end loop;
  if v_total <= 0 then raise exception 'إجمالي الفاتورة لازم يكون أكبر من صفر'; end if;
  update cafe_purchases set total = v_total where id = v_id;
  if p_kind = 'supplies' then
    insert into cafe_expenses(spent_on, category, amount, note, paid_from, purchase_id, created_by)
      values (v_day, 'مستلزمات', v_total, coalesce(nullif(btrim(coalesce(p_note,'')),''), 'مشتريات مستلزمات'), p_paid_from, v_id, auth.uid());
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_report(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); r jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then raise exception 'الفترة غير صحيحة'; end if;
  with days as (select d::date as day from generate_series(p_from, p_to, interval '1 day') d),
  sd as (
    select s.id, s.invoice_id, s.payment_method, s.total, dd.day
      from cafe_sales s
      cross join lateral (select d.day from days d where p24b_in_day(s.created_at, d.day, v_tz) limit 1) dd
     where s.status = 'paid'
  ),
  it as (select i.sale_id, i.name, i.qty, i.unit_price, i.unit_cost from cafe_sale_items i where i.sale_id in (select id from sd)),
  ex as (select e.spent_on, e.category, e.amount from cafe_expenses e where e.spent_on between p_from and p_to),
  pu as (select p.bought_on, p.total, p.kind from cafe_purchases p where p.bought_on between p_from and p_to),
  dp as (select p.amount, dd.day from cafe_debt_payments p
           cross join lateral (select d.day from days d where p24b_in_day(p.created_at, d.day, v_tz) limit 1) dd where p.status = 'paid'),
  wd as (select w.kind, w.amount, dd.day from cafe_withdrawals w
           cross join lateral (select d.day from days d where p24b_in_day(w.created_at, d.day, v_tz) limit 1) dd where w.status = 'ok')
  select jsonb_build_object(
    'from', p_from, 'to', p_to,
    'sales',        (select coalesce(sum(total),0) from sd),
    'salon_sales',  (select coalesce(sum(total),0) from sd where invoice_id is not null),
    'street_sales', (select coalesce(sum(total),0) from sd where invoice_id is null),
    'orders',       (select count(*) from sd where payment_method <> 'staff'),
    'staff_drinks', jsonb_build_object('orders', (select count(*) from sd where payment_method = 'staff'),
                      'qty',  (select coalesce(sum(i.qty),0) from it i join sd on sd.id = i.sale_id where sd.payment_method = 'staff'),
                      'cost', (select coalesce(sum(i.qty * i.unit_cost),0) from it i join sd on sd.id = i.sale_id where sd.payment_method = 'staff')),
    'cogs',         (select coalesce(sum(qty * unit_cost),0) from it),
    'purchases',    (select coalesce(sum(total),0) from pu),
    'expenses',     (select coalesce(sum(amount),0) from ex),
    'net_profit',   (select coalesce(sum(total),0) from sd) - (select coalesce(sum(qty * unit_cost),0) from it) - (select coalesce(sum(amount),0) from ex),
    'by_method',    jsonb_build_object(
                      'cash',   (select coalesce(sum(total),0) from sd where payment_method = 'cash'),
                      'card',   (select coalesce(sum(total),0) from sd where payment_method = 'card'),
                      'wallet', (select coalesce(sum(total),0) from sd where payment_method = 'wallet'),
                      'credit', (select coalesce(sum(total),0) from sd where payment_method = 'credit')),
    'credit_sales',   (select coalesce(sum(total),0) from sd where payment_method = 'credit'),
    'debt_collected', (select coalesce(sum(amount),0) from dp),
    'withdrawals',    (select coalesce(sum(amount),0) from wd),
    'withdrawals_by_kind', coalesce((select jsonb_agg(jsonb_build_object('kind', kind, 'amount', a) order by a desc)
                       from (select kind, sum(amount) a from wd group by kind) t), '[]'::jsonb),
    'outstanding_debt', (select coalesce(sum(b), 0) from (select cafe_debtor_balance(c.id) b from cafe_customers c) z where b > 0),
    'top_debtors', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'balance', b) order by b desc)
                       from (select c.id, c.name, cafe_debtor_balance(c.id) b from cafe_customers c) z where b > 0), '[]'::jsonb),
    'top', coalesce((select jsonb_agg(jsonb_build_object('name', n, 'qty', q, 'revenue', rev) order by q desc, rev desc)
                       from (select name n, sum(qty) q, sum(qty * unit_price) rev from it where sale_id not in (select id from sd where payment_method = 'staff') group by name order by sum(qty) desc, sum(qty * unit_price) desc limit 10) t), '[]'::jsonb),
    'by_day', coalesce((select jsonb_agg(jsonb_build_object('day', d.day,
                         'sales', (select coalesce(sum(total),0) from sd where sd.day = d.day),
                         'orders', (select count(*) from sd where sd.day = d.day and sd.payment_method <> 'staff'),
                         'cogs', (select coalesce(sum(i2.qty * i2.unit_cost),0) from it i2 join sd on sd.id = i2.sale_id where sd.day = d.day),
                         'expenses', (select coalesce(sum(amount),0) from ex where ex.spent_on = d.day),
                         'purchases', (select coalesce(sum(total),0) from pu where pu.bought_on = d.day)) order by d.day) from days d), '[]'::jsonb),
    'expenses_by_category', coalesce((select jsonb_agg(jsonb_build_object('category', category, 'amount', a) order by a desc)
                       from (select category, sum(amount) a from ex group by category) t), '[]'::jsonb),
    'low_stock', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'stock', stock, 'min', min_stock) order by name)
                       from cafe_products where active and track_stock and stock <= min_stock), '[]'::jsonb)
  ) into r;
  return r;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_save_product(p_id bigint, p_name text, p_price numeric, p_cost numeric, p_track boolean, p_min integer, p_active boolean, p_sort integer DEFAULT 0)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint := p_id; v_name text := btrim(coalesce(p_name,''));
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if v_name = '' then raise exception 'اكتب اسم المنتج'; end if;
  if p_price is null or p_price < 0 then raise exception 'السعر غير صحيح'; end if;
  if p_cost is null or p_cost < 0 then raise exception 'التكلفة غير صحيحة'; end if;
  if coalesce(p_min, 0) < 0 then raise exception 'الحد الأدنى غير صحيح'; end if;
  if exists (select 1 from cafe_products x where lower(x.name) = lower(v_name) and x.id is distinct from p_id) then raise exception 'فيه منتج بنفس الاسم'; end if;
  if p_id is null then
    insert into cafe_products(name, price, cost, track_stock, min_stock, active, sort)
      values (v_name, p_price, p_cost, coalesce(p_track,false), coalesce(p_min,0), coalesce(p_active,true), coalesce(p_sort,0)) returning id into v_id;
  else
    update cafe_products set name = v_name, price = p_price, cost = p_cost, track_stock = coalesce(p_track,false), min_stock = coalesce(p_min,0),
           active = coalesce(p_active,true), sort = coalesce(p_sort,0) where id = p_id;
    if not found then raise exception 'المنتج مش موجود'; end if;
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_sell(p_items jsonb, p_method text, p_invoice bigint DEFAULT NULL::bigint, p_note text DEFAULT NULL::text, p_debtor bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; it jsonb; v_qty int; r cafe_products; v_total numeric := 0; v_method text := p_method; v_inv invoices; v_deb_id bigint;
begin
  if not can_use_cafe() then raise exception 'غير مصرح'; end if;
  if p_method = 'staff' and (p_invoice is not null or p_debtor is not null) then raise exception 'مشروب الاستاف مش بيتسجل على فاتورة ولا آجل'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'اختار منتج واحد على الأقل'; end if;
  if p_invoice is not null then
    select * into v_inv from invoices where id = p_invoice;
    if not found then raise exception 'الفاتورة مش موجودة'; end if;
    v_method := v_inv.payment_method;                    -- المشروب بيتدفع مع فاتورة الصالون بنفس الطريقة
  end if;
  if v_method = 'staff' then
    null;                                                -- مشروب استاف: مفيش دفع ومفيش فلوس
  elsif v_method = 'credit' then
    if p_invoice is not null then raise exception 'الآجل مش متاح مع فاتورة الصالون'; end if;
    if p_debtor is null then raise exception 'اختار العميل اللي هيتسجّل عليه الآجل'; end if;
    select id into v_deb_id from cafe_customers where id = p_debtor and active for update;
    if not found then raise exception 'العميل مش موجود'; end if;
  else
    perform cafe_pay_ok(v_method);
  end if;
  insert into cafe_sales(invoice_id, payment_method, total, note, created_by, debtor_id)
    values (p_invoice, v_method, 0, nullif(btrim(coalesce(p_note,'')),''), auth.uid(), v_deb_id) returning id into v_id;
  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := coalesce((it->>'qty')::int, 1);
    if v_qty < 1 or v_qty > 99 then raise exception 'كمية غير صحيحة'; end if;
    select * into r from cafe_products where id = (it->>'id')::bigint and active for update;
    if not found then raise exception 'منتج غير موجود أو متوقف'; end if;
    if r.track_stock then
      if r.stock < v_qty then raise exception 'المخزون مش كفاية: %', r.name; end if;
      update cafe_products set stock = stock - v_qty where id = r.id;
      insert into cafe_stock_movements(product_id, qty, reason, created_by) values (r.id, -v_qty, 'sale', auth.uid());
    end if;
    insert into cafe_sale_items(sale_id, product_id, name, qty, unit_price, unit_cost) values (v_id, r.id, r.name, v_qty, case when v_method = 'staff' then 0 else r.price end, r.cost);
    v_total := v_total + (case when v_method = 'staff' then 0 else r.price end) * v_qty;
  end loop;
  update cafe_sales set total = v_total where id = v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_staff_day()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_day date := biz_today(); v_tz text := my_tz(); v_mgr boolean := is_mgr(); v_me uuid := auth.uid(); v_own boolean := is_owner(); v_from timestamptz; v_to timestamptz; v_open boolean;
begin
  if not can_use_cafe() then raise exception 'غير مصرح'; end if;
  if not v_mgr then select * into v_from, v_to, v_open from p34_my_shift(); end if;
  return jsonb_build_object('day', v_day, 'scope', case when v_mgr then 'all' else 'mine' end,
    'shift', case when v_mgr then null else jsonb_build_object('from', case when v_from = 'infinity' then null else v_from end, 'to', case when v_from = 'infinity' then null else v_to end, 'open', v_open) end,
    'sales', (select jsonb_build_object('orders', count(*) filter (where s.payment_method <> 'staff'), 'staff_drinks', count(*) filter (where s.payment_method = 'staff'),
                'cash',   coalesce(sum(s.total) filter (where s.payment_method = 'cash'), 0),
                'card',   coalesce(sum(s.total) filter (where s.payment_method = 'card'), 0),
                'wallet', coalesce(sum(s.total) filter (where s.payment_method = 'wallet'), 0),
                'credit', coalesce(sum(s.total) filter (where s.payment_method = 'credit'), 0))
                from cafe_sales s where s.status = 'paid' and (case when v_mgr then p24b_in_day(s.created_at, v_day, v_tz) else (s.created_by = v_me and s.created_at between v_from and v_to) end)),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'amount', e.amount, 'category', e.category, 'note', e.note, 'at', e.created_at,
                  'can_void', v_own or (e.created_by = v_me and e.created_at > now() - interval '30 minutes')) order by e.id desc)
                from cafe_expenses e where e.purchase_id is null and (case when v_mgr then e.spent_on = v_day else (e.created_by = v_me and e.created_at between v_from and v_to) end)), '[]'::jsonb),
    'withdrawals', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, 'amount', w.amount, 'kind', w.kind, 'note', w.note, 'at', w.created_at,
                  'can_void', v_own or (w.created_by = v_me and w.created_at > now() - interval '30 minutes')) order by w.id desc)
                from cafe_withdrawals w where w.status = 'ok' and (case when v_mgr then p24b_in_day(w.created_at, v_day, v_tz) else (w.created_by = v_me and w.created_at between v_from and v_to) end)), '[]'::jsonb),
    'collections', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'amount', p.amount, 'debtor', c.name, 'note', p.note, 'at', p.created_at,
                  'can_void', v_own or (p.created_by = v_me and p.created_at > now() - interval '30 minutes')) order by p.id desc)
                from cafe_debt_payments p join cafe_customers c on c.id = p.debtor_id
               where p.status = 'paid' and (case when v_mgr then p24b_in_day(p.created_at, v_day, v_tz) else (p.created_by = v_me and p.created_at between v_from and v_to) end)), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_void_collection(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare d cafe_debt_payments; m cash_moves;
begin
  select * into d from cafe_debt_payments where id = p_id for update;
  if not found then raise exception 'التحصيل مش موجود'; end if;
  if d.status = 'void' then raise exception 'التحصيل ده اتلغى قبل كده'; end if;
  if not (is_owner() or (can_use_cafe() and d.created_by = auth.uid() and d.created_at > now() - interval '30 minutes')) then
    raise exception 'غير مصرح'; end if;
  if d.cash_move_id is not null then
    select * into m from cash_moves where id = d.cash_move_id;
    if found then
      if not is_owner() and exists (select 1 from cash_closings c where c.day = m.day) then raise exception 'اليوم اتقفل. كلّم المالك'; end if;
      insert into deletion_log(table_name, row_id, row_data, extra, deleted_by) values ('cash_moves', m.id::text, to_jsonb(m), jsonb_build_object('cafe_debt_payment', d.id), auth.uid());
      delete from cash_moves where id = m.id;
    end if;
  end if;
  update cafe_debt_payments set status = 'void', voided_at = now(), voided_by = auth.uid() where id = d.id;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_void_purchase(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p cafe_purchases; r record;
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  select * into p from cafe_purchases where id = p_id for update;
  if not found then raise exception 'فاتورة الشراء مش موجودة'; end if;
  if p.kind = 'stock' then
    for r in select x.product_id, x.qty from cafe_purchase_items x join cafe_products c on c.id = x.product_id where x.purchase_id = p.id and c.track_stock loop
      if (select stock from cafe_products where id = r.product_id) < r.qty::int then raise exception 'مينفعش تلغي الشراء: المخزون اتباع منه'; end if;
      update cafe_products set stock = stock - r.qty::int where id = r.product_id;
      insert into cafe_stock_movements(product_id, qty, reason, created_by) values (r.product_id, -r.qty::int, 'purchase_void', auth.uid());
    end loop;
  end if;
  insert into deletion_log(table_name, row_id, row_data, extra, deleted_by)
    values ('cafe_purchases', p.id::text, to_jsonb(p), jsonb_build_object('items', (select jsonb_agg(to_jsonb(i)) from cafe_purchase_items i where i.purchase_id = p.id)), auth.uid());
  delete from cafe_purchases where id = p.id;   -- المصروف المرتبط والبنود بيتمسحوا معاها (cascade)
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_void_sale(p_id bigint, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s cafe_sales; r record;
begin
  select * into s from cafe_sales where id = p_id for update;
  if not found then raise exception 'عملية البيع مش موجودة'; end if;
  if s.status = 'void' then raise exception 'العملية دي اتلغت قبل كده'; end if;
  if not (is_mgr() or (can_use_cafe() and s.created_by = auth.uid() and s.invoice_id is null and s.created_at > now() - interval '30 minutes')) then
    raise exception 'غير مصرح'; end if;
  if s.debtor_id is not null then
    perform 1 from cafe_customers where id = s.debtor_id for update;
    if cafe_debtor_balance(s.debtor_id) - s.total < 0 then
      raise exception 'العميل سدّد جزء من الآجل ده. الغي التحصيل الأول وبعدين الغي البيع'; end if;
  end if;
  for r in select i.product_id, i.qty from cafe_sale_items i join cafe_products p on p.id = i.product_id
            where i.sale_id = s.id and p.track_stock loop
    update cafe_products set stock = stock + r.qty where id = r.product_id;
    insert into cafe_stock_movements(product_id, qty, reason, created_by) values (r.product_id, r.qty, 'void', auth.uid());
  end loop;
  update cafe_sales set status = 'void', voided_at = now(), voided_by = auth.uid(), void_reason = nullif(btrim(coalesce(p_reason,'')),'') where id = s.id;
end $function$
;

CREATE OR REPLACE FUNCTION public.cafe_void_withdrawal(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare w cafe_withdrawals; m cash_moves; t staff_transactions; v_day date;
begin
  select * into w from cafe_withdrawals where id = p_id for update;
  if not found then raise exception 'السحب مش موجود'; end if;
  if w.status = 'void' then raise exception 'السحب ده اتلغى قبل كده'; end if;
  if not (is_owner() or (can_use_cafe() and w.created_by = auth.uid() and w.created_at > now() - interval '30 minutes')) then
    raise exception 'غير مصرح'; end if;
  if w.ref_table = 'cash_moves' then
    select * into m from cash_moves where id = w.ref_id;
    if found then
      if not is_owner() and exists (select 1 from cash_closings c where c.day = m.day) then raise exception 'اليوم اتقفل. كلّم المالك'; end if;
      insert into deletion_log(table_name, row_id, row_data, extra, deleted_by) values ('cash_moves', m.id::text, to_jsonb(m), jsonb_build_object('cafe_withdrawal', w.id), auth.uid());
      delete from cash_moves where id = m.id;
    end if;
  else
    select * into t from staff_transactions where id = w.ref_id;
    if found then
      v_day := (t.created_at at time zone my_tz())::date;
      if not is_owner() and exists (select 1 from cash_closings c where c.day in (v_day, biz_today())) then raise exception 'اليوم اتقفل. كلّم المالك'; end if;
      insert into deletion_log(table_name, row_id, row_data, extra, deleted_by) values ('staff_transactions', t.id::text, to_jsonb(t), jsonb_build_object('cafe_withdrawal', w.id), auth.uid());
      delete from staff_transactions where id = t.id;
    end if;
  end if;
  update cafe_withdrawals set status = 'void', voided_at = now(), voided_by = auth.uid() where id = w.id;
end $function$
;

CREATE OR REPLACE FUNCTION public.call_ticket(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments;
begin
  if not p15_can_touch(p_id) then raise exception 'غير مصرح'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if a.status::text not in ('upcoming', 'checked_in') then raise exception 'مينفعش تنادي على التذكرة دي'; end if;
  update appointments set called_at = now(), call_count = call_count + 1 where id = p_id;
  perform p15_log(p_id, case when a.call_count = 0 then 'call' else 'recall' end, null, jsonb_build_object('attempt', a.call_count + 1));
end $function$
;

CREATE OR REPLACE FUNCTION public.can_approve_disc()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select is_mgr() or exists (select 1 from profiles p where p.id=auth.uid() and coalesce((p.perms->>'approve_discount')::boolean,false)); $function$
;

CREATE OR REPLACE FUNCTION public.can_use_cafe()
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r text; pm jsonb; d jsonb;
begin
  select p.role::text, p.perms into r, pm from profiles p where p.id = auth.uid();
  if r is null then return false; end if;
  if r in ('owner','manager') then return true; end if;
  if pm is not null and pm ? 'use_cafe' then return coalesce((pm->>'use_cafe')::boolean, false); end if;
  d := perm_defaults(r::user_role);
  if d ? 'use_cafe' then return coalesce((d->>'use_cafe')::boolean, false); end if;
  return coalesce(can_use_pos(), false);
end $function$
;

CREATE OR REPLACE FUNCTION public.can_use_pos()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists ( select 1 from profiles p where p.id = auth.uid() and p.role::text <> 'customer'
    and (p.role::text in ('owner','manager') or coalesce((p.perms ->> 'use_pos')::boolean, p.role::text = 'cashier'))); $function$
;

CREATE OR REPLACE FUNCTION public.cancel_late_request(p_id bigint, p_phone text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
begin
  update late_requests q set status = 'cancelled', decided_at = now()
   where q.id = p_id and q.status = 'pending' and q.customer_id in (select c.id from customers c where c.phone = v_ph);
  if not found then raise exception 'مفيش طلب معلّق بالرقم ده'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.cancel_my_appt(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  update appointments a set status = 'cancelled'
   where a.id = p_id and a.status = 'upcoming' and a.called_at is null
     and a.customer_id in (select c.id from customers c where c.user_id = auth.uid()
                           or c.guardian_id in (select g.id from customers g where g.user_id = auth.uid()));
  if not found then raise exception 'مينفعش تلغي الحجز ده'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.cancel_redeem_request(p_id bigint)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  update redeem_requests q set status = 'cancelled', decided_at = now()
   where q.id = p_id and q.status = 'pending' and q.customer_id in (select id from customers where user_id = auth.uid()) $function$
;

CREATE OR REPLACE FUNCTION public.cancel_target_award(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  update staff_target_awards set status = 'cancelled' where id = p_id and status = 'earned';
end $function$
;

CREATE OR REPLACE FUNCTION public.cancel_transfer_request(p_req bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  update ticket_transfers t set status = 'cancelled', decided_at = now()
   where t.id = p_req and t.status = 'pending' and t.requested_by = auth.uid();
  if not found then raise exception 'مينفعش تلغي الطلب ده'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.cashier_add_advance(p_staff uuid, p_amount numeric, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_d date := p16_today(); v_id bigint;
begin
  if not p16_cash_ops() then raise exception 'غير مصرح'; end if;
  if exists (select 1 from cash_closings c where c.day = v_d) then raise exception 'اليوم اتقفل — مينفعش تسجل عمليات جديدة'; end if;
  if not exists (select 1 from profiles p where p.id = p_staff and p.role::text in ('barber','assistant','cashier','manager')) then
    raise exception 'الموظف غير موجود'; end if;
  if p_amount is null or p_amount <= 0 or p_amount > 10000000 then raise exception 'المبلغ غير صحيح'; end if;
  insert into staff_transactions(staff_id, kind, amount, note)
  values (p_staff, 'advance', round(p_amount,2), nullif(btrim(coalesce(p_note,'')),'')) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.cashier_add_expense(p_category text, p_amount numeric, p_note text DEFAULT NULL::text, p_paid_from text DEFAULT 'drawer'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_d date := p16_today(); v_id bigint; v_cat text := btrim(coalesce(p_category,''));
begin
  if not p16_cash_ops() then raise exception 'غير مصرح'; end if;
  if exists (select 1 from cash_closings c where c.day = v_d) then raise exception 'اليوم اتقفل — مينفعش تسجل عمليات جديدة'; end if;
  if v_cat = '' or char_length(v_cat) > 60 then raise exception 'اختار البند'; end if;
  if p_amount is null or p_amount <= 0 or p_amount > 10000000 then raise exception 'المبلغ غير صحيح'; end if;
  if coalesce(p_paid_from,'drawer') not in ('drawer','other') then raise exception 'مصدر الدفع غير صحيح'; end if;
  insert into expenses(spent_on, category, amount, note, paid_from)
  values (v_d, v_cat, round(p_amount,2), nullif(btrim(coalesce(p_note,'')),''), coalesce(p_paid_from,'drawer')) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.cashier_add_move(p_kind text, p_amount numeric, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_d date := p16_today(); v_id bigint;
begin
  if not p16_cash_ops() then raise exception 'غير مصرح'; end if;
  if exists (select 1 from cash_closings c where c.day = v_d) then raise exception 'اليوم اتقفل — مينفعش تسجل عمليات جديدة'; end if;
  if p_kind not in ('withdraw','deposit') then raise exception 'نوع العملية غير صحيح'; end if;
  if p_amount is null or p_amount <= 0 or p_amount > 10000000 then raise exception 'المبلغ غير صحيح'; end if;
  insert into cash_moves(day, kind, amount, note) values (v_d, p_kind, round(p_amount,2), nullif(btrim(coalesce(p_note,'')),'')) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.cashier_board()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_d date := p16_today();
begin
  if not p16_cash_ops() then raise exception 'غير مصرح'; end if;
  return jsonb_build_object(
    'day', v_d,
    'closed', exists (select 1 from cash_closings c where c.day = v_d),
    'cats', coalesce((select jsonb_agg(c.name order by c.id) from expense_categories c where c.active), '[]'::jsonb),
    'staff', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.full_name) order by p.full_name)
                         from profiles p where p.role::text in ('barber','assistant','cashier','manager')), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('category', e.category, 'amount', e.amount, 'note', e.note, 'paid_from', e.paid_from) order by e.id desc)
                            from expenses e where e.spent_on = v_d and e.purchase_id is null), '[]'::jsonb),
    'moves', coalesce((select jsonb_agg(jsonb_build_object('kind', m.kind, 'amount', m.amount, 'note', m.note) order by m.id desc)
                         from cash_moves m where m.day = v_d), '[]'::jsonb),
    'advances', coalesce((select jsonb_agg(jsonb_build_object('staff', p.full_name, 'amount', t.amount, 'note', t.note) order by t.id desc)
                            from staff_transactions t join profiles p on p.id = t.staff_id
                           where t.kind = 'advance' and (t.created_at at time zone my_tz())::date = v_d), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.cashier_can_ops()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select can_use_pos() and (
    is_mgr() or coalesce((select (p.perms->>'cash_ops')::boolean from profiles p where p.id = auth.uid()), true)
  );
$function$
;

CREATE OR REPLACE FUNCTION public.cashier_offline_op(p_request_id uuid, p_kind text, p_args jsonb, p_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_user uuid := auth.uid(); v_resp jsonb; v_amt numeric;
begin
  if v_user is null or not p16_cash_ops() then raise exception 'غير مصرح'; end if;
  if p_request_id is null or p_args is null or jsonb_typeof(p_args) <> 'object' then raise exception 'بيانات العملية غير مكتملة'; end if;
  perform pg_advisory_xact_lock(hashtextextended('offop:' || p_request_id::text, 0));
  select response into v_resp from offline_op_receipts where request_id = p_request_id and created_by = v_user;
  if found then return v_resp; end if;
  if exists (select 1 from offline_op_receipts where request_id = p_request_id) then raise exception 'معرّف العملية مستخدم بحساب آخر'; end if;
  v_amt := (p_args->>'amount')::numeric;
  if p_kind = 'expense' then
    v_resp := cashier_add_expense(p_args->>'category', v_amt, nullif(p_args->>'note', ''), coalesce(nullif(p_args->>'paid_from', ''), 'drawer'));
  elsif p_kind = 'advance' then
    v_resp := cashier_add_advance((p_args->>'staff')::uuid, v_amt, nullif(p_args->>'note', ''));
  elsif p_kind = 'move' then
    v_resp := cashier_add_move(p_args->>'kind', v_amt, nullif(p_args->>'note', ''));
  else
    raise exception 'نوع العملية غير مدعوم';
  end if;
  insert into offline_op_receipts(request_id, kind, created_by, response, occurred_at)
    values (p_request_id, p_kind, v_user, v_resp, case when p_at <= now() then p_at end);
  return v_resp;
end $function$
;

CREATE OR REPLACE FUNCTION public.challenge_answer(p_id bigint, p_accept boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare s challenge_spins; v_appt bigint;
begin
  select * into s from challenge_spins where id = p_id for update;
  if not found or s.status <> 'offered' or s.created_at < now() - interval '1 hour' then raise exception 'التحدي ده مش متاح'; end if;
  select a.id into v_appt from appointments a where a.customer_id = s.customer_id and p_challenge_can(a.id) limit 1;
  if v_appt is null then raise exception 'العميل ده مش على تذكرتك'; end if;
  update challenge_spins set status = case when p_accept then 'accepted' else 'declined' end, accepted_at = case when p_accept then now() end where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.challenge_cancel(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare s challenge_spins;
begin
  select * into s from challenge_spins where id = p_id and status in ('offered','accepted') for update;
  if not found then raise exception 'التحدي ده مش متاح'; end if;
  if not exists (select 1 from appointments a where a.customer_id = s.customer_id and p_challenge_can(a.id)) then raise exception 'العميل ده مش على تذكرتك'; end if;
  update challenge_spins set status = 'cancelled' where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.challenge_confirm(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare s challenge_spins; v_hours int := p_ref_cfg('challenge_expire_hours',6)::int; v_appt bigint;
begin
  select * into s from challenge_spins where id = p_id for update;
  if not found or s.status <> 'accepted' then raise exception 'التحدي ده اتأكّد أو اتلغى قبل كده'; end if;
  if s.accepted_at < now() - make_interval(hours => v_hours) then raise exception 'التحدي ده انتهت صلاحيته'; end if;
  select a.id into v_appt from appointments a where a.customer_id = s.customer_id and p_challenge_can(a.id) limit 1;
  if v_appt is null then raise exception 'العميل ده مش على تذكرتك دلوقتي'; end if;
  update challenge_spins set status = 'done', done_at = now(), done_by = auth.uid() where id = p_id;
  if s.points > 0 then perform add_points(s.customer_id, s.points, 'challenge', null, 'تحدي: ' || left(s.title, 80)); end if;
  return jsonb_build_object('points', s.points);
end $function$
;

CREATE OR REPLACE FUNCTION public.challenge_present()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_hours int := p_ref_cfg('challenge_expire_hours',6)::int; v_on boolean := p11_cfg_bool('challenge_on', false); v_max int := p_ref_cfg('challenge_daily_max',1)::int;
begin
  if not (coalesce(is_mgr(), false) or coalesce(can_use_pos(), false) or exists (select 1 from profiles where id = auth.uid() and role::text = 'barber')) then raise exception 'غير مصرح'; end if;
  return jsonb_build_object('on', v_on, 'list', case when not v_on then '[]'::jsonb else coalesce((
    select jsonb_agg(jsonb_build_object('appt', a.id, 'ticket', a.ticket_code, 'customer', c.name, 'status', a.status::text,
       'earned', e.pts, 'level', p_challenge_level(e.pts),
       'left_today', greatest(v_max - (select count(*) from challenge_spins x where x.customer_id = c.id and x.created_at > now() - interval '1 day'), 0),
       'current', (select jsonb_build_object('id', s.id, 'title', s.title, 'rarity', s.rarity, 'points', s.points, 'status', s.status)
                     from challenge_spins s where s.customer_id = c.id
                      and ((s.status = 'offered' and s.created_at > now() - interval '1 hour') or (s.status = 'accepted' and s.accepted_at > now() - make_interval(hours => v_hours)))
                     order by s.id desc limit 1)) order by a.status::text desc, a.id)
    from appointments a join customers c on c.id = a.customer_id
    cross join lateral (select coalesce(sum(points),0)::int pts from challenge_spins y where y.customer_id = c.id and y.status = 'done') e
   where p_challenge_can(a.id)), '[]'::jsonb) end);
end $function$
;

CREATE OR REPLACE FUNCTION public.challenge_report(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not coalesce(is_mgr(), false) then raise exception 'غير مصرح'; end if;
  return jsonb_build_object(
    'spins', (select count(*) from challenge_spins where created_at > now() - make_interval(days => p_days)),
    'accepted', (select count(*) from challenge_spins where status in ('accepted','done') and created_at > now() - make_interval(days => p_days)),
    'done', (select count(*) from challenge_spins where status = 'done' and created_at > now() - make_interval(days => p_days)),
    'points_given', (select coalesce(sum(points),0) from challenge_spins where status = 'done' and created_at > now() - make_interval(days => p_days)),
    'pending', (select count(*) from challenge_spins where status = 'accepted'),
    'by_title', (select coalesce(jsonb_agg(jsonb_build_object('title', title, 'n', n, 'done', d) order by n desc), '[]'::jsonb) from (select title, count(*) n, count(*) filter (where status='done') d from challenge_spins where created_at > now() - make_interval(days => p_days) group by title limit 20) q));
end $function$
;

CREATE OR REPLACE FUNCTION public.challenge_spin(p_appt bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare a appointments; c customers; v_today int; v_max int := p_ref_cfg('challenge_daily_max',1)::int; v_cap int := p_ref_cfg('challenge_month_points',1000)::int;
        v_hours int := p_ref_cfg('challenge_expire_hours',6)::int; v_tot int; v_pick int; v_acc int := 0; d challenge_defs; v_ch challenge_defs; v_month int; v_id bigint; v_open int; v_room int;
begin
  if not p11_cfg_bool('challenge_on', false) then raise exception 'عجلة التحدي مش شغّالة دلوقتي'; end if;
  if not p_challenge_can(p_appt) then raise exception 'العميل ده مش حاضر على تذكرتك'; end if;
  select * into a from appointments where id = p_appt;
  select * into c from customers where id = a.customer_id for update;
  select count(*) into v_open from challenge_spins where customer_id = c.id
     and ((status = 'offered' and created_at > now() - interval '1 hour') or (status = 'accepted' and accepted_at > now() - make_interval(hours => v_hours)));
  if v_open > 0 then raise exception 'العميل ده عنده تحدي لسه مخلصش'; end if;
  select count(*) into v_today from challenge_spins where customer_id = c.id and created_at > now() - interval '1 day';
  if v_today >= v_max then raise exception 'العميل ده وصل للحد الأقصى من لفات التحدي النهارده'; end if;
  select coalesce(sum(points),0) into v_month from challenge_spins where created_at >= date_trunc('month', now()) and status in ('done','accepted');
  v_room := case when v_cap > 0 then greatest(v_cap - v_month, 0) else 2147483647 end;
  select coalesce(sum(weight),0) into v_tot from challenge_defs where active and points <= v_room;
  if v_tot <= 0 then raise exception 'عجلة التحدي مقفولة لحد الشهر الجاي'; end if;
  v_pick := floor(random() * v_tot)::int;
  for d in select * from challenge_defs where active and points <= v_room order by sort, id loop
    v_acc := v_acc + d.weight;
    if v_pick < v_acc then v_ch := d; exit; end if;
  end loop;
  insert into challenge_spins(customer_id, def_id, title, rarity, points) values (c.id, v_ch.id, v_ch.title, v_ch.rarity, v_ch.points) returning id into v_id;
  return jsonb_build_object('id', v_id, 'customer', c.name, 'title', v_ch.title, 'rarity', v_ch.rarity, 'points', v_ch.points);
end $function$
;

CREATE OR REPLACE FUNCTION public.check_in(p_lat double precision DEFAULT NULL::double precision, p_lng double precision DEFAULT NULL::double precision)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_now timestamp; v_sh staff_shifts; v_late int := 0; v_note text; v_leave boolean; v_d int;
begin
  if not has_perm('use_attendance') then raise exception 'غير مصرح'; end if;
  if exists (select 1 from attendance where staff_id = auth.uid() and check_out is null) then raise exception 'إنت مسجل حضور بالفعل'; end if;
  v_d := geo_check(p_lat, p_lng);
  v_now := now() at time zone my_tz();
  select exists (select 1 from staff_leaves l where l.staff_id = auth.uid() and v_now::date between l.from_date and l.to_date) into v_leave;
  select * into v_sh from staff_shifts where staff_id = auth.uid() and weekday = extract(dow from v_now)::int;
  if v_leave then v_note := 'يوم إجازة';
  elsif v_sh.staff_id is not null and v_sh.is_off then v_note := 'يوم إجازة أسبوعية';
  elsif v_sh.staff_id is not null then v_late := greatest(0, floor(extract(epoch from (v_now::time - v_sh.start_time)) / 60)::int); end if;
  insert into attendance(staff_id, late_min, note, in_dist) values (auth.uid(), v_late, v_note, v_d);
  return case when v_note is not null then 'اتسجل حضورك (' || v_note || ')'
              when v_late > 0 then 'اتسجل حضورك - متأخر ' || v_late || ' دقيقة' else 'اتسجل حضورك في الميعاد ✓' end;
end $function$
;

CREATE OR REPLACE FUNCTION public.check_out(p_lat double precision DEFAULT NULL::double precision, p_lng double precision DEFAULT NULL::double precision)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_in timestamptz; v_d int;
begin
  if not has_perm('use_attendance') then raise exception 'غير مصرح'; end if;
  v_d := geo_check(p_lat, p_lng);
  update attendance set check_out = now(), out_dist = v_d
   where id = (select a.id from attendance a where a.staff_id = auth.uid() and a.check_out is null order by a.check_in desc limit 1)
  returning check_in into v_in;
  if not found then raise exception 'مفيش حضور مسجل'; end if;
  return 'اتسجل انصرافك - مدة الشغل ' || round(extract(epoch from now() - v_in) / 3600, 1) || ' ساعة';
end $function$
;

CREATE OR REPLACE FUNCTION public.checkout_invoice(p_customer bigint, p_barber uuid, p_items jsonb, p_discount_pct numeric, p_method text, p_appointment bigint DEFAULT NULL::bigint, p_redemption bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare it jsonb; v_inv bigint; v_sub numeric := 0; v_disc numeric; v_total numeric; v_name text; v_price numeric; v_qty int; v_max numeric;
        v_rd loyalty_redemptions; v_rw loyalty_rewards; v_rdisc numeric := 0; v_c customers; v_mult numeric; v_pts int; v_every int; v_ass uuid; v_apct numeric;
begin
  if not has_perm('use_pos') then raise exception 'غير مصرح'; end if;
  v_max := (setting('max_discount_pct','20'::jsonb))::text::numeric;
  if not is_mgr() and coalesce(p_discount_pct,0) > v_max then raise exception 'أقصى خصم مسموح % بالمية', v_max; end if;
  if p_appointment is not null then
    if p_customer is null then select a.customer_id into p_customer from appointments a where a.id = p_appointment; end if;
    if p_barber is null then select a.barber_id into p_barber from appointments a where a.id = p_appointment; end if;
  end if;
  insert into invoices(customer_id,barber_id,appointment_id,subtotal,discount,total,payment_method) values (p_customer,p_barber,p_appointment,0,0,0,p_method) returning id into v_inv;
  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := coalesce((it->>'qty')::int,1); v_ass := null; v_apct := null;
    if it->>'type' = 'service' then select name, price into v_name, v_price from services where id = (it->>'id')::bigint;
      if nullif(it->>'assistant','') is not null then
        if p_barber is null then raise exception 'اختار الحلاق الأول قبل ما تحدد مساعد'; end if;
        select pr.id, pr.commission_pct into v_ass, v_apct from profiles pr where pr.id = (it->>'assistant')::uuid and pr.role = 'assistant';
        if v_ass is null then raise exception 'المساعد غير صالح'; end if;
      end if;
    else
      update products set stock = stock - v_qty where id = (it->>'id')::bigint returning name, price into v_name, v_price;
      insert into stock_movements(product_id,qty,reason) values ((it->>'id')::bigint,-v_qty,'sale');
    end if;
    insert into invoice_items(invoice_id,item_type,item_id,name,qty,unit_price,assistant_id,assistant_pct) values (v_inv,it->>'type',(it->>'id')::bigint,v_name,v_qty,v_price,v_ass,v_apct);
    v_sub := v_sub + v_price * v_qty;
  end loop;
  v_disc := v_sub * coalesce(p_discount_pct,0) / 100;
  if p_redemption is not null then
    select * into v_rd from loyalty_redemptions where id = p_redemption and status = 'active' and customer_id = p_customer;
    if v_rd.id is null then raise exception 'الكوبون غير صالح'; end if;
    select * into v_rw from loyalty_rewards where id = v_rd.reward_id;
    v_rdisc := case v_rw.kind when 'amount' then v_rw.value when 'pct' then v_sub * v_rw.value / 100
      else coalesce((select ii.unit_price from invoice_items ii where ii.invoice_id = v_inv and ii.item_type = 'service' and ii.item_id = v_rw.service_id limit 1), 0) end;
    if v_rdisc <= 0 then raise exception 'الكوبون ده مش مناسب للفاتورة دي'; end if;
    update loyalty_redemptions set status = 'used', used_at = now(), invoice_id = v_inv where id = p_redemption;
  end if;
  v_disc := least(v_sub, v_disc + v_rdisc); v_total := v_sub - v_disc;
  update invoices set subtotal = v_sub, discount = v_disc, total = v_total where id = v_inv;
  -- خصم المساعد: نسبته (اللي اتسجلت وقت الفاتورة) من اللي الزبون دفعه فعلًا على الخدمة دي (بعد توزيع الخصم)
  update invoice_items set assistant_cut = round(unit_price * qty * (case when v_sub > 0 then (v_sub - v_disc) / v_sub else 0 end) * assistant_pct / 100, 2)
   where invoice_id = v_inv and assistant_id is not null;
  if p_customer is not null then
    select * into v_c from customers where id = p_customer;
    select t.mult into v_mult from loyalty_tier(v_c.lifetime_points) t;
    v_pts := floor(v_total / greatest((setting('points_per_currency','10'::jsonb))::text::numeric, 1) * v_mult)::int;
    if v_pts > 0 then perform add_points(p_customer, v_pts, 'purchase', v_inv, 'فاتورة'); end if;
    update customers set visits = visits + 1 where id = p_customer;
    v_every := greatest((setting('visit_bonus_every','5'::jsonb))::text::int, 1);
    if (v_c.visits + 1) % v_every = 0 then
      perform add_points(p_customer, (setting('visit_bonus_points','100'::jsonb))::text::int, 'visit', v_inv, 'مكافأة ' || (v_c.visits + 1) || ' زيارة'); end if;
  end if;
  if p_appointment is not null then perform p15_complete_ticket(p_appointment); end if;
  return v_inv;
end $function$
;

CREATE OR REPLACE FUNCTION public.claim_birthday_gift()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; v_pts int; b date;
begin
  select * into c from customers where user_id = auth.uid() for update;
  if c.id is null then raise exception 'مفيش حساب عميل'; end if;
  if not coalesce((select (value #>> '{}') <> 'false' from app_settings where key = 'birthday_enabled'), true) then raise exception 'هدية عيد الميلاد متوقفة دلوقتي'; end if;
  v_pts := coalesce((select nullif(value #>> '{}','')::numeric from app_settings where key = 'birthday_points' and jsonb_typeof(value) = 'number'), 50)::int;
  if c.birthday is null then raise exception 'ضيف تاريخ ميلادك الأول'; end if;
  if coalesce(c.birthday_gift_year, 0) = extract(year from current_date)::int then raise exception 'استلمت هدية السنة دي'; end if;
  if not exists (select 1 from invoices i where i.customer_id = c.id) then raise exception 'الهدية متاحة بعد أول زيارة'; end if;
  b := make_date(extract(year from current_date)::int, extract(month from c.birthday)::int, least(extract(day from c.birthday)::int, 28));
  if current_date not between b - 3 and b + 7 then raise exception 'مش معاد الهدية لسه'; end if;
  update customers set birthday_gift_year = extract(year from current_date)::int where id = c.id;
  if v_pts > 0 then perform add_points(c.id, v_pts, 'birthday', null, 'هدية عيد ميلاد'); end if;
  return v_pts;
end $function$
;

CREATE OR REPLACE FUNCTION public.claim_login(p_phone text, p_code text, p_new_pw text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare r login_codes;
begin
  if p_phone !~ '^01[0-9]{9}$' or p_code !~ '^[0-9]{6}$' or length(coalesce(p_new_pw,'')) < 32 then return false; end if;
  select * into r from login_codes where phone=p_phone for update;
  if not found or r.expires_at < now() or r.attempts >= 5 then return false; end if;
  update login_codes set attempts = attempts + 1 where phone=p_phone;
  if r.code_hash <> crypt(p_code, r.code_hash) then return false; end if;
  update auth.users set encrypted_password = crypt(p_new_pw, gen_salt('bf')), updated_at = now()
   where email = p_phone||'@c.abu-yousef-salon.com';
  if not found then return false; end if;
  delete from login_codes where phone=p_phone;
  return true;
end $function$
;

CREATE OR REPLACE FUNCTION public.claim_social_follow(p_platform text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_c bigint;
begin
  if p_platform not in ('tiktok','instagram','facebook') then raise exception 'منصة غير معروفة'; end if;
  select id into v_c from customers where user_id = auth.uid() and guardian_id is null;
  if v_c is null then raise exception 'سجّل بياناتك الأول'; end if;
  insert into social_follow_claims(customer_id, platform) values (v_c, p_platform) on conflict (customer_id, platform) do nothing;
end $function$
;

CREATE OR REPLACE FUNCTION public.clean_perm_overrides()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare p record; d jsonb; k text; np jsonb; n int := 0; keys int := 0; removed int;
begin
  if not is_owner() then raise exception 'للمالك فقط'; end if;
  for p in select id, role, perms from profiles where role in ('cashier','barber','assistant') and perms is not null and perms <> '{}'::jsonb loop
    d := perm_defaults(p.role); np := p.perms; removed := 0;
    for k in select jsonb_object_keys(p.perms) loop
      continue when k in ('use_cafe','cafe_only') or k like 'mg\_%';
      continue when jsonb_typeof(p.perms->k) <> 'boolean';
      if (p.perms->k)::boolean = coalesce((d->>k)::boolean, false) then np := np - k; removed := removed + 1; end if;
    end loop;
    if removed > 0 then
      update profiles set perms = np where id = p.id;
      n := n + 1; keys := keys + removed;
    end if;
  end loop;
  insert into settings_history(key, old_value, new_value, reason, changed_by)
    values ('clean_perm_overrides', null, jsonb_build_object('staff', n, 'keys', keys), 'شيل استثناءات مطابقة لافتراضي الدور', auth.uid());
  return jsonb_build_object('staff', n, 'keys', keys);
end $function$
;

CREATE OR REPLACE FUNCTION public.close_day(p_day date, p_counted_cash numeric, p_counted_card numeric, p_counted_wallet numeric, p_opening numeric, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare f jsonb; v_open numeric; v_ec numeric; v_ecard numeric; v_ew numeric; v_row cash_closings; v_today date := (now() at time zone my_tz())::date;
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  if p_day is null or p_day > v_today then raise exception 'مينفعش تقفل يوم لسه ما جاش'; end if;
  if not is_mgr() and p_day <> v_today then raise exception 'قفل الأيام اللي فاتت للمالك بس'; end if;
  if p_counted_cash is null or p_counted_card is null or p_counted_wallet is null or least(p_counted_cash,p_counted_card,p_counted_wallet) < 0 then
    raise exception 'اكتب الكاش والكارت والمحفظة (اكتب 0 لو مفيش)'; end if;
  if exists (select 1 from cash_closings c where c.day = p_day) then raise exception 'اليوم ده اتقفل قبل كده'; end if;
  f := day_figures(p_day);
  v_open := case when p_opening is not null and is_mgr() then p_opening else (f->>'opening')::numeric end;
  v_ec := expected_cash_of(f, v_open); v_ecard := (f->>'card_sales')::numeric; v_ew := (f->>'wallet_sales')::numeric;
  insert into cash_closings(day, opening, expected_cash, expected_card, expected_wallet, counted_cash, counted_card, counted_wallet,
                            diff_cash, diff_card, diff_wallet, breakdown, note)
  values (p_day, v_open, v_ec, v_ecard, v_ew, p_counted_cash, p_counted_card, p_counted_wallet,
          p_counted_cash - v_ec, p_counted_card - v_ecard, p_counted_wallet - v_ew, f, nullif(btrim(coalesce(p_note,'')),''))
  returning * into v_row;
  update business_days set closed_at = biz_stamp(now()), closed_by = auth.uid() where day = p_day and closed_at is null; /* p24b_close */ /* p29_close_stamp */
  return to_jsonb(v_row);
end $function$
;

CREATE OR REPLACE FUNCTION public.close_day_preview(p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare f jsonb; s timestamptz; e timestamptz; big jsonb; pend int; upc int; v_open numeric;
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  f := day_figures(p_day);
  s := coalesce(p24b_start(p_day), p_day::timestamptz);
  select coalesce(b.closed_at, now()) into e from business_days b where b.day = p_day;
  e := coalesce(e, now());
  select coalesce(jsonb_agg(jsonb_build_object('kind', u.k, 'who', u.w, 'amount', u.a, 'note', u.n) order by u.a desc), '[]'::jsonb) into big
  from (
    select * from (
      select 'سلفة موظف'::text k, p.full_name::text w, t.amount a, t.note::text n
        from staff_transactions t join profiles p on p.id = t.staff_id
       where t.kind = 'advance' and t.created_at >= s and t.created_at <= e
      union all
      select 'مصروف', x.category::text, x.amount, x.note::text
        from expenses x where x.spent_on = p_day and x.paid_from = 'drawer' and x.purchase_id is null
      union all
      select case m.kind when 'withdraw' then 'سحب من الدرج' else 'إضافة للدرج' end, ''::text, m.amount, m.note::text
        from cash_moves m where m.day = p_day
    ) z where z.a >= 300 order by z.a desc limit 6
  ) u;
  select count(*) filter (where a.status in ('checked_in','in_service')), count(*) filter (where a.status = 'upcoming')
    into pend, upc from appointments a where a.day = p_day;
  v_open := (f->>'opening')::numeric;
  return jsonb_build_object('figures', f, 'opening', v_open, 'expected_cash', expected_cash_of(f, v_open),
                            'big', big, 'pending', coalesce(pend,0), 'upcoming', coalesce(upc,0));
end $function$
;

CREATE OR REPLACE FUNCTION public.close_stale_ticket(p_id bigint)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments;
begin
  if not (can_use_pos() or has_perm('manage_appts') or is_mgr()) then raise exception 'غير مصرح'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if a.status::text <> 'in_service' then raise exception 'التذكرة دي مش عالقة'; end if;
  if a.day >= p16_today() then raise exception 'ده لسه تذكرة النهارده — استخدم زرار «انتهت»'; end if;
  if exists (select 1 from invoices i where i.appointment_id = a.id) then
    update appointments set status = 'done', finished_at = coalesce(finished_at, now()) where id = p_id;
    return 'done';
  end if;
  update appointments set status = 'cancelled' where id = p_id;
  return 'cancelled';
end $function$
;

CREATE OR REPLACE FUNCTION public.company_by_code(p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c companies;
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  select * into c from companies where code = upper(regexp_replace(coalesce(p_code,''), '\s', '', 'g'));
  if not found then return null; end if;
  return jsonb_build_object('id', c.id, 'name', c.name, 'pct', c.discount_pct);
end $function$
;

CREATE OR REPLACE FUNCTION public.company_join(p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c companies; v_cu bigint;
begin
  if auth.uid() is null then raise exception 'سجّل دخول الأول'; end if;
  select id into v_cu from customers where user_id = auth.uid() limit 1;
  if v_cu is null then raise exception 'حساب العميل غير موجود'; end if;
  select * into c from companies where code = upper(regexp_replace(coalesce(p_code,''), '\s', '', 'g'));
  if not found or not c.active or c.starts_on > (now() at time zone 'Africa/Cairo')::date
     or (c.ends_on is not null and c.ends_on < (now() at time zone 'Africa/Cairo')::date) then
    raise exception 'الكود غير صحيح أو الاتفاق منتهي';
  end if;
  update customers set company_id = c.id, company_linked_at = now(), company_linked_by = null where id = v_cu;
  return jsonb_build_object('id', c.id, 'name', c.name, 'pct', c.discount_pct);
end $function$
;

CREATE OR REPLACE FUNCTION public.company_leave()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null then raise exception 'سجّل دخول الأول'; end if;
  update customers set company_id = null, company_linked_at = null, company_linked_by = null where user_id = auth.uid();
end $function$
;

CREATE OR REPLACE FUNCTION public.company_link_customer(p_customer bigint, p_company bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  if p_company is not null and not exists (select 1 from companies where id = p_company and active) then raise exception 'الشركة مش متاحة'; end if;
  update customers set company_id = p_company, company_linked_at = case when p_company is null then null else now() end,
         company_linked_by = case when p_company is null then null else auth.uid() end
   where id = p_customer;
  if not found then raise exception 'العميل غير موجود'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.company_list()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', c.id, 'name', c.name, 'code', case when is_mgr() then c.code else null end, 'pct', c.discount_pct,
      'max', c.max_per_invoice, 'start', c.starts_on, 'end', c.ends_on, 'active', c.active,
      'bundles', c.on_bundles, 'limit', c.monthly_limit, 'notes', c.notes,
      'valid', c.active and c.starts_on <= (now() at time zone 'Africa/Cairo')::date
               and (c.ends_on is null or c.ends_on >= (now() at time zone 'Africa/Cairo')::date),
      'excluded', coalesce((select jsonb_agg(e.service_id) from company_excluded_services e where e.company_id = c.id), '[]'::jsonb),
      'members', (select count(*) from customers u where u.company_id = c.id))
    order by c.active desc, c.name) from companies c), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.company_report(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_f timestamptz := (coalesce(p_from, date '2000-01-01')::timestamp at time zone 'Africa/Cairo');
        v_t timestamptz := ((coalesce(p_to, date '2100-01-01') + 1)::timestamp at time zone 'Africa/Cairo');
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(x order by (x->>'discounts')::numeric desc) from (
    select jsonb_build_object(
      'id', c.id, 'name', c.name, 'pct', c.discount_pct, 'active', c.active,
      'members', (select count(*) from customers u where u.company_id = c.id),
      'beneficiaries', (select count(distinct i.customer_id) from invoices i where i.company_id = c.id and i.created_at >= v_f and i.created_at < v_t),
      'uses', (select count(*) from invoices i where i.company_id = c.id and i.created_at >= v_f and i.created_at < v_t),
      'gross', coalesce((select sum(i.subtotal) from invoices i where i.company_id = c.id and i.created_at >= v_f and i.created_at < v_t), 0),
      'discounts', coalesce((select sum(i.company_discount) from invoices i where i.company_id = c.id and i.created_at >= v_f and i.created_at < v_t), 0),
      'net', coalesce((select sum(i.total) from invoices i where i.company_id = c.id and i.created_at >= v_f and i.created_at < v_t), 0),
      'top', coalesce((select jsonb_agg(jsonb_build_object('name', t.name, 'qty', t.q) order by t.q desc) from (
          select ii.name, sum(ii.qty) q from invoice_items ii join invoices i on i.id = ii.invoice_id
           where i.company_id = c.id and i.created_at >= v_f and i.created_at < v_t and ii.item_type = 'service'
           group by ii.name order by sum(ii.qty) desc limit 5) t), '[]'::jsonb)
    ) x from companies c) q), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.company_save(p_id bigint, p_name text, p_code text, p_pct numeric, p_max numeric, p_start date, p_end date, p_active boolean, p_bundles boolean, p_limit integer, p_notes text, p_excluded bigint[])
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; v_code text := upper(regexp_replace(coalesce(p_code,''), '\s', '', 'g'));
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if coalesce(trim(p_name),'') = '' then raise exception 'اسم الشركة مطلوب'; end if;
  if p_pct is null or p_pct <= 0 or p_pct > 100 then raise exception 'نسبة الخصم غير صحيحة'; end if;
  if p_end is not null and p_start is not null and p_end < p_start then raise exception 'تاريخ النهاية قبل البداية'; end if;
  if v_code = '' then v_code := 'C' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 5)); end if;
  if p_id is null then
    insert into companies(name, code, discount_pct, max_per_invoice, starts_on, ends_on, active, on_bundles, monthly_limit, notes, created_by)
    values (trim(p_name), v_code, p_pct, p_max, coalesce(p_start, (now() at time zone 'Africa/Cairo')::date), p_end,
            coalesce(p_active, true), coalesce(p_bundles, true), p_limit, nullif(trim(coalesce(p_notes,'')),''), auth.uid())
    returning id into v_id;
  else
    update companies set name = trim(p_name), code = v_code, discount_pct = p_pct, max_per_invoice = p_max,
      starts_on = coalesce(p_start, starts_on), ends_on = p_end, active = coalesce(p_active, active),
      on_bundles = coalesce(p_bundles, on_bundles), monthly_limit = p_limit, notes = nullif(trim(coalesce(p_notes,'')),'')
     where id = p_id returning id into v_id;
    if v_id is null then raise exception 'الشركة غير موجودة'; end if;
  end if;
  delete from company_excluded_services where company_id = v_id;
  insert into company_excluded_services(company_id, service_id)
    select v_id, s from unnest(coalesce(p_excluded, '{}')) s where exists (select 1 from services where id = s)
    on conflict do nothing;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.confirm_arrival(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments;
begin
  if not p15_can_touch(p_id) then raise exception 'غير مصرح'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if a.status::text <> 'upcoming' then raise exception 'التذكرة دي مش في الانتظار'; end if;
  if a.called_at is null and not (is_mgr() or has_perm('manage_appts')) then
    raise exception 'نادي على العميل الأول'; end if;
  update appointments set status = 'checked_in' where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.current_period()
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select case when t >= '06:00' and t < '12:00' then 'morning' when t >= '12:00' and t < '17:00' then 'afternoon'
              when t >= '17:00' then 'evening' else 'night' end
  from (select (now() at time zone my_tz())::time t) x $function$
;

CREATE OR REPLACE FUNCTION public.customer_merge(p_keep bigint, p_drop bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare k customers; d customers; f record; v_n int; v_moved jsonb := '{}'::jsonb;
  v_fin text[] := array['invoices', 'appointments', 'loyalty_ledger', 'loyalty_redemptions', 'reviews', 'open_invoices', 'late_requests'];
begin
  if not is_mgr() then raise exception 'الدمج للمالك أو المدير بس'; end if;
  if p_keep is null or p_drop is null or p_keep = p_drop then raise exception 'اختار عميلين مختلفين'; end if;
  perform 1 from customers where id in (p_keep, p_drop) order by id for update;
  select * into k from customers where id = p_keep;
  select * into d from customers where id = p_drop;
  if k.id is null or d.id is null then raise exception 'العميل مش موجود'; end if;
  if k.user_id is not null and d.user_id is not null then raise exception 'الاتنين عندهم حساب تطبيق مختلف — مينفعش دمج'; end if;
  if exists (select 1 from customers where id = p_keep and guardian_id = p_drop) or exists (select 1 from customers where id = p_drop and guardian_id = p_keep) then
    raise exception 'العميلين مرتبطين كولي أمر وتابع — مينفعش دمج'; end if;
  if exists (select 1 from open_invoices where customer_id = p_drop) then raise exception 'المكرر عنده فاتورة مفتوحة. اقفلها الأول'; end if;

  -- أرشيف كامل للمكرر قبل أي تغيير
  insert into deletion_log(table_name, row_id, row_data, extra, deleted_by)
    values ('customers_merged', p_drop::text, to_jsonb(d), jsonb_build_object('merged_into', p_keep, 'keep_before', to_jsonb(k)), auth.uid());

  -- فك ربط حساب التطبيق من المكرر (الفريد على user_id) قبل ما ننقله
  if d.user_id is not null then update customers set user_id = null where id = p_drop; end if;

  -- نقل كل الجداول المرتبطة بالعميل (ديناميكي، يشمل أي جدول يتضاف بعدين)
  for f in
    select c.conrelid::regclass::text as tbl, a.attname::text as col, c.conrelid::regclass::oid as oid
      from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
     where c.contype = 'f' and c.confrelid = 'public.customers'::regclass and c.conrelid <> 'public.customers'::regclass
       and c.conrelid <> 'public.customer_phones'::regclass
  loop
    begin
      execute format('update %s set %I = $1 where %I = $2', f.tbl, f.col, f.col) using p_keep, p_drop;
      get diagnostics v_n = row_count;
    exception when unique_violation then
      if split_part(f.tbl, '.', 2) = any (v_fin) or f.tbl = any (v_fin) then raise; end if;
      -- جدول غير مالي فيه تعارض (إعدادات/تذكيرات مكررة): نسيب بيانات الأساسي ونشيل بتاعة المكرر
      execute format('delete from %s where %I = $1', f.tbl, f.col) using p_drop;
      get diagnostics v_n = row_count;
      v_n := -v_n;
    end;
    if v_n <> 0 then v_moved := v_moved || jsonb_build_object(f.tbl, v_n); end if;
  end loop;

  update customers set referred_by = p_keep where referred_by = p_drop and id <> p_keep;
  update customers set referred_by = null where id = p_keep and referred_by = p_drop;
  update customers set guardian_id = p_keep where guardian_id = p_drop and id <> p_keep;

  update customers set points = coalesce(points, 0) + coalesce(d.points, 0),
         lifetime_points = coalesce(lifetime_points, 0) + coalesce(d.lifetime_points, 0),
         visits = coalesce(visits, 0) + coalesce(d.visits, 0),
         user_id = coalesce(user_id, d.user_id),
         avatar = coalesce(avatar, d.avatar), birthday = coalesce(birthday, d.birthday),
         guardian_id = coalesce(guardian_id, d.guardian_id), company_id = coalesce(company_id, d.company_id),
         referred_by = coalesce(referred_by, d.referred_by), referral_rewarded_at = coalesce(referral_rewarded_at, d.referral_rewarded_at)
   where id = p_keep;

  delete from customers where id = p_drop;
  -- رقم المكرر بقى رقم تاني للأساسي (+ أي أرقام تانية كانت للمكرر)
  update customer_phones set customer_id = p_keep where customer_id = p_drop;
  if d.phone is not null and d.phone <> '' and d.phone is distinct from k.phone then
    insert into customer_phones(phone, customer_id, note) values (d.phone, p_keep, 'دمج عميل مكرر') on conflict (phone) do nothing;
  end if;
  return jsonb_build_object('ok', true, 'keep', p_keep, 'moved', v_moved, 'points_added', coalesce(d.points, 0), 'visits_added', coalesce(d.visits, 0), 'alias', d.phone);
end $function$
;

CREATE OR REPLACE FUNCTION public.customer_phone_add(p_customer bigint, p_phone text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_ph text := regexp_replace(translate(coalesce(p_phone, ''), '٠١٢٣٤٥٦٧٨٩', '0123456789'), '\D', '', 'g');
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح (11 رقم ويبدأ بـ 01)'; end if;
  if not exists (select 1 from customers where id = p_customer) then raise exception 'العميل مش موجود'; end if;
  if exists (select 1 from customers where phone = v_ph and id = p_customer) then raise exception 'ده الرقم الأساسي للعميل'; end if;
  if exists (select 1 from customer_phones where phone = v_ph) then raise exception 'الرقم ده مسجل كرقم تاني لعميل'; end if;
  insert into customer_phones(phone, customer_id) values (v_ph, p_customer);
end $function$
;

CREATE OR REPLACE FUNCTION public.customer_phone_remove(p_phone text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_mgr() then raise exception 'للمالك أو المدير بس'; end if;
  delete from customer_phones where phone = p_phone;
end $function$
;

CREATE OR REPLACE FUNCTION public.customers_overview()
 RETURNS TABLE(id bigint, name text, phone text, points integer, lifetime_points integer, visits integer, spent numeric, last_visit timestamp with time zone, joined timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select c.id, c.name, c.phone, c.points, c.lifetime_points, c.visits,
    coalesce((select sum(i.total) from invoices i where i.customer_id = c.id), 0),
    (select max(i.created_at) from invoices i where i.customer_id = c.id), c.created_at
  from customers c where is_mgr() or has_perm('view_customers') order by 6 desc, 2 $function$
;

CREATE OR REPLACE FUNCTION public.dash_bucket(t timestamp without time zone, g text)
 RETURNS timestamp without time zone
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select case g when 'day' then date_trunc('day', t)
                when 'week' then date_trunc('week', t + interval '2 days') - interval '2 days'
                else date_trunc('month', t) end $function$
;

CREATE OR REPLACE FUNCTION public.day_figures(p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare f jsonb := day_figures_salon(p_day); v_tz text := my_tz(); cc numeric; cd numeric; cw numeric; ce numeric; cp numeric;
begin
  select coalesce(sum(total) filter (where payment_method = 'cash'),0), coalesce(sum(total) filter (where payment_method = 'card'),0),
         coalesce(sum(total) filter (where payment_method = 'wallet'),0)
    into cc, cd, cw from cafe_sales s where s.status = 'paid' and p24b_in_day(s.created_at, p_day, v_tz);
  select coalesce(sum(amount),0) into ce from cafe_expenses e where e.spent_on = p_day and e.paid_from = 'drawer' and e.purchase_id is null;
  select coalesce(sum(total),0) into cp from cafe_purchases p where p.bought_on = p_day and p.paid_from = 'drawer';
  return f || jsonb_build_object(
    'cash_sales',   (f->>'cash_sales')::numeric + cc, 'card_sales', (f->>'card_sales')::numeric + cd, 'wallet_sales', (f->>'wallet_sales')::numeric + cw,
    'exp_cash',     (f->>'exp_cash')::numeric + ce,   'pur_cash',   (f->>'pur_cash')::numeric + cp,
    'cafe_cash', cc, 'cafe_card', cd, 'cafe_wallet', cw, 'cafe_exp_cash', ce, 'cafe_pur_cash', cp);
end $function$
;

CREATE OR REPLACE FUNCTION public.day_figures_salon(p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); r jsonb;
begin
  select jsonb_build_object(
    'invoices', (select count(*) from invoices i where p24b_in_day(i.created_at, p_day, v_tz)),
    'cash_sales', (select coalesce(sum(i.total),0) from invoices i where p24b_in_day(i.created_at, p_day, v_tz) and i.payment_method = 'cash'),
    'card_sales', (select coalesce(sum(i.total),0) from invoices i where p24b_in_day(i.created_at, p_day, v_tz) and i.payment_method = 'card'),
    'wallet_sales', (select coalesce(sum(i.total),0) from invoices i where p24b_in_day(i.created_at, p_day, v_tz) and i.payment_method = 'wallet'),
    'exp_cash', (select coalesce(sum(e.amount),0) from expenses e where e.spent_on = p_day and e.paid_from = 'drawer' and e.purchase_id is null),
    'pur_cash', (select coalesce(sum(p.paid),0) from purchases p where p.bought_on = p_day and p.paid_from = 'drawer'),
    'sup_cash', (select coalesce(sum(s.amount),0) from supplier_payments s where s.paid_on = p_day and s.paid_from = 'drawer'),
    'sal_cash', (select coalesce(sum(s.amount),0) from salary_payments s where s.paid_on = p_day and s.paid_from = 'drawer'),
    'adv_cash', (select coalesce(sum(t.amount),0) from staff_transactions t where t.kind = 'advance' and p24b_in_day(t.created_at, p_day, v_tz)),
    'moves_out', (select coalesce(sum(m.amount),0) from cash_moves m where m.day = p_day and m.kind = 'withdraw'),
    'moves_in', (select coalesce(sum(m.amount),0) from cash_moves m where m.day = p_day and m.kind = 'deposit'),
    'opening', coalesce((select c.counted_cash from cash_closings c where c.day < p_day order by c.day desc limit 1), 0)
  ) into r;
  return r;
end $function$
;

CREATE OR REPLACE FUNCTION public.day_prev_out(p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.day_report(p_day date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return day_report_core(coalesce(p_day, (now() at time zone my_tz())::date));
end $function$
;

CREATE OR REPLACE FUNCTION public.day_report_core(p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_tz text := my_tz(); v_fig jsonb; v_inv record; v_void int; v_voidsum numeric;
  v_exp numeric; v_att int; v_late int; v_lateMin int; v_absent jsonb; v_stale int; v_lowM jsonb; v_lowP jsonb;
  v_apr int; v_closed boolean; v_cl cash_closings; v_alerts jsonb := '[]'::jsonb; v_pct numeric;
  v_now timestamp := now() at time zone my_tz(); v_today boolean := (now() at time zone my_tz())::date = p_day;
begin
  v_fig := day_figures(p_day);
  select count(*) n, coalesce(sum(total), 0) total, coalesce(sum(subtotal), 0) subtotal, coalesce(sum(discount), 0) disc,
         coalesce(sum(company_discount), 0) cdisc, coalesce(sum(unpaid), 0) unpaid, count(*) filter (where unpaid > 0) unpaid_n
    into v_inv from invoices where p24b_in_day(created_at, p_day, v_tz);
  select count(*), coalesce(sum(nullif(row_data->>'total', '')::numeric), 0) into v_void, v_voidsum
    from deletion_log where table_name = 'invoices' and p24b_in_day(deleted_at, p_day, v_tz);
  select coalesce(sum(amount), 0) into v_exp from expenses where spent_on = p_day;
  select count(distinct staff_id), count(*) filter (where late_min > 0), coalesce(sum(late_min), 0)
    into v_att, v_late, v_lateMin from attendance where (check_in at time zone v_tz)::date = p_day;
  v_absent := '[]'::jsonb;
  if v_today then
    select coalesce(jsonb_agg(p.full_name order by p.full_name), '[]'::jsonb) into v_absent
      from staff_shifts s join profiles p on p.id = s.staff_id
     where s.weekday = extract(dow from p_day)::int and not s.is_off and s.start_time < v_now::time - interval '60 minutes'
       and p.role::text not in ('owner', 'customer')
       and not exists (select 1 from attendance a where a.staff_id = s.staff_id and (a.check_in at time zone v_tz)::date = p_day)
       and not exists (select 1 from staff_leaves l where l.staff_id = s.staff_id and p_day between l.from_date and l.to_date);
  end if;
  select count(*) into v_stale from open_invoices where opened_at < now() - interval '3 hours';
  select coalesce(jsonb_agg(name order by name), '[]'::jsonb) into v_lowM from (select name from materials where active and min_stock > 0 and stock <= min_stock limit 8) x;
  select coalesce(jsonb_agg(name order by name), '[]'::jsonb) into v_lowP from (select name from products where active and min_stock > 0 and stock <= min_stock limit 8) x;
  select (select count(*) from discount_requests where status = 'pending') + (select count(*) from approval_requests where status = 'pending') into v_apr;
  select * into v_cl from cash_closings where day = p_day order by id desc limit 1;
  v_closed := v_cl.id is not null;
  v_pct := case when v_inv.subtotal > 0 then round(v_inv.disc / v_inv.subtotal * 100, 1) else 0 end;

  -- التنبيهات (كل واحد ليه سبب واضح من الأرقام)
  if v_void >= 1 then v_alerts := v_alerts || jsonb_build_object('level', case when v_void >= 3 then 'high' else 'warn' end, 'text', v_void || ' فاتورة اتلغت النهارده بإجمالي ' || v_voidsum || ' ج'); end if;
  if v_pct >= 15 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'text', 'نسبة الخصومات ' || v_pct || '% من المبيعات (قبل الخصم)'); end if;
  if v_inv.unpaid_n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'text', v_inv.unpaid_n || ' فاتورة فيها مبلغ آجل بإجمالي ' || v_inv.unpaid || ' ج'); end if;
  if v_stale > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'text', v_stale || ' فاتورة مفتوحة من أكتر من 3 ساعات'); end if;
  if jsonb_array_length(v_absent) > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'text', 'لسه ماسجلوش حضور: ' || (select string_agg(x, '، ') from jsonb_array_elements_text(v_absent) x)); end if;
  if jsonb_array_length(v_lowM) + jsonb_array_length(v_lowP) > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'text', 'مخزون وصل للحد الأدنى: ' || (select string_agg(x, '، ') from (select jsonb_array_elements_text(v_lowM) x union all select jsonb_array_elements_text(v_lowP)) q)); end if;
  if v_apr > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'text', v_apr || ' طلب موافقة مستني قرارك'); end if;
  if v_closed and (coalesce(v_cl.diff_cash, 0) <> 0) then v_alerts := v_alerts || jsonb_build_object('level', 'high', 'text', 'فرق في جرد الكاش: ' || v_cl.diff_cash || ' ج'); end if;
  if v_today and not v_closed and v_now::time >= time '23:30' then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'text', 'اليوم لسه ما اتقفلش في الخزنة'); end if;

  return jsonb_build_object('day', p_day, 'closed', v_closed, 'figures', v_fig,
    'sales', jsonb_build_object('invoices', v_inv.n, 'total', v_inv.total, 'subtotal', v_inv.subtotal, 'discount', v_inv.disc, 'discount_pct', v_pct, 'company_discount', v_inv.cdisc, 'unpaid', v_inv.unpaid),
    'voids', jsonb_build_object('count', v_void, 'total', v_voidsum),
    'expenses', v_exp,
    'attendance', jsonb_build_object('present', v_att, 'late', v_late, 'late_min', v_lateMin, 'absent', v_absent),
    'open_stale', v_stale, 'low_stock', jsonb_build_object('materials', v_lowM, 'products', v_lowP),
    'pending_approvals', v_apr,
    'closing', case when v_closed then jsonb_build_object('diff_cash', v_cl.diff_cash, 'diff_card', v_cl.diff_card, 'diff_wallet', v_cl.diff_wallet) end,
    'alerts', v_alerts);
end $function$
;

CREATE OR REPLACE FUNCTION public.day_report_push()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_day date := (now() at time zone my_tz())::date; r jsonb; v_body text; v_n int;
begin
  if (now() at time zone my_tz())::time < time '23:00' then return 0; end if;
  insert into day_report_runs(day) values (v_day) on conflict do nothing;
  if not found then return 0; end if;
  r := day_report_core(v_day);
  v_n := jsonb_array_length(r->'alerts');
  v_body := 'مبيعات ' || (r->'sales'->>'total') || ' ج (' || (r->'sales'->>'invoices') || ' فاتورة) · مصروفات ' || (r->>'expenses') || ' ج'
            || case when v_n > 0 then ' · ' || v_n || ' تنبيه' else ' · مفيش تنبيهات ✓' end;
  begin
    perform push_send(push_staff_ids(array['owner'], null, null), 'ملخص اليوم', v_body, 'day', 'dayrep_' || v_day, false);
  exception when others then null;
  end;
  return 1;
end $function$
;

CREATE OR REPLACE FUNCTION public.day_summary(p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare f jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  f := day_figures(p_day);
  return f || jsonb_build_object('expected_cash', expected_cash_of(f, (f->>'opening')::numeric),
    'closed', exists (select 1 from cash_closings c where c.day = p_day));
end $function$
;

CREATE OR REPLACE FUNCTION public.debt_add(p_customer bigint, p_name text, p_phone text, p_amount numeric, p_note text DEFAULT NULL::text, p_date date DEFAULT NULL::date)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_nm text := nullif(btrim(coalesce(p_name, '')), ''); v_ph text := nullif(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), ''); v_id bigint; v_at timestamptz;
begin
  if not coalesce(is_mgr(), false) then raise exception 'تسجيل دين يدوي للمدير بس'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'اكتب مبلغ الدين'; end if;
  if p_customer is null and v_nm is null then raise exception 'اختار العميل أو اكتب اسمه'; end if;
  if p_customer is not null and not exists (select 1 from customers where id = p_customer) then raise exception 'العميل مش موجود'; end if;
  if p_date is not null and p_date > (now() at time zone my_tz())::date then raise exception 'تاريخ الدين في المستقبل'; end if;
  v_at := case when p_date is null then now() else (p_date::timestamp + time '12:00') at time zone my_tz() end;
  insert into invoices(customer_id, subtotal, discount, total, payment_method, unpaid, debtor_name, debtor_phone, created_at)
  values (p_customer, 0, 0, 0, 'cash', round(p_amount, 2), v_nm, v_ph, v_at) returning id into v_id;
  if nullif(btrim(coalesce(p_note, '')), '') is not null then
    begin insert into audit_log(table_name, op, row_id, actor, summary) values ('invoices', 'debt_add', v_id::text, auth.uid(), left('دين يدوي: ' || p_note, 200)); exception when others then null; end;
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.debt_collect(p_invoice bigint, p_amount numeric, p_method text DEFAULT 'cash'::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare i invoices; v_rem numeric; v_new bigint;
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  if p_method not in ('cash', 'card', 'wallet') then raise exception 'طريقة الدفع غير صحيحة'; end if;
  select * into i from invoices where id = p_invoice for update;
  if not found or i.unpaid <= 0 then raise exception 'مفيش دين على الفاتورة دي'; end if;
  select i.unpaid - coalesce(sum(x.total), 0) into v_rem from invoices x where x.settles_invoice = i.id;
  if p_amount is null or p_amount <= 0 then raise exception 'اكتب مبلغ السداد'; end if;
  if p_amount > v_rem + 0.004 then raise exception 'المبلغ (%) أكبر من المتبقي (%)', p_amount, v_rem; end if;
  insert into invoices(customer_id, barber_id, subtotal, discount, total, payment_method, settles_invoice, debtor_name, debtor_phone)
  values (i.customer_id, i.barber_id, round(p_amount, 2), 0, round(p_amount, 2), p_method, i.id, i.debtor_name, i.debtor_phone)
  returning id into v_new;
  return v_new;
end $function$
;

CREATE OR REPLACE FUNCTION public.debts_list(p_customer bigint DEFAULT NULL::bigint)
 RETURNS TABLE(invoice_id bigint, no bigint, created_at timestamp with time zone, customer_id bigint, name text, phone text, barber text, unpaid numeric, collected numeric, remaining numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  return query
  select i.id, i.no, i.created_at, i.customer_id, coalesce(c.name, i.debtor_name, '—')::text,
         coalesce(c.phone, i.debtor_phone)::text, b.full_name::text, i.unpaid,
         coalesce(s.t, 0)::numeric, (i.unpaid - coalesce(s.t, 0))::numeric
    from invoices i
    left join customers c on c.id = i.customer_id
    left join profiles b on b.id = i.barber_id
    left join lateral (select sum(x.total) t from invoices x where x.settles_invoice = i.id) s on true
   where i.unpaid > 0 and i.unpaid - coalesce(s.t, 0) > 0.004
     and (p_customer is null or i.customer_id = p_customer)
   order by i.created_at;
end $function$
;

CREATE OR REPLACE FUNCTION public.decide_discount(p_id bigint, p_ok boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r discount_requests;
begin
  if not can_approve_disc() then raise exception 'مش معاك صلاحية الموافقة'; end if;
  select * into r from discount_requests where id=p_id for update;
  if not found or r.status<>'pending' then raise exception 'الطلب ده اتقفل أو مش موجود'; end if;
  if p_ok then
    if r.requested_by=auth.uid() and not is_mgr() then raise exception 'مينفعش توافق على طلبك بنفسك'; end if;
    if r.pct > my_disc_limit() then raise exception 'الخصم ده فوق حدّك'; end if;
  end if;
  update discount_requests set status=case when p_ok then 'approved' else 'rejected' end, decided_by=auth.uid(), decided_at=now() where id=p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.decide_late_request(p_id bigint, p_approve boolean, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r late_requests%rowtype; t jsonb; v_note text := nullif(btrim(coalesce(p_note,'')), '');
begin
  if not (coalesce(p11_is_manager(), false) or coalesce(p11_perm('approve_late_booking'), false)) then raise exception 'غير مصرح'; end if;
  select * into r from late_requests where id = p_id for update;
  if not found then raise exception 'الطلب مش موجود'; end if;
  if r.status <> 'pending' then raise exception 'الطلب اتقرر عليه قبل كده'; end if;
  if p_approve then
    perform set_config('app.late_ok', '1', true);
    t := p14_make_ticket(r.customer_id, r.barber_id, r.day, r.period, r.services, 'upcoming'::appt_status, 'late_approved');
    perform set_config('app.late_ok', '0', true);
    if coalesce((t->>'existing')::boolean, false) then raise exception 'العميل عنده حجز نشط، مينفعش يتفتح له حجز تاني'; end if;
    update late_requests set status = 'approved', decided_by = auth.uid(), decided_at = now(), decision_note = v_note,
           appointment_id = (t->>'id')::bigint where id = r.id;
  else
    if v_note is null or char_length(v_note) < 2 then raise exception 'اكتب سبب الرفض'; end if;
    update late_requests set status = 'rejected', decided_by = auth.uid(), decided_at = now(), decision_note = v_note where id = r.id;
  end if;
  return jsonb_build_object('ok', true, 'status', case when p_approve then 'approved' else 'rejected' end, 'ticket', t);
end $function$
;

CREATE OR REPLACE FUNCTION public.decide_redeem(p_id bigint, p_approve boolean, p_note text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare q redeem_requests; v_code text;
begin
  if not p17_can_approve_redeem() then raise exception 'غير مصرح'; end if;
  select * into q from redeem_requests where id = p_id for update;
  if not found or q.status <> 'pending' then raise exception 'الطلب ده اتعالج قبل كده'; end if;
  if p_approve then
    v_code := p17_core_redeem(q.customer_id, q.reward_id);
    update redeem_requests set status = 'approved', code = v_code, decided_at = now(), decided_by = auth.uid() where id = p_id;
    return v_code;
  end if;
  update redeem_requests set status = 'rejected', note = nullif(trim(p_note), ''), decided_at = now(), decided_by = auth.uid() where id = p_id;
  return 'rejected';
end $function$
;

CREATE OR REPLACE FUNCTION public.decide_transfer(p_req bigint, p_ok boolean, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare t ticket_transfers; r jsonb; v_code text;
begin
  select * into t from ticket_transfers where id = p_req for update;
  if not found then raise exception 'الطلب مش موجود'; end if;
  if not (is_mgr() or has_perm('manage_appts') or auth.uid() in (t.from_barber, t.to_barber)) then raise exception 'غير مصرح'; end if;
  if t.status <> 'pending' then raise exception 'الطلب ده اتقرر فيه قبل كده'; end if;
  if p_ok then
    begin
      r := p15_move(t.appointment_id, t.to_barber, t.id);
    exception when others then
      update ticket_transfers set status = 'rejected', decided_by = auth.uid(), decided_at = now(),
             decision_note = 'تعذّر التنفيذ: ' || sqlerrm where id = p_req;
      perform p15_log(t.appointment_id, 'transfer_failed', sqlerrm, jsonb_build_object('request_id', p_req));
      raise;
    end;
    v_code := r->>'code';
    update ticket_transfers set status = 'approved', decided_by = auth.uid(), decided_at = now(), decision_note = p_note, new_code = v_code where id = p_req;
  else
    update ticket_transfers set status = 'rejected', decided_by = auth.uid(), decided_at = now(), decision_note = p_note where id = p_req;
    perform p15_log(t.appointment_id, 'transfer_rejected', p_note, jsonb_build_object('request_id', p_req));
  end if;
  return jsonb_build_object('ok', true, 'approved', p_ok, 'code', v_code);
end $function$
;

CREATE OR REPLACE FUNCTION public.decide_urgent(p_id bigint, p_ok boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments;
begin
  if not is_mgr() then raise exception 'الموافقة على المستعجل للإدارة بس'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if a.status::text not in ('upcoming', 'checked_in') then raise exception 'التذكرة دي مبقتش في الانتظار'; end if;
  if p_ok then
    perform p17_urgent_place(p_id);
  else
    perform set_config('p17.urgent', '1', true);
    update appointments set urgent_state = 'declined', urgent_by = auth.uid() where id = p_id;
    perform p15_log(p_id, 'urgent_declined', null, '{}'::jsonb);
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.delete_customer(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_owner() then raise exception 'للمالك فقط'; end if;
  update invoices set customer_id = null where customer_id = p_id;
  update invoices set appointment_id = null where appointment_id in (select id from appointments where customer_id = p_id);
  delete from reviews where customer_id = p_id;
  delete from appointments where customer_id = p_id;
  delete from loyalty_redemptions where customer_id = p_id;
  delete from customers where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.deletion_execute(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare r account_deletion_requests; c customers;
begin
  if not is_owner() then raise exception 'القرار للمالك بس'; end if;
  select * into r from account_deletion_requests where id = p_id for update;
  if not found or r.status <> 'pending' then raise exception 'الطلب اتقفل أو مش موجود'; end if;
  select * into c from customers where id = r.customer_id for update;
  if exists (select 1 from appointments a where a.customer_id = c.id and a.status::text in ('upcoming', 'checked_in', 'in_service'))
     or exists (select 1 from open_invoices o where o.customer_id = c.id) then
    raise exception 'العميل عنده حجز أو فاتورة مفتوحة. استنى لما تخلص';
  end if;
  insert into deletion_log(table_name, row_id, row_data, extra)
    values ('customers_anonymized', c.id::text, jsonb_build_object('id', c.id, 'visits', c.visits, 'request', p_id), null);
  delete from customer_looks where customer_id = c.id;
  delete from customer_notifications where customer_id = c.id;
  delete from customer_feedback where customer_id = c.id;
  delete from fixed_reminders where customer_id = c.id;
  delete from customer_prefs where customer_id = c.id;
  delete from next_visit_reminders where customer_id = c.id;
  delete from winback_log where customer_id = c.id;
  delete from tryon_log where customer_id = c.id;
  update customers set name = 'عميل محذوف', phone = null, avatar = null, birthday = null, user_id = null, points = 0,
         company_id = null, guardian_id = null, referral_code = null where id = c.id;
  update account_deletion_requests set status = 'done', decided_by = auth.uid(), decided_at = now() where id = p_id;
  return jsonb_build_object('ok', true, 'auth_user_id', r.auth_user_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.deletion_reject(p_id bigint, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_owner() then raise exception 'القرار للمالك بس'; end if;
  update account_deletion_requests set status = 'rejected', decided_by = auth.uid(), decided_at = now(), note = left(p_note, 300) where id = p_id and status = 'pending';
  if not found then raise exception 'الطلب اتقفل أو مش موجود'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.deletion_requests_list()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'customer_id', r.customer_id, 'name', c.name, 'phone', c.phone, 'visits', c.visits,
      'points', c.points, 'at', r.requested_at, 'auth_user_id', r.auth_user_id) order by r.requested_at)
    from account_deletion_requests r join customers c on c.id = r.customer_id where r.status = 'pending'), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.dist_m(a double precision, b double precision, c double precision, d double precision)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select (2 * 6371000 * asin(sqrt(power(sin(radians(c - a) / 2), 2) + cos(radians(a)) * cos(radians(c)) * power(sin(radians(d - b) / 2), 2))))::int $function$
;

CREATE OR REPLACE FUNCTION public.drawer_audit(p_limit integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return coalesce((
    select jsonb_agg(t.x order by t.x->>'day' desc)
    from (
      select jsonb_build_object('day', c.day, 'at_close', round(c.expected_cash - c.opening, 2), 'now_net', n.v, 'changed', round(n.v - (c.expected_cash - c.opening), 2)) x
      from (select * from cash_closings order by day desc limit greatest(1, least(coalesce(p_limit, 30), 120))) c
      cross join lateral (select round(expected_cash_of(range_figures(c.day, c.day), 0), 2) v) n
      where abs(n.v - (c.expected_cash - c.opening)) >= 1
    ) t
  ), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.drawer_range(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare f jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then raise exception 'الفترة غير صحيحة'; end if;
  f := range_figures(p_from, p_to);
  return f || jsonb_build_object('expected_cash', expected_cash_of(f, (f->>'opening')::numeric));
end $function$
;

CREATE OR REPLACE FUNCTION public.drawer_rows(p_from date, p_to date, p_kind text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); r jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then raise exception 'الفترة غير صحيحة'; end if;
  if p_kind not in ('sales','in','out','exp','adv','sal','pur','sup') then raise exception 'نوع غير معروف'; end if;
  with w as (select b.day, p24b_start(b.day) s, coalesce(b.closed_at, 'infinity'::timestamptz) e from business_days b),
  a as (
    select 'sales'::text k, ('فاتورة #' || i.no::text) lbl, null::text sub,
           coalesce((select w.day from w where i.created_at >= w.s and i.created_at < w.e order by w.day desc limit 1), (i.created_at at time zone v_tz)::date) d,
           i.created_at at_, i.total amt
      from invoices i where i.payment_method = 'cash'
    union all
    select 'sales', ('كافيه #' || s.id::text), 'مبيعات كافيه',
           coalesce((select w.day from w where s.created_at >= w.s and s.created_at < w.e order by w.day desc limit 1), (s.created_at at time zone v_tz)::date),
           s.created_at, s.total
      from cafe_sales s where s.status = 'paid' and s.payment_method = 'cash'
    union all
    select 'in', coalesce(nullif(m.note,''), 'إيداع في الدرج'), null, m.day, m.created_at, m.amount from cash_moves m where m.kind = 'deposit'
    union all
    select 'out', coalesce(nullif(m.note,''), 'سحب من الدرج'), null, m.day, m.created_at, m.amount from cash_moves m where m.kind = 'withdraw'
    union all
    select 'exp', e.category || coalesce(' — ' || nullif(e.note,''), ''), null, e.spent_on, e.created_at, e.amount
      from expenses e where e.paid_from = 'drawer' and e.purchase_id is null
    union all
    select 'exp', 'كافيه · ' || e.category || coalesce(' — ' || nullif(e.note,''), ''), null, e.spent_on, e.created_at, e.amount
      from cafe_expenses e where e.paid_from = 'drawer' and e.purchase_id is null
    union all
    select 'adv', coalesce(p.full_name, 'موظف') || coalesce(' — ' || nullif(t.note,''), ''), null,
           coalesce((select w.day from w where t.created_at >= w.s and t.created_at < w.e order by w.day desc limit 1), (t.created_at at time zone v_tz)::date),
           t.created_at, t.amount
      from staff_transactions t left join profiles p on p.id = t.staff_id where t.kind = 'advance'
    union all
    select 'sal', coalesce(p.full_name, 'موظف') || coalesce(' — ' || nullif(s.note,''), ''), null, s.paid_on, s.created_at, s.amount
      from salary_payments s left join profiles p on p.id = s.staff_id where s.paid_from = 'drawer'
    union all
    select 'pur', 'مشتريات' || coalesce(' — ' || nullif(p.note,''), ''), null, p.bought_on, p.created_at, p.paid
      from purchases p where p.paid_from = 'drawer'
    union all
    select 'pur', 'مشتريات كافيه' || coalesce(' — ' || nullif(p.note,''), ''), null, p.bought_on, p.created_at, p.total
      from cafe_purchases p where p.paid_from = 'drawer'
    union all
    select 'sup', coalesce(su.name, 'مورد') || coalesce(' — ' || nullif(s.note,''), ''), null, s.paid_on, s.created_at, s.amount
      from supplier_payments s left join suppliers su on su.id = s.supplier_id where s.paid_from = 'drawer'
  )
  select coalesce(jsonb_agg(jsonb_build_object('label', lbl, 'sub', sub, 'day', d, 'amount', amt) order by d desc, at_ desc nulls last), '[]'::jsonb)
    into r from a where k = p_kind and d between p_from and p_to;
  return r;
end $function$
;

CREATE OR REPLACE FUNCTION public.edit_business_day(p_day date, p_opened_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_closed_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare b business_days; v_open timestamptz; v_close timestamptz; v_prev timestamptz; v_next business_days; r1 boolean := false; r2 boolean := false;
begin
  if not is_owner() then raise exception 'للمالك فقط'; end if;
  select * into b from business_days where day = p_day;
  if b.day is null then raise exception 'اليوم ده مش متسجل كيوم عمل'; end if;
  if p_closed_at is not null and b.closed_at is null then
    raise exception 'اليوم ده لسه مفتوح — اقفله من الخزنة بجرد الدرج الأول، وبعدين عدّل وقت القفل'; end if;
  if p_opened_at is null and p_closed_at is null then raise exception 'اكتب وقت الفتح أو القفل'; end if;
  v_open := coalesce(p_opened_at, b.opened_at); v_close := coalesce(p_closed_at, b.closed_at);
  if v_open > now() + interval '2 minutes' then raise exception 'وقت الفتح في المستقبل'; end if;
  if v_close is not null then
    if v_close <= v_open then raise exception 'وقت القفل لازم يكون بعد وقت الفتح'; end if;
    if v_close > now() + interval '2 minutes' then raise exception 'وقت القفل في المستقبل'; end if;
    select max(closed_at) into v_prev from business_days where closed_at is not null and day < p_day;
    if v_prev is not null and v_close <= v_prev then raise exception 'وقت القفل لازم يكون بعد قفل اليوم اللي قبله'; end if;
    select * into v_next from business_days where day > p_day order by day limit 1;
    if v_next.day is not null and v_next.closed_at is not null and v_close >= v_next.closed_at then
      raise exception 'وقت القفل لازم يكون قبل قفل اليوم اللي بعده'; end if;
  end if;
  insert into deletion_log(table_name, row_id, row_data, extra, deleted_by)
    values ('business_days', p_day::text, to_jsonb(b), jsonb_build_object('reason', 'edit_business_day'), auth.uid());
  update business_days set opened_at = v_open, closed_at = v_close where day = p_day;
  if p_closed_at is not null and p_closed_at is distinct from b.closed_at then
    r1 := p32_refresh_closing(p_day, 'edit_business_day: recomputed expected');
    if v_next.day is not null then r2 := p32_refresh_closing(v_next.day, 'edit_business_day: recomputed expected (next day)'); end if;
  end if;
  return jsonb_build_object('day', p_day, 'opened_at', v_open, 'closed_at', v_close, 'refreshed_closing', r1, 'refreshed_next_closing', r2);
end $function$
;

CREATE OR REPLACE FUNCTION public.epay_ref_used(p_channel text, p_ref text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case when not (is_mgr() or can_use_pos()) then null
    else exists (select 1 from invoices where pay_channel = p_channel and lower(btrim(pay_ref)) = lower(btrim(p_ref))) end
$function$
;

CREATE OR REPLACE FUNCTION public.expected_cash_of(f jsonb, p_opening numeric)
 RETURNS numeric
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select p_opening + (f->>'cash_sales')::numeric - (f->>'exp_cash')::numeric - (f->>'pur_cash')::numeric - (f->>'sup_cash')::numeric
       - (f->>'sal_cash')::numeric - (f->>'adv_cash')::numeric - (f->>'moves_out')::numeric + (f->>'moves_in')::numeric $function$
;

CREATE OR REPLACE FUNCTION public.export_report(p_token text, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  tz text := my_tz(); cap constant int := 1000;
  tf timestamptz; tt timestamptz;
  v_sales jsonb; v_bar jsonb; v_att jsonb; v_inv jsonb; v_svc jsonb; v_cash jsonb;
  n_sales int; n_bar int; n_att int; n_inv int; n_svc int; n_cash int;
  h text;
begin
  if is_owner() then null;
  else
    if p_token is null or p_token = '' then raise exception 'غير مصرح'; end if;
    h := encode(extensions.digest(p_token, 'sha256'), 'hex');
    update export_tokens set last_used_at = now() where token_hash = h and revoked_at is null;
    if not found then raise exception 'غير مصرح'; end if;
  end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'الفترة غير صحيحة'; end if;
  if p_to - p_from > 366 then raise exception 'الفترة أطول من سنة'; end if;
  tf := p_from::timestamp at time zone tz; tt := (p_to + 1)::timestamp at time zone tz;

  -- المبيعات والأرباح: [رقم, تاريخ, عميل, حلاق, حالة, دفع, مبيعات, تكلفة منتجات, مصروفات, عمولات, رواتب/مكافآت, ملاحظات]
  -- نفس معادلة الربح في "التقرير الشامل": مبيعات − تكلفة منتجات − مصروفات − عمولات − (راتب ثابت + مكافآت − خصومات)
  with r as (
    select 1 g, i.created_at ts,
      jsonb_build_array(i.no, to_char(i.created_at at time zone tz, 'YYYY-MM-DD HH24:MI'), coalesce(c.name, 'عميل عابر'), b.full_name, 'مدفوعة', case i.payment_method when 'cash' then 'كاش' when 'card' then 'كارت' when 'wallet' then 'محفظة' else i.payment_method end, i.total,
        coalesce((select sum(p.cost * ii.qty) from invoice_items ii join products p on p.id = ii.item_id where ii.invoice_id = i.id and ii.item_type = 'product'), 0),
        null,
        case when b.role::text = 'assistant' then 0 else round((i.total - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(b.commission_pct, 0) / 100 + inv_comm_adj(i.id, coalesce(b.commission_pct, 0)), 2) end,
        null, null) j
      from invoices i left join customers c on c.id = i.customer_id left join profiles b on b.id = i.barber_id
     where i.created_at >= tf and i.created_at < tt
    union all
    select 2, e.spent_on::timestamp at time zone tz,
      jsonb_build_array(null, e.spent_on::text, null, null, 'مصروف', null, null, null, e.amount, null, null, e.category || coalesce(' — ' || nullif(e.note,''), ''))
      from expenses e where e.spent_on >= p_from and e.spent_on <= p_to
    union all
    select 3, tt - interval '1 second',
      jsonb_build_array(null, p_to::text, null, pr.full_name, 'راتب ثابت (استحقاق الفترة)', null, null, null, null, null, round(salary_part_for(pr.id, pr.salary, tf, tt), 2), null)
      from profiles pr where pr.role::text <> 'owner' and coalesce(pr.salary, 0) > 0 and round(salary_part_for(pr.id, pr.salary, tf, tt), 2) > 0
    union all
    select 4, t.created_at,
      jsonb_build_array(null, to_char(t.created_at at time zone tz, 'YYYY-MM-DD HH24:MI'), null, pr.full_name, case when t.kind = 'bonus' and coalesce(t.note,'') like 'أجر يوم%' then 'أجر يوم' when t.kind = 'bonus' then 'مكافأة' else 'خصم' end, null, null, null, null, null,
        case t.kind when 'bonus' then t.amount else -t.amount end, t.note)
      from staff_transactions t join profiles pr on pr.id = t.staff_id
     where t.kind in ('bonus','deduction') and t.created_at >= tf and t.created_at < tt and pr.role::text <> 'owner'
  ), o as (select j, row_number() over (order by ts, g) rn from r)
  select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_sales, n_sales from o;

  -- حسابات الحلاقين: [تاريخ, معرّف, اسم, إيراد خدمات, عمولة, راتب/مكافأة, سلفة/سحب, خصم, (معادلة), نوع, مرجع, ملاحظات]
  with r as (
    select 1 g, i.created_at::date d0, i.barber_id sid,
      jsonb_build_array((i.created_at at time zone tz)::date::text, i.barber_id::text, b.full_name, sum(i.total),
        case when b.role::text = 'assistant' then 0 else round(sum(i.total - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(b.commission_pct, 0) / 100 + coalesce(sum(inv_comm_adj(i.id, coalesce(b.commission_pct, 0))), 0), 2) end,
        null, null, null, null, 'خدمات', count(*)::text || ' فاتورة', null) j,
      (i.created_at at time zone tz)::date d
      from invoices i join profiles b on b.id = i.barber_id
     where i.created_at >= tf and i.created_at < tt group by (i.created_at at time zone tz)::date, i.barber_id, b.full_name, b.role, b.commission_pct, i.created_at::date
    union all
    select 2, null, pr.id,
      jsonb_build_array(p_to::text, pr.id::text, pr.full_name, null, null, round(salary_part_for(pr.id, pr.salary, tf, tt), 2), null, null, null, 'راتب ثابت (استحقاق الفترة)', null, null), p_to
      from profiles pr where pr.role::text <> 'owner' and coalesce(pr.salary, 0) > 0 and round(salary_part_for(pr.id, pr.salary, tf, tt), 2) > 0
    union all
    select 3, null, t.staff_id,
      jsonb_build_array((t.created_at at time zone tz)::date::text, t.staff_id::text, pr.full_name,
        null, null, case when t.kind = 'bonus' then t.amount end, case when t.kind = 'advance' then t.amount end, case when t.kind = 'deduction' then t.amount end, null,
        case when t.kind = 'bonus' and coalesce(t.note,'') like 'أجر يوم%' then 'أجر يوم' when t.kind = 'bonus' then 'مكافأة' when t.kind = 'advance' then 'سلفة' else 'خصم' end, t.id::text, t.note), (t.created_at at time zone tz)::date
      from staff_transactions t join profiles pr on pr.id = t.staff_id
     where t.created_at >= tf and t.created_at < tt and pr.role::text <> 'owner'
    union all
    select 4, null, s.staff_id,
      jsonb_build_array(s.paid_on::text, s.staff_id::text, pr.full_name, null, null, null, s.amount, null, null, 'مرتب مدفوع', s.id::text, s.note), s.paid_on
      from salary_payments s join profiles pr on pr.id = s.staff_id where s.paid_on >= p_from and s.paid_on <= p_to
  ), o as (select j, row_number() over (order by d, g) rn from r)
  select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_bar, n_bar from o;

  -- الحضور: [تاريخ, معرّف, اسم, وردية من, وردية إلى, حضور, انصراف, دقائق تأخير, حالة, ملاحظات]
  with o as (
    select jsonb_build_array((a.check_in at time zone tz)::date::text, a.staff_id::text, pr.full_name,
        to_char(sh.start_time, 'HH24:MI'), to_char(sh.end_time, 'HH24:MI'),
        to_char(a.check_in at time zone tz, 'HH24:MI'), to_char(a.check_out at time zone tz, 'HH24:MI'),
        coalesce(a.late_min, 0), case when a.check_out is null then 'لم يسجل انصراف' else 'حاضر' end, a.note) j,
      row_number() over (order by a.check_in) rn
      from attendance a join profiles pr on pr.id = a.staff_id
      left join staff_shifts sh on sh.staff_id = a.staff_id and sh.weekday = extract(dow from (a.check_in at time zone tz))::int and not coalesce(sh.is_off, false)
     where a.check_in >= tf and a.check_in < tt
  ) select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_att, n_att from o;

  -- المخزون: [تاريخ, كود, اسم, نوع حركة, وارد, منصرف, (معادلة), تكلفة وحدة, (معادلة), مرجع, ملاحظات]
  with o as (
    select jsonb_build_array(to_char(m.created_at at time zone tz, 'YYYY-MM-DD HH24:MI'), m.product_id::text, p.name, m.reason,
        case when m.qty > 0 then m.qty end, case when m.qty < 0 then -m.qty end, null, p.cost, null, m.id::text, null) j,
      row_number() over (order by m.created_at, m.id) rn
      from stock_movements m join products p on p.id = m.product_id
     where m.created_at >= tf and m.created_at < tt
  ) select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_inv, n_inv from o;

  -- العملاء والخدمات: [رقم فاتورة, تاريخ, معرّف عميل, خدمة, حلاق, كمية, إيراد, حالة, ملاحظات]
  with o as (
    select jsonb_build_array(i.no, to_char(i.created_at at time zone tz, 'YYYY-MM-DD HH24:MI'), i.customer_id::text, ii.name, b.full_name, ii.qty, ii.qty * ii.unit_price, 'مدفوعة', null) j,
      row_number() over (order by i.created_at, ii.id) rn
      from invoice_items ii join invoices i on i.id = ii.invoice_id left join profiles b on b.id = i.barber_id
     where ii.item_type = 'service' and i.created_at >= tf and i.created_at < tt
  ) select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_svc, n_svc from o;

  -- الخزنة: [تاريخ, نقدي متوقع, نقدي فعلي, إضافات, سحوبات, (فرق), كارت, محافظ, تحويلات, ملاحظات]
  with d as (select gs::date as day from generate_series(p_from, p_to, interval '1 day') gs),
  f as (
    select d.day, day_figures(d.day) fg, cc.expected_cash, cc.counted_cash, cc.note, cc.opening cl_open,
           exists (select 1 from business_days b where b.day = d.day and b.closed_at is null) is_open
      from d left join cash_closings cc on cc.day = d.day
  ), o as (
    select jsonb_build_array(f.day::text,
        coalesce(f.expected_cash, expected_cash_of(f.fg, (f.fg->>'opening')::numeric)),
        f.counted_cash, (f.fg->>'moves_in')::numeric, (f.fg->>'moves_out')::numeric, null,
        (f.fg->>'card_sales')::numeric, (f.fg->>'wallet_sales')::numeric, null,
        case when f.counted_cash is not null then coalesce(f.note, 'مقفول بجرد') when f.is_open then 'اليوم مفتوح (لسه ما اتجردش)' else 'لم يُجرد' end) j,
      row_number() over (order by f.day) rn
      from f where f.counted_cash is not null or f.is_open or (f.fg->>'invoices')::int > 0 or (f.fg->>'moves_in')::numeric > 0 or (f.fg->>'moves_out')::numeric > 0
              or (f.fg->>'exp_cash')::numeric > 0 or (f.fg->>'adv_cash')::numeric > 0
  ) select coalesce(jsonb_agg(j order by rn) filter (where rn <= cap), '[]'::jsonb), count(*) into v_cash, n_cash from o;

  return jsonb_build_object(
    'meta', jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
      'counts', jsonb_build_object('sales', n_sales, 'barbers', n_bar, 'attendance', n_att, 'inventory', n_inv, 'services', n_svc, 'cash', n_cash),
      'truncated', (greatest(n_sales, n_bar, n_att, n_inv, n_svc, n_cash) > cap)),
    'sales', v_sales, 'barbers', v_bar, 'attendance', v_att, 'inventory', v_inv, 'services', v_svc, 'cash', v_cash);
end $function$
;

CREATE OR REPLACE FUNCTION public.finish_ticket(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments;
begin
  if not p15_can_touch(p_id) then raise exception 'غير مصرح'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if a.status::text <> 'in_service' then raise exception 'الخدمة لسه ما بدأتش'; end if;
  update appointments set status = 'done', finished_at = now() where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.fixed_reminder_delete(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or p11_perm('manage_appts')) then raise exception 'غير مصرح'; end if;
  delete from fixed_reminders where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.fixed_reminder_list()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or p11_perm('manage_appts')) then raise exception 'غير مصرح'; end if;
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'customer_id', r.customer_id, 'name', c.name, 'phone', c.phone,
        'weekday', r.weekday, 'time', to_char(r.at_time, 'HH24:MI'), 'book', r.book, 'offset', r.visit_offset, 'period', r.period,
        'barber_id', r.barber_id, 'services', r.services, 'message', r.message, 'active', r.active, 'last', r.last_run_on)
        order by r.weekday, r.at_time) from fixed_reminders r join customers c on c.id = r.customer_id), '[]'::jsonb),
    'pending', coalesce((select jsonb_agg(jsonb_build_object('id', u.id, 'name', c.name, 'phone', c.phone, 'message', u.message,
        'note', u.note, 'ticket_id', u.ticket_id, 'on', u.run_on) order by u.created_at) from fixed_reminder_runs u
        join customers c on c.id = u.customer_id where u.status = 'pending'), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.fixed_reminder_run_due()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; v_now timestamp := now() at time zone my_tz(); v_today date := (now() at time zone my_tz())::date;
        v_day date; j jsonb; v_note text; v_tk bigint; v_msg text; v_run bigint; n int := 0; v_dn text;
        v_wd text[] := array['الأحد','الاتنين','التلات','الأربع','الخميس','الجمعة','السبت'];
begin
  for r in select fr.*, c.name as cname, c.phone as cphone from fixed_reminders fr join customers c on c.id = fr.customer_id
            where fr.active and fr.weekday = extract(dow from v_now)::int
              and v_now >= (v_today + fr.at_time)
              and (fr.last_run_on is null or fr.last_run_on < v_today)
  loop
    v_day := v_today + r.visit_offset; v_note := null; v_tk := null;
    v_dn := v_wd[extract(dow from v_day)::int + 1] || case when r.period is not null then ' ' || push_period(r.period) else '' end;
    if r.book then
      begin
        if coalesce(r.cphone, '') !~ '^01[0-9]{9}$' then raise exception 'رقم موبايل العميل ناقص أو غلط'; end if;
        j := p14_book_core(r.cname, r.cphone, r.barber_id, v_day, r.period, r.services, 'fixed');
        v_tk := (j->'ticket'->>'id')::bigint;
        v_note := case when coalesce((j->>'existing')::boolean, false) then 'عنده حجز نشط بالفعل (مش حجز جديد)' else 'اتحجز له دور رقم ' || coalesce(j->'ticket'->>'no', '?') end;
      exception when others then
        v_note := 'ماقدرتش أحجز: ' || sqlerrm;
      end;
    end if;
    v_msg := replace(replace(coalesce(r.message, 'أهلاً {name} 👋 بنفكرك بميعادك في صالون أبو يوسف ✂️ {day}'), '{name}', coalesce(r.cname, '')), '{day}', v_dn);
    insert into fixed_reminder_runs(reminder_id, customer_id, run_on, message, note, ticket_id)
      values (r.id, r.customer_id, v_today, v_msg, v_note, v_tk) on conflict (reminder_id, run_on) do nothing returning id into v_run;
    update fixed_reminders set last_run_on = v_today where id = r.id;
    if v_run is not null then
      n := n + 1;
      begin
        perform push_send(push_staff_ids(array['cashier'], 'manage_appts', null), 'ابعت تذكير لـ ' || coalesce(r.cname, 'عميل'),
          coalesce(v_note || ' · ', '') || 'دوس وابعتله الرسالة بالواتساب', 'fix', 'fixed_' || r.id, false);
      exception when others then null;
      end;
    end if;
    v_run := null;
  end loop;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.fixed_reminder_save(p_id bigint, p_customer bigint, p_weekday integer, p_time time without time zone, p_book boolean, p_offset integer, p_period text, p_barber uuid, p_services bigint[], p_message text, p_active boolean)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v bigint;
begin
  if not (is_mgr() or p11_perm('manage_appts')) then raise exception 'غير مصرح'; end if;
  if p_weekday is null or p_weekday not between 0 and 6 then raise exception 'اختار اليوم'; end if;
  if p_time is null then raise exception 'اكتب الساعة'; end if;
  if not exists (select 1 from customers where id = p_customer) then raise exception 'العميل غير موجود'; end if;
  if coalesce(p_book, true) and (p_period is null or p_period not in ('morning','afternoon','evening','night')) then raise exception 'اختار فترة الحجز'; end if;
  if p_message is not null and length(p_message) > 400 then raise exception 'الرسالة أطول من 400 حرف'; end if;
  if p_id is null then
    insert into fixed_reminders(customer_id, weekday, at_time, book, visit_offset, period, barber_id, services, message, active, created_by)
    values (p_customer, p_weekday, p_time, coalesce(p_book, true), coalesce(p_offset, 0), p_period, p_barber, coalesce(p_services, '{}'),
            nullif(trim(coalesce(p_message, '')), ''), coalesce(p_active, true), auth.uid()) returning id into v;
  else
    update fixed_reminders set customer_id = p_customer, weekday = p_weekday, at_time = p_time, book = coalesce(p_book, true),
      visit_offset = coalesce(p_offset, 0), period = p_period, barber_id = p_barber, services = coalesce(p_services, '{}'),
      message = nullif(trim(coalesce(p_message, '')), ''), active = coalesce(p_active, true)
     where id = p_id returning id into v;
    if v is null then raise exception 'الميعاد غير موجود'; end if;
  end if;
  return v;
end $function$
;

CREATE OR REPLACE FUNCTION public.fixed_run_mark(p_run bigint, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or p11_perm('manage_appts')) then raise exception 'غير مصرح'; end if;
  if p_status not in ('sent','dismissed') then raise exception 'حالة غير صحيحة'; end if;
  update fixed_reminder_runs set status = p_status, sent_at = now(), sent_by = auth.uid() where id = p_run and status = 'pending';
end $function$
;

CREATE OR REPLACE FUNCTION public.full_report(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb; m numeric; s numeric; v_tz text := my_tz(); d1 date; d2 date;
        v_purch boolean := p11_cfg_bool('exp_count_purchases', false) or not p11_cfg_bool('profit_include_materials', true);
begin
  r := full_report_base(p_from, p_to);
  m := materials_cost_range(p_from, p_to);
  d1 := (p_from at time zone v_tz)::date; d2 := (p_to at time zone v_tz)::date;
  select coalesce(sum(amount), 0) into s from expenses where category = 'مستلزمات' and spent_on >= d1 and spent_on < d2;
  if v_purch then
    return r || jsonb_build_object('materials', 0, 'materials_info', m, 'supplies_purchased', s, 'supplies_basis', 'purchase');
  end if;
  return r || jsonb_build_object('materials', m, 'supplies_purchased', s, 'supplies_basis', 'consumption',
         'cogs', coalesce((r->>'cogs')::numeric, 0) + m,
         'expenses', greatest(coalesce((r->>'expenses')::numeric, 0) - s, 0),
         'expense_cats', coalesce((select jsonb_agg(x) from jsonb_array_elements(r->'expense_cats') x where x->>'c' is distinct from 'مستلزمات'), '[]'::jsonb),
         'profit', coalesce((r->>'profit')::numeric, 0) - m + s);
end $function$
;

CREATE OR REPLACE FUNCTION public.full_report_base(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); d1 date; d2 date; v_rev numeric; v_n int; v_cogs numeric; v_exp numeric; v_staff jsonb; v_cost numeric; v_comm numeric; v_sal numeric; v_bon numeric; v_ded numeric;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to <= p_from then raise exception 'الفترة غير صحيحة'; end if;
  d1 := (p_from at time zone tz)::date; d2 := (p_to at time zone tz)::date;
  select coalesce(sum(total),0), count(*) into v_rev, v_n from invoices where created_at >= p_from and created_at < p_to;
  select coalesce(sum(p.cost * ii.qty),0) into v_cogs from invoice_items ii join invoices i on i.id = ii.invoice_id join products p on p.id = ii.item_id
    where ii.item_type = 'product' and i.created_at >= p_from and i.created_at < p_to;
  select coalesce(sum(amount),0) into v_exp from expenses where spent_on >= d1 and spent_on < d2;

  with s as (
    select pr.id, pr.full_name n, pr.role::text r,
      coalesce(sales.sales,0) sales, coalesce(sales.cuts,0) cuts,
      case when pr.role = 'assistant' then 0 else round(coalesce(sales.net,0) * coalesce(pr.commission_pct,0) / 100 + coalesce((select sum(inv_comm_adj(i4.id, coalesce(pr.commission_pct,0))) from invoices i4 where i4.barber_id = pr.id and i4.created_at >= p_from and i4.created_at < p_to), 0), 2) end comm,
      (case when pr.salary > 0 then round(salary_part_for(pr.id, pr.salary, p_from, p_to), 2) else 0 end) + coalesce(t.wg,0) sal, /* p22_wage */
      coalesce(t.bon,0) bon, coalesce(t.ded,0) ded, coalesce(t.adv,0) adv,
      coalesce((select sum(sp.amount) from salary_payments sp where sp.staff_id = pr.id and sp.created_at >= p_from and sp.created_at < p_to),0) paid,
      coalesce((select (staff_statement(pr.id, null, now())->>'closing')::numeric),0) balance
    from profiles pr
    left join lateral (select sum(i.total) sales, count(*) cuts, sum(i.total - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) net
                         from invoices i where i.barber_id = pr.id and i.created_at >= p_from and i.created_at < p_to) sales on true
    left join lateral (select sum(amount) filter (where kind='bonus' and coalesce(note,'') not like 'أجر يوم%') bon, sum(amount) filter (where kind='bonus' and coalesce(note,'') like 'أجر يوم%') wg, sum(amount) filter (where kind='deduction') ded, sum(amount) filter (where kind='advance') adv
                         from staff_transactions where staff_id = pr.id and created_at >= p_from and created_at < p_to) t on true
    where pr.role <> 'owner'
  )
  select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',n,'role',r,'sales',sales,'cuts',cuts,'commission',comm,'salary',sal,'bonus',bon,'deduction',ded,
           'advance',adv,'paid',paid,'balance',balance,'cost',comm + sal + bon - ded) order by sales desc, n),'[]'::jsonb),
         coalesce(sum(comm),0), coalesce(sum(sal),0), coalesce(sum(bon),0), coalesce(sum(ded),0), coalesce(sum(comm + sal + bon - ded),0)
    into v_staff, v_comm, v_sal, v_bon, v_ded, v_cost from s where sales > 0 or comm <> 0 or sal <> 0 or bon <> 0 or ded <> 0 or adv > 0 or paid > 0 or balance <> 0;

  return jsonb_build_object('revenue',v_rev,'invoices',v_n,'cogs',v_cogs,'expenses',v_exp,'staff_cost',v_cost,
    'commissions',v_comm,'salaries',v_sal,'bonuses',v_bon,'deductions',v_ded,
    'profit', v_rev - v_cogs - v_exp - v_cost, 'staff', v_staff,
    'expense_cats', (select coalesce(jsonb_agg(jsonb_build_object('c',c,'t',t,'n',n) order by t desc),'[]'::jsonb) from (select category c, sum(amount) t, count(*) n from expenses where spent_on >= d1 and spent_on < d2 group by 1) x),
    'by_pay', (select coalesce(jsonb_agg(jsonb_build_object('m',payment_method,'n',n,'t',t) order by t desc),'[]'::jsonb) from (select payment_method, count(*) n, sum(total) t from invoices where created_at >= p_from and created_at < p_to group by 1) x));
end $function$
;

CREATE OR REPLACE FUNCTION public.geo_check(p_lat double precision, p_lng double precision)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_lat float8 := nullif(setting('salon_lat','null'::jsonb) #>> '{}', '')::float8; v_lng float8 := nullif(setting('salon_lng','null'::jsonb) #>> '{}', '')::float8;
        v_r int := coalesce((setting('attendance_radius_m','150'::jsonb))::text::int, 150); v_d int;
begin
  if v_lat is null or v_lng is null then return null; end if;
  if p_lat is null or p_lng is null then raise exception 'فعّل الموقع (GPS) واسمح للتطبيق يوصل له'; end if;
  v_d := dist_m(v_lat, v_lng, p_lat, p_lng);
  if v_d > v_r then raise exception 'إنت بعيد عن الصالون (% متر). لازم تكون جوه % متر', v_d, v_r; end if;
  return v_d;
end $function$
;

CREATE OR REPLACE FUNCTION public.gift_card_list()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not coalesce(is_mgr(),false) then raise exception 'غير مصرح'; end if;
  return jsonb_build_object(
    'outstanding', (select coalesce(sum(amount),0) from gift_cards where status = 'active'),
    'count_active', (select count(*) from gift_cards where status = 'active'),
    'rows', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'code', g.code, 'amount', g.amount, 'status', g.status, 'method', g.method, 'created_at', g.created_at, 'buyer', b.name, 'redeemed_by', r.name, 'redeemed_at', g.redeemed_at, 'note', g.note) order by g.id desc)
       from (select * from gift_cards order by id desc limit 100) g left join customers b on b.id = g.buyer_customer_id left join customers r on r.id = g.redeemed_customer_id), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.gift_card_redeem(p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; g gift_cards; a member_accounts; v_code text := upper(regexp_replace(coalesce(p_code,''), '[^A-Za-z0-9]', '', 'g')); v_today date := p_mb_today();
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  select * into c from customers where user_id = auth.uid();
  if not found then raise exception 'سجّل دخولك الأول'; end if;
  if (select count(*) from gift_redeem_log where user_id = auth.uid() and not ok and at > now() - interval '1 hour') >= 5 then
    raise exception 'محاولات غلط كتير. جرّب بعد ساعة'; end if;
  perform pg_advisory_xact_lock(hashtext('mb' || c.id::text));
  select * into g from gift_cards where code = v_code for update;
  if not found or g.status <> 'active' then
    insert into gift_redeem_log(user_id, ok) values (auth.uid(), false);
    -- الإدخال ده لازم يفضل حتى لو الدالة رجعت خطأ: بنرجّع نتيجة بدل exception
    return jsonb_build_object('ok', false, 'error', case when found and g.status = 'redeemed' then 'الكارت ده اتستخدم قبل كده' else 'الكود غلط أو الكارت مش متاح' end);
  end if;
  select * into a from member_accounts where customer_id = c.id for update;
  if not found then
    insert into member_accounts(customer_id, plan_name, weekly_visits, penalty_pct, started_on, expires_on)
      values (c.id, 'رصيد هدية', 1, 0, v_today, v_today + 365) returning * into a;
  elsif a.status in ('frozen','closed') then
    return jsonb_build_object('ok', false, 'error', 'اشتراكك مجمّد أو مقفول، كلّم الصالون');
  end if;
  perform p_mb_move(a.id, 'topup', 'paid', g.amount, null, null, 'gift', 'كارت هدية ' || substr(g.code, 1, 2) || '••••••' || substr(g.code, 9));
  update gift_cards set status = 'redeemed', redeemed_customer_id = c.id, redeemed_at = now() where id = g.id;
  insert into gift_redeem_log(user_id, ok) values (auth.uid(), true);
  select * into a from member_accounts where id = a.id;
  return jsonb_build_object('ok', true, 'amount', g.amount, 'paid', a.paid_bal, 'bonus', a.bonus_bal);
end $function$
;

CREATE OR REPLACE FUNCTION public.gift_card_sell(p_amount numeric, p_method text DEFAULT 'cash'::text, p_buyer bigint DEFAULT NULL::bigint, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_code text; v_id bigint; v_today date := p_mb_today(); v_try int := 0;
begin
  if not (coalesce(is_mgr(),false) or coalesce(can_use_pos(),false)) then raise exception 'غير مصرح'; end if;
  if p_amount is null or p_amount < 50 or p_amount > 10000 then raise exception 'مبلغ الكارت من 50 لـ 10000 جنيه'; end if;
  if p_method not in ('cash','card','wallet') then raise exception 'طريقة دفع غير مدعومة'; end if;
  if p_buyer is not null and not exists (select 1 from customers where id = p_buyer) then raise exception 'العميل مش موجود'; end if;
  if p_method = 'cash' and exists (select 1 from cash_closings c where c.day = v_today) then raise exception 'اليوم اتقفل — مينفعش تسجل عمليات جديدة'; end if;
  loop
    v_code := p_gift_code(); v_try := v_try + 1;
    begin
      insert into gift_cards(code, amount, buyer_customer_id, method, note, created_by) values (v_code, round(p_amount,2), p_buyer, p_method, nullif(btrim(coalesce(p_note,'')),''), auth.uid()) returning id into v_id;
      exit;
    exception when unique_violation then
      if v_try > 8 then raise exception 'تعذّر إنشاء كود، حاول تاني'; end if;
    end;
  end loop;
  if p_method = 'cash' then insert into cash_moves(day, kind, amount, note) values (v_today, 'deposit', round(p_amount,2), '[كارت هدية] بيع كارت #' || v_id); end if;
  return jsonb_build_object('id', v_id, 'code', v_code, 'amount', round(p_amount,2));
end $function$
;

CREATE OR REPLACE FUNCTION public.gift_card_void(p_id bigint, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not coalesce(is_mgr(),false) then raise exception 'غير مصرح'; end if;
  if length(btrim(coalesce(p_reason,''))) < 3 then raise exception 'اكتب سبب الإلغاء'; end if;
  update gift_cards set status = 'void', void_reason = btrim(p_reason), voided_at = now() where id = p_id and status = 'active';
  if not found then raise exception 'الكارت مش موجود أو اتستخدم قبل كده'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.guard_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_l timestamp; h record; v_sp time; v_ok boolean;
begin
  if new.barber_id is null then return new; end if;
  v_l := new.starts_at at time zone my_tz();
  select * into h from barber_hours(v_l::date) b where b.barber_id = new.barber_id;
  if h.barber_id is null then return new; end if;
  select spill_end into v_sp from barber_spill(v_l::date) where barber_id = new.barber_id;
  v_ok := (not h.is_off and v_l::time >= h.start_time and v_l::time < h.end_time)
       or (v_sp is not null and v_l::time < v_sp);
  if not v_ok then raise exception 'الحلاق مش متاح في الميعاد ده'; end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.guard_customer_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if current_user in ('authenticated','anon') and not is_mgr() then
    if tg_op = 'INSERT' then
      if coalesce(new.points,0) <> 0 or coalesce(new.lifetime_points,0) <> 0 or coalesce(new.visits,0) <> 0 or new.user_id is not null then
        raise exception 'غير مصرح بتحديد النقاط أو الزيارات أو ربط الحساب مباشرة'; end if;
    else
      if new.points is distinct from old.points or new.lifetime_points is distinct from old.lifetime_points
         or new.visits is distinct from old.visits or new.user_id is distinct from old.user_id then
        raise exception 'غير مصرح بتعديل النقاط أو الزيارات أو ربط الحساب مباشرة'; end if;
    end if;
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.guard_invoice()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.appointment_id is not null then
    if exists (select 1 from invoices i where i.appointment_id = new.appointment_id) then
      raise exception 'الحجز ده اتحاسب قبل كده'; end if;
    if exists (select 1 from appointments a where a.id = new.appointment_id and a.status::text in ('cancelled','no_show')) then
      raise exception 'الحجز ده ملغي أو العميل ما حضرش'; end if;
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.guard_profiles_mgr()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if current_user in ('authenticated','anon') and my_role()::text = 'manager' then
    if old.role::text in ('owner','manager') or new.role::text in ('owner','manager') then
      raise exception 'مينفعش المدير يعدّل حساب المالك أو مدير تاني أو يدّي دور مدير/مالك';
    end if;
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.guard_stock()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if new.stock < 0 and new.stock < old.stock then raise exception 'المخزون مش كفاية: %', new.name; end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.handle_new_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  insert into profiles(id, full_name)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email,'@',1)));
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.has_perm(k text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select case when p.role::text in ('owner','manager') then true
                               when p.perms ? k then (p.perms->>k)::boolean
                               else coalesce((perm_defaults(p.role)->>k)::boolean, false) end
                   from profiles p where p.id = auth.uid()), false) $function$
;

CREATE OR REPLACE FUNCTION public.hr_eval_list(p_week date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare ws date := hr_week_start(p_week);
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('staff_id', p.id, 'name', p.full_name, 'week', ws, 'eval', (select to_jsonb(e) - 'created_by' from hr_evals e where e.staff_id = p.id and e.week_start = ws)) order by p.full_name)
                     from profiles p where p.role = 'barber'), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_eval_save(p_staff uuid, p_week date, p_q integer, p_p integer, p_h integer, p_m integer, p_c integer, p_note text DEFAULT NULL::text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare ws date := hr_week_start(p_week); v_tot int;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from profiles where id = p_staff and role = 'barber') then raise exception 'الموظف مش حلاق'; end if;
  if p_q not between 0 and 30 or p_p not between 0 and 25 or p_h not between 0 and 15 or p_m not between 0 and 20 or p_c not between 0 and 10 then
    raise exception 'الدرجات: الجودة 30، المواعيد 25، النظافة 15، التعامل 20، التعاون 10 كحد أقصى'; end if;
  insert into hr_evals(staff_id, week_start, quality, punctuality, hygiene, manner, coop, note, created_by)
    values (p_staff, ws, p_q, p_p, p_h, p_m, p_c, nullif(btrim(coalesce(p_note, '')), ''), auth.uid())
  on conflict (staff_id, week_start) do update set quality = excluded.quality, punctuality = excluded.punctuality, hygiene = excluded.hygiene,
    manner = excluded.manner, coop = excluded.coop, note = excluded.note, created_by = auth.uid()
  returning total into v_tot;
  return v_tot;
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_get()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return jsonb_build_object('policy', (select to_jsonb(p) from hr_policy p where id = 1),
    'week', hr_week_start((now() at time zone my_tz())::date),
    'barbers', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', full_name, 'pct', commission_pct) order by full_name) from profiles where role = 'barber'), '[]'::jsonb),
    'late_fine_on', coalesce(p11_cfg_bool('late_fine_enabled', true), true));
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_inc_row(p_staff uuid, p_week date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare pol hr_policy; ws date := hr_week_start(p_week); v_tz text := my_tz(); v_created date; k int; wk date; v_c numeric; v_cur numeric; v_sum numeric := 0; v_n int := 0;
        v_avg numeric; v_inc numeric; v_base numeric; v_tot int; v_f numeric; v_canc boolean; v_final numeric := 0; v_paid numeric; v_st text; t jsonb; v_name text;
begin
  select * into pol from hr_policy where id = 1;
  select (created_at at time zone v_tz)::date, full_name into v_created, v_name from profiles where id = p_staff;
  select commission into v_cur from staff_summary(p_staff, (ws::timestamp at time zone v_tz), ((ws + 7)::timestamp at time zone v_tz));
  v_cur := coalesce(v_cur, 0);
  for k in 1..pol.avg_weeks loop
    wk := ws - 7 * k;
    continue when wk + 7 <= v_created;   -- أسبوع قبل ما يشتغل
    continue when exists (select 1 from hr_violations v where v.staff_id = p_staff and v.status = 'confirmed' and v.kind = 'absence' and v.day >= wk and v.day < wk + 7);   -- غياب غير مبرر
    select commission into v_c from staff_summary(p_staff, (wk::timestamp at time zone v_tz), ((wk + 7)::timestamp at time zone v_tz));
    v_sum := v_sum + coalesce(v_c, 0); v_n := v_n + 1;
  end loop;
  v_avg := case when v_n > 0 then round(v_sum / v_n, 2) end;
  v_inc := greatest(v_cur - coalesce(v_avg, v_cur), 0);
  v_base := round(v_inc * pol.incentive_pct / 100, 2);
  select total into v_tot from hr_evals where staff_id = p_staff and week_start = ws;
  if v_tot is not null then
    for t in select * from jsonb_array_elements(pol.tiers) loop
      if v_tot >= (t->>0)::numeric then v_f := (t->>1)::numeric; exit; end if;
    end loop;
  end if;
  v_canc := exists (select 1 from hr_violations v where v.staff_id = p_staff and v.status = 'confirmed' and v.kind = 'major' and v.day >= ws and v.day < ws + 7);
  select amount into v_paid from hr_incentive_paid where staff_id = p_staff and week_start = ws;
  if v_f is not null and not v_canc then v_final := round(v_base * v_f / 100, 2); end if;
  v_st := case when v_paid is not null then 'paid' when v_avg is null then 'no_baseline' when v_canc then 'cancelled' when v_tot is null then 'no_eval'
               when v_base = 0 then 'no_increase' when v_final = 0 then 'zero' else 'ready' end;
  return jsonb_build_object('staff_id', p_staff, 'name', v_name, 'week', ws, 'week_commission', v_cur, 'avg', v_avg, 'weeks_used', v_n, 'increase', v_inc,
    'base_incentive', v_base, 'eval_total', v_tot, 'factor', v_f, 'cancelled', v_canc, 'final', v_final, 'paid', v_paid, 'status', v_st);
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_incentive_pay(p_staff uuid, p_week date)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare r jsonb; v_amt numeric; ws date := hr_week_start(p_week);
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  r := hr_inc_row(p_staff, ws);
  if r->>'status' <> 'ready' then raise exception 'الحافز مش جاهز للصرف (الحالة: %)', r->>'status'; end if;
  v_amt := (r->>'final')::numeric;
  insert into hr_incentive_paid(staff_id, week_start, amount, paid_by) values (p_staff, ws, v_amt, auth.uid());
  perform staff_bonus_add(p_staff, v_amt, 'حافز أسبوعي (اللائحة) أسبوع ' || ws, false, null);
  return v_amt;
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_incentives(p_week date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(hr_inc_row(p.id, p_week) order by p.full_name) from profiles p where p.role = 'barber'), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_late_status(p_month date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_tz text := my_tz(); m0 date := date_trunc('month', coalesce(p_month, (now() at time zone my_tz())::date))::date; g int;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select grace_min into g from hr_policy where id = 1;
  return coalesce((select jsonb_agg(x order by (x->>'count')::int desc, x->>'name') from (
    select jsonb_build_object('staff_id', a.staff_id, 'name', p.full_name, 'count', count(*),
             'step', case when count(*) = 1 then 'warning' when count(*) = 2 then 'final_warning' else 'penalty' end,
             'days', jsonb_agg(jsonb_build_object('day', (a.check_in at time zone v_tz)::date, 'min', a.late_min) order by a.check_in)) x
      from attendance a join profiles p on p.id = a.staff_id
     where (a.check_in at time zone v_tz)::date >= m0 and (a.check_in at time zone v_tz)::date < (m0 + interval '1 month')::date and coalesce(a.late_min, 0) > g
     group by a.staff_id, p.full_name) q), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_policy_save(p jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_owner() then raise exception 'اللائحة للمالك بس'; end if;
  update hr_policy set
    incentive_pct = coalesce((p->>'incentive_pct')::numeric, incentive_pct),
    avg_weeks = coalesce((p->>'avg_weeks')::int, avg_weeks),
    grace_min = coalesce((p->>'grace_min')::int, grace_min),
    tiers = coalesce(p->'tiers', tiers), updated_at = now() where id = 1;
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_violation_add(p_staff uuid, p_day date, p_kind text, p_code text, p_details text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_id bigint;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if btrim(coalesce(p_details, '')) = '' then raise exception 'اكتب وقائع المخالفة'; end if;
  insert into hr_violations(staff_id, day, kind, code, details, created_by) values (p_staff, coalesce(p_day, (now() at time zone my_tz())::date), p_kind, nullif(btrim(coalesce(p_code, '')), ''), btrim(p_details), auth.uid()) returning id into v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_violation_decide(p_id bigint, p_confirm boolean, p_reply text, p_action text DEFAULT 'none'::text, p_amount numeric DEFAULT 0)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v hr_violations; v_ded bigint;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select * into v from hr_violations where id = p_id for update;
  if not found then raise exception 'المخالفة مش موجودة'; end if;
  if v.status <> 'open' then raise exception 'المخالفة دي اتقرر فيها قبل كده'; end if;
  if not p_confirm then
    update hr_violations set status = 'dismissed', reply = nullif(btrim(coalesce(p_reply, '')), ''), decided_by = auth.uid(), decided_at = now() where id = p_id;
    return;
  end if;
  if btrim(coalesce(p_reply, '')) = '' then raise exception 'سجّل أقوال الحلاق الأول (اللائحة بتطلب سماع رده قبل التأكيد)'; end if;
  if p_action not in ('none', 'warning', 'final_warning', 'penalty') then raise exception 'إجراء غير صحيح'; end if;
  if p_action = 'penalty' then
    if coalesce(p_amount, 0) <= 0 then raise exception 'اكتب مبلغ الجزاء'; end if;
    insert into staff_transactions(staff_id, kind, amount, note, created_by) values (v.staff_id, 'deduction', p_amount, 'جزاء لائحة: ' || left(v.details, 80), auth.uid()) returning id into v_ded;
  end if;
  update hr_violations set status = 'confirmed', reply = btrim(p_reply), action = p_action, amount = case when p_action = 'penalty' then p_amount else 0 end,
         ded_id = v_ded, decided_by = auth.uid(), decided_at = now() where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_violation_list(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'staff_id', v.staff_id, 'name', p.full_name, 'day', v.day, 'kind', v.kind, 'code', v.code, 'details', v.details,
           'reply', v.reply, 'status', v.status, 'action', v.action, 'amount', v.amount) order by v.day desc, v.id desc)
           from hr_violations v left join profiles p on p.id = v.staff_id where v.day between p_from and p_to), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.hr_week_start(p_d date)
 RETURNS date
 LANGUAGE sql
 STABLE
AS $function$
  select p_d - ((extract(dow from p_d)::int - (select week_dow from hr_policy where id = 1) + 7) % 7)
$function$
;

CREATE OR REPLACE FUNCTION public.incentive_approve(p_staff uuid, p_ws date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb; v_status text; v_final numeric; v_tx bigint; v_ins int;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_ws <> p_week_start(p_ws) then raise exception 'تاريخ بداية الأسبوع غلط'; end if;
  perform pg_advisory_xact_lock(hashtext('incentive:' || p_staff::text || ':' || p_ws::text));
  r := p_incentive_week(p_staff, p_ws); v_status := r->>'status'; v_final := (r->>'final_incentive')::numeric;
  if v_status not in ('ready', 'cancelled', 'no_baseline', 'no_increase') then raise exception 'الأسبوع مش جاهز للاعتماد (%)', v_status; end if;
  insert into staff_incentive_weeks(staff_id, week_start, income, avg_income, increase, base_incentive, rating_total, rating_factor, cancelled, final_incentive, status)
  values (p_staff, p_ws, (r->>'income')::numeric, (r->>'avg_income')::numeric, (r->>'increase')::numeric, (r->>'base_incentive')::numeric,
          (r->>'rating')::int, (r->>'rating_factor')::numeric, (r->>'cancelled')::boolean, v_final, v_status)
  on conflict (staff_id, week_start) do nothing;
  get diagnostics v_ins = row_count;
  if v_ins = 0 then raise exception 'الأسبوع ده اتعتمد قبل كده'; end if;
  if v_final > 0 then
    insert into staff_transactions(staff_id, kind, amount, note) values (p_staff, 'bonus', v_final, 'حافز أسبوعي (لائحة الحوافز) — أسبوع ' || to_char(p_ws, 'YYYY-MM-DD')) returning id into v_tx;
    update staff_incentive_weeks set tx_id = v_tx where staff_id = p_staff and week_start = p_ws;
  end if;
  return jsonb_build_object('ok', true, 'status', v_status, 'final_incentive', v_final);
end $function$
;

CREATE OR REPLACE FUNCTION public.incentive_board(p_ws date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ws date; r jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  ws := p_week_start(coalesce(p_ws, (now() at time zone my_tz())::date - 7));
  select coalesce(jsonb_agg(p_incentive_week(p.id, ws) || jsonb_build_object('name', p.full_name, 'enabled', coalesce(c.enabled, true)) order by p.full_name), '[]'::jsonb) into r
    from profiles p left join staff_incentive_cfg c on c.staff_id = p.id where p.role::text = 'barber';
  return jsonb_build_object('week_start', ws, 'week_end', ws + 6, 'closed', ws + 6 < (now() at time zone my_tz())::date, 'rows', r);
end $function$
;

CREATE OR REPLACE FUNCTION public.incentive_set_enabled(p_staff uuid, p_enabled boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  insert into staff_incentive_cfg(staff_id, enabled) values (p_staff, coalesce(p_enabled, true)) on conflict (staff_id) do update set enabled = excluded.enabled;
end $function$
;

CREATE OR REPLACE FUNCTION public.inv_comm_adj(p_inv bigint, p_barber_pct numeric)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(sum(
    greatest(ii.unit_price*ii.qty - coalesce(ii.assistant_cut,0) - coalesce(ii.mat_cost,0), 0)
    * case when coalesce(i.subtotal,0) > 0 then i.total / i.subtotal else 1 end
    * (ii.comm_pct - coalesce(p_barber_pct,0)) / 100), 0)
  from invoice_items ii join invoices i on i.id = ii.invoice_id
  where ii.invoice_id = p_inv and ii.comm_pct is not null;
$function$
;

CREATE OR REPLACE FUNCTION public.invoice_attach_customer(p_invoice bigint, p_customer bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare i invoices; v_c customers; v_mult numeric; v_pts int := 0; v_base numeric; v_every int; v_loy boolean := p11_cfg_bool('ff_loyalty',true); v_bonus int := 0;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select * into i from invoices where id = p_invoice for update;
  if not found then raise exception 'الفاتورة مش موجودة'; end if;
  if i.customer_id is not null then raise exception 'الفاتورة دي مربوطة بعميل بالفعل'; end if;
  select * into v_c from customers where id = p_customer for update;
  if not found then raise exception 'العميل مش موجود'; end if;
  update invoices set customer_id = p_customer where id = p_invoice;
  if v_loy then
    select t.mult into v_mult from loyalty_tier(v_c.lifetime_points) t;
    v_base := case when p11_cfg_bool('disc_affects_points',true) then i.total else i.subtotal end;
    v_pts := floor(v_base / greatest((setting('points_per_currency','10'::jsonb))::text::numeric,1) * coalesce(v_mult,1))::int;
    if v_pts > 0 then
      perform add_points(p_customer, v_pts, 'purchase', p_invoice, 'فاتورة قديمة #' || i.no);
      update loyalty_ledger set created_at = i.created_at where id = (select max(id) from loyalty_ledger where customer_id = p_customer and invoice_id = p_invoice and reason = 'purchase');
    end if;
  end if;
  update customers set visits = visits + 1 where id = p_customer;
  if v_loy then
    v_every := greatest((setting('visit_bonus_every','5'::jsonb))::text::int,1);
    if (v_c.visits + 1) % v_every = 0 then
      v_bonus := (setting('visit_bonus_points','100'::jsonb))::text::int;
      perform add_points(p_customer, v_bonus, 'visit', p_invoice, 'مكافأة ' || (v_c.visits + 1) || ' زيارة');
    end if;
  end if;
  return jsonb_build_object('points', v_pts, 'bonus', v_bonus, 'visits', v_c.visits + 1, 'name', v_c.name);
end $function$
;

CREATE OR REPLACE FUNCTION public.invoice_remove_item(p_invoice bigint, p_item bigint, p_force boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  i invoices; it invoice_items; v_led loyalty_ledger;
  v_day date; v_closed boolean := false; v_n int;
  v_sub numeric; v_disc numeric; v_total numeric; v_unpaid numeric;
  v_old_base numeric; v_new_base numeric; v_new_pts int; v_diff int := 0;
  v_restored boolean := false; v_aff boolean := p11_cfg_bool('disc_affects_points', true);
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select * into i from invoices where id = p_invoice for update;
  if not found then raise exception 'الفاتورة مش موجودة'; end if;
  if i.settles_invoice is not null then raise exception 'دي فاتورة سداد دين، مينفعش تتعدّل'; end if;
  select * into it from invoice_items where id = p_item and invoice_id = p_invoice for update;
  if not found then raise exception 'البند مش موجود في الفاتورة دي'; end if;
  select count(*) into v_n from invoice_items where invoice_id = p_invoice;
  if v_n <= 1 then raise exception 'ده آخر بند في الفاتورة. لو عايز تلغيها احذف الفاتورة كلها'; end if;

  select b.day into v_day from business_days b where b.closed_at is not null and i.created_at < b.closed_at order by b.closed_at limit 1;
  v_closed := v_day is not null and exists (select 1 from cash_closings c where c.day = v_day);
  if v_closed and not coalesce(p_force, false) then
    return jsonb_build_object('removed', false, 'needs_force', true, 'day', v_day);
  end if;

  v_sub    := greatest(i.subtotal - it.unit_price * it.qty, 0);
  v_disc   := least(coalesce(i.discount, 0), v_sub);
  v_unpaid := least(coalesce(i.unpaid, 0), v_sub - v_disc);
  v_total  := (v_sub - v_disc - v_unpaid) + coalesce(i.extra_paid, 0);

  if it.item_type = 'product' and it.item_id is not null then
    update products set stock = stock + it.qty where id = it.item_id;
    v_restored := found;
    if v_restored then
      insert into stock_movements(product_id, qty, reason) values (it.item_id, it.qty, 'void');
    end if;
  end if;

  if i.customer_id is not null then
    select * into v_led from loyalty_ledger where invoice_id = i.id and reason = 'purchase' order by id limit 1;
    if found and v_led.points > 0 then
      v_old_base := case when v_aff then i.total else i.subtotal end;
      v_new_base := case when v_aff then v_total else v_sub end;
      if v_old_base > 0 then
        v_new_pts := floor(v_led.points * least(v_new_base / v_old_base, 1))::int;
        v_diff := v_led.points - v_new_pts;
        if v_diff > 0 then
          update loyalty_ledger set points = v_new_pts, note = coalesce(note, '') || ' (اتعدّلت: اتحذف بند من الفاتورة)' where id = v_led.id;
          update customers set points = greatest(points - v_diff, 0), lifetime_points = greatest(lifetime_points - v_diff, 0) where id = i.customer_id;
        end if;
      end if;
    end if;
  end if;

  insert into deletion_log(table_name, row_id, row_data, extra, deleted_by)
  values ('invoice_items', it.id::text, to_jsonb(it),
          jsonb_build_object('invoice_id', i.id, 'invoice_no', i.no, 'old_total', i.total, 'new_total', v_total,
                             'stock_restored', v_restored, 'points_reduced', v_diff, 'day_was_closed', v_closed), auth.uid());

  delete from invoice_items where id = it.id;
  update invoices set subtotal = v_sub, discount = v_disc, total = v_total, unpaid = v_unpaid where id = i.id;

  if v_closed then perform p32_refresh_closing(v_day, 'invoice_remove_item #' || i.no); end if;

  return jsonb_build_object('removed', true, 'no', i.no, 'item', it.name, 'old_total', i.total, 'new_total', v_total,
                            'stock_restored', v_restored, 'points_reduced', v_diff, 'refreshed_day', case when v_closed then v_day end);
end $function$
;

CREATE OR REPLACE FUNCTION public.invoice_set_paid(p_invoice bigint, p_paid numeric, p_force boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare i invoices; v_day date; v_closed boolean := false;
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  select * into i from invoices where id = p_invoice for update;
  if not found then raise exception 'الفاتورة مش موجودة'; end if;
  if not is_mgr() and (i.created_at < now() - interval '15 minutes' or i.cashier_id is distinct from auth.uid()) then
    raise exception 'تعديل المبلغ المدفوع للمدير بعد ما الفاتورة تعدي 15 دقيقة'; end if;
  if p_paid is null or p_paid < i.subtotal - i.discount then raise exception 'المبلغ المدفوع (%) أقل من المطلوب (%)', coalesce(p_paid,0), i.subtotal - i.discount; end if;
  if p_paid - (i.subtotal - i.discount) > 100000 then raise exception 'المبلغ كبير بشكل غير طبيعي'; end if;
  -- يوم الفاتورة = أول يوم اتقفل بعد وقتها (نفس تعريف نافذة اليوم)
  select b.day into v_day from business_days b where b.closed_at is not null and i.created_at < b.closed_at order by b.closed_at limit 1;
  v_closed := v_day is not null and exists (select 1 from cash_closings c where c.day = v_day);
  if v_closed then
    if not is_mgr() then raise exception 'اليوم ده مقفول: التعديل للمدير'; end if;
    if not coalesce(p_force, false) then
      return jsonb_build_object('needs_force', true, 'day', v_day, 'due', i.subtotal - i.discount);
    end if;
  end if;
  update invoices set total = p_paid, extra_paid = p_paid - (i.subtotal - i.discount) where id = p_invoice;
  if v_closed then perform p32_refresh_closing(v_day, 'invoice_set_paid #' || i.no); end if;
  return jsonb_build_object('due', i.subtotal - i.discount, 'paid', p_paid, 'extra', p_paid - (i.subtotal - i.discount), 'refreshed_day', case when v_closed then v_day end);
end $function$
;

CREATE OR REPLACE FUNCTION public.invoice_set_payment(p_invoice bigint, p_channel text, p_ref text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare i invoices; r text := nullif(btrim(coalesce(p_ref, '')), '');
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  select * into i from invoices where id = p_invoice for update;
  if not found then raise exception 'الفاتورة مش موجودة'; end if;
  if not is_mgr() and (i.created_at < now() - interval '15 minutes' or i.cashier_id is distinct from auth.uid()) then
    raise exception 'تعديل طريقة الدفع للمدير بعد ما الفاتورة تعدي 15 دقيقة'; end if;
  if i.payment_method <> 'wallet' then raise exception 'القناة دي للدفع بالمحفظة بس'; end if;
  if p_channel is null or p_channel not in ('vodafone_cash', 'instapay', 'other_wallet') then raise exception 'قناة دفع غير صحيحة'; end if;
  if p_channel in ('vodafone_cash', 'instapay') and (r is null or char_length(r) < 4) then raise exception 'اكتب رقم العملية (4 أرقام/حروف على الأقل)'; end if;
  begin
    update invoices set pay_channel = p_channel, pay_ref = r where id = p_invoice;
  exception when unique_violation then
    raise exception 'رقم العملية ده اتسجّل قبل كده على فاتورة تانية';
  end;
end $function$
;

CREATE OR REPLACE FUNCTION public.invoice_set_unpaid(p_invoice bigint, p_unpaid numeric, p_name text DEFAULT NULL::text, p_phone text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare i invoices; v_nm text := nullif(btrim(coalesce(p_name, '')), ''); v_ph text := nullif(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), '');
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  select * into i from invoices where id = p_invoice for update;
  if not found then raise exception 'الفاتورة مش موجودة'; end if;
  if not is_mgr() and (i.created_at < now() - interval '15 minutes' or i.cashier_id is distinct from auth.uid()) then
    raise exception 'تسجيل الدين للمدير بعد ما الفاتورة تعدي 15 دقيقة'; end if;
  if i.settles_invoice is not null then raise exception 'دي فاتورة سداد'; end if;
  if i.unpaid > 0 then raise exception 'الفاتورة دي عليها دين متسجل بالفعل'; end if;
  if i.extra_paid > 0 then raise exception 'الفاتورة دي فيها زيادة مدفوعة — مينفعش يتسجل عليها دين'; end if;
  if p_unpaid is null or p_unpaid <= 0 then raise exception 'مبلغ الباقي لازم يكون أكبر من صفر'; end if;
  if p_unpaid >= i.total then raise exception 'الباقي (%) لازم يكون أقل من إجمالي الفاتورة (%) — لازم الزبون يدفع جزء على الأقل', p_unpaid, i.total; end if;
  if i.customer_id is null and v_nm is null then raise exception 'اكتب اسم الزبون اللي عليه الباقي'; end if;
  update invoices set total = total - p_unpaid, unpaid = p_unpaid, debtor_name = v_nm, debtor_phone = v_ph where id = p_invoice;
  return jsonb_build_object('paid', i.total - p_unpaid, 'unpaid', p_unpaid);
end $function$
;

CREATE OR REPLACE FUNCTION public.is_day_closed(p_day date)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case when is_mgr() or has_perm('use_pos') then exists (select 1 from cash_closings c where c.day = p_day) else null end $function$
;

CREATE OR REPLACE FUNCTION public.is_front()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(my_role()::text in ('owner','cashier','manager'), false) $function$
;

CREATE OR REPLACE FUNCTION public.is_mgr()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(my_role()::text in ('owner','manager'), false) $function$
;

CREATE OR REPLACE FUNCTION public.is_owner()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select coalesce(my_role() = 'owner', false) $function$
;

CREATE OR REPLACE FUNCTION public.is_staff()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(my_role()::text in ('owner','cashier','barber','manager'), false) $function$
;

CREATE OR REPLACE FUNCTION public.item_count(p_product bigint, p_boxes integer, p_open numeric DEFAULT 0, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p products; m materials; v_open numeric := coalesce(p_open, 0); d int;
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if p_boxes is null or p_boxes < 0 then raise exception 'عدد العلب غلط'; end if;
  select * into p from products where id = p_product and not archived for update;
  if not found then raise exception 'الصنف مش موجود'; end if;
  select * into m from materials where product_id = p_product for update;
  if found then
    if v_open < 0 or v_open >= m.pack_size then raise exception 'المفتوح لازم يكون أقل من محتوى العلبة (% %)', m.pack_size, m.unit; end if;
    update materials set open_qty = v_open, stock = p_boxes * pack_size + v_open where id = m.id;
  end if;
  d := p_boxes - p.stock;
  if d <> 0 then
    update products set stock = p_boxes where id = p_product;
    insert into stock_movements(product_id, qty, reason) values (p_product, d, 'count');
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.item_from_material(p_material bigint, p_pack numeric, p_pack_cost numeric, p_price numeric, p_for_sale boolean DEFAULT false)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare m materials; v_pid bigint; v_boxes int; v_open numeric; v_stock numeric;
begin
  if not is_mgr() then raise exception 'للمالك أو المدير بس'; end if;
  if p_pack is null or p_pack <= 0 or p_pack > 1000000 then raise exception 'محتوى العلبة غلط'; end if;
  if coalesce(p_pack_cost, -1) < 0 then raise exception 'سعر شراء العلبة غلط'; end if;
  select * into m from materials where id = p_material and not coalesce(archived, false) for update;
  if not found then raise exception 'الخامة مش موجودة'; end if;
  if m.product_id is not null then raise exception 'الخامة دي مربوطة بصنف بالفعل'; end if;
  if exists (select 1 from products x where lower(btrim(x.name)) = lower(btrim(m.name)) and not x.archived) then raise exception 'فيه صنف بنفس الاسم «%»', m.name; end if;
  v_stock := greatest(m.stock, 0);
  v_boxes := floor(v_stock / p_pack)::int;
  v_open := v_stock - v_boxes * p_pack;
  insert into products(name, price, cost, stock, min_stock, for_sale)
    values (m.name, coalesce(p_price, 0), p_pack_cost, v_boxes, ceil(greatest(m.min_stock, 0) / p_pack)::int, coalesce(p_for_sale, false)) returning id into v_pid;
  insert into stock_movements(product_id, qty, reason) select v_pid, v_boxes, 'restock' where v_boxes > 0;
  update materials set product_id = v_pid, pack_size = p_pack, open_qty = v_open, cost = round(p_pack_cost / p_pack, 3),
         min_stock = ceil(greatest(min_stock, 0) / p_pack) * p_pack, stock = v_boxes * p_pack + v_open where id = p_material;
  return v_pid;
end $function$
;

CREATE OR REPLACE FUNCTION public.item_issue(p_material bigint, p_qty numeric, p_note text DEFAULT NULL::text)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare m materials;
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'اكتب كمية أكبر من صفر'; end if;
  select * into m from materials where id = p_material and not coalesce(archived, false);
  if not found then raise exception 'الصنف مش موجود'; end if;
  if m.stock < p_qty then raise exception 'رصيد المخزون (% %) مش كفاية', round(m.stock, 3), m.unit; end if;
  insert into material_movements(material_id, qty, reason, note, created_by) values (p_material, -p_qty, 'shop_issue', coalesce(nullif(btrim(coalesce(p_note, '')), ''), 'صرف للمحل'), auth.uid());
  return (select stock from materials where id = p_material);
end $function$
;

CREATE OR REPLACE FUNCTION public.item_make_shared(p_product bigint, p_consumption jsonb DEFAULT '[]'::jsonb, p_unit text DEFAULT 'قطعة'::text, p_pack numeric DEFAULT 1)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p products; v_mid bigint; r jsonb; v_q numeric; v_unit text := coalesce(nullif(btrim(p_unit), ''), 'قطعة'); v_pack numeric := coalesce(p_pack, 1);
begin
  if not is_mgr() then raise exception 'للمالك أو المدير بس'; end if;
  if v_pack <= 0 or v_pack > 1000000 then raise exception 'حجم العبوة غلط'; end if;
  select * into p from products where id = p_product;
  if not found then raise exception 'الصنف مش موجود'; end if;
  select id into v_mid from materials where product_id = p_product;
  if v_mid is null then
    insert into materials(name, unit, stock, min_stock, cost, active, product_id, pack_size, open_qty)
      values (p.name, v_unit, p.stock * v_pack, p.min_stock * v_pack, round(p.cost / v_pack, 3), true, p_product, v_pack, 0) returning id into v_mid;
  else
    update materials set unit = v_unit, pack_size = v_pack, stock = p.stock * v_pack + least(open_qty, v_pack), open_qty = least(open_qty, v_pack),
           cost = round(p.cost / v_pack, 3), min_stock = p.min_stock * v_pack where id = v_mid;
  end if;
  for r in select * from jsonb_array_elements(coalesce(p_consumption, '[]'::jsonb)) loop
    v_q := (r->>'qty')::numeric;
    if v_q is null or v_q < 0 or v_q > 1000000 then raise exception 'كمية الاستهلاك غلط'; end if;
    if v_q = 0 then
      delete from service_materials where service_id = (r->>'service_id')::bigint and material_id = v_mid;
    else
      insert into service_materials(service_id, material_id, qty) values ((r->>'service_id')::bigint, v_mid, v_q)
        on conflict (service_id, material_id) do update set qty = excluded.qty;
    end if;
  end loop;
  return v_mid;
end $function$
;

CREATE OR REPLACE FUNCTION public.item_save(p_id bigint, p_name text, p_unit text, p_pack numeric, p_cost numeric, p_price numeric, p_for_sale boolean, p_min numeric, p_group text, p_consumable boolean, p_consumption jsonb DEFAULT '[]'::jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_mgr() then raise exception 'للمالك أو المدير بس'; end if;
  return item_save_core(p_id, p_name, p_unit, p_pack, p_cost, p_price, p_for_sale, p_min, p_group, p_consumable, p_consumption);
end $function$
;

CREATE OR REPLACE FUNCTION public.item_save_core(p_id bigint, p_name text, p_unit text, p_pack numeric, p_cost numeric, p_price numeric, p_for_sale boolean, p_min numeric, p_group text, p_consumable boolean, p_consumption jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_id bigint := p_id; v_name text := btrim(coalesce(p_name, '')); v_unit text := coalesce(nullif(btrim(coalesce(p_unit, '')), ''), 'قطعة');
        v_pack numeric := coalesce(p_pack, 1); v_mid bigint; p products; r jsonb; v_q numeric; v_grp text := nullif(btrim(coalesce(p_group, '')), '');
begin
  if v_name = '' then raise exception 'اكتب اسم الصنف'; end if;
  if v_pack <= 0 or v_pack > 1000000 then raise exception 'محتوى العلبة غلط'; end if;
  if coalesce(p_cost, 0) < 0 or coalesce(p_price, 0) < 0 or coalesce(p_min, 0) < 0 then raise exception 'الأسعار والحد الأدنى لازم أرقام موجبة'; end if;
  if exists (select 1 from products x where lower(btrim(x.name)) = lower(v_name) and not x.archived and x.id is distinct from v_id) then
    raise exception 'فيه صنف بنفس الاسم «%»', v_name;
  end if;
  if v_id is null then
    insert into products(name, price, cost, stock, min_stock, for_sale)
      values (v_name, coalesce(p_price, 0), coalesce(p_cost, 0), 0, round(coalesce(p_min, 0))::int, coalesce(p_for_sale, true)) returning id into v_id;
  else
    update products set name = v_name, price = coalesce(p_price, 0), cost = coalesce(p_cost, 0), min_stock = round(coalesce(p_min, 0))::int, for_sale = coalesce(p_for_sale, true)
     where id = v_id and not archived;
    if not found then raise exception 'الصنف مش موجود'; end if;
  end if;
  select * into p from products where id = v_id;
  select id into v_mid from materials where product_id = v_id;
  if coalesce(p_consumable, false) then
    if v_mid is null then
      insert into materials(name, unit, stock, min_stock, cost, active, product_id, pack_size, open_qty, group_name)
        values (v_name, v_unit, p.stock * v_pack, p.min_stock * v_pack, round(p.cost / v_pack, 3), true, v_id, v_pack, 0, v_grp) returning id into v_mid;
    else
      update materials set name = v_name, unit = v_unit, pack_size = v_pack, open_qty = least(open_qty, v_pack),
             stock = p.stock * v_pack + least(open_qty, v_pack), cost = round(p.cost / v_pack, 3), min_stock = p.min_stock * v_pack, group_name = v_grp, active = true
       where id = v_mid;
    end if;
    for r in select * from jsonb_array_elements(coalesce(p_consumption, '[]'::jsonb)) loop
      v_q := (r->>'qty')::numeric;
      if v_q is null or v_q < 0 or v_q > 1000000 then raise exception 'كمية الاستهلاك غلط'; end if;
      if v_q = 0 then delete from service_materials where service_id = (r->>'service_id')::bigint and material_id = v_mid;
      else insert into service_materials(service_id, material_id, qty) values ((r->>'service_id')::bigint, v_mid, v_q)
             on conflict (service_id, material_id) do update set qty = excluded.qty;
      end if;
    end loop;
  elsif v_mid is not null then          -- اتشال الاستهلاك: الخامة بتتوقف وتتشال من الخدمات
    delete from service_materials where material_id = v_mid;
    update materials set active = false, optional = false where id = v_mid;
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.item_shop_count(p_material bigint, p_qty numeric, p_note text DEFAULT NULL::text)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare m materials;
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if p_qty is null or p_qty < 0 then raise exception 'الكمية غلط'; end if;
  select * into m from materials where id = p_material and not coalesce(archived, false) for update;
  if not found then raise exception 'الصنف مش موجود'; end if;
  if p_qty <> m.shop_qty then
    insert into material_movements(material_id, qty, reason, note, created_by) values (p_material, p_qty - m.shop_qty, 'shop_count', coalesce(nullif(btrim(coalesce(p_note, '')), ''), 'جرد المحل'), auth.uid());
  end if;
  return p_qty;
end $function$
;

CREATE OR REPLACE FUNCTION public.items_consumption(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz();
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(x order by (x->>'cost')::numeric desc) from (
    select jsonb_build_object('id', m.id, 'name', m.name, 'unit', m.unit,
             'service_qty', coalesce(sum(-mm.qty) filter (where mm.reason in ('service','service_option')), 0) - coalesce(sum(mm.qty) filter (where mm.reason = 'service_void'), 0),
             'issue_qty', coalesce(sum(-mm.qty) filter (where mm.reason = 'issue'), 0),
             'cost', round(m.cost * (coalesce(sum(-mm.qty) filter (where mm.reason in ('service','service_option','issue')), 0) - coalesce(sum(mm.qty) filter (where mm.reason = 'service_void'), 0)), 2)) x
      from material_movements mm join materials m on m.id = mm.material_id
     where mm.reason in ('service','service_option','service_void','issue') and (mm.created_at at time zone v_tz)::date between p_from and p_to
     group by m.id, m.name, m.unit, m.cost) q), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.kiosk_att(p_token text, p_code text, p_pin text, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_p profiles; v_open attendance; v_now timestamp; v_sh staff_shifts; v_late int := 0; v_note text; v_leave boolean; v_fails int; v_in timestamptz;
begin
  if not exists (select 1 from kiosk_devices where active and token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex')) then
    return jsonb_build_object('ok', false, 'device', false, 'msg', 'الجهاز ده مش مصرّح'); end if;
  p_code := trim(coalesce(p_code, ''));
  delete from kiosk_fails where at < now() - interval '1 day';
  select count(*) into v_fails from kiosk_fails where code = p_code and at > now() - interval '10 minutes';
  if v_fails >= 5 then return jsonb_build_object('ok', false, 'msg', 'محاولات غلط كتير. استنى 10 دقايق أو كلّم المدير'); end if;
  select p.* into v_p from profiles p join staff_pins s on s.staff_id = p.id
   where p.code = p_code and p.role::text not in ('owner', 'customer') and s.pin_hash = crypt(coalesce(p_pin, ''), s.pin_hash) limit 1;
  if v_p.id is null then
    insert into kiosk_fails(code) values (p_code);
    return jsonb_build_object('ok', false, 'msg', 'الكود أو الـ PIN غلط'); end if;
  delete from kiosk_fails where code = p_code;
  perform pg_advisory_xact_lock(hashtext('kiosk_att:' || v_p.id::text));
  select * into v_open from attendance where staff_id = v_p.id and check_out is null order by check_in desc limit 1;

  if p_action = 'status' then
    return jsonb_build_object('ok', true, 'name', v_p.full_name, 'present', v_open.id is not null, 'since', v_open.check_in);
  elsif p_action = 'in' then
    if v_open.id is not null then return jsonb_build_object('ok', false, 'msg', 'إنت مسجل حضور بالفعل'); end if;
    v_now := now() at time zone my_tz();
    select exists (select 1 from staff_leaves l where l.staff_id = v_p.id and v_now::date between l.from_date and l.to_date) into v_leave;
    select * into v_sh from staff_shifts where staff_id = v_p.id and weekday = extract(dow from v_now)::int;
    if v_leave then v_note := 'يوم إجازة';
    elsif v_sh.staff_id is not null and v_sh.is_off then v_note := 'يوم إجازة أسبوعية';
    elsif v_sh.staff_id is not null then v_late := greatest(0, floor(extract(epoch from (v_now::time - v_sh.start_time)) / 60)::int); end if;
    insert into attendance(staff_id, late_min, note, source) values (v_p.id, v_late, v_note, 'kiosk');
    return jsonb_build_object('ok', true, 'name', v_p.full_name, 'msg',
      case when v_note is not null then 'اتسجل حضورك (' || v_note || ')'
           when v_late > 0 then 'اتسجل حضورك - متأخر ' || v_late || ' دقيقة' else 'اتسجل حضورك في الميعاد ✓' end);
  elsif p_action = 'out' then
    if v_open.id is null then return jsonb_build_object('ok', false, 'msg', 'مفيش حضور مسجل'); end if;
    update attendance set check_out = now() where id = v_open.id returning check_in into v_in;
    return jsonb_build_object('ok', true, 'name', v_p.full_name, 'msg', 'اتسجل انصرافك - مدة الشغل ' || round(extract(epoch from now() - v_in) / 3600, 1) || ' ساعة');
  end if;
  return jsonb_build_object('ok', false, 'msg', 'أمر غير معروف');
end $function$
;

CREATE OR REPLACE FUNCTION public.kiosk_att_offline(p_token text, p_code text, p_pin text, p_action text, p_at timestamp with time zone, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare v_p profiles; v_open attendance; v_now timestamp; v_sh staff_shifts; v_late int := 0; v_note text; v_leave boolean;
        v_fails int; v_resp jsonb; v_id bigint;
begin
  if not exists (select 1 from kiosk_devices where active and token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex')) then
    return jsonb_build_object('ok', false, 'device', false, 'msg', 'الجهاز ده مش مصرّح');
  end if;
  if p_request_id is null or p_at is null or p_action not in ('in', 'out') then return jsonb_build_object('ok', false, 'msg', 'بيانات غير مكتملة'); end if;
  perform pg_advisory_xact_lock(hashtextextended('offop:' || p_request_id::text, 0));
  select response into v_resp from offline_op_receipts where request_id = p_request_id;
  if found then return v_resp; end if;
  if p_at > now() + interval '2 minutes' then return jsonb_build_object('ok', false, 'msg', 'وقت العملية في المستقبل'); end if;
  if p_at < now() - interval '36 hours' then return jsonb_build_object('ok', false, 'msg', 'العملية أقدم من 36 ساعة، سجّلها المدير يدوي'); end if;

  p_code := trim(coalesce(p_code, ''));
  delete from kiosk_fails where at < now() - interval '1 day';
  select count(*) into v_fails from kiosk_fails where code = p_code and at > now() - interval '10 minutes';
  if v_fails >= 5 then return jsonb_build_object('ok', false, 'msg', 'محاولات غلط كتير. استنى 10 دقايق أو كلّم المدير'); end if;
  select p.* into v_p from profiles p join staff_pins s on s.staff_id = p.id
   where p.code = p_code and p.role::text not in ('owner', 'customer') and s.pin_hash = crypt(coalesce(p_pin, ''), s.pin_hash) limit 1;
  if v_p.id is null then
    insert into kiosk_fails(code) values (p_code);
    return jsonb_build_object('ok', false, 'msg', 'الكود أو الـ PIN غلط');
  end if;
  delete from kiosk_fails where code = p_code;
  perform pg_advisory_xact_lock(hashtext('kiosk_att:' || v_p.id::text));

  if p_action = 'in' then
    if exists (select 1 from attendance a where a.staff_id = v_p.id
                and a.check_in <= p_at and coalesce(a.check_out, 'infinity'::timestamptz) > p_at) then
      v_resp := jsonb_build_object('ok', false, 'name', v_p.full_name, 'msg', 'مسجل حضور بالفعل في الوقت ده');
      return v_resp;
    end if;
    v_now := p_at at time zone my_tz();
    select exists (select 1 from staff_leaves l where l.staff_id = v_p.id and v_now::date between l.from_date and l.to_date) into v_leave;
    select * into v_sh from staff_shifts where staff_id = v_p.id and weekday = extract(dow from v_now)::int;
    if v_leave then v_note := 'يوم إجازة';
    elsif v_sh.staff_id is not null and v_sh.is_off then v_note := 'يوم إجازة أسبوعية';
    elsif v_sh.staff_id is not null then v_late := greatest(0, floor(extract(epoch from (v_now::time - v_sh.start_time)) / 60)::int); end if;
    insert into attendance(staff_id, check_in, late_min, note, source) values (v_p.id, p_at, v_late, v_note, 'kiosk')
      returning id into v_id;
    v_resp := jsonb_build_object('ok', true, 'name', v_p.full_name, 'id', v_id, 'msg', 'اتسجل حضورك (أوفلاين)' || case when v_late > 0 then ' - متأخر ' || v_late || ' دقيقة' else '' end);
  else
    select * into v_open from attendance a where a.staff_id = v_p.id and a.check_out is null and a.check_in <= p_at order by a.check_in desc limit 1;
    if v_open.id is null then return jsonb_build_object('ok', false, 'name', v_p.full_name, 'msg', 'مفيش حضور مسجل قبل وقت الانصراف ده'); end if;
    if p_at - v_open.check_in > interval '20 hours' then return jsonb_build_object('ok', false, 'name', v_p.full_name, 'msg', 'مدة الشغل أكتر من 20 ساعة، راجع المدير'); end if;
    update attendance set check_out = p_at where id = v_open.id;
    v_resp := jsonb_build_object('ok', true, 'name', v_p.full_name, 'id', v_open.id, 'msg', 'اتسجل انصرافك (أوفلاين)');
  end if;
  insert into offline_op_receipts(request_id, kind, created_by, response, occurred_at) values (p_request_id, 'att_' || p_action, v_p.id, v_resp, p_at);
  return v_resp;
end $function$
;

CREATE OR REPLACE FUNCTION public.kiosk_new_token()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v text;
begin
  if auth.uid() is null or coalesce(my_role()::text, '') not in ('owner','manager','cashier') then
    raise exception 'غير مصرح';
  end if;
  delete from kiosk_tokens where created_at < now() - interval '10 minutes';
  v := replace(gen_random_uuid()::text, '-', '');
  insert into kiosk_tokens(token) values (v);
  return jsonb_build_object('token', v, 'valid_sec', 75);
end $function$
;

CREATE OR REPLACE FUNCTION public.kiosk_q(p_token text, p_code text, p_pin text, p_action text, p_id bigint DEFAULT NULL::bigint, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare w jsonb; v_list jsonb;
begin
  w := kiosk_who(p_token, p_code, p_pin);
  if not (w->>'ok')::boolean then return w; end if;
  perform set_config('request.jwt.claim.sub', w->>'id', true);
  if p_action <> 'list' then
    begin
      if p_action = 'call' then perform call_ticket(p_id);
      elsif p_action = 'arrive' then perform confirm_arrival(p_id);
      elsif p_action = 'start' then perform start_service(p_id);
      elsif p_action = 'finish' then perform finish_ticket(p_id);
      elsif p_action = 'skip' then perform skip_ticket(p_id, p_reason);
      else return jsonb_build_object('ok', false, 'msg', 'أمر غير معروف'); end if;
    exception when others then
      return jsonb_build_object('ok', false, 'msg', sqlerrm);
    end;
  end if;
  select coalesce(jsonb_agg(t order by t.ord), '[]'::jsonb) into v_list from (
    select a.id, a.ticket_code as code, c.name as cname, c.phone as cphone, b.full_name as barber,
           a.status::text as status, (a.called_at is not null) as called, a.call_count as calls,
           coalesce(a.sort_at, a.created_at) as ord,
           (select string_agg(s.name, ' + ') from appointment_services x join services s on s.id = x.service_id where x.appointment_id = a.id) as services
      from appointments a left join customers c on c.id = a.customer_id left join profiles b on b.id = a.barber_id
     where a.day between biz_today() - 1 and biz_today()
       and a.status::text in ('upcoming', 'checked_in', 'in_service')
       and p15_can_touch(a.id)) t;
  return jsonb_build_object('ok', true, 'name', w->>'name', 'tickets', v_list);
end $function$
;

CREATE OR REPLACE FUNCTION public.kiosk_scan(p_token text, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_lat float8; v_lng float8; v_msg text;
begin
  if auth.uid() is null then raise exception 'سجّل دخولك الأول'; end if;
  if p_action not in ('in','out') then raise exception 'اختار حضور أو انصراف'; end if;
  if p_token is null or not exists (select 1 from kiosk_tokens where token = p_token and created_at > now() - interval '75 seconds') then
    raise exception 'الباركود انتهى، امسح الباركود الحالي من التابلت';
  end if;
  -- الباركود نفسه بيثبت إنه جوه الصالون، فبنعدّي فحص الـGPS بإحداثيات الصالون
  v_lat := nullif(setting('salon_lat','null'::jsonb) #>> '{}', '')::float8;
  v_lng := nullif(setting('salon_lng','null'::jsonb) #>> '{}', '')::float8;
  if p_action = 'in' then v_msg := check_in(v_lat, v_lng);
  else v_msg := check_out(v_lat, v_lng); end if;
  return jsonb_build_object('action', p_action, 'msg', v_msg);
end $function$
;

CREATE OR REPLACE FUNCTION public.kiosk_team(p_token text, p_code text, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare w jsonb; v_staff jsonb;
begin
  w := kiosk_who(p_token, p_code, p_pin);
  if not (w->>'ok')::boolean then return w; end if;
  perform set_config('request.jwt.claim.sub', w->>'id', true);
  if not (is_mgr() or can_use_pos()) then return jsonb_build_object('ok', false, 'msg', 'مش مصرّح'); end if;
  select coalesce(jsonb_agg(to_jsonb(s) order by s.ord, s.name), '[]'::jsonb) into v_staff from (
    select p.id, p.full_name as name, p.role::text as role,
           case p.role::text when 'barber' then 0 when 'assistant' then 1 when 'cashier' then 2 else 3 end as ord,
           exists (select 1 from attendance at where at.staff_id = p.id and at.check_out is null) as present,
           coalesce((select jsonb_agg(t order by t.ord) from (
             select a.id, a.ticket_code as code, c.name as cname, c.phone as cphone, b.full_name as barber,
                    a.status::text as status, (a.called_at is not null) as called, a.call_count as calls,
                    coalesce(a.sort_at, a.created_at) as ord,
                    (select string_agg(s2.name, ' + ') from appointment_services x join services s2 on s2.id = x.service_id where x.appointment_id = a.id) as services
               from appointments a left join customers c on c.id = a.customer_id left join profiles b on b.id = a.barber_id
              where a.barber_id = p.id and a.day between biz_today() - 1 and biz_today()
                and a.status::text in ('upcoming', 'checked_in', 'in_service')) t), '[]'::jsonb) as tickets
      from profiles p where p.role::text not in ('owner', 'customer')) s;
  return jsonb_build_object('ok', true, 'name', w->>'name', 'role', w->>'role', 'staff', v_staff);
end $function$
;

CREATE OR REPLACE FUNCTION public.kiosk_who(p_token text, p_code text, p_pin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_p profiles; v_fails int;
begin
  if not exists (select 1 from kiosk_devices where active and token_hash = encode(digest(coalesce(p_token, ''), 'sha256'), 'hex')) then
    return jsonb_build_object('ok', false, 'device', false, 'msg', 'الجهاز ده مش مصرّح'); end if;
  p_code := trim(coalesce(p_code, ''));
  select count(*) into v_fails from kiosk_fails where code = p_code and at > now() - interval '10 minutes';
  if v_fails >= 5 then return jsonb_build_object('ok', false, 'msg', 'محاولات غلط كتير. استنى 10 دقايق أو كلّم المدير'); end if;
  select p.* into v_p from profiles p join staff_pins s on s.staff_id = p.id
   where p.code = p_code and p.role::text not in ('owner', 'customer') and s.pin_hash = crypt(coalesce(p_pin, ''), s.pin_hash) limit 1;
  if v_p.id is null then
    insert into kiosk_fails(code) values (p_code);
    return jsonb_build_object('ok', false, 'msg', 'الكود أو الـ PIN غلط'); end if;
  delete from kiosk_fails where code = p_code;
  return jsonb_build_object('ok', true, 'id', v_p.id, 'name', v_p.full_name, 'role', v_p.role::text);
end $function$
;

CREATE OR REPLACE FUNCTION public.late_check(p_barber uuid, p_day date, p_period text, p_services bigint[] DEFAULT NULL::bigint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); v_end timestamptz; v_ps time; v_base timestamptz;
  v_def int; v_gr int; v_ahead int; v_amin int; v_own int; v_st timestamptz; v_fin timestamptz; v_bn text; v_need boolean;
begin
  if p_barber is null or p_period is null or p_period not in ('morning','afternoon','evening','night') then
    return jsonb_build_object('needs_approval', false);
  end if;
  v_end := p20_shift_end(p_barber, p_day, p_period);
  if v_end is null then return jsonb_build_object('needs_approval', false); end if;
  v_def := greatest(coalesce((setting('default_service_min','30'::jsonb) #>> '{}')::int, 30), 5);
  v_gr  := greatest(coalesce((setting('late_request_grace_min','0'::jsonb) #>> '{}')::int, 0), 0);
  select r.s into v_ps from period_range(p_period) r;
  v_base := (p_day + v_ps) at time zone tz;
  if p_day = biz_today() then v_base := greatest(v_base, now()); end if;

  select count(*), coalesce(sum(coalesce(d.m, v_def)), 0)::int into v_ahead, v_amin
    from appointments a
    left join lateral (select sum(sv.duration_min)::int m from appointment_services x join services sv on sv.id = x.service_id where x.appointment_id = a.id) d on true
   where a.barber_id = p_barber and a.day = p_day and a.status in ('upcoming','checked_in','in_service')
     and (select r.s from period_range(a.period) r) <= v_ps;

  select coalesce(sum(sv.duration_min), 0)::int into v_own from services sv where sv.id = any(coalesce(p_services, '{}'::bigint[])) and sv.active;
  if v_own = 0 then v_own := v_def; end if;
  v_st  := v_base + make_interval(mins => v_amin);
  v_fin := v_st + make_interval(mins => v_own);
  v_need := v_fin > v_end + make_interval(mins => v_gr);
  select full_name into v_bn from profiles where id = p_barber;

  return jsonb_build_object('needs_approval', v_need, 'barber_name', v_bn,
    'shift_end', v_end, 'shift_end_txt', p20_fmt_time(v_end),
    'est_start', v_st, 'est_start_txt', p20_fmt_time(v_st),
    'est_end', v_fin, 'est_end_txt', p20_fmt_time(v_fin),
    'ahead', v_ahead, 'ahead_min', v_amin, 'own_min', v_own,
    'reason', 'الحلاق ' || coalesce(v_bn, '') || ' بيخلّص شغله الساعة ' || p20_fmt_time(v_end)
              || ' والدور المتوقع ليك ينتهي الساعة ' || p20_fmt_time(v_fin)
              || case when v_ahead > 0 then ' (قبلك ' || v_ahead || ' زبون)' else '' end);
end $function$
;

CREATE OR REPLACE FUNCTION public.late_request_status(p_id bigint, p_phone text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r late_requests%rowtype; v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_no int; v_code text;
begin
  select q.* into r from late_requests q join customers c on c.id = q.customer_id where q.id = p_id and c.phone = v_ph;
  if not found then raise exception 'الطلب مش موجود'; end if;
  if r.status = 'pending' and (r.day < biz_today() or r.est_end < now() - interval '30 minutes') then
    update late_requests set status = 'expired', decided_at = now(), decision_note = 'انتهى وقت الطلب' where id = r.id returning * into r;
  end if;
  if r.appointment_id is not null then
    select ticket_no, ticket_code into v_no, v_code from appointments where id = r.appointment_id;
  end if;
  return jsonb_build_object('id', r.id, 'status', r.status, 'reason', r.reason, 'decision_note', r.decision_note,
    'day', r.day, 'period', r.period, 'est_start_txt', p20_fmt_time(r.est_start), 'shift_end_txt', p20_fmt_time(r.shift_end),
    'appointment_id', r.appointment_id, 'ticket_no', v_no, 'ticket_code', v_code);
end $function$
;

CREATE OR REPLACE FUNCTION public.late_rules_list()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare has_mode boolean;
begin
  if not exists (select 1 from profiles where id = auth.uid() and role = 'owner') then raise exception 'للمالك فقط'; end if;
  has_mode := exists (select 1 from information_schema.columns where table_schema='public' and table_name='staff_pay_profile' and column_name='pay_mode');
  return jsonb_build_object(
    'enabled', p18_cfg('late_deduct_enabled', 'true') = 'true',
    'grace', p18_cfg('late_grace_min', '15')::numeric,
    'rate', p18_cfg('late_rate_per_min', '1')::numeric,
    'wage_on', p18_cfg('late_wage_on_checkin', 'true') = 'true',
    'staff', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', p.full_name, 'role', p.role, 'method', p18_method(p.id),
        'wage', coalesce((select daily_wage from staff_pay_profile s where s.staff_id = p.id), 0)) order by p.full_name)
      from profiles p where p.role in ('barber','assistant','cashier')), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.list_barbers()
 RETURNS TABLE(id uuid, full_name text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select id, full_name from profiles where role = 'barber' order by full_name $function$
;

CREATE OR REPLACE FUNCTION public.look_for_ticket(p_appt bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments;
begin
  select * into a from appointments where id = p_appt;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if not (is_mgr() or (a.barber_id = auth.uid() and a.status in ('upcoming','checked_in','in_service'))) then raise exception 'غير مصرح'; end if;
  if a.customer_id is null then return '{}'::jsonb; end if;
  return p_look_json(a.customer_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.look_get(p_customer bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return p_look_json(p_customer);
end $function$
;

CREATE OR REPLACE FUNCTION public.look_save(p_customer bigint, p_last_cut text, p_clipper text, p_grade text, p_beard text, p_notes text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  perform p_look_upsert(p_customer, p_last_cut, p_clipper, p_grade, p_beard, p_notes);
end $function$
;

CREATE OR REPLACE FUNCTION public.look_save_for_ticket(p_appt bigint, p_last_cut text, p_clipper text, p_grade text, p_beard text, p_notes text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments;
begin
  select * into a from appointments where id = p_appt;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if not (is_mgr() or (a.barber_id = auth.uid() and (a.status in ('upcoming','checked_in','in_service')
          or (a.status = 'done' and a.completed_at > now() - interval '30 minutes')))) then raise exception 'غير مصرح'; end if;
  if a.customer_id is null then raise exception 'مفيش عميل مسجّل على التذكرة دي'; end if;
  perform p_look_upsert(a.customer_id, p_last_cut, p_clipper, p_grade, p_beard, p_notes);
end $function$
;

CREATE OR REPLACE FUNCTION public.loyalty_tier(p_life integer)
 RETURNS TABLE(name text, mult numeric, next_at integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with s as (select (setting('tier_silver','500'::jsonb))::text::int sv, (setting('tier_gold','1500'::jsonb))::text::int gd, (setting('tier_vip','3000'::jsonb))::text::int vp)
  select case when p_life >= vp then 'VIP' when p_life >= gd then 'ذهبي' when p_life >= sv then 'فضي' else 'برونزي' end,
         (case when p_life >= vp then 2.0 when p_life >= gd then 1.5 when p_life >= sv then 1.25 else 1.0 end)::numeric,
         case when p_life >= vp then null when p_life >= gd then vp when p_life >= sv then gd else sv end
  from s $function$
;

CREATE OR REPLACE FUNCTION public.make_ticket(p_c bigint, p_b uuid, p_day date, p_period text, p_services bigint[], p_status appt_status)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb;
begin
  r := p14_make_ticket(p_c, p_b, p_day, p_period, p_services, p_status, null);
  if (r->>'existing')::boolean then
    raise exception 'عندك حجز نشط بالفعل (دور رقم %)، ألغِه أو خلّصه الأول', coalesce(r->>'no','-');
  end if;
  return (r->>'id')::bigint;
end $function$
;

CREATE OR REPLACE FUNCTION public.make_urgent(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments;
begin
  if not is_mgr() then raise exception 'المستعجل للإدارة بس'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if a.status::text not in ('upcoming', 'checked_in') then raise exception 'التذكرة دي مبقتش في الانتظار'; end if;
  perform p17_urgent_place(p_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.mark_announcement_read(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not p11_is_staff() then raise exception 'غير مصرح'; end if;
  insert into announcement_reads(announcement_id, user_id) values (p_id, auth.uid())
  on conflict do nothing;
end $function$
;

CREATE OR REPLACE FUNCTION public.mark_no_show(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin perform skip_ticket(p_id, 'لم يحضر'); end $function$
;

CREATE OR REPLACE FUNCTION public.mark_notification_read(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  update customer_notifications set read_at = coalesce(read_at, now())
   where id = p_id and (customer_id in (select p11_my_customer_ids()) or p11_is_manager());
end $function$
;

CREATE OR REPLACE FUNCTION public.material_count(p_id bigint, p_counted numeric, p_note text DEFAULT NULL::text)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_cur numeric; v_diff numeric;
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if coalesce(p_counted,-1) < 0 then raise exception 'الكمية غلط'; end if;
  select stock into v_cur from materials where id = p_id for update;
  if not found then raise exception 'الخامة مش موجودة'; end if;
  v_diff := p_counted - v_cur;
  if v_diff <> 0 then insert into material_movements(material_id, qty, reason, note) values (p_id, v_diff, 'count', p_note); end if;
  return v_diff;
end $function$
;

CREATE OR REPLACE FUNCTION public.material_delete(p_id bigint)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare m materials; v_mv int; v_open int;
begin
  if not is_mgr() then raise exception 'المسح للمالك أو المدير بس'; end if;
  select * into m from materials where id = p_id and not archived for update;
  if not found then raise exception 'الخامة مش موجودة'; end if;
  select count(*) into v_mv from material_movements where material_id = p_id;
  insert into deletion_log(table_name, row_id, row_data, extra, deleted_by)
    values ('materials', p_id::text, to_jsonb(m), jsonb_build_object('movements', v_mv, 'mode', case when v_mv = 0 then 'deleted' else 'archived' end), auth.uid());
  delete from service_materials where material_id = p_id;
  if v_mv = 0 then
    delete from materials where id = p_id;
    return 'deleted';
  end if;
  update materials set archived = true, active = false,
         name = left(name, 80) || ' (محذوفة #' || id || ')' where id = p_id;
  return 'archived';
end $function$
;

CREATE OR REPLACE FUNCTION public.material_restock(p_id bigint, p_qty numeric, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if coalesce(p_qty,0) <= 0 then raise exception 'الكمية لازم تكون أكبر من صفر'; end if;
  insert into material_movements(material_id, qty, reason, note) values (p_id, p_qty, 'restock', p_note);
end $function$
;

CREATE OR REPLACE FUNCTION public.material_save(p_id bigint, p_name text, p_unit text, p_min numeric, p_cost numeric, p_active boolean DEFAULT true)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint;
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if btrim(coalesce(p_name,'')) = '' then raise exception 'اسم الخامة مطلوب'; end if;
  if coalesce(p_min,0) < 0 or coalesce(p_cost,0) < 0 then raise exception 'قيمة غلط'; end if;
  if p_id is null then
    insert into materials(name, unit, min_stock, cost, active) values (btrim(p_name), coalesce(nullif(btrim(p_unit),''),'قطعة'), coalesce(p_min,0), coalesce(p_cost,0), coalesce(p_active,true)) returning id into v_id;
  else
    update materials set name = btrim(p_name), unit = coalesce(nullif(btrim(p_unit),''),unit), min_stock = coalesce(p_min,0), cost = coalesce(p_cost,0), active = coalesce(p_active,true) where id = p_id returning id into v_id;
    if v_id is null then raise exception 'الخامة مش موجودة'; end if;
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.material_set_cost_commission(p_id bigint, p_on boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  update materials set cost_in_commission = coalesce(p_on, false) where id = p_id;
  if not found then raise exception 'الخامة مش موجودة'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.material_set_group(p_id bigint, p_group text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  update materials set group_name = nullif(btrim(coalesce(p_group, '')), '') where id = p_id;
  if not found then raise exception 'الخامة مش موجودة'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.material_set_optional(p_id bigint, p_optional boolean, p_qty numeric DEFAULT 1, p_auto boolean DEFAULT NULL::boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if coalesce(p_qty, 1) <= 0 or coalesce(p_qty, 1) > 100000 then raise exception 'الكمية غلط'; end if;
  update materials set optional = coalesce(p_optional, false), opt_qty = coalesce(p_qty, 1), opt_auto = coalesce(p_auto, opt_auto) where id = p_id;
  if not found then raise exception 'الخامة مش موجودة'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.materials_cost_range(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select round(coalesce(sum(coalesce(mm.unit_cost, m.cost) * -mm.qty), 0), 2)  -- الاستهلاك qty سالب، والإلغاء qty موجب فبيخصم نفسه
    from material_movements mm join materials m on m.id = mm.material_id
   where mm.reason in ('service', 'service_option', 'issue', 'service_void', 'service_option_void')
     and mm.created_at >= p_from and mm.created_at < p_to $function$
;

CREATE OR REPLACE FUNCTION public.materials_vs_supplies(p_months integer DEFAULT 6)
 RETURNS TABLE(month date, supplies numeric, consumed numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare i int; d1 date; m date; v_tz text := my_tz();
begin
  if not (is_mgr() or has_perm('view_reports')) then raise exception 'غير مصرح'; end if;
  m := date_trunc('month', (now() at time zone v_tz))::date;
  for i in 0 .. greatest(least(coalesce(p_months, 6), 24), 1) - 1 loop
    d1 := (m - make_interval(months => i))::date;
    return query select d1,
      coalesce((select sum(e.amount) from expenses e where e.category = 'مستلزمات' and e.spent_on >= d1 and e.spent_on < (d1 + interval '1 month')::date), 0),
      coalesce((select sum(-mm.qty * mt.cost) from material_movements mm join materials mt on mt.id = mm.material_id
                 where mm.reason not in ('initial', 'restock')
                   and mm.created_at >= d1::timestamp at time zone v_tz and mm.created_at < (d1 + interval '1 month')::date::timestamp at time zone v_tz), 0);
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION public.member_adjust(p_customer bigint, p_bucket text, p_amount numeric, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a member_accounts;
begin
  if not coalesce(is_mgr(),false) then raise exception 'غير مصرح'; end if;
  if p_bucket not in ('paid','bonus') then raise exception 'نوع الرصيد غلط'; end if;
  if p_amount is null or p_amount = 0 then raise exception 'اكتب مبلغ صحيح'; end if;
  if length(btrim(coalesce(p_note,''))) < 3 then raise exception 'اكتب سبب التصحيح'; end if;
  select * into a from member_accounts where customer_id = p_customer for update;
  if not found then raise exception 'مفيش اشتراك للعميل ده'; end if;
  perform p_mb_move(a.id, 'adjust', p_bucket, p_amount, null, null, null, 'تصحيح: ' || btrim(p_note));
  select * into a from member_accounts where id = a.id;
  return jsonb_build_object('paid', a.paid_bal, 'bonus', a.bonus_bal);
end $function$
;

CREATE OR REPLACE FUNCTION public.member_checkout(p_customer bigint, p_barber uuid, p_items jsonb, p_discount_pct numeric, p_discount_fixed numeric, p_appointment bigint DEFAULT NULL::bigint, p_redemption bigint DEFAULT NULL::bigint, p_request bigint DEFAULT NULL::bigint, p_bundle bigint DEFAULT NULL::bigint, p_cafe jsonb DEFAULT NULL::jsonb, p_outside boolean DEFAULT false, p_company bigint DEFAULT NULL::bigint, p_cash_diff boolean DEFAULT false, p_diff_method text DEFAULT 'cash'::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_inv bigint; i invoices; a member_accounts; v_today date := p_mb_today(); v_cur int; v_s date; v_n int; sp jsonb; v_p numeric; v_b numeric; v_r numeric; v_name text; v_cust bigint := p_customer;
begin
  if not can_use_pos() then raise exception 'غير مصرح'; end if;
  if p_cafe is not null and jsonb_typeof(p_cafe) = 'array' and jsonb_array_length(p_cafe) > 0 then raise exception 'الدفع من الرصيد مش متاح مع منتجات الكوفي كورنر'; end if;
  if v_cust is null and p_appointment is not null then select customer_id into v_cust from appointments where id = p_appointment; end if;
  if v_cust is null then raise exception 'الدفع من الرصيد لعميل مسجّل بس'; end if;
  perform pg_advisory_xact_lock(hashtext('mb' || v_cust::text));
  select * into a from member_accounts where customer_id = v_cust for update;
  if not found then raise exception 'العميل ده مالوش اشتراك'; end if;
  if a.status = 'frozen' then raise exception 'الاشتراك مجمّد'; end if;
  if a.status = 'closed' then raise exception 'الاشتراك مقفول'; end if;
  perform p_mb_settle(a.id);
  select * into a from member_accounts where id = a.id;
  v_inv := pos_checkout_b(p_bundle, null, v_cust, p_barber, p_items, p_discount_pct, p_discount_fixed, 'cash', p_appointment, p_redemption, p_request, coalesce(p_outside,false), p_company);
  select * into i from invoices where id = v_inv;
  if coalesce(i.total,0) <= 0 then raise exception 'الفاتورة إجماليها صفر، مفيش حاجة تتخصم من الرصيد'; end if;
  v_cur := ((v_today - a.started_on) / 7) + 1; v_s := a.started_on + 7 * (v_cur - 1);
  v_n := p_mb_visits(v_cust, v_s, v_s + 7);   -- بيشمل الفاتورة دي (فيها خدمة وإجماليها > 0)
  if v_n < 1 then v_n := 1; end if;
  sp := p_mb_split(a.paid_bal, a.bonus_bal, i.total, v_n);
  v_p := (sp->>'paid')::numeric; v_b := (sp->>'bonus')::numeric; v_r := i.total - v_p - v_b;
  if v_p + v_b <= 0 then raise exception 'مفيش رصيد كفاية في حساب العميل'; end if;
  if v_r > 0.004 then
    if not coalesce(p_cash_diff, false) then raise exception 'الرصيد مايكفيش: الفرق % جنيه. أكّد دفع الفرق', v_r; end if;
    if coalesce(p_diff_method,'cash') not in ('cash','card','wallet') then raise exception 'طريقة دفع الفرق غير مدعومة'; end if;
    if coalesce(p_diff_method,'cash') = 'cash' and exists (select 1 from cash_closings c where c.day = v_today) then raise exception 'اليوم اتقفل — مينفعش تسجل عمليات جديدة'; end if;
  end if;
  if v_p > 0 then perform p_mb_move(a.id, 'spend', 'paid', -v_p, v_inv, null, null, 'فاتورة #' || i.no || ' (زيارة ' || v_n || ' في الأسبوع)'); end if;
  if v_b > 0 then perform p_mb_move(a.id, 'spend', 'bonus', -v_b, v_inv, null, null, 'فاتورة #' || i.no || ' (زيارة ' || v_n || ' في الأسبوع)'); end if;
  update invoices set payment_method = 'member' where id = v_inv;
  if v_r > 0.004 then
    select name into v_name from customers where id = v_cust;
    insert into member_diff_pay(invoice_id, method, amount) values (v_inv, coalesce(p_diff_method,'cash'), round(v_r,2));
    if coalesce(p_diff_method,'cash') = 'cash' then insert into cash_moves(day, kind, amount, note) values (v_today, 'deposit', round(v_r, 2), '[رصيد اشتراك] فرق فاتورة #' || i.no || ' — ' || coalesce(v_name, '')); end if;
  end if;
  return v_inv;
end $function$
;

CREATE OR REPLACE FUNCTION public.member_get(p_customer bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint;
begin
  if not (coalesce(is_mgr(),false) or coalesce(can_use_pos(),false)) then raise exception 'غير مصرح'; end if;
  select id into v_id from member_accounts where customer_id = p_customer;
  if v_id is null then return null; end if;
  return p_mb_summary(v_id, true);
end $function$
;

CREATE OR REPLACE FUNCTION public.member_list()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record;
begin
  if not coalesce(is_mgr(),false) then raise exception 'غير مصرح'; end if;
  for r in select id from member_accounts loop perform p_mb_settle(r.id); end loop;
  return jsonb_build_object(
    'totals', (select jsonb_build_object('accounts', count(*), 'paid', coalesce(sum(paid_bal),0), 'bonus', coalesce(sum(bonus_bal),0)) from member_accounts where status in ('active','frozen','expired')),
    'rows', coalesce((select jsonb_agg(jsonb_build_object('customer_id', a.customer_id, 'name', coalesce(c.name,'عميل'), 'phone', c.phone, 'plan', a.plan_name, 'status', a.status, 'paid', a.paid_bal, 'bonus', a.bonus_bal, 'expires_on', a.expires_on) order by a.paid_bal + a.bonus_bal desc)
        from member_accounts a left join customers c on c.id = a.customer_id), '[]'::jsonb),
    'penalties_30d', (select coalesce(sum(-amount),0) from member_ledger where kind = 'weekly_penalty' and created_at > now() - interval '30 days'));
end $function$
;

CREATE OR REPLACE FUNCTION public.member_me()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; v_id bigint;
begin
  select * into c from customers where user_id = auth.uid();
  if not found then return null; end if;
  select id into v_id from member_accounts where customer_id = c.id;
  if v_id is null then return null; end if;
  return p_mb_summary(v_id, true);
end $function$
;

CREATE OR REPLACE FUNCTION public.member_notice_run()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; v_today date := p_mb_today(); v_cur int; v_s date; v_e date; v_vis int; v_pen numeric; v_n int := 0; v_uid uuid; v_ins int;
begin
  for r in select a.* from member_accounts a where a.status = 'active' and a.bonus_bal > 0 and v_today <= a.expires_on loop
    begin
      perform p_mb_settle(r.id);
      select * into r from member_accounts where id = r.id;
      continue when r.status <> 'active' or r.bonus_bal <= 0;
      v_cur := ((v_today - r.started_on) / 7) + 1; v_s := r.started_on + 7 * (v_cur - 1); v_e := v_s + 7;   -- آخر يوم في الأسبوع = v_e - 1
      continue when (v_e - 1) - v_today > 1;
      v_vis := p_mb_visits(r.customer_id, v_s, v_e);
      continue when v_vis >= r.weekly_visits;
      select user_id into v_uid from customers where id = r.customer_id;
      continue when v_uid is null;
      insert into member_notices(account_id, cycle, week_no) values (r.id, r.cycle, v_cur) on conflict do nothing;
      get diagnostics v_ins = row_count;
      continue when v_ins = 0;
      v_pen := round(r.bonus_bal * r.penalty_pct / 100, 2);
      perform push_send(array[v_uid], 'ناقصك ' || (r.weekly_visits - v_vis) || ' زيارة 💈',
        'لو ماكمّلتش زياراتك قبل نهاية ' || case when v_e - 1 = v_today then 'النهارده' else 'بكرة' end || '، هيتخصم ' || trim(to_char(v_pen, 'FM999999990.##')) || ' جنيه من رصيد الهدية بس. رصيدك الأساسي في أمان.',
        'home', 'mnotice-' || r.id || '-' || r.cycle || '-' || v_cur, false);
      v_n := v_n + 1;
    exception when others then null;
    end;
  end loop;
  return v_n;
end $function$
;

CREATE OR REPLACE FUNCTION public.member_quote(p_customer bigint, p_total numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a member_accounts; v_today date := p_mb_today(); v_cur int; v_s date; v_vis int; v_n int; sp jsonb; v_use numeric; v_has boolean;
begin
  if not (coalesce(is_mgr(),false) or coalesce(can_use_pos(),false)) then raise exception 'غير مصرح'; end if;
  select * into a from member_accounts where customer_id = p_customer;
  if not found then return null; end if;
  perform p_mb_settle(a.id);
  select * into a from member_accounts where id = a.id;
  v_cur := ((v_today - a.started_on) / 7) + 1; v_s := a.started_on + 7 * (v_cur - 1);
  v_vis := p_mb_visits(a.customer_id, v_s, v_s + 7);
  v_has := exists (select 1 from invoices i where i.customer_id = a.customer_id and i.settles_invoice is null and coalesce(i.total,0) > 0 and (i.created_at at time zone my_tz())::date = v_today
                    and exists (select 1 from invoice_items x where x.invoice_id = i.id and x.item_type = 'service'));
  v_n := v_vis + case when v_has then 0 else 1 end;
  sp := p_mb_split(a.paid_bal, a.bonus_bal, coalesce(p_total,0), v_n);
  v_use := (sp->>'paid')::numeric + (sp->>'bonus')::numeric;
  return jsonb_build_object('status', a.status, 'paid_bal', a.paid_bal, 'bonus_bal', a.bonus_bal, 'visit_no', v_n,
    'use_paid', (sp->>'paid')::numeric, 'use_bonus', (sp->>'bonus')::numeric, 'cash_due', greatest(coalesce(p_total,0) - v_use, 0), 'usable', a.status in ('active','expired'));
end $function$
;

CREATE OR REPLACE FUNCTION public.member_reverse_invoice(p_invoice bigint, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; n int := 0; v_tot numeric := 0;
begin
  if not coalesce(is_mgr(), false) then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from member_ledger where invoice_id = p_invoice and kind = 'spend') then raise exception 'الفاتورة دي ماتدفعتش من رصيد'; end if;
  if exists (select 1 from member_ledger where invoice_id = p_invoice and kind = 'adjust') then raise exception 'الفاتورة دي اتعكست قبل كده'; end if;
  for r in select account_id, bucket, -amount amt from member_ledger where invoice_id = p_invoice and kind = 'spend' loop
    perform p_mb_move(r.account_id, 'adjust', r.bucket, r.amt, p_invoice, null, null, 'عكس دفع فاتورة' || coalesce(' — ' || nullif(btrim(coalesce(p_note, '')), ''), ''));
    n := n + 1; v_tot := v_tot + r.amt;
  end loop;
  return jsonb_build_object('reversed', n, 'amount', v_tot);
end $function$
;

CREATE OR REPLACE FUNCTION public.member_set_status(p_customer bigint, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not coalesce(is_mgr(),false) then raise exception 'غير مصرح'; end if;
  if p_status not in ('active','frozen','closed') then raise exception 'حالة غلط'; end if;
  perform p_mb_settle((select id from member_accounts where customer_id = p_customer));
  update member_accounts set status = p_status where customer_id = p_customer and (status <> 'expired' or p_status = 'closed');
  if not found then raise exception 'مفيش اشتراك للعميل ده'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.member_settle_all()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; n int := 0;
begin
  if auth.uid() is not null and not coalesce(is_mgr(),false) then raise exception 'غير مصرح'; end if;
  for r in select id from member_accounts where status in ('active','frozen') loop perform p_mb_settle(r.id); n := n + 1; end loop;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.member_topup(p_customer bigint, p_plan bigint, p_method text DEFAULT 'cash'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare pl member_plans; a member_accounts; v_today date := p_mb_today(); v_name text;
begin
  if not (coalesce(is_mgr(),false) or coalesce(can_use_pos(),false)) then raise exception 'غير مصرح'; end if;
  if p_method not in ('cash','card','wallet') then raise exception 'طريقة دفع غير مدعومة'; end if;
  select * into pl from member_plans where id = p_plan and active;
  if not found then raise exception 'الباقة مش متاحة'; end if;
  select name into v_name from customers where id = p_customer;
  if not found then raise exception 'العميل مش موجود'; end if;
  if p_method = 'cash' and exists (select 1 from cash_closings c where c.day = v_today) then raise exception 'اليوم اتقفل — مينفعش تسجل عمليات جديدة'; end if;
  perform pg_advisory_xact_lock(hashtext('mb' || p_customer::text));
  select * into a from member_accounts where customer_id = p_customer for update;
  if not found then
    insert into member_accounts(customer_id, plan_id, plan_name, weekly_visits, penalty_pct, started_on, expires_on)
      values (p_customer, pl.id, pl.name, pl.weekly_visits, pl.penalty_pct, v_today, v_today + pl.valid_days) returning * into a;
  else
    if a.status = 'frozen' then raise exception 'الاشتراك مجمّد، فكّه الأول'; end if;
    if a.status = 'closed' then raise exception 'الاشتراك مقفول'; end if;
    perform p_mb_settle(a.id);
    select * into a from member_accounts where id = a.id;
    if a.status = 'expired' then
      update member_accounts set status = 'active', cycle = cycle + 1, started_on = v_today, weeks_settled = 0 where id = a.id;
    end if;
    update member_accounts set plan_id = pl.id, plan_name = pl.name, weekly_visits = pl.weekly_visits, penalty_pct = pl.penalty_pct,
      expires_on = greatest(expires_on, v_today + pl.valid_days) where id = a.id;
  end if;
  perform p_mb_move(a.id, 'topup', 'paid', pl.price, null, null, p_method, 'شحن باقة ' || pl.name);
  if pl.bonus > 0 then perform p_mb_move(a.id, 'bonus_grant', 'bonus', pl.bonus, null, null, null, 'هدية باقة ' || pl.name); end if;
  if p_method = 'cash' then insert into cash_moves(day, kind, amount, note) values (v_today, 'deposit', pl.price, '[رصيد اشتراك] شحن — ' || v_name); end if;
  select * into a from member_accounts where id = a.id;
  return jsonb_build_object('account', a.id, 'paid', a.paid_bal, 'bonus', a.bonus_bal, 'expires_on', a.expires_on);
end $function$
;

CREATE OR REPLACE FUNCTION public.monthly_profit(p_months integer DEFAULT 12)
 RETURNS TABLE(month date, invoices bigint, revenue numeric, cogs numeric, commissions numeric, salaries numeric, bonuses numeric, deductions numeric, expenses numeric, profit numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare i int; d1 date; m date; t jsonb; v_tz text := my_tz();
begin
  if not (is_mgr() or has_perm('view_reports')) then raise exception 'غير مصرح'; end if;
  m := date_trunc('month', (now() at time zone v_tz))::date;
  for i in 0 .. greatest(least(coalesce(p_months,12),24),1) - 1 loop
    d1 := (m - make_interval(months => i))::date;
    t := (report_data(d1::timestamp at time zone v_tz, (d1 + interval '1 month')::date::timestamp at time zone v_tz))->'totals';
    return query select d1, coalesce((t->>'invoices')::bigint,0), coalesce((t->>'revenue')::numeric,0), coalesce((t->>'cogs')::numeric,0),
      coalesce((t->>'commissions')::numeric,0), coalesce((t->>'salaries')::numeric,0), coalesce((t->>'bonuses')::numeric,0),
      coalesce((t->>'deductions')::numeric,0), coalesce((t->>'expenses')::numeric,0), coalesce((t->>'profit')::numeric,0);
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION public.move_entry_day(p_kind text, p_id bigint, p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_old date; v_ts timestamptz; s timestamptz; e timestamptz; v_closed timestamptz; v_new timestamptz;
begin
  if not is_owner() then raise exception 'النقل للمالك بس'; end if;
  if p_day is null or not exists (select 1 from business_days where day = p_day) then raise exception 'اليوم ده مش يوم عمل مسجّل'; end if;
  s := coalesce(p24b_start(p_day), p_day::timestamptz);
  select closed_at into v_closed from business_days where day = p_day;
  if p_kind = 'cash_move' then
    select day into v_old from cash_moves where id = p_id;
    if v_old is null then raise exception 'الحركة مش موجودة'; end if;
    update cash_moves set day = p_day where id = p_id;
  elsif p_kind = 'expense' then
    select spent_on into v_old from expenses where id = p_id and purchase_id is null;
    if v_old is null then raise exception 'المصروف مش موجود (أو تابع لمشتريات)'; end if;
    update expenses set spent_on = p_day where id = p_id;
  elsif p_kind = 'staff_tx' then
    select created_at into v_ts from staff_transactions where id = p_id;
    if v_ts is null then raise exception 'الحركة مش موجودة'; end if;
    select b.day into v_old from business_days b
     where coalesce(p24b_start(b.day), b.day::timestamptz) <= v_ts and v_ts <= coalesce(b.closed_at, 'infinity'::timestamptz)
     order by b.day desc limit 1;
    e := coalesce(v_closed, now());
    v_new := case when v_closed is not null then greatest(s + interval '1 second', e - interval '1 second') else now() end;
    update staff_transactions set created_at = v_new where id = p_id;
  else
    raise exception 'نوع غير معروف';
  end if;
  if v_old is not null and v_old <> p_day then perform p32_refresh_closing(v_old, 'move_entry_day: ' || p_kind || ' #' || p_id); end if;
  perform p32_refresh_closing(p_day, 'move_entry_day: ' || p_kind || ' #' || p_id);
  return jsonb_build_object('from', v_old, 'to', p_day);
end $function$
;

CREATE OR REPLACE FUNCTION public.my_company()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c companies;
begin
  if auth.uid() is null then return null; end if;
  select co.* into c from customers cu join companies co on co.id = cu.company_id where cu.user_id = auth.uid() limit 1;
  if not found then return null; end if;
  return jsonb_build_object('id', c.id, 'name', c.name, 'pct', c.discount_pct, 'bundles', c.on_bundles, 'max', c.max_per_invoice,
    'valid', c.active and c.starts_on <= (now() at time zone 'Africa/Cairo')::date
             and (c.ends_on is null or c.ends_on >= (now() at time zone 'Africa/Cairo')::date),
    'end', c.ends_on,
    'excluded', coalesce((select jsonb_agg(e.service_id) from company_excluded_services e where e.company_id = c.id), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.my_delete_cancel()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  update account_deletion_requests set status = 'cancelled', decided_at = now()
   where status = 'pending' and customer_id in (select id from customers where user_id = auth.uid());
end $function$
;

CREATE OR REPLACE FUNCTION public.my_delete_request()
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c customers; v_id bigint;
begin
  select * into c from customers where user_id = auth.uid() limit 1;
  if not found then raise exception 'غير مصرح'; end if;
  if exists (select 1 from appointments a where a.customer_id = c.id and a.status::text in ('upcoming', 'checked_in', 'in_service')) then
    raise exception 'عندك حجز شغّال، الغيه أو استنى لما يخلص قبل طلب الحذف';
  end if;
  insert into account_deletion_requests(customer_id, auth_user_id) values (c.id, c.user_id)
    on conflict (customer_id) where status = 'pending' do nothing returning id into v_id;
  if v_id is null then raise exception 'طلب الحذف اتبعت قبل كده وبيتراجع'; end if;
  begin perform push_send(push_staff_ids(array['owner'], null, null), 'طلب حذف حساب عميل', 'عميل طلب حذف حسابه وبياناته. راجعه من شاشة الموافقات.', 'apr', 'adr_' || v_id, false);
  exception when others then null; end;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.my_delete_status()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select r.status from account_deletion_requests r join customers c on c.id = r.customer_id
   where c.user_id = auth.uid() and r.status = 'pending' limit 1 $function$
;

CREATE OR REPLACE FUNCTION public.my_dependents()
 RETURNS TABLE(id bigint, name text, points integer, visits integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select d.id, d.name, d.points, d.visits from customers d join customers g on g.id = d.guardian_id
   where g.user_id = auth.uid() order by d.id $function$
;

CREATE OR REPLACE FUNCTION public.my_disc_limit()
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select least(p11_cfg_num('disc_global_max_pct',20),
    case when is_owner() then 100 when can_approve_disc() then p11_cfg_num('disc_manager_max_pct',30) else p11_cfg_num('disc_cashier_max_pct',10) end); $function$
;

CREATE OR REPLACE FUNCTION public.my_family_tickets()
 RETURNS TABLE(id bigint, ticket_no integer, day date, period text, status text, person text, barber text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.id, a.ticket_no, a.day, a.period, a.status::text, d.name, pr.full_name
    from appointments a join customers d on d.id = a.customer_id join customers g on g.id = d.guardian_id
    left join profiles pr on pr.id = a.barber_id
   where g.user_id = auth.uid() and a.status in ('upcoming','checked_in','in_service') order by a.id $function$
;

CREATE OR REPLACE FUNCTION public.my_feedback(p_secrets text[] DEFAULT '{}'::text[])
 RETURNS TABLE(message text, created_at timestamp with time zone, reply text, replied_at timestamp with time zone, kind text, status text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare cid bigint;
begin
  select id into cid from customers where user_id = auth.uid();
  if cid is null then raise exception 'مفيش حساب عميل'; end if;
  return query select f.message, f.created_at, f.reply, f.replied_at, f.kind, f.status from customer_feedback f
    where f.customer_id = cid
       or f.secret_hash in (select encode(sha256(convert_to(s, 'UTF8')), 'hex') from unnest(coalesce(p_secrets, '{}'::text[])) s limit 20)
    order by f.created_at desc limit 50;
end $function$
;

CREATE OR REPLACE FUNCTION public.my_history()
 RETURNS TABLE(id bigint, day date, period text, ticket_no integer, status appt_status, barber_name text, services text, paid numeric, points integer, rated boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.id, a.day, a.period, a.ticket_no, a.status, pr.full_name,
    coalesce((select string_agg(sv.name, ' + ') from appointment_services s2 join services sv on sv.id = s2.service_id where s2.appointment_id = a.id), ''),
    (select i.total from invoices i where i.appointment_id = a.id limit 1),
    (select coalesce(sum(l.points),0)::int from loyalty_ledger l join invoices i on i.id = l.invoice_id where i.appointment_id = a.id and l.reason = 'purchase'),
    exists (select 1 from reviews r where r.appointment_id = a.id)
  from appointments a left join profiles pr on pr.id = a.barber_id
  where a.customer_id in (select c.id from customers c where c.user_id = auth.uid())
  order by a.day desc nulls last, a.id desc limit 50 $function$
;

CREATE OR REPLACE FUNCTION public.my_incentive()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare me uuid := auth.uid(); ws date := p_week_start((now() at time zone my_tz())::date);
begin
  if me is null then raise exception 'سجّل دخول'; end if;
  return jsonb_build_object(
    'current', p_incentive_week(me, ws), 'last', p_incentive_week(me, ws - 7),
    'history', coalesce((select jsonb_agg(to_jsonb(h) order by h.week_start desc) from (select week_start, final_incentive, status, rating_total from staff_incentive_weeks where staff_id = me order by week_start desc limit 6) h), '[]'::jsonb),
    'ratings', coalesce((select jsonb_agg(to_jsonb(r) order by r.week_start desc) from (select week_start, total, quality, punctuality, cleanliness, behavior, cooperation from staff_weekly_ratings where staff_id = me order by week_start desc limit 4) r), '[]'::jsonb),
    'violations', coalesce((select jsonb_agg(to_jsonb(v) order by v.occurred_on desc) from (select id, kind, major, occurred_on, details, status, decision from staff_violations where staff_id = me order by occurred_on desc limit 10) v), '[]'::jsonb),
    'acked', exists (select 1 from staff_policy_ack where staff_id = me and version = 'v1'),
    'enabled', coalesce((select enabled from staff_incentive_cfg where staff_id = me), true));
end $function$
;

CREATE OR REPLACE FUNCTION public.my_last_visit()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select (select jsonb_build_object(
      'id', a.id, 'day', a.day, 'barber_id', a.barber_id, 'barber_name', pr.full_name,
      'service_ids', coalesce((select jsonb_agg(s2.service_id order by s2.service_id) from appointment_services s2 join services sv on sv.id = s2.service_id where s2.appointment_id = a.id and sv.active), '[]'::jsonb),
      'services', coalesce((select string_agg(sv.name, ' + ') from appointment_services s2 join services sv on sv.id = s2.service_id where s2.appointment_id = a.id), ''))
    from appointments a left join profiles pr on pr.id = a.barber_id
    where a.status = 'done' and a.customer_id in (select c.id from customers c where c.user_id = auth.uid())
    order by a.day desc nulls last, a.id desc limit 1) $function$
;

CREATE OR REPLACE FUNCTION public.my_late_request()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r late_requests%rowtype;
begin
  select q.* into r from late_requests q join customers c on c.id = q.customer_id
   where c.user_id = auth.uid() order by q.id desc limit 1;
  if not found then return null; end if;
  return jsonb_build_object('id', r.id, 'status', r.status, 'reason', r.reason, 'decision_note', r.decision_note,
    'day', r.day, 'period', r.period, 'appointment_id', r.appointment_id, 'created_at', r.created_at);
end $function$
;

CREATE OR REPLACE FUNCTION public.my_look()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare cid bigint;
begin
  select id into cid from customers where user_id = auth.uid();
  if cid is null then raise exception 'مفيش حساب عميل'; end if;
  return p_look_json(cid);
end $function$
;

CREATE OR REPLACE FUNCTION public.my_look_wish(p_style text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare cid bigint; s text := nullif(left(btrim(coalesce(p_style, '')), 80), '');
begin
  select id into cid from customers where user_id = auth.uid();
  if cid is null then raise exception 'مفيش حساب عميل'; end if;
  insert into customer_looks(customer_id, wish_style, updated_at) values (cid, s, now())
  on conflict (customer_id) do update set wish_style = excluded.wish_style;
end $function$
;

CREATE OR REPLACE FUNCTION public.my_next_visit()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c customers; v_gap int; v_p next_visit_reminders; v_last timestamptz;
begin
  select * into c from customers where user_id = auth.uid() limit 1;
  if not found then raise exception 'غير مصرح'; end if;
  select round(avg(g))::int into v_gap from (
    select extract(epoch from (created_at - lag(created_at) over (order by created_at))) / 86400 g from invoices where customer_id = c.id) x where g >= 1;
  select max(created_at) into v_last from invoices where customer_id = c.id;
  select * into v_p from next_visit_reminders where customer_id = c.id and status = 'pending';
  return jsonb_build_object('suggested', least(greatest(coalesce(v_gap, 21), 7), 60), 'last_visit', v_last,
    'pending', case when v_p.id is not null then jsonb_build_object('on', v_p.remind_on) end);
end $function$
;

CREATE OR REPLACE FUNCTION public.my_next_visit_cancel()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  update next_visit_reminders set status = 'cancelled'
   where status = 'pending' and customer_id in (select id from customers where user_id = auth.uid());
end $function$
;

CREATE OR REPLACE FUNCTION public.my_next_visit_set(p_days integer)
 RETURNS date
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c customers; v_on date;
begin
  select * into c from customers where user_id = auth.uid() limit 1;
  if not found then raise exception 'غير مصرح'; end if;
  if p_days is null or p_days not between 5 and 90 then raise exception 'اختار مدة من 5 لـ 90 يوم'; end if;
  v_on := (now() at time zone my_tz())::date + p_days;
  update next_visit_reminders set status = 'cancelled' where customer_id = c.id and status = 'pending';
  insert into next_visit_reminders(customer_id, remind_on) values (c.id, v_on);
  return v_on;
end $function$
;

CREATE OR REPLACE FUNCTION public.my_pay_claim(p_appt bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; c pay_claims;
begin
  select * into a from appointments where id = p_appt;
  if not found or not exists (select 1 from customers x where x.id = a.customer_id and x.user_id = auth.uid()) then return null; end if;
  if exists (select 1 from invoices where appointment_id = p_appt) then return jsonb_build_object('status','paid'); end if;
  select * into c from pay_claims where appointment_id = p_appt order by id desc limit 1;
  if not found then return jsonb_build_object('status','none'); end if;
  return jsonb_build_object('status', c.status, 'ref', c.ref, 'amount', c.amount);
end $function$
;

CREATE OR REPLACE FUNCTION public.my_prefs()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c customers;
begin
  select * into c from customers where user_id = auth.uid() limit 1;
  if not found then raise exception 'غير مصرح'; end if;
  return jsonb_build_object('marketing_ok', coalesce((select marketing_ok from customer_prefs where customer_id = c.id), true));
end $function$
;

CREATE OR REPLACE FUNCTION public.my_prefs_set(p_marketing boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c customers;
begin
  select * into c from customers where user_id = auth.uid() limit 1;
  if not found then raise exception 'غير مصرح'; end if;
  insert into customer_prefs(customer_id, marketing_ok) values (c.id, coalesce(p_marketing, true))
    on conflict (customer_id) do update set marketing_ok = excluded.marketing_ok, updated_at = now();
end $function$
;

CREATE OR REPLACE FUNCTION public.my_profile()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; v_on boolean; v_pts int; v_ok boolean := false; b date;
begin
  select * into c from customers where user_id = auth.uid();
  if c.id is null then raise exception 'مفيش حساب عميل'; end if;
  v_on := coalesce((select (value #>> '{}') <> 'false' from app_settings where key = 'birthday_enabled'), true);
  v_pts := coalesce((select nullif(value #>> '{}','')::numeric from app_settings where key = 'birthday_points' and jsonb_typeof(value) = 'number'), 50)::int;
  if v_on and v_pts > 0 and c.birthday is not null and coalesce(c.birthday_gift_year, 0) <> extract(year from current_date)::int
     and exists (select 1 from invoices i where i.customer_id = c.id) then
    -- من 3 أيام قبل لحد 7 أيام بعد عيد الميلاد
    b := make_date(extract(year from current_date)::int, extract(month from c.birthday)::int, least(extract(day from c.birthday)::int, 28));
    v_ok := current_date between b - 3 and b + 7;
  end if;
  return jsonb_build_object('name', c.name, 'avatar', c.avatar, 'birthday', c.birthday,
    'birthday_enabled', v_on, 'birthday_points', v_pts, 'can_claim_birthday', v_ok);
end $function$
;

CREATE OR REPLACE FUNCTION public.my_queue(p_barber uuid DEFAULT NULL::uuid, p_day date DEFAULT NULL::date)
 RETURNS TABLE(id bigint, day date, period text, ticket_no integer, ticket_code text, queue_no integer, status appt_status, called boolean, call_count integer, eta text, finished boolean, customer_name text, services text, sort_at timestamp with time zone, skip_reason text, transfer_count integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.id, a.day, a.period, a.ticket_no, a.ticket_code, a.queue_no, a.status, a.called_at is not null, a.call_count, a.eta, a.finished_at is not null,
         c.name,
         coalesce((select string_agg(sv.name, ' + ') from appointment_services x join services sv on sv.id = x.service_id where x.appointment_id = a.id), ''),
         a.sort_at, a.skip_reason, a.transfer_count
    from appointments a left join customers c on c.id = a.customer_id
   where a.day = coalesce(p_day, biz_today())
     and a.status::text in ('upcoming', 'checked_in', 'in_service', 'no_show')
     and ((coalesce(p_barber, auth.uid()) = auth.uid() and has_perm('view_own_schedule') and a.barber_id = auth.uid())
          or ((is_mgr() or has_perm('manage_appts')) and (p_barber is null or a.barber_id = p_barber)))
   order by (a.status::text = 'no_show'), a.sort_at, a.id
$function$
;

CREATE OR REPLACE FUNCTION public.my_redeem_requests()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'status', q.status, 'note', q.note,
           'name', (select r.name from loyalty_rewards r where r.id::text = q.reward_id),
           'cost', (select r.cost from loyalty_rewards r where r.id::text = q.reward_id),
           'at', q.created_at) order by q.id desc), '[]'::jsonb)
  from redeem_requests q join customers c on c.id = q.customer_id
  where c.user_id = auth.uid() and (q.status = 'pending' or (q.status = 'rejected' and q.decided_at > now() - interval '3 days')) $function$
;

CREATE OR REPLACE FUNCTION public.my_referral()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; v_pts int := p_ref_cfg('referral_points',50)::int;
begin
  if not p_ref_on() then return jsonb_build_object('enabled', false); end if;
  select * into c from customers where user_id = auth.uid();
  if c.id is null then raise exception 'مفيش حساب عميل'; end if;
  return jsonb_build_object(
    'enabled', true, 'code', p_ref_code(c.id), 'points', v_pts, 'referrer_points', p_ref_cfg('referral_referrer_points', v_pts)::int,
    'invited', (select count(*) from customers x where x.referred_by = c.id),
    'rewarded', (select count(*) from customers x where x.referred_by = c.id and x.referral_rewarded_at is not null),
    'earned', coalesce((select sum(points) from loyalty_ledger l where l.customer_id = c.id and l.reason = 'referral'),0),
    'referrer', (select name from customers r where r.id = c.referred_by),
    'can_apply', c.referred_by is null and c.visits = 0 and not exists (select 1 from invoices i where i.customer_id = c.id));
end $function$
;

CREATE OR REPLACE FUNCTION public.my_referral_list()
 RETURNS TABLE(first_name text, status text, created_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select split_part(btrim(x.name), ' ', 1),
         case when x.referral_rewarded_at is not null then 'rewarded'
              when x.visits > 0 or exists (select 1 from invoices i where i.customer_id = x.id) then 'visited'
              else 'registered' end,
         x.created_at
    from customers x join customers me on me.id = x.referred_by
   where me.user_id = auth.uid()
   order by x.created_at desc limit 50 $function$
;

CREATE OR REPLACE FUNCTION public.my_role()
 RETURNS user_role
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select role from profiles where id = auth.uid() $function$
;

CREATE OR REPLACE FUNCTION public.my_social_claims()
 RETURNS TABLE(platform text, status text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select s.platform, s.status from social_follow_claims s join customers c on c.id = s.customer_id where c.user_id = auth.uid() $function$
;

CREATE OR REPLACE FUNCTION public.my_targets_progress(p_staff uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v uuid := coalesce(p_staff, auth.uid());
begin
  if v is null then raise exception 'غير مصرح'; end if;
  if v is distinct from auth.uid() and not is_mgr() then raise exception 'غير مصرح'; end if;
  if v = auth.uid() and not is_mgr()
     and coalesce((select perms->>'view_own_target' from profiles where id = v), 'true') = 'false' then
    return '[]'::jsonb;
  end if;
  return p13_progress(v, true);
end $function$
;

CREATE OR REPLACE FUNCTION public.my_tz()
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$ select coalesce(setting('timezone','"Africa/Cairo"'::jsonb) #>> '{}', 'Africa/Cairo') $function$
;

CREATE OR REPLACE FUNCTION public.my_urgent()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select jsonb_build_object('id', a.id, 'state', a.urgent_state, 'status', a.status::text, 'multiplier', p11_cfg_num('urgent_multiplier', 2),
           'ahead', p11_ahead(a.id))
    from appointments a join customers c on c.id = a.customer_id
   where c.user_id = auth.uid() and a.urgent_state is not null and a.status::text in ('upcoming', 'checked_in', 'in_service')
   order by a.id desc limit 1), 'null'::jsonb)
$function$
;

CREATE OR REPLACE FUNCTION public.next_visit_run()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare r record; v_uid uuid; n int := 0; v_today date := (now() at time zone my_tz())::date;
begin
  -- قياس الرجوع: زيارة بعد إرسال التذكير (خلال 14 يوم)
  update next_visit_reminders x set status = 'converted', converted_at = now()
   where x.status = 'sent' and exists (select 1 from invoices i where i.customer_id = x.customer_id and i.created_at > x.sent_at and i.created_at < x.sent_at + interval '14 days');
  if (now() at time zone my_tz())::time < time '11:00' then return 0; end if;
  for r in select x.id, x.customer_id, c.user_id from next_visit_reminders x join customers c on c.id = x.customer_id
            where x.status = 'pending' and x.remind_on <= v_today
  loop
    insert into customer_notifications(customer_id, kind, title, body)
      values (r.customer_id, 'next_visit', 'ميعاد حلاقتك الجاية ✂️', 'عدّى وقت من آخر زيارة. احجز دورك النهارده من التطبيق.');
    if r.user_id is not null then
      begin perform push_send(array[r.user_id], 'ميعاد حلاقتك الجاية ✂️', 'احجز دورك النهارده من التطبيق', 'book', 'nextvisit_' || r.id, false);
      exception when others then null;
      end;
    end if;
    update next_visit_reminders set status = 'sent', sent_at = now() where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.open_business_day(p_day date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare cal date := (now() at time zone my_tz())::date; v date := coalesce(p_day, (now() at time zone my_tz())::date); o date; lastc timestamptz; lastd date;
begin
  if not (coalesce(is_mgr(), false) or coalesce(current_setting('app.autopilot', true), '') = '1') then raise exception 'غير مصرح'; end if;
  select day into o from business_days where closed_at is null;
  if o is not null then raise exception 'فيه يوم مفتوح بالفعل (%). اقفله الأول من الخزنة.', o; end if;
  if v > cal then raise exception 'مينفعش تفتح يوم لسه ما جاش'; end if;
  if exists (select 1 from cash_closings c where c.day >= v) then raise exception 'يوم % أو اللي بعده اتقفل قبل كده (اتعمله جرد). اختار يوم بعد آخر يوم اتقفل، أو امسح الجرد من الخزنة الأول.', v; end if;
  select max(day), max(closed_at) into lastd, lastc from business_days;
  if p_day is not null and lastd is not null and v <= lastd then raise exception 'اليوم ده (%) اتفتح قبل كده. اختار يوم بعد %.', v, lastd; end if;
  if p_day is not null and lastc is not null and (((now() at time zone my_tz()) + least(0, v - biz_natural_day()) * interval '1 day') at time zone my_tz()) < lastc then
    raise exception 'آخر يوم اتقفل % — لازم تختار يوم بعده.', to_char(lastc at time zone my_tz(), 'YYYY-MM-DD HH24:MI'); end if;
  /* p26_guard */
  if p_day is null and exists (select 1 from invoices i where (i.created_at at time zone my_tz())::date = v - 1)
     and not exists (select 1 from cash_closings c where c.day = v - 1)
     and not exists (select 1 from business_days b where b.day = v - 1 and b.closed_at is not null) then
    raise exception 'يوم % فيه شغل ولسه ما اتقفلش بجرد الدرج. اقفله الأول من الخزنة (اختار يوم % واعمل قفل اليوم) وبعدها افتح اليوم الجديد.', v - 1, v - 1;
  end if;
  insert into business_days(day, opened_at, opened_by)
    values (v, case when v < ((now() at time zone my_tz()) - interval '6 hours')::date then (v::timestamp at time zone my_tz()) else now() end, auth.uid())
    on conflict (day) do update set closed_at = null, closed_by = null, opened_by = auth.uid();
  /* p31_carry */
  begin perform p31_carry_over(v); exception when others then raise warning 'p31 carry: %', sqlerrm; end;
  return business_day_state();
end $function$
;

CREATE OR REPLACE FUNCTION public.owner_dashboard(p_from date DEFAULT NULL::date, p_to date DEFAULT NULL::date, p_group text DEFAULT 'day'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tz text := my_tz();
  v_today date := biz_today();
  v_from date := coalesce(p_from, biz_today());
  v_to date := coalesce(p_to, coalesce(p_from, biz_today()));
  v_s timestamptz; v_e timestamptz;
  v_inactive int := coalesce((setting('inactive_days','45'::jsonb))::text::int, 45);
  v_vip int := (setting('tier_vip','3000'::jsonb))::text::int;
  v_sum jsonb; v_bk jsonb; v_series jsonb; v_services jsonb; v_products jsonb; v_barbers jsonb; v_seg jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_group is null or p_group not in ('day','week','month') then raise exception 'تجميع غير صحيح'; end if;
  if v_to < v_from then raise exception 'التاريخ غير صحيح'; end if;
  if v_to - v_from > 366 then raise exception 'الفترة أطول من سنة'; end if;
  v_s := v_from::timestamp at time zone v_tz;
  v_e := (v_to + 1)::timestamp at time zone v_tz;

  -- الملخص (المبيعات = إجمالي الفواتير بعد الخصم. صافي الإيراد = المبيعات − العمولات، قبل المصروفات وتكلفة المنتجات)
  with inv as (
    select i.total, i.subtotal, i.discount, i.customer_id, coalesce((select sum(mx.mat_cost) from invoice_items mx where mx.invoice_id = i.id), 0) as mc,
           case when i.barber_id is null then 0 else coalesce(ic.pct, p.commission_pct, 0) end as pct, case when i.barber_id is null then 0 else inv_comm_adj(i.id, coalesce(ic.pct, p.commission_pct, 0)) end as adj
    from invoices i
    left join invoice_commissions ic on ic.invoice_id = i.id
    left join profiles p on p.id = i.barber_id
    where i.created_at >= v_s and i.created_at < v_e)
  select jsonb_build_object(
    'sales', coalesce(sum(total),0), 'gross', coalesce(sum(subtotal),0), 'discounts', coalesce(sum(discount),0),
    'invoices', count(*), 'customers', count(distinct customer_id),
    'avg_invoice', case when count(*) > 0 then round(sum(total) / count(*), 2) else null end,
    'commissions', coalesce(round(sum((total - mc) * pct / 100 + adj), 2), 0),
    'net_revenue', coalesce(sum(total),0) - coalesce(round(sum((total - mc) * pct / 100 + adj), 2), 0))
  into v_sum from inv;

  select jsonb_build_object(
    'bookings', count(*),
    'attended', count(*) filter (where a.status::text in ('checked_in','in_service','done')),
    'cancelled', count(*) filter (where a.status::text = 'cancelled'),
    'no_show', count(*) filter (where a.status::text = 'no_show'),
    'pending', count(*) filter (where a.status::text = 'upcoming'))
  into v_bk from appointments a
  where coalesce(a.day, (a.starts_at at time zone v_tz)::date) between v_from and v_to;
  v_sum := v_sum || v_bk;

  -- الرسم البياني (يومي/أسبوعي/شهري) مع ملء الفترات الفاضية
  select coalesce(jsonb_agg(jsonb_build_object('d', to_char(g.d, 'YYYY-MM-DD'), 'sales', coalesce(s.sales,0), 'invoices', coalesce(s.n,0),
           'customers', coalesce(s.c,0), 'bookings', coalesce(bk.n,0)) order by g.d), '[]'::jsonb)
  into v_series
  from generate_series(dash_bucket(v_from::timestamp, p_group), v_to::timestamp,
         case p_group when 'day' then interval '1 day' when 'week' then interval '7 days' else interval '1 month' end) as g(d)
  left join (select dash_bucket(i.created_at at time zone v_tz, p_group) as d, sum(i.total) as sales, count(*) as n, count(distinct i.customer_id) as c
             from invoices i where i.created_at >= v_s and i.created_at < v_e group by 1) s on s.d = g.d
  left join (select dash_bucket(coalesce(a.day, (a.starts_at at time zone v_tz)::date)::timestamp, p_group) as d, count(*) as n
             from appointments a where coalesce(a.day, (a.starts_at at time zone v_tz)::date) between v_from and v_to group by 1) bk on bk.d = g.d;

  -- الأكتر مبيعًا (قبل خصم الفاتورة)
  select coalesce(jsonb_agg(t order by t.revenue desc), '[]'::jsonb) into v_services from (
    select ii.name, sum(ii.qty)::int as qty, sum(ii.qty * ii.unit_price) as revenue
    from invoice_items ii join invoices i on i.id = ii.invoice_id
    where i.created_at >= v_s and i.created_at < v_e and ii.item_type = 'service'
    group by ii.item_id, ii.name order by revenue desc limit 5) t;
  select coalesce(jsonb_agg(t order by t.revenue desc), '[]'::jsonb) into v_products from (
    select ii.name, sum(ii.qty)::int as qty, sum(ii.qty * ii.unit_price) as revenue
    from invoice_items ii join invoices i on i.id = ii.invoice_id
    where i.created_at >= v_s and i.created_at < v_e and ii.item_type = 'product'
    group by ii.item_id, ii.name order by revenue desc limit 5) t;

  -- أداء الحلاقين
  select coalesce(jsonb_agg(b order by b.sales desc, b.name), '[]'::jsonb) into v_barbers from (
    select p.id, p.full_name as name,
      (select coalesce(sum(i.total),0) from invoices i where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as sales,
      (select count(*) from invoices i where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as invoices,
      (select count(distinct i.customer_id) from invoices i where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as customers,
      (select coalesce(sum(ii.qty),0) from invoice_items ii join invoices i on i.id = ii.invoice_id
         where i.barber_id = p.id and ii.item_type = 'service' and i.created_at >= v_s and i.created_at < v_e) as services,
      (select coalesce(round(sum((i.total - coalesce((select sum(mx.mat_cost) from invoice_items mx where mx.invoice_id = i.id), 0)) * coalesce(ic.pct, p.commission_pct, 0) / 100 + inv_comm_adj(i.id, coalesce(ic.pct, p.commission_pct, 0))), 2), 0)
         from invoices i left join invoice_commissions ic on ic.invoice_id = i.id
         where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as commission,
      (select case when count(*) > 0 then round(sum(i.total) / count(*), 2) end from invoices i
         where i.barber_id = p.id and i.created_at >= v_s and i.created_at < v_e) as avg_invoice,
      (select round(avg(r.rating), 2) from reviews r where r.barber_id = p.id and r.created_at >= v_s and r.created_at < v_e) as rating,
      (select count(*) from appointments a where a.barber_id = p.id
         and coalesce(a.day, (a.starts_at at time zone v_tz)::date) between v_from and v_to) as bookings
    from profiles p where p.role = 'barber') b;

  -- شرائح العملاء: جدد/عائدون حسب الفترة. VIP وغير النشطين حاليًا (مش مرتبطين بالفترة)
  with fv as (select i.customer_id, min(i.created_at) as first_at, max(i.created_at) as last_at
              from invoices i where i.customer_id is not null group by 1),
       act as (select distinct i.customer_id from invoices i
               where i.customer_id is not null and i.created_at >= v_s and i.created_at < v_e)
  select jsonb_build_object(
    'total', (select count(*) from customers),
    'new', (select count(*) from fv where fv.first_at >= v_s and fv.first_at < v_e),
    'returning', (select count(*) from act join fv on fv.customer_id = act.customer_id where fv.first_at < v_s),
    'vip', (select count(*) from customers c where c.lifetime_points >= v_vip),
    'inactive', (select count(*) from fv where fv.last_at < now() - make_interval(days => v_inactive)
                   and not exists (select 1 from appointments a where a.customer_id = fv.customer_id
                                   and a.status::text in ('upcoming','checked_in','in_service'))),
    'inactive_days', v_inactive)
  into v_seg;

  return jsonb_build_object(
    'range', jsonb_build_object('from', v_from, 'to', v_to, 'group', p_group, 'tz', v_tz),
    'summary', v_sum, 'series', v_series, 'top_services', v_services, 'top_products', v_products,
    'barbers', v_barbers, 'segments', v_seg);
end $function$
;

CREATE OR REPLACE FUNCTION public.owner_export_tokens()
 RETURNS TABLE(id bigint, label text, created_at timestamp with time zone, last_used_at timestamp with time zone, revoked_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  return query select t.id, t.label, t.created_at, t.last_used_at, t.revoked_at from export_tokens t order by t.id desc;
end $function$
;

CREATE OR REPLACE FUNCTION public.owner_make_export_token(p_label text DEFAULT 'إكسيل'::text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare t text;
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  t := 'xl_' || encode(extensions.gen_random_bytes(24), 'hex');
  insert into export_tokens(label, token_hash) values (coalesce(nullif(btrim(p_label),''),'إكسيل'), encode(extensions.digest(t, 'sha256'), 'hex'));
  return t;   -- بيظهر مرة واحدة بس
end $function$
;

CREATE OR REPLACE FUNCTION public.owner_revoke_export_token(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  update export_tokens set revoked_at = now() where id = p_id and revoked_at is null;
end $function$
;

CREATE OR REPLACE FUNCTION public.owner_salaries()
 RETURNS TABLE(id uuid, salary numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return query select p.id, coalesce(p.salary::numeric, 0) from profiles p;
end $function$
;

CREATE OR REPLACE FUNCTION public.owner_set_rule(p_key text, p_value jsonb, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare d rule_defs; n numeric; g numeric; m numeric; c numeric;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select * into d from rule_defs where key=p_key; if not found then raise exception 'قاعدة غير معروفة'; end if;
  if d.kind='bool' and jsonb_typeof(p_value)<>'boolean' then raise exception 'القيمة لازم تكون تشغيل/إيقاف'; end if;
  if d.kind in ('int','num') then
    if jsonb_typeof(p_value)<>'number' then raise exception 'القيمة لازم تكون رقم'; end if;
    n := (p_value #>> '{}')::numeric;
    if n < d.min or n > d.max then raise exception 'القيمة لازم بين % و%', d.min, d.max; end if;
    if d.kind='int' and n<>trunc(n) then raise exception 'لازم رقم صحيح'; end if;
  end if;
  if d.kind='list' and (jsonb_typeof(p_value)<>'string' or (p_value #>> '{}') !~ '^[0-9]{1,3}(,[0-9]{1,3})*$') then raise exception 'اكتب أرقام بفاصلة مثل 0,5,10'; end if;
  if p_key in ('disc_global_max_pct','disc_manager_max_pct','disc_cashier_max_pct') then
    g := case when p_key='disc_global_max_pct' then n else p11_cfg_num('disc_global_max_pct',20) end;
    m := case when p_key='disc_manager_max_pct' then n else p11_cfg_num('disc_manager_max_pct',30) end;
    c := case when p_key='disc_cashier_max_pct' then n else p11_cfg_num('disc_cashier_max_pct',10) end;
    if not (c <= m and m <= g) then raise exception 'الترتيب لازم: كاشير ≤ موافقة ≤ أقصى حد في النظام (% ≤ % ≤ %)', c, m, g; end if;
  end if;
  perform set_config('app.reason', coalesce(p_reason,''), true);
  insert into app_settings(key,value) values (p_key,p_value) on conflict (key) do update set value=excluded.value;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_ahead(p_id bigint)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select count(*)::int
  from appointments m
  join appointments a
    on a.id <> m.id and a.day = m.day
   and (a.sort_at, a.id) < (m.sort_at, m.id)
   and a.status::text in ('upcoming','checked_in','in_service')
   and (m.barber_id is null or a.barber_id is null or a.barber_id = m.barber_id)
  where m.id = p_id
$function$
;

CREATE OR REPLACE FUNCTION public.p11_apply_day_adj(p_staff uuid, p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare pf staff_pay_profile%rowtype; v_h numeric; v_rate numeric; v_ded numeric := 0; v_bon numeric := 0;
        v_net numeric; v_reason text; v_tx bigint; v_amt numeric; v_kind text; tz text := p11_tz();
begin
  if not p11_cfg_bool('daily_salary_adjustment_enabled', false) then return null; end if;
  if exists (select 1 from profiles where id = p_staff and role = 'assistant') then return null; end if;
  select * into pf from staff_pay_profile where staff_id = p_staff;
  if not found or not pf.adjust_by_attendance or pf.daily_wage <= 0 then return null; end if;

  select coalesce(sum(extract(epoch from (t.check_out - t.check_in)) / 3600.0), 0) into v_h
    from attendance t
   where t.staff_id = p_staff and t.check_out is not null and (t.check_in at time zone tz)::date = p_day;
  v_h := round(v_h, 2);
  v_rate := pf.daily_wage / pf.standard_hours;
  if v_h < pf.standard_hours then
    v_ded := round((pf.standard_hours - v_h) * v_rate * pf.deduct_rate / 100, 2);
    v_reason := 'ساعات أقل من المعتاد (' || v_h || ' من ' || pf.standard_hours || ')';
  elsif v_h > pf.standard_hours and pf.bonus_rate > 0 then
    v_bon := round((v_h - pf.standard_hours) * v_rate * pf.bonus_rate / 100, 2);
    v_reason := 'ساعات إضافية (' || v_h || ' من ' || pf.standard_hours || ')';
  else
    v_reason := 'ساعات مطابقة';
  end if;
  v_ded := least(v_ded, pf.daily_wage);
  v_net := round(pf.daily_wage - v_ded + v_bon, 2);

  select transaction_id into v_tx from salary_day_adjustments where staff_id = p_staff and day = p_day;
  v_amt := abs(v_bon - v_ded);
  v_kind := case when v_bon > v_ded then 'bonus' else 'deduction' end;
  begin
    if v_amt > 0 then
      if v_tx is null then
        insert into staff_transactions(staff_id, kind, amount, note)
        values (p_staff, v_kind, v_amt, 'تسوية ساعات الحضور ' || p_day) returning id into v_tx;
      else
        update staff_transactions set kind = v_kind, amount = v_amt where id = v_tx;
      end if;
    elsif v_tx is not null then
      update staff_transactions set amount = 0 where id = v_tx;
    end if;
  exception when others then
    raise warning 'p11 salary txn: %', sqlerrm;
  end;

  insert into salary_day_adjustments(staff_id, day, hours_worked, standard_hours, base_wage, deduction, bonus, net_day, reason, transaction_id)
  values (p_staff, p_day, v_h, pf.standard_hours, pf.daily_wage, v_ded, v_bon, v_net, v_reason, v_tx)
  on conflict (staff_id, day) do update set
    hours_worked = excluded.hours_worked, standard_hours = excluded.standard_hours, base_wage = excluded.base_wage,
    deduction = excluded.deduction, bonus = excluded.bonus, net_day = excluded.net_day,
    reason = excluded.reason, transaction_id = coalesce(excluded.transaction_id, salary_day_adjustments.transaction_id),
    updated_at = now();
  return jsonb_build_object('staff_id', p_staff, 'day', p_day, 'hours', v_h, 'base', pf.daily_wage,
                            'deduction', v_ded, 'bonus', v_bon, 'net', v_net, 'reason', v_reason);
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_apply_display(j jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not p11_cfg_bool('show_queue_number', true)   then j := j - 'ticket_no' - 'ticket_code' - 'current_no'; end if;
  if not p11_cfg_bool('show_people_ahead', true)   then j := j - 'ahead'; end if;
  if not p11_cfg_bool('show_estimated_wait', true) then j := j - 'est_wait_min'; end if;
  return j;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_appt_after_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if coalesce(current_setting('p31.carry', true), '') = '1' then return NEW; end if;
  begin
    if TG_OP = 'INSERT' then
      perform p11_notify_near_turn(NEW.day, NEW.period::text);
    else
      if NEW.status is distinct from OLD.status then
        if NEW.status::text = 'done' then perform p11_learn(NEW.id); end if;
        perform p11_notify_near_turn(NEW.day, NEW.period::text);
      end if;
      if NEW.called_at is not null and NEW.called_at is distinct from OLD.called_at and NEW.customer_id is not null then
        insert into customer_notifications(customer_id, appointment_id, kind, title, body)
        values (NEW.customer_id, NEW.id, 'called', 'دورك دلوقتي', 'اتنادى عليك — اتفضل على الصالون')
        on conflict (appointment_id, kind) do nothing;
      end if;
    end if;
  exception when others then
    raise warning 'p11 notify/learn: %', sqlerrm;
  end;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_appt_before_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_day date; v_today date; v_mgr boolean; v_n int; v_lim numeric; v_pick uuid;
begin
  v_mgr   := p11_is_manager();
  v_today := biz_today();
  v_day   := coalesce(NEW.day, (NEW.starts_at at time zone p11_tz())::date, v_today);

  NEW.created_by := coalesce(NEW.created_by, auth.uid());
  if NEW.booking_source is null then
    NEW.booking_source := case when auth.uid() is null then 'public'
                               when v_mgr then 'admin' else 'app' end;
  end if;

  -- ميزة 4: حدود الحجز (الأونر والكاشير مستثنيين، 0 = بلا حد)
  if not v_mgr then
    v_lim := p11_cfg_num('max_daily_bookings', 0);
    if v_lim > 0 then
      select count(*) into v_n from appointments a
       where a.day = v_day and a.status::text not in ('cancelled','no_show');
      if v_n >= v_lim then raise exception 'تم الوصول للحد الأقصى للحجوزات في اليوم ده'; end if;
    end if;
    v_lim := p11_cfg_num('max_active_per_customer', 0);
    if v_lim > 0 and NEW.customer_id is not null then
      select count(*) into v_n from appointments a
       where a.customer_id = NEW.customer_id
         and a.status::text in ('upcoming','checked_in','in_service')
         and coalesce(a.day, (a.starts_at at time zone p11_tz())::date) >= v_today;
      if v_n >= v_lim then raise exception 'عندك حجز نشط بالفعل، خلّصه الأول'; end if;
    end if;
  end if;

  -- ميزة 2: توزيع ذكي فقط لو العميل ما اختارش حلاق والإعداد مفعّل
  if NEW.barber_id is null and p11_cfg_bool('smart_assignment_enabled', false) then
    begin
      v_pick := p11_pick_barber(v_day, NEW.period::text);
      if v_pick is not null then NEW.barber_id := v_pick; end if;
    exception when others then
      raise warning 'p11 smart assignment: %', sqlerrm;
    end;
  end if;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_appt_before_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if NEW.status is distinct from OLD.status then
    if NEW.status::text = 'in_service' and NEW.service_started_at is null then NEW.service_started_at := now(); end if;
    if NEW.status::text = 'done'       and NEW.completed_at     is null then NEW.completed_at     := now(); end if;
    if NEW.status::text = 'no_show'    and NEW.no_show_at       is null then NEW.no_show_at       := now(); end if;
  end if;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_appt_cancel_rule()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_h numeric;
begin
  if NEW.status::text = 'cancelled' and OLD.status::text is distinct from 'cancelled'
     and OLD.status::text = 'upcoming'
     and coalesce(auth.role(), '') in ('anon', 'authenticated')
     and not p11_is_staff() then
    v_h := p11_cfg_num('cancel_before_hours', 0);
    if v_h > 0 and NEW.starts_at is not null and NEW.starts_at - now() < v_h * interval '1 hour' then
      raise exception 'مينفعش تلغي الحجز قبل الميعاد بأقل من % ساعة', v_h;
    end if;
  end if;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_appt_track_eta()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if NEW.eta::text = 'on_way' and OLD.eta::text is distinct from 'on_way' and NEW.on_way_at is null then
    NEW.on_way_at := now();
  end if;
  if (NEW.eta::text = 'arrived' and OLD.eta::text is distinct from 'arrived'
      or NEW.status::text = 'checked_in' and OLD.status::text is distinct from 'checked_in')
     and NEW.arrived_at is null then
    NEW.arrived_at := now();
  end if;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_attendance_after_checkout()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  begin
    perform p11_apply_day_adj(NEW.staff_id, (NEW.check_in at time zone p11_tz())::date);
  exception when others then
    raise warning 'p11 attendance adj: %', sqlerrm;   -- ما نعطّلش تسجيل الانصراف أبدًا
  end;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_can_post()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select p11_perm('manage_announcements')
$function$
;

CREATE OR REPLACE FUNCTION public.p11_cfg(p_key text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select value from app_settings where key = p_key
$function$
;

CREATE OR REPLACE FUNCTION public.p11_cfg_bool(p_key text, p_default boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v jsonb;
begin
  select value into v from app_settings where key = p_key;
  if v is null then return p_default; end if;
  return lower(trim(both '"' from v::text)) in ('true','t','1','yes','on');
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_cfg_num(p_key text, p_default numeric)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v jsonb;
begin
  select value into v from app_settings where key = p_key;
  if v is null then return p_default; end if;
  begin
    return trim(both '"' from v::text)::numeric;
  exception when others then
    return p_default;
  end;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_ensure_policy(p_table text, p_name text, p_ddl text)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not exists (select 1 from pg_policies where schemaname='public' and tablename=p_table and policyname=p_name) then
    execute p_ddl;
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_est_minutes(p_appt bigint)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v numeric; v_min int; v_on boolean;
begin
  v_min := p11_cfg_num('duration_learning_min_samples', 3)::int;
  v_on  := p11_cfg_bool('duration_learning_enabled', true);
  select sum(coalesce(
           case when v_on then (select st.avg_min from service_duration_stats st
                                 where st.barber_id = a.barber_id and st.service_id = x.service_id
                                   and st.samples >= v_min) end,
           sv.duration_min, 30))
    into v
  from appointments a
  join appointment_services x on x.appointment_id = a.id
  left join services sv on sv.id = x.service_id
  where a.id = p_appt;
  if v is null or v <= 0 then v := 30; end if;
  return v;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_is_manager()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(p11_role() in ('owner','cashier','manager'), false) $function$
;

CREATE OR REPLACE FUNCTION public.p11_is_staff()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(p11_role() in ('owner','cashier','barber','assistant','manager'), false) $function$
;

CREATE OR REPLACE FUNCTION public.p11_learn(p_appt bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments%rowtype; v_min numeric; v_tot numeric; r record;
begin
  select * into a from appointments where id = p_appt;
  if not found or a.barber_id is null or a.service_started_at is null then return; end if;
  v_min := extract(epoch from (coalesce(a.completed_at, now()) - a.service_started_at)) / 60.0;
  if v_min < 3 or v_min > 360 then return; end if;       -- استبعاد القيم الشاذة
  select sum(coalesce(sv.duration_min, 30)) into v_tot
    from appointment_services x left join services sv on sv.id = x.service_id
   where x.appointment_id = p_appt;
  if v_tot is null or v_tot <= 0 then return; end if;
  for r in select x.service_id, coalesce(sv.duration_min, 30) d
             from appointment_services x left join services sv on sv.id = x.service_id
            where x.appointment_id = p_appt and x.service_id is not null loop
    insert into service_duration_stats(barber_id, service_id, samples, avg_min, last_min)
    values (a.barber_id, r.service_id, 1, round(v_min * r.d / v_tot, 2), round(v_min * r.d / v_tot, 2))
    on conflict (barber_id, service_id) do update set
      avg_min = round(((service_duration_stats.avg_min * least(service_duration_stats.samples, 29))
                       + excluded.avg_min) / (least(service_duration_stats.samples, 29) + 1), 2),
      samples = service_duration_stats.samples + 1,
      last_min = excluded.last_min,
      updated_at = now();
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_my_customer_ids()
 RETURNS SETOF bigint
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select id from customers where user_id = auth.uid()
$function$
;

CREATE OR REPLACE FUNCTION public.p11_notify_near_turn(p_day date, p_period text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_th numeric;
begin
  if p_day is null or not p11_cfg_bool('near_turn_notifications', true) then return; end if;
  v_th := p11_cfg_num('near_turn_threshold', 2);
  if v_th < 0 then return; end if;
  insert into customer_notifications(customer_id, appointment_id, kind, title, body)
  select a.customer_id, a.id, 'near_turn', 'اقترب دورك',
         case when x.n = 0 then 'أنت التالي — جهّز نفسك' else 'فاضل ' || x.n || ' قبلك — جهّز نفسك' end
  from appointments a
  cross join lateral (select p11_ahead(a.id) n) x
  where a.day = p_day
    and a.status::text = 'upcoming'
    and a.customer_id is not null
    and x.n <= v_th
  on conflict (appointment_id, kind) do nothing;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_perm(p_key text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  return coalesce(is_mgr(), false) or coalesce(has_perm(p_key), false);
exception when others then
  return false;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_pick_barber(p_day date, p_period text)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid; v_today date := biz_today();
begin
  select pr.id into v_id
  from profiles pr
  cross join lateral (
    select coalesce(sum(p11_est_minutes(a.id)), 0) mins, count(*) n
      from appointments a
     where a.barber_id = pr.id and a.day = p_day
       and (p_period is null or a.period::text = p_period)
       and a.status::text in ('upcoming','checked_in','in_service')) ld
  where pr.role::text = 'barber'
    and not exists (select 1 from staff_shifts s
                     where s.staff_id = pr.id and s.weekday = extract(dow from p_day)::int and s.is_off)
    and not exists (select 1 from staff_leaves l
                     where l.staff_id = pr.id and p_day between l.from_date and l.to_date)
    and (not p11_cfg_bool('smart_assignment_require_checkin', false) or p_day <> v_today
         or exists (select 1 from attendance t where t.staff_id = pr.id and t.check_out is null))
  order by ld.mins asc, ld.n asc, pr.id
  limit 1;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_queue_core(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare m appointments%rowtype; v_ahead int; v_wait numeric := 0; v_est numeric; r record;
        v_nb int; v_cur int; v_bname text; v_th numeric;
begin
  select * into m from appointments where id = p_id;
  if not found then return null; end if;
  v_ahead := p11_ahead(p_id);
  v_th    := p11_cfg_num('near_turn_threshold', 2);

  for r in
    select a.id, a.status::text st, a.service_started_at ss
      from appointments a
     where a.id <> m.id and a.day = m.day
       and (a.sort_at, a.id) < (m.sort_at, m.id)
       and a.status::text in ('upcoming','checked_in','in_service')
       and (m.barber_id is null or a.barber_id is null or a.barber_id = m.barber_id)
  loop
    v_est := p11_est_minutes(r.id);
    if r.st = 'in_service' and r.ss is not null then
      v_est := greatest(v_est - extract(epoch from (now() - r.ss)) / 60.0, 1);
    end if;
    v_wait := v_wait + v_est;
  end loop;

  if m.barber_id is null then            -- حلاق مفتوح: وزّع الانتظار على الحلاقين الموجودين
    select greatest(count(*), 1) into v_nb
      from attendance t join profiles pr on pr.id = t.staff_id
     where pr.role::text = 'barber' and t.check_out is null
       and (t.check_in at time zone p11_tz())::date = m.day;
    v_wait := v_wait / v_nb;
  end if;

  select min(a.ticket_no) into v_cur from appointments a
   where a.day = m.day and a.status::text = 'in_service'
     and (m.barber_id is null or a.barber_id is null or a.barber_id = m.barber_id);
  select full_name into v_bname from profiles where id = m.barber_id;

  return jsonb_build_object(
    'id', m.id, 'status', m.status::text, 'day', m.day, 'period', m.period::text,
    'ticket_no', m.ticket_no, 'ticket_code', m.ticket_code, 'barber_id', m.barber_id, 'barber_name', v_bname,
    'ahead', v_ahead, 'est_wait_min', round(v_wait), 'est_service_min', round(p11_est_minutes(m.id)),
    'current_no', v_cur, 'called', m.called_at is not null,
    'near_turn', (m.status::text = 'upcoming' and v_ahead <= v_th and v_th >= 0),
    'near_turn_threshold', v_th);
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_role()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select role::text from profiles where id = auth.uid()
$function$
;

CREATE OR REPLACE FUNCTION public.p11_selfcheck()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare cron_on boolean; cron_job boolean := false;
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  cron_on := exists (select 1 from pg_extension where extname = 'pg_cron');
  if cron_on then
    begin
      execute $c$select exists (select 1 from cron.job where jobname = 'p11-no-show-sweep')$c$ into cron_job;
    exception when others then cron_job := false;
    end;
  end if;
  return jsonb_build_object(
    'pg_cron_installed', cron_on, 'no_show_job_scheduled', cron_job,
    'has_public_book',  exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname='public' and p.proname='public_book'),
    'has_book_ticket',  exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname='public' and p.proname='book_ticket'),
    'has_no_show_enum', exists (select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid where t.typname='appt_status' and e.enumlabel='no_show'),
    'triggers', (select coalesce(jsonb_agg(tgname order by tgname), '[]') from pg_trigger
                  where not tgisinternal and tgname like 'zz_p11_%'),
    'realtime_tables', (select coalesce(jsonb_agg(tablename), '[]') from pg_publication_tables
                         where pubname = 'supabase_realtime' and tablename in ('customer_notifications','team_announcements')),
    'settings', (select coalesce(jsonb_object_agg(key, value), '{}') from app_settings
                  where key in ('no_show_after_minutes','smart_assignment_enabled','max_daily_bookings',
                                'max_active_per_customer','near_turn_threshold','daily_salary_adjustment_enabled')));
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_settle_calc(p_staff uuid, p_from timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_last timestamptz; v_from timestamptz; v_to timestamptz := now(); v_net numeric; v_paid numeric;
begin
  select max(created_at) into v_last from staff_settlements where staff_id = p_staff;
  v_from := coalesce(p_from, v_last, (date_trunc('month', now() at time zone p11_tz())) at time zone p11_tz());
  select s.net into v_net from staff_summary(p_staff, v_from, v_to) s;
  select coalesce(sum(amount), 0) into v_paid from salary_payments
   where staff_id = p_staff and created_at > v_from and created_at < v_to;
  return jsonb_build_object('from', v_from, 'to', v_to, 'net', coalesce(v_net, 0), 'paid', v_paid,
                            'balance', round(coalesce(v_net, 0) - v_paid, 2));
end $function$
;

CREATE OR REPLACE FUNCTION public.p11_touch_announcement()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin NEW.updated_at := now(); return NEW; end $function$
;

CREATE OR REPLACE FUNCTION public.p11_tz()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(nullif(trim(both '"' from (select value::text from app_settings where key='timezone')), ''), 'UTC')
$function$
;

CREATE OR REPLACE FUNCTION public.p12_attendance_after_checkin()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare pf staff_pay_profile%rowtype; v_day date; v_row assistant_day_pay%rowtype; v_tx bigint;
begin
  begin
    select * into pf from staff_pay_profile where staff_id = NEW.staff_id;
    if not found or pf.pay_mode <> 'daily_attendance' or pf.daily_wage <= 0 then return NEW; end if;
    v_day := (NEW.check_in at time zone p11_tz())::date;

    select * into v_row from assistant_day_pay where staff_id = NEW.staff_id and day = v_day;
    if not found then
      select id into v_tx from staff_transactions where staff_id = NEW.staff_id and kind = 'bonus' and note = 'أجر يوم ' || v_day order by id limit 1; /* p19_dedupe */
      if v_tx is null then
        insert into staff_transactions(staff_id, kind, amount, note)
        values (NEW.staff_id, 'bonus', pf.daily_wage, 'أجر يوم ' || v_day) returning id into v_tx;
      end if;
      insert into assistant_day_pay(staff_id, day, wage, standard_hours, grace_min, net_day, wage_tx_id)
      values (NEW.staff_id, v_day, pf.daily_wage, pf.standard_hours, pf.late_grace_min, pf.daily_wage, v_tx);
    else
      if v_row.ded_tx_id is not null then delete from staff_transactions where id = v_row.ded_tx_id; end if;
      update assistant_day_pay
         set deduction = 0, deduct_hours = 0, late_min = 0, net_day = wage, closed = false,
             ded_tx_id = null, updated_at = now()
       where id = v_row.id;
    end if;

    if NEW.check_out is not null then
      perform p12_recalc_day(NEW.staff_id, v_day);
    end if;
  exception when others then
    raise warning 'p12 checkin: %', sqlerrm;
  end;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p12_attendance_after_checkout()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  begin
    perform p12_recalc_day(NEW.staff_id, (NEW.check_in at time zone p11_tz())::date);
  exception when others then
    raise warning 'p12 checkout: %', sqlerrm;
  end;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p12_deduct_hours(p_worked_min integer, p_std_min integer, p_grace integer)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case when p_grace >= 600 then 0
              when (p_std_min - p_worked_min) > p_grace
              then ceil((p_std_min - p_worked_min - p_grace) / 60.0)::integer
              else 0 end
$function$
;

CREATE OR REPLACE FUNCTION public.p12_recalc_day(p_staff uuid, p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare d assistant_day_pay%rowtype; tz text := p11_tz();
        v_open integer; v_worked integer; v_std integer; v_late integer;
        v_dh integer := 0; v_ded numeric := 0; v_note text; v_tx bigint;
begin
  select * into d from assistant_day_pay where staff_id = p_staff and day = p_day;
  if not found then return null; end if;

  select count(*) filter (where check_out is null),
         coalesce(round(sum(extract(epoch from (check_out - check_in))) filter (where check_out is not null) / 60.0), 0)::integer
    into v_open, v_worked
    from attendance
   where staff_id = p_staff and (check_in at time zone tz)::date = p_day;

  if v_open > 0 then
    update assistant_day_pay set worked_min = v_worked, closed = false, updated_at = now()
     where id = d.id;
    return jsonb_build_object('staff_id', p_staff, 'day', p_day, 'closed', false, 'worked_min', v_worked);
  end if;

  v_std  := round(d.standard_hours * 60)::integer;
  v_late := greatest(0, v_std - v_worked);
  /* p31: خصم الساعات الناقصة اتوقف — التأخير بالدقيقة بس (trg_late_deduct) */
  v_dh   := 0;
  v_ded  := least(d.wage, round(v_dh * d.wage / d.standard_hours, 2));
  v_note := 'تأخير ' || v_dh || ' ساعة (' || v_late || ' دقيقة أقل من ' || d.standard_hours || ' ساعة) ' || p_day;
  v_tx   := d.ded_tx_id;

  if v_ded > 0 then
    if v_tx is null then
      insert into staff_transactions(staff_id, kind, amount, note)
      values (p_staff, 'deduction', v_ded, v_note) returning id into v_tx;
    else
      update staff_transactions set amount = v_ded, note = v_note where id = v_tx;
    end if;
  elsif v_tx is not null then
    delete from staff_transactions where id = v_tx;
    v_tx := null;
  end if;

  update assistant_day_pay
     set worked_min = v_worked, late_min = v_late, deduct_hours = v_dh, deduction = v_ded,
         net_day = round(d.wage - v_ded, 2), closed = true, ded_tx_id = v_tx, updated_at = now()
   where id = d.id;

  return jsonb_build_object('staff_id', p_staff, 'day', p_day, 'closed', true, 'worked_min', v_worked,
                            'late_min', v_late, 'deduct_hours', v_dh, 'deduction', v_ded,
                            'net', round(d.wage - v_ded, 2));
end $function$
;

CREATE OR REPLACE FUNCTION public.p13_actual(p_staff uuid, p_metric text, p_s date, p_e date)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := p11_tz(); v_from timestamptz; v_to timestamptz; v numeric;
begin
  v_from := (p_s::timestamp at time zone tz);
  v_to   := ((p_e + 1)::timestamp at time zone tz);
  if p_metric = 'sales' then
    select coalesce(sum(total), 0) into v from invoices where barber_id = p_staff and created_at >= v_from and created_at < v_to;
  elsif p_metric = 'cuts' then
    select count(*) into v from invoices where barber_id = p_staff and created_at >= v_from and created_at < v_to;
  elsif p_metric = 'customers' then
    select count(distinct customer_id) into v from invoices where barber_id = p_staff and created_at >= v_from and created_at < v_to;
  elsif p_metric = 'rating' then
    select coalesce(avg(rating), 0) into v from reviews where barber_id = p_staff and created_at >= v_from and created_at < v_to;
  end if;
  return coalesce(v, 0);
end $function$
;

CREATE OR REPLACE FUNCTION public.p13_invoice_after()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  begin
    if NEW.barber_id is not null and NEW.settles_invoice is null then perform p13_progress(NEW.barber_id, true); end if;
  exception when others then
    raise warning 'p13 invoice awards: %', sqlerrm;
  end;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p13_pct_extra(p_staff uuid, p_s date, p_e date, p_pct numeric)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text:=p11_tz(); f timestamptz; t timestamptz; s numeric; ac numeric; outs numeric; mc numeric;
begin
  f:=(p_s::timestamp at time zone tz); t:=((p_e+1)::timestamp at time zone tz);
  select coalesce(sum(total),0) into s from invoices where barber_id=p_staff and created_at>=f and created_at<t;
  select coalesce(sum(ii.assistant_cut),0), coalesce(sum(ii.mat_cost),0) into ac, mc
    from invoice_items ii join invoices i on i.id=ii.invoice_id where i.barber_id=p_staff and i.created_at>=f and i.created_at<t;
  select coalesce(sum(ii.unit_price*ii.qty),0) into outs from invoice_items ii join invoices i on i.id=ii.invoice_id
    where i.barber_id=p_staff and i.created_at>=f and i.created_at<t and ii.item_type='service' and ii.item_id=0 and ii.name='خدمة خارج المحل';
  return round(greatest(s-ac-outs-mc,0)*coalesce(p_pct,0)/100,2);
end $function$
;

CREATE OR REPLACE FUNCTION public.p13_progress(p_staff uuid, p_record boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_today date := biz_today();
        r record; w record; v_act numeric; v_pct numeric; v_tiers jsonb; v_next jsonb; v_out jsonb := '[]'::jsonb;
begin
  if not exists (select 1 from profiles where id = p_staff and role::text = 'barber') then
    return '[]'::jsonb;
  end if;
  for r in
    select distinct on (t.metric, t.period) t.*
      from staff_targets t
     where t.active and (t.staff_id = p_staff or t.staff_id is null)
     order by t.metric, t.period, (t.staff_id is null)
  loop
    select * into w from p13_window(r.period, v_today);
    v_act := p13_actual(p_staff, r.metric, w.s, w.e);
    v_pct := round(v_act / r.target_value * 100, 1);

    select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'pct', x.threshold_pct, 'label', x.label,
             'amount', x.reward_amount, 'bonus_pct', x.bonus_pct, 'reached', v_pct >= x.threshold_pct) order by x.threshold_pct), '[]'::jsonb)
      into v_tiers from staff_target_tiers x where x.target_id = r.id;

    if p_record then
      insert into staff_target_awards(target_id, tier_id, staff_id, period_start, period_end, metric, period, label, achieved_pct, amount, bonus_pct)
      select r.id, x.id, p_staff, w.s, w.e, r.metric, r.period, x.label, v_pct,
             x.reward_amount + case when x.bonus_pct>0 and p11_cfg_bool('target_commission_bonus', true) then p13_pct_extra(p_staff, w.s, w.e, x.bonus_pct) else 0 end, x.bonus_pct
        from staff_target_tiers x
       where x.target_id = r.id and v_pct >= x.threshold_pct
         and (x.bonus_pct = 0 or x.reward_amount > 0 or p11_cfg_bool('target_commission_bonus', true))
      on conflict (tier_id, staff_id, period_start) do update
        set amount = excluded.amount, achieved_pct = excluded.achieved_pct
        where staff_target_awards.status = 'earned' and staff_target_awards.bonus_pct > 0;
    end if;

    v_next := null;
    select jsonb_build_object('label', x.label, 'pct', x.threshold_pct,
             'remaining', round(greatest(x.threshold_pct / 100 * r.target_value - v_act, 0), 2), 'amount', x.reward_amount, 'bonus_pct', x.bonus_pct)
      into v_next
      from staff_target_tiers x where x.target_id = r.id and x.threshold_pct > v_pct
     order by x.threshold_pct limit 1;

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', r.id, 'title', coalesce(r.title, ''), 'metric', r.metric, 'period', r.period,
      'start', w.s, 'end', w.e, 'days_left', greatest(w.e - v_today + 1, 0),
      'target', r.target_value, 'actual', round(v_act, 2), 'pct', v_pct, 'tiers', v_tiers, 'next', v_next));
  end loop;
  return v_out;
end $function$
;

CREATE OR REPLACE FUNCTION public.p13_sweep()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare b record;
begin
  for b in select id from profiles where role::text = 'barber' loop
    begin perform p13_progress(b.id, true);
    exception when others then raise warning 'p13 sweep %: %', b.id, sqlerrm; end;
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION public.p13_window(p_period text, p_day date, OUT s date, OUT e date)
 RETURNS record
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ws int;
begin
  if p_period = 'day' then
    s := p_day; e := p_day;
  elsif p_period = 'week' then
    ws := p11_cfg_num('week_start_dow', 6)::int;
    s := p_day - ((((extract(dow from p_day)::int - ws) % 7) + 7) % 7);
    e := s + 6;
  else
    s := date_trunc('month', p_day)::date;
    e := (date_trunc('month', p_day) + interval '1 month - 1 day')::date;
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.p14_book_core(p_name text, p_phone text, p_barber uuid, p_day date, p_period text, p_services bigint[], p_source text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_n text := btrim(coalesce(p_name,''));
  v_c bigint; v_e time; v_tz text := my_tz(); r jsonb; v_t record;
  v_today date := biz_today();
  v_ahead int := greatest(coalesce((setting('days_ahead','5'::jsonb) #>> '{}')::int, 5), 1);
  v_off int := coalesce((setting('weekly_off','5'::jsonb) #>> '{}')::int, -1);
begin
  if not coalesce((setting('booking_open','true'::jsonb) #>> '{}')::boolean, true) then raise exception 'الحجز متوقف حاليًا'; end if;
  if char_length(v_n) < 2 or char_length(v_n) > 60 then raise exception 'اكتب اسمك'; end if;
  if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح'; end if;

  perform pg_advisory_xact_lock(hashtextextended('p14ph:' || v_ph, 0));

  select c.id into v_c from customers c where (c.phone = v_ph or c.id = public.phone_alias_customer(v_ph));
  if v_c is null then
    insert into customers(name, phone) values (v_n, v_ph) on conflict (phone) where phone is not null do nothing;
    select c.id into v_c from customers c where (c.phone = v_ph or c.id = public.phone_alias_customer(v_ph));
  end if;

  -- حجز نشط موجود؟ اعرضه (قبل أي فحص للتاريخ/الفترة لأن العميل مش هينشئ حجز جديد أصلًا)
  select a.id into v_t from appointments a
   where a.customer_id = v_c and a.status in ('upcoming','checked_in','in_service') order by a.id limit 1;

  if v_t.id is null then
    if p_period is null or p_period not in ('morning','afternoon','evening','night') then raise exception 'اختار الفترة'; end if;
    if p_day is null or p_day < v_today or p_day > v_today + v_ahead - 1 then raise exception 'التاريخ ده مش متاح للحجز'; end if;
    if extract(dow from p_day)::int = v_off then raise exception 'الصالون إجازة في اليوم ده'; end if;
    select r2.e into v_e from period_range(p_period) r2;
    if p_day = v_today and (now() at time zone v_tz)::time >= v_e then raise exception 'الفترة دي خلصت'; end if;
  end if;

  if v_t.id is null then perform p20_guard_late(p_barber, p_day, p_period, p_services); end if;
  r := p14_make_ticket(v_c, p_barber, p_day, p_period, p_services, 'upcoming'::appt_status, p_source);

  select a.id, a.ticket_no, a.day, a.period, a.status::text as st, pr.full_name as bn into v_t
    from appointments a left join profiles pr on pr.id = a.barber_id where a.id = (r->>'id')::bigint;
  return jsonb_build_object('ok', true, 'existing', coalesce((r->>'existing')::boolean, false),
    'ticket', jsonb_build_object('id', v_t.id, 'no', v_t.ticket_no, 'day', v_t.day, 'period', v_t.period,
                                 'barber', v_t.bn, 'status', v_t.st));
end $function$
;

CREATE OR REPLACE FUNCTION public.p14_make_ticket(p_c bigint, p_b uuid, p_day date, p_period text, p_services bigint[], p_status appt_status, p_source text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_b uuid := p_b; v_no int; v_id bigint; v_tz text := my_tz();
  v_max int := coalesce((setting('max_queue_per_period','12'::jsonb) #>> '{}')::int, 12);
  v_cnt int; v_ex record; v_cn text; v_qn int; v_code text;
  v_n int := coalesce(array_length(p_services,1), 0);
begin
  perform pg_advisory_xact_lock(hashtextextended('p14c:' || p_c::text, 0));

  select a.id, a.ticket_no, a.status::text as st into v_ex
    from appointments a
   where a.customer_id = p_c and a.status in ('upcoming','checked_in','in_service')
   order by a.id limit 1;
  if v_ex.id is not null then
    return jsonb_build_object('existing', true, 'id', v_ex.id, 'no', v_ex.ticket_no, 'status', v_ex.st);
  end if;

  if v_n > 10 then raise exception 'عدد الخدمات كبير'; end if;
  if v_n > 0 and (select count(*) from services s where s.id = any(p_services) and s.active)
               <> (select count(distinct x) from unnest(p_services) x) then
    raise exception 'في خدمة مش متاحة، حدّث الصفحة وجرّب تاني';
  end if;

  if v_b is null then
    -- اقتراح "أي حلاق": الأقل انتظارًا ثم الأقل مدة، والكاشير يقدر يغيّره بعدين
    select ab.id into v_b from available_barbers(p_day, p_period) ab
     order by (not coalesce(barber_arrived(ab.id), false)), ab.waiting, ab.est_min, ab.id limit 1;
  elsif not exists (select 1 from available_barbers(p_day, p_period) ab where ab.id = v_b) then
    raise exception 'الحلاق مش متاح في الفترة دي';
  end if;
  if v_b is null then raise exception 'مفيش حلاق متاح في الفترة دي'; end if;

  perform pg_advisory_xact_lock(hashtextextended('p14q:' || v_b::text || ':' || p_day::text || ':' || p_period, 0));

  perform pg_advisory_xact_lock(hashtextextended('p15d:' || v_b::text || ':' || p_day::text, 0));
  v_code := barber_letter(v_b);

  for i in 1..5 loop
    select count(*) filter (where a.status::text <> 'cancelled'), coalesce(max(a.ticket_no),0) + 1
      into v_cnt, v_no
      from appointments a where a.barber_id = v_b and a.day = p_day and a.period = p_period;
    select coalesce(max(a.queue_no),0) + 1 into v_qn from appointments a where a.barber_id = v_b and a.day = p_day;
    if v_cnt >= v_max then raise exception 'الفترة دي اكتملت، اختار فترة تانية'; end if;
    begin
      insert into appointments(customer_id, barber_id, starts_at, status, day, period, ticket_no, queue_no, ticket_code, booking_source)
      values (p_c, v_b, (p_day + (select r.s from period_range(p_period) r)) at time zone v_tz,
              p_status, p_day, p_period, v_no, v_qn, v_code || '-' || lpad(v_qn::text, 3, '0'), p_source)
      returning id into v_id;
      exit;
    exception when unique_violation then
      get stacked diagnostics v_cn = constraint_name;
      if v_cn = 'one_active_appt_per_customer' then
        select a.id, a.ticket_no, a.status::text as st into v_ex
          from appointments a
         where a.customer_id = p_c and a.status in ('upcoming','checked_in','in_service')
         order by a.id limit 1;
        return jsonb_build_object('existing', true, 'id', v_ex.id, 'no', v_ex.ticket_no, 'status', v_ex.st);
      end if;
      if i = 5 then raise exception 'الدور زحمة دلوقتي، جرّب تاني'; end if;
    end;
  end loop;

  insert into appointment_services(appointment_id, service_id)
    select v_id, s.id from services s where s.id = any(p_services) and s.active;
  return jsonb_build_object('existing', false, 'id', v_id, 'no', v_no, 'code', v_code || '-' || lpad(v_qn::text, 3, '0'), 'status', p_status::text);
end $function$
;

CREATE OR REPLACE FUNCTION public.p14_notify_new_booking()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_bn text; v_ahead int; v_user uuid; v_body text;
begin
  begin
    if NEW.customer_id is null or NEW.status::text not in ('upcoming','checked_in') then return NEW; end if;
    select full_name into v_bn from profiles where id = NEW.barber_id;
    v_ahead := p11_ahead(NEW.id);
    v_body := 'دورك رقم #' || coalesce(NEW.ticket_no::text,'-') || ' عند ' || coalesce(v_bn,'—')
              || case when v_ahead = 0 then ' — أنت التالي' else ' — فاضل ' || v_ahead || ' قبلك' end;
    insert into customer_notifications(customer_id, appointment_id, kind, title, body)
    values (NEW.customer_id, NEW.id, 'booked:' || v_ahead, 'تم تأكيد حجزك', v_body) on conflict do nothing;
    select user_id into v_user from customers where id = NEW.customer_id;
    if v_user is not null then perform push_send(array[v_user], 'تم تأكيد حجزك', v_body, 'queue', 'bk-' || NEW.id, false); end if;
  exception when others then raise warning 'p14 new booking notify: %', sqlerrm;
  end;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p14_notify_order_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  begin
    if (OLD.status::text in ('upcoming','checked_in','in_service')) is distinct from (NEW.status::text in ('upcoming','checked_in','in_service'))
       or NEW.barber_id is distinct from OLD.barber_id then   -- خرج من القائمة النشطة، أو رجع لها (استرجاع متخطّى)، أو اتنقل
      perform p14_notify_queue(OLD.barber_id, OLD.day, OLD.period::text, NEW.id);
      if NEW.barber_id is distinct from OLD.barber_id then
        perform p14_notify_queue(NEW.barber_id, NEW.day, NEW.period::text, NEW.id);
      end if;
    end if;
  exception when others then raise warning 'p14 order notify: %', sqlerrm;
  end;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p14_notify_queue(p_barber uuid, p_day date, p_period text, p_except bigint DEFAULT NULL::bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_th numeric := p11_cfg_num('near_turn_threshold', 2);
begin
  if p_barber is null or p_day is null then return; end if;
  insert into customer_notifications(customer_id, appointment_id, kind, title, body)
  select a.customer_id, a.id, 'pos:' || x.n || ':' || (coalesce(h.cnt, 0) + 1), 'اتغيّر ترتيبك',
         case when x.n = 0 then 'أنت التالي' else 'ترتيبك دلوقتي: فاضل ' || x.n || ' قبلك' end
    from appointments a
    cross join lateral (select p11_ahead(a.id) as n) x
    left join lateral (select count(*) as cnt,
                              (array_agg(split_part(cn.kind, ':', 2) order by cn.id desc))[1] as last_n
                         from customer_notifications cn
                        where cn.appointment_id = a.id and cn.kind ~ '^(pos|booked|barber_changed):') h on true
   where a.barber_id = p_barber and a.day = p_day
     and a.status::text in ('upcoming','checked_in') and a.customer_id is not null
     and a.id is distinct from p_except
     and h.last_n is distinct from x.n::text
     and (x.n > v_th or exists (select 1 from customer_notifications nt
                                 where nt.appointment_id = a.id and nt.kind = 'near_turn' and nt.created_at < now()))
  on conflict do nothing;
end $function$
;

CREATE OR REPLACE FUNCTION public.p14_reassign_core(p_id bigint, p_barber uuid)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select public.p15_move(p_id, p_barber, null) $function$
;

CREATE OR REPLACE FUNCTION public.p15_appt_audit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ev text; rs text;
begin
  if NEW.status is not distinct from OLD.status then return NEW; end if;
  ev := case NEW.status::text
    when 'checked_in' then 'present'
    when 'in_service' then 'service_start'
    when 'done'       then 'service_done'
    when 'cancelled'  then 'cancel'
    when 'no_show'    then 'skip'
    when 'upcoming'   then 'return' end;
  rs := case when NEW.status::text = 'no_show' then NEW.skip_reason else nullif(current_setting('p15.reason', true), '') end;
  insert into ticket_events(appointment_id, ticket_code, barber_id, day, event, from_status, to_status, actor, actor_role, reason, detail)
  values (NEW.id, coalesce(NEW.ticket_code, '#' || NEW.ticket_no), NEW.barber_id, NEW.day, ev, OLD.status::text, NEW.status::text,
          auth.uid(), coalesce(p11_role(), case when auth.uid() is null then 'system' end), rs, '{}'::jsonb);
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p15_appt_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare o text := OLD.status::text; n text := NEW.status::text; ok boolean;
begin
  if n = o then return NEW; end if;
  if coalesce(current_setting('p31.carry', true), '') = '1' and o = 'checked_in' and n = 'upcoming' then return NEW; end if;
  ok := case o
    when 'upcoming'   then n in ('checked_in', 'cancelled', 'no_show')
    when 'checked_in' then n in ('in_service', 'done', 'cancelled', 'no_show')
    when 'in_service' then n in ('done', 'cancelled')
    when 'no_show'    then n = 'upcoming' and coalesce(current_setting('p15.return', true), '') = '1'
    else false end;
  if not ok then
    raise exception 'انتقال غير مسموح للتذكرة: % ← %', o, n using errcode = 'check_violation';
  end if;
  if n = 'checked_in' and NEW.present_at is null then NEW.present_at := now(); end if;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p15_can_touch(p_id bigint)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(is_mgr() or has_perm('manage_appts')
    or (has_perm('view_own_schedule') and exists (select 1 from appointments a where a.id = p_id and a.barber_id = auth.uid())), false)
$function$
;

CREATE OR REPLACE FUNCTION public.p15_complete_ticket(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare s text;
begin
  select status::text into s from appointments where id = p_id for update;
  if s is null or s in ('done', 'cancelled') then return; end if;
  if s = 'no_show' then raise exception 'التذكرة دي اتخطّت — رجّعها الأول'; end if;
  if s = 'upcoming' then update appointments set status = 'checked_in' where id = p_id; end if;
  update appointments set status = 'done', finished_at = coalesce(finished_at, now()) where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.p15_events_readonly()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin raise exception 'سجل التدقيق للقراءة فقط'; end $function$
;

CREATE OR REPLACE FUNCTION public.p15_log(p_appt bigint, p_event text, p_reason text DEFAULT NULL::text, p_detail jsonb DEFAULT '{}'::jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments;
begin
  select * into a from appointments where id = p_appt;
  insert into ticket_events(appointment_id, ticket_code, barber_id, day, event, actor, actor_role, reason, detail)
  values (p_appt, coalesce(a.ticket_code, '#' || a.ticket_no), a.barber_id, a.day, p_event, auth.uid(), p11_role(), p_reason, coalesce(p_detail, '{}'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.p15_move(p_id bigint, p_barber uuid, p_req bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  m appointments%rowtype; k1 text; k2 text; d1 text; d2 text; v_qn int; v_tn int; v_code text; v_old text; v_bn text; v_user uuid;
  v_cap int := coalesce((setting('max_queue_per_period','12'::jsonb) #>> '{}')::int, 12); v_cnt int;
begin
  if p_barber is null then raise exception 'اختار الحلاق'; end if;
  select * into m from appointments where id = p_id;
  if not found then raise exception 'الحجز غير موجود'; end if;
  if m.barber_id = p_barber then return jsonb_build_object('ok', true, 'changed', false); end if;

  k1 := 'p14q:' || coalesce(m.barber_id::text,'-') || ':' || m.day::text || ':' || m.period;
  k2 := 'p14q:' || p_barber::text || ':' || m.day::text || ':' || m.period;
  d1 := 'p15d:' || coalesce(m.barber_id::text,'-') || ':' || m.day::text;
  d2 := 'p15d:' || p_barber::text || ':' || m.day::text;
  if k1 < k2 then perform pg_advisory_xact_lock(hashtextextended(k1,0)); perform pg_advisory_xact_lock(hashtextextended(k2,0));
  else perform pg_advisory_xact_lock(hashtextextended(k2,0)); perform pg_advisory_xact_lock(hashtextextended(k1,0)); end if;
  if d1 < d2 then perform pg_advisory_xact_lock(hashtextextended(d1,0)); perform pg_advisory_xact_lock(hashtextextended(d2,0));
  else perform pg_advisory_xact_lock(hashtextextended(d2,0)); perform pg_advisory_xact_lock(hashtextextended(d1,0)); end if;

  select * into m from appointments where id = p_id for update;
  if m.status::text not in ('upcoming', 'checked_in') then
    raise exception 'مينفعش تغيّر الحلاق بعد بدء الخدمة أو بعد انتهاء الحجز'; end if;
  if m.barber_id = p_barber then return jsonb_build_object('ok', true, 'changed', false); end if;
  if not exists (select 1 from available_barbers(m.day, m.period) ab where ab.id = p_barber) then
    raise exception 'الحلاق مش متاح في الفترة دي'; end if;

  select count(*) filter (where a.status::text <> 'cancelled') into v_cnt
    from appointments a where a.barber_id = p_barber and a.day = m.day and a.period = m.period;
  if v_cnt >= v_cap then raise exception 'قائمة الحلاق ده مكتملة'; end if;
  select coalesce(max(a.ticket_no),0) + 1 into v_tn from appointments a where a.barber_id = p_barber and a.day = m.day and a.period = m.period;
  select coalesce(max(a.queue_no),0) + 1 into v_qn from appointments a where a.barber_id = p_barber and a.day = m.day;
  v_code := barber_letter(p_barber) || '-' || lpad(v_qn::text, 3, '0');
  v_old := coalesce(m.ticket_code, '#' || m.ticket_no);

  update appointments set barber_id = p_barber, ticket_no = v_tn, queue_no = v_qn, ticket_code = v_code, sort_at = clock_timestamp(),
         called_at = null, eta = null,
         orig_ticket_code = coalesce(orig_ticket_code, v_old), orig_barber_id = coalesce(orig_barber_id, m.barber_id),
         transfer_count = transfer_count + 1
   where id = p_id;
  perform p15_log(p_id, 'transfer', null, jsonb_build_object('from_barber', m.barber_id, 'to_barber', p_barber, 'old_code', v_old, 'new_code', v_code, 'request_id', p_req));

  select full_name into v_bn from profiles where id = p_barber;
  begin
    insert into customer_notifications(customer_id, appointment_id, kind, title, body)
    values (m.customer_id, m.id, 'barber_changed:' || (m.transfer_count + 1)::text, 'اتغيّر الحلاق',
            'دورك دلوقتي عند ' || coalesce(v_bn,'—') || ' — رقم ' || v_code)
    on conflict do nothing;
    select user_id into v_user from customers where id = m.customer_id;
    if v_user is not null then
      perform push_send(array[v_user], 'اتغيّر الحلاق', 'دورك دلوقتي عند ' || coalesce(v_bn,'—') || ' — رقم ' || v_code, 'queue', 'mv-' || m.id, false);
    end if;
  exception when others then raise warning 'p15 move notify: %', sqlerrm;
  end;
  return jsonb_build_object('ok', true, 'changed', true, 'barber', v_bn, 'no', v_tn, 'code', v_code, 'old_code', v_old);
end $function$
;

CREATE OR REPLACE FUNCTION public.p16_cash_ops()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select case when p.role::text in ('owner','manager') then true
                               when p.perms ? 'cash_ops' then coalesce((p.perms->>'cash_ops')::boolean, false)
                               else coalesce((perm_defaults(p.role)->>'cash_ops')::boolean, false) end
                     from profiles p where p.id = auth.uid()), false) $function$
;

CREATE OR REPLACE FUNCTION public.p16_today()
 RETURNS date
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$ select biz_today() $function$
;

CREATE OR REPLACE FUNCTION public.p17_can_approve_redeem()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(is_mgr(), false) or coalesce(can_use_pos(), false) or coalesce(has_perm('manage_appts'), false) $function$
;

CREATE OR REPLACE FUNCTION public.p17_core_redeem(p_customer bigint, p_reward text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_uid uuid; v_code text; o1 text; o2 text;
begin
  select user_id into v_uid from customers where id = p_customer;
  if v_uid is null then raise exception 'العميل ده مش عنده حساب في التطبيق'; end if;
  o1 := current_setting('request.jwt.claim.sub', true); o2 := current_setting('request.jwt.claims', true);
  perform set_config('request.jwt.claim.sub', v_uid::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_uid, 'role', 'authenticated')::text, true);
  execute format('select public.redeem_reward(%L)', p_reward) into v_code;
  perform set_config('request.jwt.claim.sub', coalesce(o1, ''), true);
  perform set_config('request.jwt.claims', coalesce(o2, ''), true);
  return v_code;
end $function$
;

CREATE OR REPLACE FUNCTION public.p17_urgent_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if coalesce(current_setting('p17.urgent', true), '') = '1' or is_mgr() then return new; end if;
  if tg_op = 'INSERT' then
    if new.is_urgent or new.urgent_state is not null then raise exception 'المستعجل للإدارة بس'; end if;
  elsif new.is_urgent is distinct from old.is_urgent or new.urgent_state is distinct from old.urgent_state then
    raise exception 'المستعجل للإدارة بس';
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.p17_urgent_place(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; v_first timestamptz; v_lastu timestamptz; v_new timestamptz;
begin
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  perform set_config('p17.urgent', '1', true);
  select min(x.sort_at) filter (where not x.is_urgent), max(x.sort_at) filter (where x.is_urgent)
    into v_first, v_lastu
    from appointments x
   where x.barber_id is not distinct from a.barber_id and x.day = a.day
     and x.id <> a.id and x.status::text in ('upcoming', 'checked_in');
  v_new := case when v_lastu is not null then v_lastu + interval '1 millisecond'
                when v_first is not null then v_first - interval '1 second'
                else a.sort_at end;
  update appointments set is_urgent = true, urgent_state = 'approved', urgent_by = auth.uid(), urgent_at = coalesce(urgent_at, now()), sort_at = least(v_new, a.sort_at)
   where id = p_id;
  perform p15_log(p_id, 'urgent_approved', null, '{}'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.p18_apply_method(p_staff uuid, p_method text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare w numeric := 0; h numeric := 12; g int := 10; has_mode boolean; v_mode text; want_wage boolean;
begin
  if p_method not in ('flat','att','adj','none') then raise exception 'طريقة غير معروفة'; end if;
  has_mode := exists (select 1 from information_schema.columns where table_schema='public' and table_name='staff_pay_profile' and column_name='pay_mode');
  select coalesce(daily_wage,0), coalesce(standard_hours,12) into w, h from staff_pay_profile where staff_id = p_staff;
  if has_mode then
    execute format('select pay_mode, coalesce(late_grace_min,10) from staff_pay_profile where staff_id = %L', p_staff) into v_mode, g;
  end if;
  w := coalesce(w, 0); h := coalesce(h, 12); g := coalesce(g, 10);
  if g >= 600 then g := 10; end if;   -- السماح الكبير بتاع "خصم الدقيقة" مش بيتورّث للطرق التانية

  want_wage := p_method = 'flat' and w > 0 and p18_cfg('late_wage_on_checkin', 'true') = 'true';
  if p_method in ('att','adj') and w <= 0 then raise exception 'حدد الأجر اليومي للموظف الأول من ملفه'; end if;

  -- وقف أجر اليوم بالحضور لو مش مطلوب (مع الاحتفاظ بإعداداته)
  if has_mode and v_mode = 'daily_attendance' and p_method <> 'att' and not want_wage then
    execute format('select set_daily_pay(%L,%L,%L,%L,%L)', p_staff, w, h, g, false);
  end if;
  -- وقف التعديل بالساعات لو شغال
  if p_method <> 'adj' then
    update staff_pay_profile set adjust_by_attendance = false where staff_id = p_staff and adjust_by_attendance;
  end if;

  if p_method = 'att' then
    execute format('select set_daily_pay(%L,%L,%L,%L,%L)', p_staff, w, h, g, true);
  elsif want_wage then
    execute format('select set_daily_pay(%L,%L,%L,%L,%L)', p_staff, w, h, 600, true);   -- يومية عند الحضور من غير خصم ساعات
  elsif p_method = 'adj' then
    if has_mode then
      execute format('update staff_pay_profile set adjust_by_attendance = true, pay_mode = %L where staff_id = %L', 'monthly', p_staff);
    else
      update staff_pay_profile set adjust_by_attendance = true where staff_id = p_staff;
    end if;
  end if;

  insert into late_rule(staff_id, method, updated_at) values (p_staff, p_method, now())
    on conflict (staff_id) do update set method = excluded.method, updated_at = now();
end $function$
;

CREATE OR REPLACE FUNCTION public.p18_cfg(p_key text, p_def text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v text;
begin
  select trim(both '"' from value::text) into v from app_settings where key = p_key limit 1;
  return coalesce(nullif(v, ''), p_def);
exception when others then return p_def;
end $function$
;

CREATE OR REPLACE FUNCTION public.p18_kind_ok(k text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select pg_get_constraintdef(c.oid) ilike '%''' || k || '''%'
                   from pg_constraint c where c.conname = 'staff_transactions_kind_check' limit 1), true) $function$
;

CREATE OR REPLACE FUNCTION public.p18_late_deduct()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_mark text; v_late int; v_grace numeric; v_rate numeric; v_amt numeric; v_on boolean; v_role text; v_id bigint;
begin
  if tg_op = 'DELETE' then
    begin delete from staff_transactions where kind = 'deduction' and note like '%[late#' || old.id::text || ']%';
    exception when others then null; end;
    return old;
  end if;
  begin
    v_mark := '[late#' || new.id::text || ']';
    v_late := coalesce(new.late_min, 0);
    v_grace := p18_cfg('late_grace_min', '15')::numeric;
    v_rate := p18_cfg('late_rate_per_min', '1')::numeric;
    v_on := p18_cfg('late_deduct_enabled', 'true') = 'true';
    select role into v_role from profiles where id = new.staff_id;

    if not v_on or v_role is null or v_role in ('owner','manager') or p18_method(new.staff_id) <> 'flat' or v_late <= v_grace or not p18_kind_ok('deduction') then
      delete from staff_transactions where kind = 'deduction' and note like '%' || v_mark || '%';
      return new;
    end if;
    v_amt := v_late * v_rate;
    select id into v_id from staff_transactions where kind = 'deduction' and note like '%' || v_mark || '%' limit 1;
    if v_id is not null then
      update staff_transactions set amount = v_amt, note = 'خصم تأخير ' || v_late || ' دقيقة ' || v_mark where id = v_id;
    else
      insert into staff_transactions(staff_id, kind, amount, note, created_at)
      values (new.staff_id, 'deduction', v_amt, 'خصم تأخير ' || v_late || ' دقيقة ' || v_mark, coalesce(new.check_in, now()));
    end if;
  exception when others then
    raise warning 'late deduction skipped: %', sqlerrm;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.p18_method(p_staff uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select method from late_rule where staff_id = p_staff), p18_cfg('late_default_method', 'flat')) $function$
;

CREATE OR REPLACE FUNCTION public.p18_set_cfg(p_key text, p_val text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  update app_settings set value = p_val::text where key = p_key;
  if not found then
    execute format('insert into app_settings(key, value) values (%L, %L)', p_key, p_val);
  end if;
exception when others then
  update app_settings set value = to_jsonb(p_val) where key = p_key;
  if not found then execute format('insert into app_settings(key, value) values (%L, to_jsonb(%L::text))', p_key, p_val); end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.p19_pay_cutover()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_today date := (now() at time zone p11_tz())::date; v_start date;
begin
  if new.pay_mode = 'daily_attendance' and (tg_op = 'INSERT' or old.pay_mode is distinct from 'daily_attendance') then
    v_start := v_today;
    -- لو سجّل حضور النهارده قبل التحويل ومحدش نزّله يومية، النهارده يتحسب راتب عادي (يتسجل بكرة) فمتتحسبش مرتين
    if exists (select 1 from attendance a where a.staff_id = new.staff_id and (a.check_in at time zone p11_tz())::date = v_today)
       and not exists (select 1 from assistant_day_pay d where d.staff_id = new.staff_id and d.day = v_today) then
      v_start := v_today + 1;
    end if;
    if exists (select 1 from profiles p where p.id = new.staff_id and p.role::text = 'assistant') then /* p25_by_days */
      v_start := least(v_start, (select (p.created_at at time zone p11_tz())::date from profiles p where p.id = new.staff_id),
        coalesce((select min(to_date(substring(t.note from 'أجر يوم (\d{4}-\d{2}-\d{2})'), 'YYYY-MM-DD')) from staff_transactions t where t.staff_id = new.staff_id and t.kind::text = 'bonus' and t.note ~ '^أجر يوم \d{4}-\d{2}-\d{2}'), v_start));
    end if;
    new.att_from := coalesce(new.att_from, v_start);
    new.att_to := null;
  elsif tg_op = 'UPDATE' and old.pay_mode = 'daily_attendance' and new.pay_mode <> 'daily_attendance' and new.att_from is not null then
    new.att_to := greatest(v_today, new.att_from);
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.p19_present(p_barber uuid, p_day date)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_on boolean := coalesce(setting('booking_require_checkin', 'true'::jsonb) #>> '{}', 'true') <> 'false';
begin
  if not v_on then return true; end if;
  if p_day is distinct from biz_today() then return true; end if;
  return exists (select 1 from attendance a
                  where a.staff_id = p_barber and a.check_out is null and a.check_in > now() - interval '20 hours');
end $function$
;

CREATE OR REPLACE FUNCTION public.p20_audit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare j jsonb; o jsonb; n jsonb; ch text[]; v_name text; v_role text; v_sum text; v_id text; v_uid uuid;
begin
  begin
    v_uid := auth.uid();
    if tg_op = 'INSERT' then n := to_jsonb(new); j := n;
    elsif tg_op = 'DELETE' then o := to_jsonb(old); j := o;
    else
      o := to_jsonb(old); n := to_jsonb(new); j := n;
      select array_agg(e.key) into ch from jsonb_each(n) e
       where o -> e.key is distinct from e.value and e.key not in ('updated_at','edited_at','sort_at');
      if ch is null then return null; end if;
      select jsonb_object_agg(k, o -> k), jsonb_object_agg(k, n -> k) into o, n from unnest(ch) k;
    end if;
    v_id := coalesce(j ->> 'id', j ->> 'key', j ->> 'staff_id', j ->> 'day');
    select string_agg(k || '=' || left(j ->> k, 60), ' · ') into v_sum
      from unnest(array['no','name','full_name','note','label','kind','amount','total','price','status','reason','category','key','value','ticket_no','day','paid_amount']) k
     where j ? k and nullif(j ->> k, '') is not null;
    if v_uid is not null then select full_name, role::text into v_name, v_role from profiles where id = v_uid; end if;
    insert into audit_log(table_name, op, row_id, actor, actor_name, actor_role, summary, changed, old_data, new_data)
    values (tg_table_name, lower(tg_op), v_id, v_uid, coalesce(v_name, case when v_uid is null then 'النظام' else '؟' end), coalesce(v_role, case when v_uid is null then 'system' end), v_sum, ch, o, n);
  exception when others then
    raise warning 'audit skipped: %', sqlerrm;
  end;
  return null;
end $function$
;

CREATE OR REPLACE FUNCTION public.p20_audit_lock()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin raise exception 'الأرشيف للقراءة فقط'; end $function$
;

CREATE OR REPLACE FUNCTION public.p20_fmt_time(p timestamp with time zone)
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select to_char(p at time zone my_tz(), 'HH12:MI') || case when extract(hour from (p at time zone my_tz())) < 12 then ' ص' else ' م' end
$function$
;

CREATE OR REPLACE FUNCTION public.p20_guard_late(p_barber uuid, p_day date, p_period text, p_services bigint[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_b uuid := p_barber; lc jsonb;
begin
  -- مقفول افتراضيًا لحد ما شاشة الطلب تتنشر عند العميل: غيّره لـ true من الإعدادات (app_settings.late_request_enabled)
  if not coalesce((setting('late_request_enabled','false'::jsonb) #>> '{}')::boolean, false) then return; end if;
  if coalesce(current_setting('app.late_ok', true), '') = '1' then return; end if;
  if coalesce(p11_is_manager(), false) or coalesce(p11_perm('manage_appts'), false) then return; end if;
  if v_b is null then
    select ab.id into v_b from available_barbers(p_day, p_period) ab order by ab.waiting, ab.est_min, ab.id limit 1;
  end if;
  if v_b is null then return; end if;
  lc := late_check(v_b, p_day, p_period, p_services);
  if coalesce((lc->>'needs_approval')::boolean, false) then
    raise exception using errcode = 'P0020', message = 'محتاج موافقة المالك: ' || (lc->>'reason');
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.p20_shift_end(p_barber uuid, p_day date, p_period text)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); s record; v_sp time;
begin
  if p_period = 'night' then
    select spill_end into v_sp from barber_spill(p_day) where barber_id = p_barber;
    if v_sp is not null then return (p_day + v_sp) at time zone tz; end if;
  end if;
  select * into s from staff_shifts where staff_id = p_barber and weekday = extract(dow from p_day)::int;
  if not found or s.is_off then return null; end if;
  if s.end_time <= s.start_time then return ((p_day + 1) + s.end_time) at time zone tz; end if;
  return (p_day + s.end_time) at time zone tz;
end $function$
;

CREATE OR REPLACE FUNCTION public.p20_stmt_lock()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin raise exception 'الأرشيف للقراءة فقط'; end $function$
;

CREATE OR REPLACE FUNCTION public.p21_auto_checkout()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; tz text := my_tz(); d date; sh record; e_ts timestamp; v_end timestamptz; n int := 0;
  v_on boolean := coalesce(setting('auto_checkout_enabled', 'true'::jsonb) #>> '{}', 'true') <> 'false';
begin
  if not v_on then return 0; end if;
  for r in select a.id, a.staff_id, a.check_in, a.note from attendance a
            where a.check_out is null and a.check_in > now() - interval '7 days' and a.check_in < now() loop
    v_end := null;
    d := (r.check_in at time zone tz)::date;
    -- لو حضر بعد نص الليل وقبل نهاية شيفت ليلي بدأ إمبارح، ده شيفت إمبارح
    select * into sh from staff_shifts where staff_id = r.staff_id and weekday = extract(dow from d - 1)::int;
    if found and not sh.is_off and sh.start_time is not null and sh.end_time is not null and sh.end_time <= sh.start_time
       and (r.check_in at time zone tz) < d + sh.end_time then
      v_end := (d + sh.end_time) at time zone tz;
    else
      -- شيفت اليوم اللي سجّل فيه حضور
      select * into sh from staff_shifts where staff_id = r.staff_id and weekday = extract(dow from d)::int;
      if found and not sh.is_off and sh.start_time is not null and sh.end_time is not null then
        e_ts := case when sh.end_time <= sh.start_time then (d + 1) + sh.end_time else d + sh.end_time end;
        if (r.check_in at time zone tz) < e_ts then v_end := e_ts at time zone tz; end if;
      end if;
    end if;
    if v_end is not null and v_end <= now() and v_end > r.check_in then
      update attendance set check_out = v_end,
             note = case when coalesce(note, '') = '' then 'انصراف تلقائي (آخر الشيفت)' else note || ' · انصراف تلقائي (آخر الشيفت)' end
       where id = r.id and check_out is null;
      n := n + 1;
    end if;
  end loop;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.p23_queue_names(p_id bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case when coalesce((select value::text from app_settings where key = 'queue_show_names'), 'true') = 'false' then '[]'::jsonb
  else coalesce((
    select jsonb_agg(jsonb_build_object(
             'code', coalesce(a.ticket_code, '#' || a.ticket_no),
             'name', btrim(split_part(btrim(coalesce(c.name, 'عميل')), ' ', 1)
                     || coalesce(' ' || nullif(left(btrim(split_part(btrim(coalesce(c.name, '')), ' ', 2)), 1), '') || '.', '')),
             'status', a.status::text)
           order by a.sort_at, a.id)
    from appointments m
    join appointments a on a.id <> m.id and a.day = m.day
     and (a.sort_at, a.id) < (m.sort_at, m.id)
     and a.status::text in ('upcoming','checked_in','in_service')
     and (m.barber_id is null or a.barber_id is null or a.barber_id = m.barber_id)
    left join customers c on c.id = a.customer_id
    where m.id = p_id), '[]'::jsonb) end
$function$
;

CREATE OR REPLACE FUNCTION public.p24_dup_days(p_staff uuid, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select count(*)::int
    from generate_series((p_from at time zone my_tz())::date, (p_to at time zone my_tz())::date - 1, interval '1 day') g(d)
   where exists (select 1 from staff_transactions w where w.staff_id = p_staff and w.kind::text = 'bonus' and w.note = 'أجر يوم ' || to_char(g.d, 'YYYY-MM-DD'))
     and not exists (select 1 from staff_pay_profile pp where pp.staff_id = p_staff and pp.att_from is not null
                       and g.d::date >= pp.att_from and (pp.att_to is null or g.d::date < pp.att_to))
$function$
;

CREATE OR REPLACE FUNCTION public.p24b_in_day(ts timestamp with time zone, p_day date, tz text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case
    when exists (select 1 from business_days b where b.day = p_day)
      then ts >= p24b_start(p_day) and ts < coalesce((select b.closed_at from business_days b where b.day = p_day), 'infinity'::timestamptz)
    else (ts at time zone tz)::date = p_day
         and not exists (select 1 from business_days b where ts >= p24b_start(b.day) and ts < coalesce(b.closed_at, 'infinity'::timestamptz))
  end
$function$
;

CREATE OR REPLACE FUNCTION public.p24b_start(p_day date)
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select max(c.closed_at) from business_days c where c.closed_at is not null and c.day < p_day),
                  (select least(b.opened_at, (b.day::timestamp at time zone my_tz())) from business_days b where b.day = p_day))
$function$
;

CREATE OR REPLACE FUNCTION public.p28_svc_quote(p_points integer, p_price numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare rate numeric; minp int; need int; use_ int; disc numeric;
begin
  rate := coalesce(nullif((select value #>> '{}' from app_settings where key = 'points_egp_value'), '')::numeric, 0.2);
  if rate <= 0 then rate := 0.2; end if;
  minp := coalesce(nullif((select value #>> '{}' from app_settings where key = 'service_redeem_min_points'), '')::int, 100);
  need := ceil(p_price / rate);
  use_ := greatest(least(coalesce(p_points, 0), need), 0);
  disc := least(p_price, round(use_ * rate, 2));
  return jsonb_build_object('need', need, 'use', use_, 'discount', disc, 'pay', p_price - disc, 'min', minp, 'ok', use_ >= minp and disc > 0);
end $function$
;

CREATE OR REPLACE FUNCTION public.p29_svc_q(p_points integer, p_price numeric, p_cost integer)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select case when p_cost is not null and p_cost > 0
    then jsonb_build_object('ok', p_points >= p_cost, 'min', p_cost, 'use', p_cost, 'discount', p_price, 'pay', 0)
    else p28_svc_quote(p_points, p_price) end $function$
;

CREATE OR REPLACE FUNCTION public.p31_attendance_checkin()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  begin
    if NEW.check_out is null then
      insert into customer_notifications(customer_id, appointment_id, kind, title, body)
      select a.customer_id, a.id, 'carried_barber_in', 'الحلاق وصل', 'الحلاق وصل الصالون ودورك من أول الناس — تعالى دلوقتي.'
        from appointments a
       where a.barber_id = NEW.staff_id and a.day = biz_today() and a.carried_from is not null
         and a.status::text = 'upcoming' and a.customer_id is not null
      on conflict (appointment_id, kind) do nothing;
    end if;
  exception when others then raise warning 'p31 checkin notify: %', sqlerrm;
  end;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.p31_carry_over(p_day date)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record; v_n int := 0; v_tn int; v_qn int; v_code text;
begin
  if p_day is null then return 0; end if;
  perform set_config('p31.carry', '1', true);
  for r in
    select a.id, a.barber_id, a.day, a.customer_id, a.period::text per, a.ticket_code, a.carried_from,
           row_number() over (partition by a.barber_id order by a.sort_at, a.id) rn,
           count(*) over (partition by a.barber_id) cnt,
           (select min(x.sort_at) from appointments x where x.barber_id is not distinct from a.barber_id and x.day = p_day) vmin
      from appointments a
     where a.day < p_day and a.day >= p_day - 3
       and a.status::text in ('upcoming', 'checked_in')
     order by a.barber_id, a.sort_at, a.id
  loop
    select coalesce(max(x.ticket_no), 0) + 1 into v_tn from appointments x
     where x.barber_id is not distinct from r.barber_id and x.day = p_day and x.period = r.per;
    select coalesce(max(x.queue_no), 0) + 1 into v_qn from appointments x
     where x.barber_id is not distinct from r.barber_id and x.day = p_day;
    v_code := case when r.barber_id is null then r.ticket_code else barber_letter(r.barber_id) || '-' || lpad(v_qn::text, 3, '0') end;
    update appointments set
        day = p_day, status = 'upcoming', ticket_no = v_tn, queue_no = v_qn, ticket_code = v_code,
        orig_ticket_code = coalesce(orig_ticket_code, r.ticket_code),
        carried_from = coalesce(r.carried_from, r.day),
        sort_at = coalesce(r.vmin, now()) - ((r.cnt - r.rn + 1) * interval '1 second'),
        starts_at = (p_day + (select pr.s from period_range(r.per) pr)) at time zone my_tz(),
        called_at = null, eta = null, on_way_at = null, arrived_at = null, present_at = null
     where id = r.id;
    if r.customer_id is not null then
      insert into customer_notifications(customer_id, appointment_id, kind, title, body)
      values (r.customer_id, r.id, 'carried_over', 'اتنقل حجزك لليوم',
              'مقدرناش نلحقك اليوم اللي فات، فاتنقل حجزك لليوم وهتكون من أول الناس أول ما الحلاق يوصل.')
      on conflict (appointment_id, kind) do nothing;
    end if;
    v_n := v_n + 1;
  end loop;
  return v_n;
end $function$
;

CREATE OR REPLACE FUNCTION public.p31_day_has_activity(p_since timestamp with time zone)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from invoices where created_at >= p_since)
      or exists (select 1 from expenses where created_at >= p_since)
      or exists (select 1 from cash_moves where created_at >= p_since)
      or exists (select 1 from purchases where created_at >= p_since)
      or exists (select 1 from supplier_payments where created_at >= p_since)
      or exists (select 1 from salary_payments where created_at >= p_since)
      or exists (select 1 from staff_transactions where kind = 'advance' and created_at >= p_since)
      or exists (select 1 from cafe_sales where created_at >= p_since)
      or exists (select 1 from cafe_expenses where created_at >= p_since)
      or exists (select 1 from cafe_purchases where created_at >= p_since) $function$
;

CREATE OR REPLACE FUNCTION public.p32_refresh_closing(p_day date, p_reason text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare cl cash_closings; f jsonb; v_ec numeric; v_ecard numeric; v_ew numeric;
begin
  select * into cl from cash_closings where day = p_day;
  if cl.id is null then return false; end if;
  f := day_figures(p_day);
  v_ec := expected_cash_of(f, cl.opening); v_ecard := (f->>'card_sales')::numeric; v_ew := (f->>'wallet_sales')::numeric;
  if v_ec is not distinct from cl.expected_cash and v_ecard is not distinct from cl.expected_card and v_ew is not distinct from cl.expected_wallet then return false; end if;
  insert into deletion_log(table_name, row_id, row_data, extra, deleted_by)
    values ('cash_closings', cl.id::text, to_jsonb(cl), jsonb_build_object('reason', p_reason), auth.uid());
  update cash_closings set expected_cash = v_ec, diff_cash = counted_cash - v_ec,
         expected_card = v_ecard, diff_card = counted_card - v_ecard,
         expected_wallet = v_ew, diff_wallet = counted_wallet - v_ew, breakdown = f
   where id = cl.id;
  return true;
end $function$
;

CREATE OR REPLACE FUNCTION public.p33_perm_keys()
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select array['use_pos','cash_ops','use_cafe','view_stock','restock','view_invoices','manage_appts','view_customers','view_customer_phone',
               'view_reports','use_attendance','view_own_schedule','view_own_sales','view_own_commission','view_own_finance','view_own_reviews',
               'manage_announcements','view_own_target','approve_discount'] $function$
;

CREATE OR REPLACE FUNCTION public.p34_my_shift(OUT v_from timestamp with time zone, OUT v_to timestamp with time zone, OUT v_open boolean)
 RETURNS record
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  select a.check_in, coalesce(a.check_out, now()), a.check_out is null into v_from, v_to, v_open
    from attendance a where a.staff_id = auth.uid() and a.check_in > now() - interval '36 hours' order by a.check_in desc limit 1;
  if v_from is null then v_from := 'infinity'; v_to := '-infinity'; v_open := false; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.p_challenge_can(p_appt bigint)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select exists (select 1 from appointments a where a.id = p_appt and a.status::text in ('checked_in','in_service')
     and ((exists (select 1 from profiles p where p.id = auth.uid() and p.role::text = 'barber') and a.barber_id = auth.uid())
          or coalesce(is_mgr(), false) or coalesce(can_use_pos(), false)))
$function$
;

CREATE OR REPLACE FUNCTION public.p_challenge_level(p_pts integer)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select jsonb_build_object(
    'name', (select name from challenge_levels where min_points <= p_pts order by min_points desc, sort desc limit 1),
    'next_name', (select name from challenge_levels where min_points > p_pts order by min_points limit 1),
    'next_at', (select min_points from challenge_levels where min_points > p_pts order by min_points limit 1))
$function$
;

CREATE OR REPLACE FUNCTION public.p_dep_chk()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  if new.guardian_id is not null then
    if new.guardian_id = new.id then raise exception 'مينفعش يتبع نفسه'; end if;
    if exists (select 1 from customers g where g.id = new.guardian_id and g.guardian_id is not null) then raise exception 'مينفعش تابع لتابع'; end if;
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.p_gift_code()
 RETURNS text
 LANGUAGE plpgsql
AS $function$
declare v_a text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'; v_c text := ''; i int;
begin
  for i in 1..10 loop v_c := v_c || substr(v_a, 1 + floor(random() * length(v_a))::int, 1); end loop;
  return v_c;
end $function$
;

CREATE OR REPLACE FUNCTION public.p_incentive_week(p_staff uuid, p_ws date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); v_today date := (now() at time zone v_tz)::date;
  v_pct numeric := coalesce(nullif((select value #>> '{}' from app_settings where key = 'incentive_pct'), '')::numeric, 5);
  v_wk int := coalesce(nullif((select value #>> '{}' from app_settings where key = 'incentive_weeks'), '')::int, 4);
  v_created date; v_inc numeric; v_hist jsonb := '[]'::jsonb; w date; k int; wi numeric; ab boolean; v_sum numeric := 0; v_n int := 0;
  v_avg numeric; v_incr numeric := 0; v_base numeric := 0; v_rate int; v_factor numeric; v_cancel boolean; v_final numeric; v_status text; v_done staff_incentive_weeks;
begin
  select (created_at at time zone v_tz)::date into v_created from profiles where id = p_staff;
  v_inc := p_week_income(p_staff, p_ws);
  for k in 1 .. v_wk loop
    w := p_ws - 7 * k;
    if w + 6 < v_created then continue; end if;
    wi := p_week_income(p_staff, w); ab := p_week_absent(p_staff, w);
    v_hist := v_hist || jsonb_build_array(jsonb_build_object('week', w, 'income', wi, 'excluded', ab));
    if not ab then v_sum := v_sum + wi; v_n := v_n + 1; end if;
  end loop;
  v_avg := case when v_n > 0 then round(v_sum / v_n, 2) end;
  if v_avg is not null then v_incr := round(greatest(v_inc - v_avg, 0), 2); v_base := round(v_incr * v_pct / 100, 2); end if;
  select total into v_rate from staff_weekly_ratings where staff_id = p_staff and week_start = p_ws;
  v_factor := case when v_rate is null then null when v_rate >= 90 then 1 when v_rate >= 80 then 0.75 when v_rate >= 70 then 0.5 else 0 end;
  v_cancel := exists (select 1 from staff_violations v where v.staff_id = p_staff and v.decision = 'cancel_incentive' and v.status = 'decided' and v.occurred_on between p_ws and p_ws + 6);
  select * into v_done from staff_incentive_weeks where staff_id = p_staff and week_start = p_ws;
  v_status := case when v_done.staff_id is not null then 'approved'
                   when p_ws + 6 >= v_today then 'running'
                   when v_avg is null then 'no_baseline'
                   when v_cancel then 'cancelled'
                   when v_incr <= 0 then 'no_increase'
                   when v_factor is null then 'pending_rating'
                   else 'ready' end;
  v_final := case v_status when 'approved' then v_done.final_incentive when 'ready' then round(v_base * v_factor, 2) else 0 end;
  return jsonb_build_object('staff_id', p_staff, 'week_start', p_ws, 'week_end', p_ws + 6, 'status', v_status,
    'income', v_inc, 'avg_income', v_avg, 'weeks_used', v_n, 'history', v_hist, 'increase', v_incr, 'pct', v_pct, 'base_incentive', v_base,
    'rating', v_rate, 'rating_factor', v_factor, 'cancelled', v_cancel, 'final_incentive', v_final,
    'projected', case when v_status in ('running', 'pending_rating') then round(v_base * coalesce(v_factor, 1), 2) end);
end $function$
;

CREATE OR REPLACE FUNCTION public.p_look_json(p_customer bigint)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select jsonb_build_object('last_cut', l.last_cut, 'clipper', l.clipper, 'grade', l.grade, 'beard_style', l.beard_style, 'notes', l.notes, 'wish_style', l.wish_style, 'updated_at', l.updated_at)
                   from customer_looks l where l.customer_id = p_customer), '{}'::jsonb) $function$
;

CREATE OR REPLACE FUNCTION public.p_look_upsert(p_customer bigint, p_last_cut text, p_clipper text, p_grade text, p_beard text, p_notes text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare f text[] := array[left(btrim(coalesce(p_last_cut,'')),200), left(btrim(coalesce(p_clipper,'')),100), left(btrim(coalesce(p_grade,'')),100), left(btrim(coalesce(p_beard,'')),200), left(btrim(coalesce(p_notes,'')),600)];
begin
  insert into customer_looks(customer_id, last_cut, clipper, grade, beard_style, notes, updated_by, updated_at)
  values (p_customer, nullif(f[1],''), nullif(f[2],''), nullif(f[3],''), nullif(f[4],''), nullif(f[5],''), auth.uid(), now())
  on conflict (customer_id) do update set last_cut = excluded.last_cut, clipper = excluded.clipper, grade = excluded.grade,
    beard_style = excluded.beard_style, notes = excluded.notes, updated_by = excluded.updated_by, updated_at = now();
end $function$
;

CREATE OR REPLACE FUNCTION public.p_mb_lock()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin raise exception 'دفتر الرصيد مابيتعدّلش ولا بيتمسح. التصحيح بحركة عكسية'; end $function$
;

CREATE OR REPLACE FUNCTION public.p_mb_move(p_acct bigint, p_kind text, p_bucket text, p_amount numeric, p_invoice bigint, p_week integer, p_method text, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a member_accounts;
begin
  select * into a from member_accounts where id = p_acct for update;
  if p_bucket = 'paid' then a.paid_bal := a.paid_bal + p_amount; else a.bonus_bal := a.bonus_bal + p_amount; end if;
  if a.paid_bal < 0 or a.bonus_bal < 0 then raise exception 'الرصيد مايكفيش للحركة دي'; end if;
  update member_accounts set paid_bal = a.paid_bal, bonus_bal = a.bonus_bal where id = p_acct;
  insert into member_ledger(account_id, customer_id, kind, bucket, amount, paid_after, bonus_after, invoice_id, week_no, method, note, created_by)
    values (p_acct, a.customer_id, p_kind, p_bucket, round(p_amount,2), a.paid_bal, a.bonus_bal, p_invoice, p_week, p_method, p_note, auth.uid());
end $function$
;

CREATE OR REPLACE FUNCTION public.p_mb_settle(p_acct bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a member_accounts; v_today date := p_mb_today(); v_cur int; n int; v_s date; v_e date; v_vis int; v_pen numeric;
begin
  select * into a from member_accounts where id = p_acct for update;
  if not found or a.status in ('closed') then return; end if;
  if a.status in ('active','frozen') and v_today > a.expires_on then
    if a.bonus_bal > 0 then perform p_mb_move(a.id, 'expire', 'bonus', -a.bonus_bal, null, null, null, 'انتهت صلاحية الاشتراك: الهدية اتصفّرت والرصيد الأساسي محفوظ'); end if;
    update member_accounts set status = 'expired' where id = a.id; return;
  end if;
  if a.status = 'expired' then return; end if;
  v_cur := ((v_today - a.started_on) / 7) + 1;
  for n in (a.weeks_settled + 1) .. least(v_cur - 1, a.weeks_settled + 60) loop
    v_s := a.started_on + 7 * (n - 1); v_e := v_s + 7;
    exit when v_e > v_today or v_s > a.expires_on;
    select * into a from member_accounts where id = p_acct;
    v_vis := p_mb_visits(a.customer_id, v_s, v_e); v_pen := 0;
    if a.status = 'active' and v_vis < a.weekly_visits and a.bonus_bal > 0 then
      v_pen := round(a.bonus_bal * a.penalty_pct / 100, 2);
      if v_pen > 0 then perform p_mb_move(a.id, 'weekly_penalty', 'bonus', -v_pen, null, n, null,
        'الأسبوع ' || n || ': زيارات ' || v_vis || ' من ' || a.weekly_visits || ' — خصم ' || a.penalty_pct || '% من الهدية'); end if;
    end if;
    insert into member_weeks(account_id, cycle, week_no, week_start, week_end, visits, required, penalty, note)
      values (a.id, a.cycle, n, v_s, v_e - 1, v_vis, a.weekly_visits, v_pen, case when a.status = 'frozen' then 'مجمّد: من غير خصم' end)
      on conflict do nothing;
    update member_accounts set weeks_settled = n where id = a.id;
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION public.p_mb_split(p_paid numeric, p_bonus numeric, p_total numeric, p_visit integer)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case when p_visit <= 1
    then jsonb_build_object('paid', least(p_paid, p_total), 'bonus', least(p_bonus, greatest(p_total - least(p_paid, p_total), 0)))
    else jsonb_build_object('bonus', least(p_bonus, p_total), 'paid', least(p_paid, greatest(p_total - least(p_bonus, p_total), 0))) end $function$
;

CREATE OR REPLACE FUNCTION public.p_mb_summary(p_acct bigint, p_full boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a member_accounts; v_today date := p_mb_today(); v_cur int; v_s date; v_e date; v_vis int; v_due boolean := false; v_pen numeric := 0;
begin
  perform p_mb_settle(p_acct);
  select * into a from member_accounts where id = p_acct;
  v_cur := ((v_today - a.started_on) / 7) + 1; v_s := a.started_on + 7 * (v_cur - 1); v_e := v_s + 7;
  v_vis := p_mb_visits(a.customer_id, v_s, v_e);
  if a.status = 'active' and v_vis < a.weekly_visits and a.bonus_bal > 0 and v_e - v_today <= 2 then
    v_due := true; v_pen := round(a.bonus_bal * a.penalty_pct / 100, 2); end if;
  return jsonb_build_object('account', a.id, 'status', a.status, 'plan', a.plan_name, 'paid', a.paid_bal, 'bonus', a.bonus_bal, 'total', a.paid_bal + a.bonus_bal,
    'required', a.weekly_visits, 'visits', v_vis, 'remaining', greatest(0, a.weekly_visits - v_vis), 'week_no', v_cur, 'week_start', v_s, 'week_end', v_e - 1,
    'penalty_pct', a.penalty_pct, 'started_on', a.started_on, 'expires_on', a.expires_on,
    'notice', case when v_due then jsonb_build_object('ends_on', v_e - 1, 'missing', a.weekly_visits - v_vis, 'penalty', v_pen) end,
    'ledger', case when p_full then coalesce((select jsonb_agg(jsonb_build_object('at', l.created_at, 'kind', l.kind, 'bucket', l.bucket, 'amount', l.amount, 'paid', l.paid_after, 'bonus', l.bonus_after, 'note', l.note) order by l.id desc)
        from (select * from member_ledger where account_id = a.id order by id desc limit 60) l), '[]'::jsonb) end);
end $function$
;

CREATE OR REPLACE FUNCTION public.p_mb_today()
 RETURNS date
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select (now() at time zone my_tz())::date $function$
;

CREATE OR REPLACE FUNCTION public.p_mb_visits(p_customer bigint, p_from date, p_to date)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select count(distinct (i.created_at at time zone my_tz())::date)::int from invoices i
   where i.customer_id = p_customer and i.settles_invoice is null and coalesce(i.total,0) > 0
     and (i.created_at at time zone my_tz())::date >= p_from and (i.created_at at time zone my_tz())::date < p_to
     and exists (select 1 from invoice_items x where x.invoice_id = i.id and x.item_type = 'service') $function$
;

CREATE OR REPLACE FUNCTION public.p_ref_cfg(k text, d numeric)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select nullif(value #>> '{}','')::numeric from app_settings where key = k and jsonb_typeof(value) = 'number'), d) $function$
;

CREATE OR REPLACE FUNCTION public.p_ref_code(p_customer bigint)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v text; i int := 0; chars text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
begin
  select referral_code into v from customers where id = p_customer;
  if v is not null then return v; end if;
  loop
    v := ''; for n in 1..6 loop v := v || substr(chars, 1 + floor(random()*length(chars))::int, 1); end loop;
    begin
      update customers set referral_code = v where id = p_customer and referral_code is null;
      select referral_code into v from customers where id = p_customer; return v;
    exception when unique_violation then i := i + 1; if i > 20 then raise; end if; end;
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION public.p_ref_find(p_key text, p_self bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare k text := btrim(coalesce(p_key,'')); d text := regexp_replace(k,'\D','','g'); v bigint;
begin
  if k = '' then return null; end if;
  if d ~ '^01[0-9]{9}$' then select id into v from customers where phone = d;
  else select id into v from customers where referral_code = upper(k); end if;
  if v is not null and v is not distinct from p_self then return null; end if;
  return v;
end $function$
;

CREATE OR REPLACE FUNCTION public.p_ref_on()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select (value #>> '{}') <> 'false' from app_settings where key = 'referral_enabled'), true) $function$
;

CREATE OR REPLACE FUNCTION public.p_sw_day()
 RETURNS date
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select (now() at time zone my_tz())::date $function$
;

CREATE OR REPLACE FUNCTION public.p_sw_pts(p_staff uuid)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(sum(pts),0)::int from staff_points_ledger where staff_id = p_staff $function$
;

CREATE OR REPLACE FUNCTION public.p_sw_task_ok(d staff_ch_defs, p_staff uuid, p_role text, p_day date)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select d.active
     and (case when d.staff_id is not null then d.staff_id = p_staff else (d.role = 'all' or d.role = p_role) end)
     and (d.days is null or cardinality(d.days) = 0 or extract(dow from p_day)::int = any(d.days)) $function$
;

CREATE OR REPLACE FUNCTION public.p_week_absent(p_staff uuid, p_ws date)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); v_today date := (now() at time zone v_tz)::date; d date; cr date; hit boolean := false;
begin
  select (created_at at time zone v_tz)::date into cr from profiles where id = p_staff;
  for d in select g::date from generate_series(p_ws::timestamp, (p_ws + 6)::timestamp, interval '1 day') g loop
    continue when d >= v_today or d < cr;
    continue when not exists (select 1 from business_days b where b.day = d);
    continue when not exists (select 1 from staff_shifts s where s.staff_id = p_staff and s.weekday = extract(dow from d)::int);
    continue when exists (select 1 from staff_shifts s where s.staff_id = p_staff and s.weekday = extract(dow from d)::int and s.is_off);
    continue when exists (select 1 from attendance a where a.staff_id = p_staff and (a.check_in at time zone v_tz)::date = d);
    continue when exists (select 1 from invoices i where i.barber_id = p_staff and (i.created_at at time zone v_tz)::date = d);
    continue when exists (select 1 from staff_leaves l where l.staff_id = p_staff and d between l.from_date and l.to_date);
    hit := true; exit;
  end loop;
  if not hit then
    hit := exists (select 1 from staff_violations v where v.staff_id = p_staff and v.kind in ('absence','absence_no_notice') and v.status = 'decided'
                     and coalesce(v.decision, 'none') <> 'none' and v.occurred_on between p_ws and p_ws + 6);
  end if;
  return hit;
end $function$
;

CREATE OR REPLACE FUNCTION public.p_week_income(p_staff uuid, p_ws date)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); r numeric;
begin
  select s.commission into r from staff_summary(p_staff, (p_ws::timestamp) at time zone v_tz, ((p_ws + 7)::timestamp) at time zone v_tz) s;
  return coalesce(r, 0);
end $function$
;

CREATE OR REPLACE FUNCTION public.p_week_start(d date)
 RETURNS date
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select d - ((extract(dow from d)::int - coalesce(nullif((select value #>> '{}' from app_settings where key = 'week_start_dow'), '')::int, 6) + 7) % 7) $function$
;

CREATE OR REPLACE FUNCTION public.pay_claim_for(p_appt bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c pay_claims;
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  select * into c from pay_claims where appointment_id = p_appt and status = 'pending'
    and not exists (select 1 from invoices i where i.appointment_id = p_appt) limit 1;
  if not found then return null; end if;
  return jsonb_build_object('id', c.id, 'ref', c.ref, 'amount', c.amount, 'at', c.created_at,
    'verdict', c.verdict, 'checks', c.checks, 'proof', c.proof_path, 'ocr', c.ocr);
end $function$
;

CREATE OR REPLACE FUNCTION public.pay_old_salary(p_staff uuid, p_amount numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare o jsonb; v_rem numeric; v_amt numeric; v_period date;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  perform 1 from profiles where id = p_staff for update;   -- يمنع الصرف مرتين لو الزرار اتداس مرتين
  if not found then raise exception 'الموظف مش موجود'; end if;
  o := staff_old_month(p_staff);
  if o is null then raise exception 'مفيش راتب قديم للموظف ده'; end if;
  v_rem := (o->>'rem')::numeric; v_period := (o->>'period')::date;
  if v_rem <= 0 then raise exception 'مفيش متبقي من الشهر القديم'; end if;
  v_amt := coalesce(p_amount, v_rem);
  if v_amt <= 0 or v_amt > v_rem then raise exception 'المبلغ لازم يكون أكبر من صفر ومايزيدش عن المتبقي (%)', v_rem; end if;
  insert into salary_payments(staff_id, period, amount, paid_from, note, paid_on)
  values (p_staff, v_period, v_amt, 'drawer', 'صرف الراتب القديم', biz_today());
  return jsonb_build_object('paid', v_amt, 'rem', v_rem - v_amt, 'period', v_period);
end $function$
;

CREATE OR REPLACE FUNCTION public.pay_proof_precheck(p_appt bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.pay_target_award(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a staff_target_awards%rowtype; v_tx bigint; v_extra numeric; v_base numeric;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select * into a from staff_target_awards where id = p_id for update;
  if not found then raise exception 'المكافأة غير موجودة'; end if;
  if a.status <> 'earned' then raise exception 'المكافأة دي اتصرفت أو اتلغت'; end if;
  if a.bonus_pct > 0 and p11_cfg_bool('target_commission_bonus', true) then
    if biz_today() <= a.period_end then
      raise exception 'زيادة العمولة بتتحسب على صافي الفترة كلها، استنى لحد ما تخلص (%)', a.period_end; end if;
    select coalesce(reward_amount,0) into v_base from staff_target_tiers where id = a.tier_id;
    v_extra := p13_pct_extra(a.staff_id, a.period_start, a.period_end, a.bonus_pct);
    a.amount := coalesce(v_base,0) + v_extra;
    update staff_target_awards set amount = a.amount where id = a.id;
  end if;
  if a.amount > 0 then
    insert into staff_transactions(staff_id, kind, amount, note)
    values (a.staff_id, 'bonus', a.amount, 'تحفيز تارجت: ' || coalesce(a.label, '') || case when a.bonus_pct>0 then ' (+'||a.bonus_pct||'% عمولة)' else '' end)
    returning id into v_tx;
  end if;
  update staff_target_awards set status = 'paid', paid_tx_id = v_tx, paid_by = auth.uid(), paid_at = now() where id = a.id;
  return jsonb_build_object('ok', true, 'amount', a.amount);
end $function$
;

CREATE OR REPLACE FUNCTION public.pending_claims()
 RETURNS TABLE(id bigint, customer_id bigint, customer_name text, phone text, created_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  return query select r.id, r.customer_id, c.name, c.phone, r.created_at
                 from claim_requests r join customers c on c.id = r.customer_id order by r.created_at;
end $function$
;

CREATE OR REPLACE FUNCTION public.pending_late_requests()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (coalesce(p11_is_manager(), false) or coalesce(p11_perm('approve_late_booking'), false)) then raise exception 'غير مصرح'; end if;
  update late_requests set status = 'expired', decided_at = now(), decision_note = 'انتهى وقت الطلب'
   where status = 'pending' and (day < biz_today() or est_end < now() - interval '30 minutes');
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', q.id, 'customer_id', q.customer_id, 'name', c.name, 'phone', c.phone, 'barber', pr.full_name, 'barber_id', q.barber_id,
      'day', q.day, 'period', q.period, 'est_start', q.est_start, 'est_start_txt', p20_fmt_time(q.est_start),
      'est_end_txt', p20_fmt_time(q.est_end), 'shift_end_txt', p20_fmt_time(q.shift_end), 'ahead', q.ahead,
      'reason', q.reason, 'note', q.customer_note, 'created_at', q.created_at,
      'services', coalesce((select string_agg(sv.name, '، ') from services sv where sv.id = any(q.services)), ''))
    order by q.created_at)
    from late_requests q join customers c on c.id = q.customer_id join profiles pr on pr.id = q.barber_id
   where q.status = 'pending'), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.pending_redeems()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not p17_can_approve_redeem() then raise exception 'غير مصرح'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'at', q.created_at,
            'customer', c.name, 'phone', c.phone, 'points', c.points,
            'reward', (select r.name from loyalty_rewards r where r.id::text = q.reward_id),
            'cost', (select r.cost from loyalty_rewards r where r.id::text = q.reward_id)) order by q.id), '[]'::jsonb)
          from redeem_requests q join customers c on c.id = q.customer_id where q.status = 'pending');
end $function$
;

CREATE OR REPLACE FUNCTION public.pending_transfers()
 RETURNS TABLE(id bigint, appointment_id bigint, old_code text, from_barber uuid, from_name text, to_barber uuid, to_name text, customer_name text, reason text, created_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select t.id, t.appointment_id, t.old_code, t.from_barber, pf.full_name, t.to_barber, pt.full_name, c.name, t.reason, t.created_at
    from ticket_transfers t
    join appointments a on a.id = t.appointment_id
    left join customers c on c.id = a.customer_id
    left join profiles pf on pf.id = t.from_barber
    left join profiles pt on pt.id = t.to_barber
   where t.status = 'pending' and (is_mgr() or has_perm('manage_appts') or auth.uid() in (t.from_barber, t.to_barber))
   order by t.created_at
$function$
;

CREATE OR REPLACE FUNCTION public.period_range(p text)
 RETURNS TABLE(s time without time zone, e time without time zone)
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select (case p when 'morning' then '06:00' when 'afternoon' then '12:00' when 'evening' then '17:00' else '00:00' end)::time,
         (case p when 'morning' then '12:00' when 'afternoon' then '17:00' when 'evening' then '23:59:59' else '06:00' end)::time $function$
;

CREATE OR REPLACE FUNCTION public.perm_defaults(r user_role)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select coalesce((select rp.perms from role_perms rp where rp.role = r), perm_defaults_builtin(r)) $function$
;

CREATE OR REPLACE FUNCTION public.perm_defaults_builtin(r user_role)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select case r
    when 'cashier' then '{"use_pos":true,"view_stock":true,"view_invoices":true,"manage_appts":true,"view_customers":true,"view_customer_phone":true,"use_attendance":true}'::jsonb
    when 'barber'  then '{"view_own_sales":true,"view_own_commission":true,"view_own_finance":true,"view_own_reviews":true,"view_own_schedule":true,"use_attendance":true}'::jsonb
    when 'assistant' then '{"use_attendance":true,"view_own_finance":true}'::jsonb
    else '{}'::jsonb end $function$
;

CREATE OR REPLACE FUNCTION public.phone_alias_customer(p_phone text)
 RETURNS bigint
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select customer_id from customer_phones where phone = p_phone
$function$
;

CREATE OR REPLACE FUNCTION public.policy_ack(p_version text DEFAULT 'v1'::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null then raise exception 'سجّل دخول'; end if;
  insert into staff_policy_ack(staff_id, version) values (auth.uid(), coalesce(p_version, 'v1')) on conflict do nothing;
end $function$
;

CREATE OR REPLACE FUNCTION public.pos_checkout(p_customer bigint, p_barber uuid, p_items jsonb, p_discount_pct numeric, p_discount_fixed numeric, p_method text, p_appointment bigint DEFAULT NULL::bigint, p_redemption bigint DEFAULT NULL::bigint, p_request bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_mat materials; v_msi bigint; it jsonb; v_inv bigint; v_sub numeric := 0; v_disc numeric; v_total numeric; v_name text; v_price numeric; v_qty int;
        v_rd loyalty_redemptions; v_rw loyalty_rewards; v_rdisc numeric := 0; v_c customers; v_mult numeric; v_pts int; v_every int; v_ass uuid; v_apct numeric;
        v_pct numeric := coalesce(p_discount_pct,0); v_fx numeric := coalesce(p_discount_fixed,0); v_eff numeric; r discount_requests; v_loy boolean := p11_cfg_bool('ff_loyalty',true); v_base numeric; v_bd numeric := 0; v_bid bigint; v_cd numeric := 0; v_cmp companies; v_cid bigint; v_elig numeric;
begin
  if not can_use_pos() then raise exception 'غير مصرح'; end if;
  if v_pct < 0 or v_pct > 100 or v_fx < 0 then raise exception 'قيمة خصم غير صحيحة'; end if;
  if v_pct > 0 and v_fx > 0 then raise exception 'اختار خصم نسبة أو مبلغ، مش الاتنين'; end if;
  if p_method not in ('cash','card','wallet') then raise exception 'طريقة دفع غير مدعومة'; end if;
  if p_method = 'card' and not p11_cfg_bool('pay_card_enabled',true) then raise exception 'الدفع بالكارت متوقف'; end if;
  if p_method = 'wallet' and not p11_cfg_bool('pay_wallet_enabled',true) then raise exception 'الدفع بالمحفظة متوقف'; end if;
  if p_redemption is not null and not v_loy then raise exception 'برنامج الولاء متوقف'; end if;
  if p_appointment is not null then
    if p_customer is null then select a.customer_id into p_customer from appointments a where a.id = p_appointment; end if;
    if p_barber is null then select a.barber_id into p_barber from appointments a where a.id = p_appointment; end if;
  end if;
  insert into invoices(customer_id,barber_id,appointment_id,subtotal,discount,total,payment_method) values (p_customer,p_barber,p_appointment,0,0,0,p_method) returning id into v_inv;
  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := coalesce((it->>'qty')::int,1); v_ass := null; v_apct := null;
    if v_qty < 1 then raise exception 'كمية غير صحيحة'; end if;
    if it->>'type' = 'material' then
      select * into v_mat from materials where id = (it->>'id')::bigint and active and optional;
      if v_mat.id is null then raise exception 'خامة اختيارية غير صالحة'; end if;
      select min(x.id) into v_msi from invoice_items x where x.invoice_id = v_inv and x.item_type = 'service' and x.item_id <> 0;
      if v_msi is null then raise exception 'الخامات الاختيارية بتتضاف مع خدمة بس'; end if;
      insert into material_movements(material_id, qty, reason, invoice_id, invoice_item_id, created_by) values (v_mat.id, -(v_mat.opt_qty * v_qty), 'service_option', v_inv, v_msi, auth.uid());
      update invoice_items set mat_cost = mat_cost + round(v_mat.cost * v_mat.opt_qty * v_qty, 2) where id = v_msi;
      continue;
    end if;
    if it->>'type' = 'service' then select name, price into v_name, v_price from services where id = (it->>'id')::bigint;
      if nullif(it->>'assistant','') is not null then
        if p_barber is null then raise exception 'اختار الحلاق الأول قبل ما تحدد مساعد'; end if;
        select pr.id, pr.commission_pct into v_ass, v_apct from profiles pr where pr.id = (it->>'assistant')::uuid and pr.role = 'assistant';
        if v_ass is null then raise exception 'المساعد غير صالح'; end if;
      end if;
    else
      update products set stock = stock - v_qty where id = (it->>'id')::bigint returning name, price into v_name, v_price;
      insert into stock_movements(product_id,qty,reason) values ((it->>'id')::bigint,-v_qty,'sale');
    end if;
    if v_name is null then raise exception 'عنصر غير موجود في الفاتورة'; end if;
    insert into invoice_items(invoice_id,item_type,item_id,name,qty,unit_price,assistant_id,assistant_pct) values (v_inv,it->>'type',(it->>'id')::bigint,v_name,v_qty,v_price,v_ass,v_apct);
    v_sub := v_sub + v_price * v_qty;
  end loop;

  -- الخامات الاختيارية التلقائية: مرة لكل فاتورة (لو فيها خدمة)
  if p11_cfg_bool('optional_materials_auto', true) then
    select min(x.id) into v_msi from invoice_items x where x.invoice_id = v_inv and x.item_type = 'service' and x.item_id <> 0;
    if v_msi is not null then
      for v_mat in select m.* from materials m where m.active and m.optional and m.opt_auto
          and not exists (select 1 from jsonb_array_elements(p_items) e where e->>'type' = 'material' and (e->>'id')::bigint = m.id) loop
        insert into material_movements(material_id, qty, reason, invoice_id, invoice_item_id, created_by) values (v_mat.id, -v_mat.opt_qty, 'service_option', v_inv, v_msi, auth.uid());
        update invoice_items set mat_cost = mat_cost + round(v_mat.cost * v_mat.opt_qty, 2) where id = v_msi;
      end loop;
    end if;
  end if;

  declare v_ur numeric; v_um numeric := greatest(p11_cfg_num('urgent_multiplier', 2), 1);
  begin
    if p_appointment is not null and v_um > 1 and exists (select 1 from appointments x where x.id = p_appointment and x.is_urgent and x.urgent_state = 'approved') then
      select coalesce(sum(unit_price * qty), 0) * (v_um - 1) into v_ur from invoice_items where invoice_id = v_inv and item_type = 'service';
      if v_ur > 0 then
        insert into invoice_items(invoice_id, item_type, item_id, name, qty, unit_price) values (v_inv, 'service', 0, 'رسوم مستعجل (×' || v_um || ')', 1, round(v_ur, 2));
        v_sub := v_sub + round(v_ur, 2);
      end if;
    end if;
  end;

  -- خدمة خارج المحل (مبلغ ثابت من الإعدادات)
  declare v_of numeric := greatest(p11_cfg_num('outside_fee', 0), 0);
  begin
    if coalesce(current_setting('app.pos_outside', true), '') = '1' and v_of > 0 then
      insert into invoice_items(invoice_id, item_type, item_id, name, qty, unit_price) values (v_inv, 'service', 0, 'خدمة خارج المحل', 1, round(v_of, 2));
      v_sub := v_sub + round(v_of, 2);
    end if;
  end;

  -- خصم الباقة (من الحجز، أو من اختيار الكاشير لعميل عابر)
  v_bid := coalesce(nullif(current_setting('app.pos_bundle', true), '')::bigint, (select ap.bundle_id from appointments ap where ap.id = p_appointment));
  if v_bid is not null then
    select greatest(sum(ii.unit_price) - bb.price - sum(case when bi.base is not null then ii.unit_price - bi.base else 0 end), 0) into v_bd
      from bundles bb
      cross join lateral bundle_eff(bb.id, (select coalesce(array_agg(x.item_id), '{}') from invoice_items x where x.invoice_id = v_inv and x.item_type = 'service')) bi
      join invoice_items ii on ii.invoice_id = v_inv and ii.item_type = 'service' and ii.item_id = bi.service_id
     where bb.id = v_bid and (bb.active or p_appointment is not null)
       and not exists (select 1 from bundle_eff(bb.id, (select coalesce(array_agg(x.item_id), '{}') from invoice_items x where x.invoice_id = v_inv and x.item_type = 'service')) b2 where not exists (select 1 from invoice_items i2 where i2.invoice_id = v_inv and i2.item_type = 'service' and i2.item_id = b2.service_id))
     group by bb.price;
    v_bd := coalesce(v_bd, 0);
    if v_bd > 0 and (v_pct > 0 or v_fx > 0) then raise exception 'الباقة مش بتتجمّع مع خصم تاني'; end if;
    if v_bd > 0 and p_redemption is not null and not p11_cfg_bool('disc_stack_coupon',true) then raise exception 'مينفعش باقة مع كوبون ولاء'; end if;
  end if;
  -- خصم الشركة (اتفاق معتمد: من غير موافقة مدير، بحد أقصى = نسبة الاتفاق، ويتجمّع مع خصم الباقة)
  v_cid := nullif(current_setting('app.pos_company', true), '')::bigint;
  if v_cid is not null then
    select * into v_cmp from companies where id = v_cid;
    if not found or not v_cmp.active then raise exception 'الشركة دي مش متاحة'; end if;
    if v_cmp.starts_on > (now() at time zone 'Africa/Cairo')::date or (v_cmp.ends_on is not null and v_cmp.ends_on < (now() at time zone 'Africa/Cairo')::date) then
      raise exception 'اتفاق الشركة منتهي أو لسه مبدأش'; end if;
    if v_pct > 0 or v_fx > 0 then raise exception 'خصم الشركة مش بيتجمّع مع خصم يدوي'; end if;
    if v_bd > 0 and not v_cmp.on_bundles then raise exception 'خصم الشركة مش متاح على الباقات'; end if;
    if p_redemption is not null and not p11_cfg_bool('disc_stack_coupon',true) then raise exception 'مينفعش خصم شركة مع كوبون ولاء'; end if;
    if v_cmp.monthly_limit is not null then
      if p_customer is null then raise exception 'لازم تختار العميل عشان حد الاستفادة الشهري'; end if;
      if (select count(*) from invoices x where x.company_id = v_cid and x.customer_id = p_customer
            and x.created_at >= (date_trunc('month', now() at time zone 'Africa/Cairo') at time zone 'Africa/Cairo')) >= v_cmp.monthly_limit then
        raise exception 'العميل وصل للحد الشهري للاستفادة من خصم الشركة'; end if;
    end if;
    select coalesce(sum(ii.unit_price * ii.qty), 0) into v_elig from invoice_items ii
     where ii.invoice_id = v_inv and ii.item_type = 'service' and ii.item_id <> 0
       and ii.item_id not in (select e.service_id from company_excluded_services e where e.company_id = v_cid);
    v_cd := round(greatest(v_elig - v_bd, 0) * v_cmp.discount_pct / 100, 2);
    if v_cmp.max_per_invoice is not null then v_cd := least(v_cd, v_cmp.max_per_invoice); end if;
    if v_cd <= 0 then raise exception 'مفيش في الفاتورة حاجة يطبّق عليها خصم الشركة'; end if;
  end if;
  -- قواعد الخصم (بعد معرفة الإجمالي)
  v_eff := case when v_sub > 0 then (v_sub * v_pct / 100 + v_fx) / v_sub * 100 else 0 end;
  if v_eff > 100 then raise exception 'الخصم أكبر من الفاتورة'; end if;
  if v_eff > p11_cfg_num('disc_global_max_pct',20) + 0.005 then raise exception 'الخصم فوق الحد الأقصى في النظام (% بالمية)', p11_cfg_num('disc_global_max_pct',20); end if;
  if v_eff > my_disc_limit() + 0.005 then
    select * into r from discount_requests where id = p_request for update;
    if not found or r.status <> 'approved' or r.requested_by <> auth.uid() or r.pct + 0.01 < v_eff or r.created_at < now() - interval '3 hours' then
      raise exception 'الخصم ده محتاج موافقة المدير';
    end if;
    update discount_requests set status = 'used' where id = r.id;
  end if;
  if v_eff > 0 and p_redemption is not null and not p11_cfg_bool('disc_stack_coupon',true) then raise exception 'مينفعش خصم مع كوبون ولاء'; end if;

  v_disc := v_sub * v_pct / 100 + v_fx;
  if p_redemption is not null then
    select * into v_rd from loyalty_redemptions where id = p_redemption and status = 'active' and customer_id = p_customer;
    if v_rd.id is null then raise exception 'الكوبون غير صالح'; end if;
    select * into v_rw from loyalty_rewards where id = v_rd.reward_id;
    v_rdisc := case v_rw.kind when 'amount' then v_rw.value when 'pct' then v_sub * v_rw.value / 100
      else coalesce((select ii.unit_price from invoice_items ii where ii.invoice_id = v_inv and ii.item_type = 'service' and ii.item_id = v_rw.service_id limit 1), 0) end;
    if v_rdisc <= 0 then raise exception 'الكوبون ده مش مناسب للفاتورة دي'; end if;
    update loyalty_redemptions set status = 'used', used_at = now(), invoice_id = v_inv where id = p_redemption;
  end if;
  v_disc := least(v_sub, v_disc + v_rdisc + v_bd + v_cd); v_total := v_sub - v_disc;
  update invoices set subtotal = v_sub, discount = v_disc, total = v_total, company_id = case when v_cd > 0 then v_cid end, company_discount = v_cd, company_approved_by = case when v_cd > 0 then auth.uid() end where id = v_inv;
  update invoice_items set assistant_cut = round(unit_price * qty * (case when v_sub > 0 then (case when p11_cfg_bool('disc_affects_commission',true) then (v_sub - v_disc) / v_sub else 1 end) else 0 end) * assistant_pct / 100, 2)
   where invoice_id = v_inv and assistant_id is not null;

  if p_customer is not null then
    select * into v_c from customers where id = p_customer;
    if v_loy then
      select t.mult into v_mult from loyalty_tier(v_c.lifetime_points) t;
      v_base := case when p11_cfg_bool('disc_affects_points',true) then v_total else greatest(v_sub - v_rdisc, 0) end;
      v_pts := floor(v_base / greatest((setting('points_per_currency','10'::jsonb))::text::numeric, 1) * v_mult)::int;
      if v_pts > 0 then perform add_points(p_customer, v_pts, 'purchase', v_inv, 'فاتورة'); end if;
    end if;
    update customers set visits = visits + 1 where id = p_customer;
    if v_loy then
      v_every := greatest((setting('visit_bonus_every','5'::jsonb))::text::int, 1);
      if (v_c.visits + 1) % v_every = 0 then
        perform add_points(p_customer, (setting('visit_bonus_points','100'::jsonb))::text::int, 'visit', v_inv, 'مكافأة ' || (v_c.visits + 1) || ' زيارة'); end if;
    end if;
  end if;
  if p_appointment is not null then perform p15_complete_ticket(p_appointment); end if;
  return v_inv;
end $function$
;

CREATE OR REPLACE FUNCTION public.pos_checkout_b(p_bundle bigint, p_cafe jsonb, p_customer bigint, p_barber uuid, p_items jsonb, p_discount_pct numeric, p_discount_fixed numeric, p_method text, p_appointment bigint DEFAULT NULL::bigint, p_redemption bigint DEFAULT NULL::bigint, p_request bigint DEFAULT NULL::bigint, p_outside boolean DEFAULT false, p_company bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r bigint;
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  if p_bundle is not null and not exists (select 1 from bundles where id = p_bundle and active) then raise exception 'الباقة مش متاحة'; end if;
  perform set_config('app.pos_bundle', coalesce(p_bundle::text, ''), true);
  perform set_config('app.pos_outside', case when coalesce(p_outside, false) then '1' else '' end, true);
  perform set_config('app.pos_company', coalesce(p_company::text, ''), true);
  if p_cafe is not null and jsonb_typeof(p_cafe) = 'array' and jsonb_array_length(p_cafe) > 0 then
    r := pos_checkout_cafe(p_customer, p_barber, p_items, p_discount_pct, p_discount_fixed, p_method, p_appointment, p_redemption, p_request, p_cafe);
  else
    r := pos_checkout(p_customer, p_barber, p_items, p_discount_pct, p_discount_fixed, p_method, p_appointment, p_redemption, p_request);
  end if;
  perform set_config('app.pos_bundle', '', true);
  perform set_config('app.pos_outside', '', true);
  perform set_config('app.pos_company', '', true);
  return r;
end $function$
;

CREATE OR REPLACE FUNCTION public.pos_checkout_cafe(p_customer bigint, p_barber uuid, p_items jsonb, p_discount_pct numeric, p_discount_fixed numeric, p_method text, p_appointment bigint, p_redemption bigint, p_request bigint, p_cafe jsonb)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_inv bigint;
begin
  v_inv := pos_checkout(p_customer, p_barber, p_items, p_discount_pct, p_discount_fixed, p_method, p_appointment, p_redemption, p_request);
  if p_cafe is not null and jsonb_typeof(p_cafe) = 'array' and jsonb_array_length(p_cafe) > 0 then
    perform cafe_sell(p_cafe, p_method, v_inv);
  end if;
  return v_inv;
end $function$
;

CREATE OR REPLACE FUNCTION public.pos_checkout_offline(p_request_id uuid, p_barber uuid, p_items jsonb, p_local_total numeric, p_sold_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_user uuid := auth.uid();
  v_response jsonb;
  v_total numeric;
begin
  if v_user is null or not can_use_pos() then raise exception 'غير مصرح'; end if;
  if p_request_id is null or p_local_total is null or p_local_total <= 0 then raise exception 'بيانات الفاتورة غير مكتملة'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'الفاتورة لازم تحتوي خدمة'; end if;
  if exists (select 1 from jsonb_array_elements(p_items) x where x->>'type' <> 'service' or coalesce((x->>'qty')::int,0) <> 1) then
    raise exception 'المزامنة الأوفلاين تدعم الخدمات فقط حاليًا';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || p_request_id::text, 0));
  select response into v_response from offline_checkout_receipts where request_id=p_request_id and created_by=v_user;
  if found then return v_response; end if;
  if exists (select 1 from offline_checkout_receipts where request_id=p_request_id) then raise exception 'معرّف الفاتورة مستخدم بحساب آخر'; end if;

  select coalesce(sum(s.price),0) into v_total
  from jsonb_array_elements(p_items) x
  join services s on s.id=(x->>'id')::bigint and s.active=true;
  if v_total <= 0 or round(v_total,2) <> round(p_local_total,2) then
    raise exception 'سعر الخدمة تغيّر أو لم تعد متاحة؛ راجع الفاتورة قبل المزامنة';
  end if;

  v_response := to_jsonb(pos_checkout(p_customer=>null,p_barber=>p_barber,p_items=>p_items,p_discount_pct=>0,p_discount_fixed=>0,p_method=>'cash'));
  insert into offline_checkout_receipts(request_id,created_by,response,sold_at) values(p_request_id,v_user,v_response,case when p_sold_at <= now() then p_sold_at end);
  return v_response;
end $function$
;

CREATE OR REPLACE FUNCTION public.pos_checkout_offline2(p_request_id uuid, p_barber uuid, p_items jsonb, p_local_total numeric, p_sold_at timestamp with time zone, p_method text, p_pay_channel text, p_pay_ref text, p_discount_pct numeric, p_discount_fixed numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_user uuid := auth.uid(); v_resp jsonb; v_id bigint; v_total numeric; v_note text;
  v_pct numeric := coalesce(p_discount_pct, 0); v_fx numeric := coalesce(p_discount_fixed, 0);
begin
  if v_user is null or not can_use_pos() then raise exception 'غير مصرح'; end if;
  if p_request_id is null or p_local_total is null or p_local_total <= 0 then raise exception 'بيانات الفاتورة غير مكتملة'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'الفاتورة لازم تحتوي خدمة أو منتج'; end if;
  if exists (select 1 from jsonb_array_elements(p_items) x
              where x->>'type' not in ('service', 'product') or coalesce((x->>'qty')::int, 0) < 1
                 or (x->>'type' = 'service' and (x->>'qty')::int <> 1) or (x->>'qty')::int > 99) then
    raise exception 'المزامنة الأوفلاين تدعم الخدمات والمنتجات فقط';
  end if;
  if p_method not in ('cash', 'card', 'wallet') then raise exception 'طريقة دفع غير مدعومة'; end if;
  if v_pct < 0 or v_pct > 100 or v_fx < 0 then raise exception 'خصم غير صحيح'; end if;
  if v_pct > 0 and v_fx > 0 then raise exception 'نسبة وخصم ثابت مع بعض مش مدعوم'; end if;
  if p_method = 'wallet' and (coalesce(p_pay_channel, '') not in ('vodafone_cash', 'instapay', 'other_wallet') or length(trim(coalesce(p_pay_ref, ''))) < 4) then
    raise exception 'الدفع بالمحفظة محتاج القناة ومرجع العملية';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || p_request_id::text, 0));
  select response into v_resp from offline_checkout_receipts where request_id = p_request_id and created_by = v_user;
  if found then return v_resp; end if;
  if exists (select 1 from offline_checkout_receipts where request_id = p_request_id) then raise exception 'معرّف الفاتورة مستخدم بحساب آخر'; end if;

  v_id := pos_checkout(p_customer => null, p_barber => p_barber, p_items => p_items, p_discount_pct => v_pct,
                       p_discount_fixed => v_fx, p_method => p_method)::bigint;
  select total into v_total from invoices where id = v_id;
  if v_total is null or round(v_total, 2) <> round(p_local_total, 2) then
    raise exception 'الإجمالي اتغيّر (السعر أو الخصم): الجهاز كان %، والسيستم حسب %. راجع الفاتورة', p_local_total, v_total;
  end if;
  if p_method = 'wallet' then
    begin
      perform invoice_set_payment(v_id, p_pay_channel, trim(p_pay_ref));
    exception when others then
      v_note := 'الفاتورة اتسجلت لكن قناة/مرجع المحفظة ماتسجلوش: ' || sqlerrm;
    end;
  end if;
  v_resp := jsonb_build_object('invoice', v_id, 'note', v_note);
  insert into offline_checkout_receipts(request_id, created_by, response, sold_at)
    values (p_request_id, v_user, v_resp, case when p_sold_at <= now() then p_sold_at end);
  return v_resp;
end $function$
;

CREATE OR REPLACE FUNCTION public.product_delete(p_id bigint)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare p products; v_used int;
begin
  if not is_mgr() then raise exception 'المسح للمالك أو المدير بس'; end if;
  select * into p from products where id = p_id and not archived for update;
  if not found then raise exception 'الصنف مش موجود'; end if;
  select (select count(*) from stock_movements where product_id = p_id) + (select count(*) from purchase_items where product_id = p_id) into v_used;
  insert into deletion_log(table_name, row_id, row_data, extra, deleted_by)
    values ('products', p_id::text, to_jsonb(p), jsonb_build_object('used', v_used, 'mode', case when v_used = 0 then 'deleted' else 'archived' end), auth.uid());
  if v_used = 0 then
    delete from products where id = p_id;
    return 'deleted';
  end if;
  update products set archived = true, active = false where id = p_id;
  -- لو الصنف مربوط بخامة استهلاك (patch_shared_stock) بتتوقف وتتشال من استهلاك الخدمات
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'materials' and column_name = 'product_id') then
    execute 'delete from service_materials where material_id in (select id from materials where product_id = $1)' using p_id;
    execute 'update materials set active = false, optional = false where product_id = $1' using p_id;
  end if;
  return 'archived';
end $function$
;

CREATE OR REPLACE FUNCTION public.public_board()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(jsonb_agg(x order by x->>'barber'), '[]'::jsonb) from (
    select jsonb_build_object(
      'barber', p.full_name,
      'current', (select jsonb_build_object('no', a.ticket_no, 'name', array_to_string((regexp_split_to_array(trim(c.name), '\s+'))[1:2], ' '))
                  from appointments a join customers c on c.id = a.customer_id
                  where a.barber_id = p.id and a.day = p16_today() and a.status = 'in_service' limit 1),
      'next', coalesce((select jsonb_agg(jsonb_build_object('no', t.ticket_no, 'name', t.n, 'called', t.called))
                  from (select a.ticket_no, array_to_string((regexp_split_to_array(trim(c.name), '\s+'))[1:2], ' ') n, a.called_at is not null called
                        from appointments a join customers c on c.id = a.customer_id
                        where a.barber_id = p.id and a.day = p16_today() and a.status in ('upcoming','checked_in')
                        order by a.sort_at, a.id limit 3) t), '[]'::jsonb),
      'waiting', (select count(*) from appointments a where a.barber_id = p.id and a.day = p16_today() and a.status in ('upcoming','checked_in'))
    ) x
    from profiles p
    where p.role = 'barber' and exists (select 1 from appointments a where a.barber_id = p.id and a.day = p16_today())
       or p.id in (select barber_id from barber_hours(p16_today()) where not is_off)
  ) s $function$
;

CREATE OR REPLACE FUNCTION public.public_book(p_name text, p_phone text, p_barber uuid, p_day date, p_period text, p_services bigint[])
 RETURNS TABLE(t_id bigint, t_no integer, t_day date, t_period text, t_barber text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare j jsonb;
begin
  j := p14_book_core(p_name, p_phone, p_barber, p_day, p_period, p_services, null);
  return query select (j->'ticket'->>'id')::bigint, (j->'ticket'->>'no')::int, (j->'ticket'->>'day')::date,
                      j->'ticket'->>'period', j->'ticket'->>'barber';
end $function$
;

CREATE OR REPLACE FUNCTION public.public_book_v2(p_name text, p_phone text, p_barber uuid, p_day date, p_period text, p_services bigint[] DEFAULT NULL::bigint[])
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select public.p14_book_core(p_name, p_phone, p_barber, p_day, p_period, p_services, null) $function$
;

CREATE OR REPLACE FUNCTION public.public_cancel(p_id bigint, p_phone text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  update appointments a set status = 'cancelled'
   where a.id = p_id and a.status = 'upcoming' and a.called_at is null
     and a.customer_id in (select c.id from customers c where c.phone = regexp_replace(coalesce(p_phone,''), '\D', '', 'g'));
  if not found then raise exception 'مينفعش تلغي الحجز ده'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.public_change_barber(p_id bigint, p_phone text, p_barber uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin raise exception 'نقل التذكرة لحلاق تاني بيحتاج موافقة: اطلب النقل من تطبيق العميل'; end $function$
;

CREATE OR REPLACE FUNCTION public.public_eta(p_id bigint, p_phone text, p_state text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_state not in ('on_way','arrived') then raise exception 'حالة غير صحيحة'; end if;
  update appointments a set eta = p_state, status = a.status
   where a.id = p_id and a.called_at is not null and a.status in ('upcoming','checked_in')
     and a.customer_id in (select c.id from customers c where c.phone = regexp_replace(coalesce(p_phone,''), '\D', '', 'g'));
  if not found then raise exception 'لسه ما اتنادش عليك'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.public_invoice(p_id bigint, p_phone text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object('no', i.no, 'subtotal', i.subtotal, 'discount', i.discount, 'total', i.total,
    'method', i.payment_method,
    'items', coalesce((select jsonb_agg(jsonb_build_object('name', it.name, 'qty', it.qty, 'price', it.unit_price)) from invoice_items it where it.invoice_id = i.id), '[]'::jsonb))
  from invoices i join appointments a on a.id = i.appointment_id
  where a.id = p_id and a.customer_id in (select c.id from customers c where c.phone = regexp_replace(coalesce(p_phone,''), '\D', '', 'g'))
  order by i.id desc limit 1 $function$
;

CREATE OR REPLACE FUNCTION public.public_queue_names(p_id bigint, p_phone text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ph text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if length(v_ph) = 0 or not exists (select 1 from appointments a join customers c on c.id = a.customer_id
        where a.id = p_id and regexp_replace(coalesce(c.phone, ''), '\D', '', 'g') = v_ph) then
    raise exception 'غير مصرح'; end if;
  return p23_queue_names(p_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.public_queue_status_v2(p_id bigint, p_phone text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare j jsonb; v_ph text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  perform run_no_show_sweep();
  if length(v_ph) = 0 or not exists (
       select 1 from appointments a join customers c on c.id = a.customer_id
        where a.id = p_id and regexp_replace(coalesce(c.phone, ''), '\D', '', 'g') = v_ph) then
    raise exception 'غير مصرح';
  end if;
  j := p11_queue_core(p_id);
  if j is null then return null; end if;
  return barber_arrival_json(p11_apply_display(j));
end $function$
;

CREATE OR REPLACE FUNCTION public.public_ticket(p_id bigint, p_phone text)
 RETURNS TABLE(id bigint, day date, period text, ticket_no integer, status appt_status, called boolean, eta text, finished boolean, barber_name text, current_no integer, ahead bigint, est_min bigint, total numeric, services text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.id, a.day, a.period, a.ticket_no, a.status, a.called_at is not null, a.eta, a.finished_at is not null, pr.full_name,
    (select x.ticket_no from appointments x where x.barber_id = a.barber_id and x.day = a.day and x.status = 'in_service' order by x.sort_at limit 1),
    (select count(*) from appointments x where x.barber_id = a.barber_id and x.day = a.day and (x.sort_at, x.id) < (a.sort_at, a.id) and x.status in ('upcoming','checked_in','in_service')),
    coalesce((select sum(sv.duration_min) from appointments x join appointment_services s2 on s2.appointment_id = x.id join services sv on sv.id = s2.service_id
      where x.barber_id = a.barber_id and x.day = a.day and (x.sort_at, x.id) < (a.sort_at, a.id) and x.status in ('upcoming','checked_in','in_service')), 0),
    coalesce((select sum(sv.price) from appointment_services s2 join services sv on sv.id = s2.service_id where s2.appointment_id = a.id), 0),
    coalesce((select string_agg(sv.name, ' + ') from appointment_services s2 join services sv on sv.id = s2.service_id where s2.appointment_id = a.id), '')
  from appointments a left join profiles pr on pr.id = a.barber_id
  where a.id = p_id and a.customer_id in (select c.id from customers c where c.phone = regexp_replace(coalesce(p_phone,''), '\D', '', 'g')) $function$
;

CREATE OR REPLACE FUNCTION public.purchase_edit(p_id bigint, p_supplier bigint, p_date date, p_items jsonb, p_paid numeric, p_paid_from text, p_note text, p_update_cost boolean DEFAULT false)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_new bigint;
begin
  if not is_owner() then raise exception 'تعديل الفاتورة للمالك بس'; end if;
  if not exists (select 1 from purchases where id = p_id) then raise exception 'فاتورة الشراء مش موجودة'; end if;
  perform void_purchase(p_id);
  v_new := record_purchase_v2(p_supplier, p_date, p_items, p_paid, p_paid_from, coalesce(nullif(btrim(coalesce(p_note, '')), ''), null), p_update_cost);
  return v_new;
end $function$
;

CREATE OR REPLACE FUNCTION public.push_barber_ids(p_barber uuid, p_already uuid[])
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(array_agg(id), '{}'::uuid[]) from profiles
  where id=p_barber and id is distinct from auth.uid() and not (id = any(coalesce(p_already,'{}'::uuid[])));
$function$
;

CREATE OR REPLACE FUNCTION public.push_period(p text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  select case p when 'morning' then 'الصبح' when 'afternoon' then 'العصر' when 'evening' then 'المساء' when 'night' then 'بعد منتصف الليل' else coalesce(p,'') end $function$
;

CREATE OR REPLACE FUNCTION public.push_send(p_users uuid[], p_title text, p_body text, p_tab text DEFAULT NULL::text, p_tag text DEFAULT NULL::text, p_urgent boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_url text; v_sec text;
begin
  if p_users is null or cardinality(p_users)=0 then return; end if;
  select value into v_url from push_config where key='fn_url';
  select value into v_sec from push_config where key='secret';
  if v_url is null or v_sec is null then return; end if;
  perform net.http_post(url:=v_url,
    headers:=jsonb_build_object('Content-Type','application/json','x-push-secret',v_sec),
    body:=jsonb_build_object('users',to_jsonb(p_users),'title',p_title,'body',p_body,'tab',p_tab,'tag',p_tag,'urgent',coalesce(p_urgent,false)));
exception when others then null;
end $function$
;

CREATE OR REPLACE FUNCTION public.push_staff_ids(p_roles text[], p_perm text DEFAULT NULL::text, p_exclude uuid DEFAULT NULL::uuid)
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(array_agg(id), '{}'::uuid[]) from profiles
  where id is distinct from p_exclude
    and (role::text in ('owner','manager') or role::text = any(p_roles) or (p_perm is not null and coalesce((perms->>p_perm)::boolean,false))); $function$
;

CREATE OR REPLACE FUNCTION public.push_test()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare n integer;
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  select count(*) into n from push_subscriptions where user_id=auth.uid();
  if n>0 then
    perform push_send(array[auth.uid()], 'تجربة الإشعارات 🔔', 'لو شفت الرسالة دي وسمعت الصوت يبقى كل حاجة شغالة ✓', null, 'test-'||extract(epoch from now())::bigint, true);
  end if;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.queue_names(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not exists (select 1 from appointments a join customers c on c.id = a.customer_id
                  where a.id = p_id and c.user_id = auth.uid()) then
    raise exception 'غير مصرح'; end if;
  return p23_queue_names(p_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.queue_status(p_id bigint)
 RETURNS TABLE(id bigint, day date, period text, ticket_no integer, ticket_code text, status appt_status, called boolean, eta text, finished boolean, barber_name text, current_no integer, ahead bigint, est_min bigint, total numeric, services text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.id, a.day, a.period, a.ticket_no, a.ticket_code, a.status, a.called_at is not null, a.eta, a.finished_at is not null, pr.full_name,
    (select x.ticket_no from appointments x where x.barber_id = a.barber_id and x.day = a.day and x.status = 'in_service' order by x.sort_at limit 1),
    (select count(*) from appointments x where x.barber_id = a.barber_id and x.day = a.day and (x.sort_at, x.id) < (a.sort_at, a.id) and x.status in ('upcoming','checked_in','in_service')),
    coalesce((select sum(sv.duration_min) from appointments x join appointment_services s2 on s2.appointment_id = x.id join services sv on sv.id = s2.service_id
      where x.barber_id = a.barber_id and x.day = a.day and (x.sort_at, x.id) < (a.sort_at, a.id) and x.status in ('upcoming','checked_in','in_service')), 0),
    coalesce((select sum(sv.price) from appointment_services s2 join services sv on sv.id = s2.service_id where s2.appointment_id = a.id), 0),
    coalesce((select string_agg(sv.name, ' + ') from appointment_services s2 join services sv on sv.id = s2.service_id where s2.appointment_id = a.id), '')
  from appointments a left join profiles pr on pr.id = a.barber_id
  where a.id = p_id and a.customer_id in (select c.id from customers c where c.user_id = auth.uid()) $function$
;

CREATE OR REPLACE FUNCTION public.queue_status_v2(p_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare j jsonb; v_ok boolean;
begin
  perform run_no_show_sweep();                 -- شبكة أمان لو pg_cron مش شغال
  select (p11_is_staff() or exists (select 1 from appointments a join customers c on c.id = a.customer_id
                                     where a.id = p_id and c.user_id = auth.uid())) into v_ok;
  if not coalesce(v_ok, false) then raise exception 'غير مصرح'; end if;
  j := p11_queue_core(p_id);
  if j is null then return null; end if;
  if not p11_is_staff() then j := p11_apply_display(j); end if;
  return barber_arrival_json(j);
end $function$
;

CREATE OR REPLACE FUNCTION public.range_figures(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare f jsonb := range_figures_salon(p_from, p_to); v_tz text := my_tz(); cc numeric; cd numeric; cw numeric; ce numeric; cp numeric;
begin
  with w as (select b.day, p24b_start(b.day) s, coalesce(b.closed_at, 'infinity'::timestamptz) e from business_days b),
  cs as (select s.total, s.payment_method,
           coalesce((select w.day from w where s.created_at >= w.s and s.created_at < w.e order by w.day desc limit 1), (s.created_at at time zone v_tz)::date) d
         from cafe_sales s where s.status = 'paid')
  select coalesce(sum(total) filter (where payment_method = 'cash'),0), coalesce(sum(total) filter (where payment_method = 'card'),0),
         coalesce(sum(total) filter (where payment_method = 'wallet'),0)
    into cc, cd, cw from cs where d between p_from and p_to;
  select coalesce(sum(amount),0) into ce from cafe_expenses e where e.spent_on between p_from and p_to and e.paid_from = 'drawer' and e.purchase_id is null;
  select coalesce(sum(total),0) into cp from cafe_purchases p where p.bought_on between p_from and p_to and p.paid_from = 'drawer';
  return f || jsonb_build_object(
    'cash_sales',   (f->>'cash_sales')::numeric + cc, 'card_sales', (f->>'card_sales')::numeric + cd, 'wallet_sales', (f->>'wallet_sales')::numeric + cw,
    'exp_cash',     (f->>'exp_cash')::numeric + ce,   'pur_cash',   (f->>'pur_cash')::numeric + cp,
    'cafe_cash', cc, 'cafe_card', cd, 'cafe_wallet', cw, 'cafe_exp_cash', ce, 'cafe_pur_cash', cp);
end $function$
;

CREATE OR REPLACE FUNCTION public.range_figures_salon(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); r jsonb;
begin
  with w as (select b.day, p24b_start(b.day) s, coalesce(b.closed_at, 'infinity'::timestamptz) e from business_days b),
  inv as (select i.total, i.payment_method,
            coalesce((select w.day from w where i.created_at >= w.s and i.created_at < w.e order by w.day desc limit 1), (i.created_at at time zone v_tz)::date) d
          from invoices i),
  adv as (select t.amount,
            coalesce((select w.day from w where t.created_at >= w.s and t.created_at < w.e order by w.day desc limit 1), (t.created_at at time zone v_tz)::date) d
          from staff_transactions t where t.kind = 'advance')
  select jsonb_build_object(
    'invoices', (select count(*) from inv where d between p_from and p_to),
    'revenue', (select coalesce(sum(total),0) from inv where d between p_from and p_to),
    'cash_sales', (select coalesce(sum(total),0) from inv where d between p_from and p_to and payment_method = 'cash'),
    'card_sales', (select coalesce(sum(total),0) from inv where d between p_from and p_to and payment_method = 'card'),
    'wallet_sales', (select coalesce(sum(total),0) from inv where d between p_from and p_to and payment_method = 'wallet'),
    'exp_cash', (select coalesce(sum(e.amount),0) from expenses e where e.spent_on between p_from and p_to and e.paid_from = 'drawer' and e.purchase_id is null),
    'pur_cash', (select coalesce(sum(p.paid),0) from purchases p where p.bought_on between p_from and p_to and p.paid_from = 'drawer'),
    'sup_cash', (select coalesce(sum(s.amount),0) from supplier_payments s where s.paid_on between p_from and p_to and s.paid_from = 'drawer'),
    'sal_cash', (select coalesce(sum(s.amount),0) from salary_payments s where s.paid_on between p_from and p_to and s.paid_from = 'drawer'),
    'adv_cash', (select coalesce(sum(amount),0) from adv where d between p_from and p_to),
    'moves_out', (select coalesce(sum(m.amount),0) from cash_moves m where m.day between p_from and p_to and m.kind = 'withdraw'),
    'moves_in', (select coalesce(sum(m.amount),0) from cash_moves m where m.day between p_from and p_to and m.kind = 'deposit'),
    'opening', coalesce((select c.counted_cash from cash_closings c where c.day < p_from order by c.day desc limit 1), 0)
  ) into r;
  return r;
end $function$
;

CREATE OR REPLACE FUNCTION public.rate_ticket(p_appt bigint, p_barber integer, p_service integer, p_place integer, p_tags text[], p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_c bigint; v_b uuid;
begin
  if p_barber not between 1 and 5 or p_service not between 1 and 5 or p_place not between 1 and 5 then raise exception 'التقييم من 1 لـ 5'; end if;
  if coalesce(array_length(p_tags,1),0) > 10 or length(coalesce(p_note,'')) > 500 then raise exception 'الملاحظة طويلة'; end if;
  select a.customer_id, a.barber_id into v_c, v_b from appointments a join customers c on c.id = a.customer_id
   where a.id = p_appt and c.user_id = auth.uid() and a.status::text = 'done';
  if v_c is null then raise exception 'مينفعش تقيّم الحجز ده'; end if;
  if exists (select 1 from reviews r where r.appointment_id = p_appt) then raise exception 'قيّمت الحجز ده قبل كده'; end if;
  insert into reviews(appointment_id, invoice_id, customer_id, barber_id, rating, service_rating, place_rating, tags, note)
    values (p_appt, (select i.id from invoices i where i.appointment_id = p_appt limit 1), v_c, v_b, p_barber, p_service, p_place, coalesce(p_tags,'{}'), p_note);
  perform add_points(v_c, (setting('review_bonus','20'::jsonb))::text::int, 'review', null, 'مكافأة التقييم');
end $function$
;

CREATE OR REPLACE FUNCTION public.rating_save(p_staff uuid, p_ws date, p_quality integer, p_punct integer, p_clean integer, p_behav integer, p_coop integer, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_ws <> p_week_start(p_ws) then raise exception 'تاريخ بداية الأسبوع غلط'; end if;
  if p_ws + 6 >= (now() at time zone my_tz())::date then raise exception 'الأسبوع لسه ما خلصش'; end if;
  insert into staff_weekly_ratings(staff_id, week_start, quality, punctuality, cleanliness, behavior, cooperation, note, rated_by, rated_at)
  values (p_staff, p_ws, p_quality, p_punct, p_clean, p_behav, p_coop, nullif(btrim(coalesce(p_note, '')), ''), auth.uid(), now())
  on conflict (staff_id, week_start) do update set quality = excluded.quality, punctuality = excluded.punctuality, cleanliness = excluded.cleanliness,
    behavior = excluded.behavior, cooperation = excluded.cooperation, note = excluded.note, rated_by = excluded.rated_by, rated_at = now();
end $function$
;

CREATE OR REPLACE FUNCTION public.rating_suggest(p_staff uuid, p_ws date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); a numeric; n int; late int; grace int := coalesce(nullif((select value #>> '{}' from app_settings where key = 'late_grace_min'), '')::int, 15);
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select avg(rating), count(*) into a, n from reviews where barber_id = p_staff and created_at >= (p_ws::timestamp) at time zone v_tz and created_at < ((p_ws + 7)::timestamp) at time zone v_tz;
  select count(*) into late from attendance where staff_id = p_staff and coalesce(late_min, 0) > grace
    and check_in >= (p_ws::timestamp) at time zone v_tz and check_in < ((p_ws + 7)::timestamp) at time zone v_tz;
  return jsonb_build_object('quality', case when n > 0 then round(a / 5 * 30)::int end, 'reviews', n, 'avg_rating', round(a, 2),
                            'punctuality', greatest(25 - 5 * late, 0), 'late_events', late);
end $function$
;

CREATE OR REPLACE FUNCTION public.reassign_ticket(p_id bigint, p_barber uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (p11_is_manager() or p11_perm('manage_appts')) then raise exception 'غير مصرح'; end if;
  return p14_reassign_core(p_id, p_barber);
end $function$
;

CREATE OR REPLACE FUNCTION public.recalc_day_pay(p_staff uuid, p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  return p12_recalc_day(p_staff, p_day);
end $function$
;

CREATE OR REPLACE FUNCTION public.record_purchase(p_supplier bigint, p_date date, p_kind text, p_items jsonb, p_paid numeric, p_paid_from text, p_note text, p_update_cost boolean DEFAULT false)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; it jsonb; v_total numeric := 0; v_qty numeric; v_cost numeric; v_name text; v_pid bigint; v_day date := coalesce(p_date, (now() at time zone my_tz())::date);
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_kind not in ('stock','supplies') then raise exception 'نوع الشراء غير صحيح'; end if;
  if p_paid_from not in ('drawer','other') then raise exception 'مصدر الدفع غير صحيح'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'ضيف بند واحد على الأقل'; end if;
  if p_supplier is not null and not exists (select 1 from suppliers s where s.id = p_supplier) then raise exception 'المورد غير موجود'; end if;
  insert into purchases(supplier_id, bought_on, kind, total, paid, paid_from, note)
    values (p_supplier, v_day, p_kind, 0, 0, p_paid_from, nullif(btrim(coalesce(p_note,'')),'')) returning id into v_id;
  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := (it->>'qty')::numeric; v_cost := (it->>'unit_cost')::numeric; v_pid := nullif(it->>'product_id','')::bigint;
    if v_qty is null or v_qty <= 0 or v_cost is null or v_cost < 0 then raise exception 'الكمية والسعر لازم أرقام صحيحة'; end if;
    if p_kind = 'stock' then
      if v_pid is null then raise exception 'اختار المنتج في كل بند'; end if;
      if v_qty <> trunc(v_qty) then raise exception 'كمية المنتج لازم تكون رقم صحيح'; end if;
      select pr.name into v_name from products pr where pr.id = v_pid;
      if v_name is null then raise exception 'منتج غير موجود'; end if;
      update products set stock = stock + v_qty::int where id = v_pid;
      insert into stock_movements(product_id, qty, reason) values (v_pid, v_qty::int, 'restock');
      if p_update_cost then update products set cost = v_cost where id = v_pid; end if;
    else
      v_pid := null; v_name := btrim(coalesce(it->>'name',''));
      if v_name = '' then raise exception 'اكتب اسم كل بند'; end if;
    end if;
    insert into purchase_items(purchase_id, product_id, name, qty, unit_cost) values (v_id, v_pid, v_name, v_qty, v_cost);
    v_total := v_total + round(v_qty * v_cost, 2);
  end loop;
  if v_total <= 0 then raise exception 'إجمالي الفاتورة لازم يكون أكبر من صفر'; end if;
  if p_paid is null or p_paid < 0 or p_paid > v_total then raise exception 'المدفوع لازم يكون من صفر لحد إجمالي الفاتورة'; end if;
  update purchases set total = v_total, paid = p_paid where id = v_id;
  if p_kind = 'supplies' then   -- المستلزمات بتتحسب مصروف (البضاعة بتتحسب تكلفة وقت البيع)
    insert into expenses(category, amount, note, spent_on, paid_from, supplier_id, purchase_id)
      values ('مستلزمات', v_total, coalesce(nullif(btrim(coalesce(p_note,'')),''), 'مشتريات مستلزمات'), v_day, p_paid_from, p_supplier, v_id);
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.record_purchase_v2(p_supplier bigint, p_date date, p_items jsonb, p_paid numeric, p_paid_from text, p_note text, p_update_cost boolean DEFAULT false)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint; it jsonb; v_total numeric := 0; v_sup numeric := 0; v_qty numeric; v_cost numeric; v_name text; v_ty text; v_pid bigint; v_mid bigint; v_unit text;
        v_day date := coalesce(p_date, (now() at time zone my_tz())::date); v_kinds text[] := '{}'; v_kind text; v_mat materials; v_new jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_paid_from not in ('drawer', 'other') then raise exception 'مصدر الدفع غير صحيح'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'ضيف بند واحد على الأقل'; end if;
  if p_supplier is not null and not exists (select 1 from suppliers s where s.id = p_supplier) then raise exception 'المورد غير موجود'; end if;
  insert into purchases(supplier_id, bought_on, kind, total, paid, paid_from, note)
    values (p_supplier, v_day, 'mixed', 0, 0, p_paid_from, nullif(btrim(coalesce(p_note, '')), '')) returning id into v_id;
  for it in select * from jsonb_array_elements(p_items) loop
    v_ty := coalesce(it->>'type', 'product'); v_qty := (it->>'qty')::numeric; v_cost := (it->>'unit_cost')::numeric;
    v_pid := null; v_mid := null;
    if v_qty is null or v_qty <= 0 or v_cost is null or v_cost < 0 then raise exception 'الكمية والسعر لازم أرقام صحيحة'; end if;
    if v_ty = 'product' then
      v_new := it->'new_item';
      if v_new is not null and jsonb_typeof(v_new) = 'object' and btrim(coalesce(v_new->>'name', '')) <> '' then
        select id into v_pid from products where lower(btrim(name)) = lower(btrim(v_new->>'name')) and not archived limit 1;   -- نفس الاسم موجود: نزوّد عليه
        if v_pid is null then
          v_pid := item_save_core(null, v_new->>'name', v_new->>'unit', coalesce(nullif(v_new->>'pack', '')::numeric, 1), v_cost,
                                  coalesce(nullif(v_new->>'price', '')::numeric, 0), coalesce((v_new->>'for_sale')::boolean, false),
                                  coalesce(nullif(v_new->>'min', '')::numeric, 0), v_new->>'group', coalesce((v_new->>'consumable')::boolean, false), '[]'::jsonb);
        end if;
      else
        v_pid := nullif(it->>'product_id', '')::bigint;
      end if;
      if v_pid is null then raise exception 'اختار الصنف أو اكتب بيانات صنف جديد في كل بند'; end if;
      if v_qty <> trunc(v_qty) then raise exception 'كمية المنتج لازم تكون رقم صحيح'; end if;
      select pr.name into v_name from products pr where pr.id = v_pid;
      if v_name is null then raise exception 'منتج غير موجود'; end if;
      update products set stock = stock + v_qty::int where id = v_pid;
      insert into stock_movements(product_id, qty, reason) values (v_pid, v_qty::int, 'restock');
      if p_update_cost then update products set cost = v_cost where id = v_pid; end if;
    elsif v_ty = 'material' then
      v_new := it->'new_material';
      if v_new is not null and jsonb_typeof(v_new) = 'object' and btrim(coalesce(v_new->>'name', '')) <> '' then
        v_unit := coalesce(nullif(btrim(v_new->>'unit'), ''), 'قطعة');
        select * into v_mat from materials where lower(btrim(name)) = lower(btrim(v_new->>'name')) and not coalesce(archived, false) limit 1;
        if found then v_mid := v_mat.id;     -- نفس الاسم موجود: نزوّد عليه بدل ما نكرره
        else
          insert into materials(name, unit, min_stock, cost, active, group_name)
            values (btrim(v_new->>'name'), v_unit, 0, v_cost, true, nullif(btrim(coalesce(v_new->>'group', '')), '')) returning id into v_mid;
        end if;
      else
        v_mid := nullif(it->>'material_id', '')::bigint;
      end if;
      if v_mid is null then raise exception 'اختار الخامة أو اكتب اسم نوع جديد في كل بند'; end if;
      select * into v_mat from materials where id = v_mid;
      if not found then raise exception 'الخامة مش موجودة'; end if;
      if v_mat.product_id is not null then raise exception 'الخامة «%» رصيدها من المخزون: اشتريها كـ «منتج للبيع»', v_mat.name; end if;
      v_name := v_mat.name;
      insert into material_movements(material_id, qty, reason, note) values (v_mid, v_qty, 'restock', 'فاتورة شراء #' || v_id);
      if p_update_cost then update materials set cost = v_cost where id = v_mid; end if;
    elsif v_ty = 'supplies' then
      v_name := btrim(coalesce(it->>'name', ''));
      if v_name = '' then raise exception 'اكتب اسم كل بند'; end if;
      v_sup := v_sup + round(v_qty * v_cost, 2);
    else
      raise exception 'نوع البند غير صحيح';
    end if;
    insert into purchase_items(purchase_id, product_id, material_id, item_kind, name, qty, unit_cost) values (v_id, v_pid, v_mid, v_ty, v_name, v_qty, v_cost);
    v_total := v_total + round(v_qty * v_cost, 2);
    if not (v_ty = any (v_kinds)) then v_kinds := v_kinds || v_ty; end if;
  end loop;
  if v_total <= 0 then raise exception 'إجمالي الفاتورة لازم يكون أكبر من صفر'; end if;
  if p_paid is null or p_paid < 0 or p_paid > v_total then raise exception 'المدفوع لازم يكون من صفر لحد إجمالي الفاتورة'; end if;
  v_kind := case when array_length(v_kinds, 1) = 1 then (case v_kinds[1] when 'product' then 'stock' when 'material' then 'materials' else 'supplies' end) else 'mixed' end;
  update purchases set total = v_total, paid = p_paid, kind = v_kind where id = v_id;
  if v_sup > 0 then   -- المستلزمات بس بتتحسب مصروف (المنتجات والخامات بتتحسب تكلفة وقت البيع/الاستهلاك)
    insert into expenses(category, amount, note, spent_on, paid_from, supplier_id, purchase_id)
      values ('مستلزمات', v_sup, coalesce(nullif(btrim(coalesce(p_note, '')), ''), 'مشتريات مستلزمات'), v_day, p_paid_from, p_supplier, v_id);
  end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.redeem_reward(p_reward bigint)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_c customers; v_r loyalty_rewards; v_code text;
begin
  select * into v_c from customers where user_id = auth.uid() for update;
  select * into v_r from loyalty_rewards where id = p_reward and active;
  if v_c.id is null or v_r.id is null then raise exception 'المكافأة غير متاحة'; end if;
  if v_c.points < v_r.cost then raise exception 'نقاطك مش كفاية'; end if;
  perform add_points(v_c.id, -v_r.cost, 'redeem', null, v_r.name);
  v_code := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
  insert into loyalty_redemptions(customer_id,reward_id,code) values (v_c.id, v_r.id, v_code);
  return v_code;
end $function$
;

CREATE OR REPLACE FUNCTION public.redeem_service(p_service bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; s services; q jsonb; v_use int; v_disc numeric; v_rw bigint; v_code text; v_name text;
begin
  select * into c from customers where user_id = auth.uid() for update;
  if c.id is null then raise exception 'سجّل دخول الأول'; end if;
  if not p11_cfg_bool('ff_loyalty', true) then raise exception 'برنامج الولاء متوقف'; end if;
  select * into s from services where id = p_service and active and price > 0 and redeemable;
  if s.id is null then raise exception 'الخدمة دي مش متاحة'; end if;
  q := p29_svc_q(c.points, s.price, s.redeem_points);
  if not (q->>'ok')::boolean then raise exception 'محتاج على الأقل % نقطة عشان تستبدل (عندك %)', q->>'min', c.points; end if;
  v_use := (q->>'use')::int; v_disc := (q->>'discount')::numeric;
  v_name := 'استبدال نقاط: ' || s.name || ' — خصم ' || trim(trailing '.' from trim(trailing '0' from v_disc::text)) || ' ج';
  insert into loyalty_rewards(name, cost, kind, value, service_id, active)
    values (v_name, v_use, 'amount', v_disc, s.id, false) returning id into v_rw;
  perform add_points(c.id, -v_use, 'redeem', null, v_name);
  v_code := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
  insert into loyalty_redemptions(customer_id, reward_id, code) values (c.id, v_rw, v_code);
  return jsonb_build_object('code', v_code, 'service', s.name, 'price', s.price, 'points_used', v_use, 'discount', v_disc, 'pay', s.price - v_disc);
end $function$
;

CREATE OR REPLACE FUNCTION public.redeem_service_options()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers;
begin
  select * into c from customers where user_id = auth.uid();
  if c.id is null then raise exception 'سجّل دخول الأول'; end if;
  if not p11_cfg_bool('ff_loyalty', true) then raise exception 'برنامج الولاء متوقف'; end if;
  return jsonb_build_object('points', c.points, 'items', coalesce((
    select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'price', s.price) || p29_svc_q(c.points, s.price, s.redeem_points) order by s.price, s.id)
    from services s where s.active and s.price > 0 and s.redeemable), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.register_customer(p_name text, p_phone text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_id bigint; v_uid uuid; v_mine bigint; v_pts int; v_vis int;
begin
  if auth.uid() is null then raise exception 'غير مسجل دخول'; end if;
  if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح'; end if;
  select c.id into v_mine from customers c where c.user_id = auth.uid();
  if v_mine is not null then return v_mine; end if;
  perform pg_advisory_xact_lock(hashtextextended('p14ph:' || v_ph, 0));
  select c.id, c.user_id, coalesce(c.points,0) + coalesce(c.lifetime_points,0), coalesce(c.visits,0) into v_id, v_uid, v_pts, v_vis
    from customers c where (c.phone = v_ph or c.id = public.phone_alias_customer(v_ph)) for update;
  if v_id is not null then
    if v_uid is not null then raise exception 'الرقم ده مسجل بحساب تاني'; end if;
    if v_pts = 0 and v_vis = 0 and not exists (select 1 from invoices i where i.customer_id = v_id) then
      update customers set user_id = auth.uid() where id = v_id and user_id is null;
      return v_id;
    end if;
    insert into claim_requests(customer_id, user_id) values (v_id, auth.uid()) on conflict do nothing;
    return 0;
  end if;
  insert into customers(user_id, name, phone) values (auth.uid(), coalesce(nullif(p_name,''), 'عميل'), v_ph) returning id into v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.reject_claim(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  delete from claim_requests where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.reject_pay_claim(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or can_use_pos()) then raise exception 'غير مصرح'; end if;
  update pay_claims set status = 'rejected' where id = p_id and status = 'pending';
end $function$
;

CREATE OR REPLACE FUNCTION public.remove_dependent(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not exists (select 1 from customers d join customers g on g.id = d.guardian_id where d.id = p_id and g.user_id = auth.uid()) then raise exception 'مش تابع ليك'; end if;
  if exists (select 1 from appointments where customer_id = p_id) or exists (select 1 from invoices where customer_id = p_id) then
    raise exception 'مينفعش يتمسح لأن له حجوزات أو فواتير'; end if;
  delete from customers where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.remove_push_sub(p_endpoint text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  delete from push_subscriptions where endpoint=p_endpoint and user_id=auth.uid();
end $function$
;

CREATE OR REPLACE FUNCTION public.reopen_business_day(p_day date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_day date; v_last date; r cash_closings; o business_days;
begin
  if not is_owner() then raise exception 'للمالك فقط'; end if;
  select * into o from business_days where closed_at is null;
  if found then
    if p31_day_has_activity(o.opened_at) then
      raise exception 'اليوم المفتوح (%) فيه عمليات. اقفله الأول بجرد الدرج وبعدين أعد فتح اللي قبله.', o.day; end if;
    insert into deletion_log(table_name, row_id, row_data, extra, deleted_by)
      values ('business_days', o.day::text, to_jsonb(o), jsonb_build_object('reason', 'reopen_previous_day_empty'), auth.uid());
    delete from business_days where day = o.day;
  end if;
  select max(day) into v_last from business_days;
  if v_last is null then raise exception 'مفيش أيام اتقفلت'; end if;
  v_day := coalesce(p_day, v_last);
  if v_day <> v_last then raise exception 'تقدر تعيد فتح آخر يوم اتقفل بس (%).', v_last; end if;
  select * into r from cash_closings where day = v_day;
  if found then
    insert into deletion_log(table_name, row_id, row_data, extra, deleted_by)
      values ('cash_closings', r.id::text, to_jsonb(r), jsonb_build_object('reason', 'reopen_business_day'), auth.uid());
    delete from cash_closings where id = r.id;
  end if;
  update business_days set closed_at = null, closed_by = null where day = v_day;
  return business_day_state();
end $function$
;

CREATE OR REPLACE FUNCTION public.report_data(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb; m numeric; s numeric; t jsonb; v_tz text := my_tz(); d1 date; d2 date;
        v_purch boolean := p11_cfg_bool('exp_count_purchases', false) or not p11_cfg_bool('profit_include_materials', true);
begin
  r := report_data_base(p_from, p_to);
  m := materials_cost_range(p_from, p_to);
  d1 := (p_from at time zone v_tz)::date; d2 := (p_to at time zone v_tz)::date;
  select coalesce(sum(amount), 0) into s from expenses where category = 'مستلزمات' and spent_on >= d1 and spent_on < d2;
  t := r->'totals';
  if v_purch then
    -- المشتريات هي اللي في المصروفات؛ الاستهلاك للمعلومة بس
    t := t || jsonb_build_object('materials', 0, 'materials_info', m, 'supplies_purchased', s, 'supplies_basis', 'purchase');
    return jsonb_set(r, '{totals}', t);
  end if;
  t := t || jsonb_build_object('materials', m, 'supplies_purchased', s, 'supplies_basis', 'consumption',
         'cogs', coalesce((t->>'cogs')::numeric, 0) + m,
         'expenses', greatest(coalesce((t->>'expenses')::numeric, 0) - s, 0),
         'profit', coalesce((t->>'profit')::numeric, 0) - m + s);
  r := jsonb_set(r, '{totals}', t);
  return jsonb_set(r, '{expenses}', coalesce((select jsonb_agg(x) from jsonb_array_elements(r->'expenses') x where x->>'c' is distinct from 'مستلزمات'), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.report_data_base(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz(); v_n int; v_rev numeric; v_disc numeric; v_cogs numeric; v_comm numeric; v_bon numeric; v_ded numeric; v_adv numeric; v_exp numeric;
        d1 date; d2 date; v_sal numeric; v_acut numeric;
begin
  if not (is_mgr() or has_perm('view_reports')) then raise exception 'غير مصرح'; end if;
  d1 := (p_from at time zone tz)::date; d2 := (p_to at time zone tz)::date;
  select count(*), coalesce(sum(total),0), coalesce(sum(discount),0) into v_n, v_rev, v_disc from invoices where created_at >= p_from and created_at < p_to;
  select coalesce(sum(p.cost * ii.qty),0) into v_cogs from invoice_items ii join invoices i on i.id = ii.invoice_id join products p on p.id = ii.item_id
    where ii.item_type = 'product' and i.created_at >= p_from and i.created_at < p_to;
  select coalesce(sum(s.sales * coalesce(pr.commission_pct,0) / 100),0) + coalesce((select sum(inv_comm_adj(i2.id, coalesce(p2.commission_pct,0))) from invoices i2 join profiles p2 on p2.id = i2.barber_id where i2.created_at >= p_from and i2.created_at < p_to), 0) into v_comm
    from (select barber_id, sum(total - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = invoices.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = invoices.id), 0))) sales from invoices where created_at >= p_from and created_at < p_to and barber_id is not null group by barber_id) s join profiles pr on pr.id = s.barber_id;
  select coalesce(sum(salary_part_for(pr.id, pr.salary, p_from, p_to)),0) into v_sal from profiles pr where pr.role <> 'owner' and pr.salary > 0; /* p22_wage */
  v_sal := v_sal + coalesce((select sum(w.amount) from staff_transactions w where w.kind = 'bonus' and coalesce(w.note,'') like 'أجر يوم%' and w.created_at >= p_from and w.created_at < p_to), 0);
  select coalesce(sum(ii.assistant_cut),0) into v_acut from invoice_items ii join invoices i on i.id = ii.invoice_id where i.created_at >= p_from and i.created_at < p_to;
  select coalesce(sum(amount) filter (where kind='bonus' and coalesce(note,'') not like 'أجر يوم%'),0), coalesce(sum(amount) filter (where kind='deduction'),0), coalesce(sum(amount) filter (where kind='advance'),0)
    into v_bon, v_ded, v_adv from staff_transactions where created_at >= p_from and created_at < p_to;
  select coalesce(sum(amount),0) into v_exp from expenses where spent_on >= d1 and spent_on < d2;
  return jsonb_build_object(
   'totals', jsonb_build_object('revenue',v_rev,'invoices',v_n,'avg',case when v_n > 0 then v_rev / v_n else 0 end,'discounts',v_disc,'cogs',v_cogs,
        'commissions',v_comm,'salaries',v_sal,'assistant_cuts',v_acut,'bonuses',v_bon,'deductions',v_ded,'advances',v_adv,'expenses',v_exp,'profit', v_rev - v_cogs - (v_comm + v_bon - v_ded) - v_exp - v_sal),
   'by_pay', (select coalesce(jsonb_agg(jsonb_build_object('m',payment_method,'n',n,'t',t)),'[]'::jsonb) from (select payment_method, count(*) n, sum(total) t from invoices where created_at >= p_from and created_at < p_to group by 1 order by 3 desc) x),
   'by_day', (select coalesce(jsonb_agg(jsonb_build_object('d',d,'n',n,'t',t)),'[]'::jsonb) from (select (created_at at time zone tz)::date d, count(*) n, sum(total) t from invoices where created_at >= p_from and created_at < p_to group by 1 order by 1) x),
   'by_hour', (select coalesce(jsonb_agg(jsonb_build_object('h',h,'n',n,'t',t)),'[]'::jsonb) from (select extract(hour from (created_at at time zone tz))::int h, count(*) n, sum(total) t from invoices where created_at >= p_from and created_at < p_to group by 1 order by 1) x),
   'services', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'q',q,'t',t)),'[]'::jsonb) from (select ii.name n, sum(ii.qty) q, sum(ii.qty * ii.unit_price) t from invoice_items ii join invoices i on i.id = ii.invoice_id where ii.item_type = 'service' and i.created_at >= p_from and i.created_at < p_to group by ii.name order by 3 desc limit 30) x),
   'products', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'q',q,'t',t,'p',pf)),'[]'::jsonb) from (select ii.name n, sum(ii.qty) q, sum(ii.qty * ii.unit_price) t, sum(ii.qty * (ii.unit_price - coalesce(p.cost,0))) pf from invoice_items ii join invoices i on i.id = ii.invoice_id left join products p on p.id = ii.item_id where ii.item_type = 'product' and i.created_at >= p_from and i.created_at < p_to group by ii.name order by 3 desc limit 30) x),
   'barbers', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'cuts',cuts,'sales',sales,'comm',comm,'rating',rating)),'[]'::jsonb) from (
        select pr.full_name n, count(i.id) cuts, sum(i.total) sales, sum(i.total - (coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0) + coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0))) * coalesce(pr.commission_pct,0) / 100 + coalesce((select sum(inv_comm_adj(i3.id, coalesce(pr.commission_pct,0))) from invoices i3 where i3.barber_id = pr.id and i3.created_at >= p_from and i3.created_at < p_to), 0) comm,
               (select round(avg(r.rating),2) from reviews r where r.barber_id = pr.id and r.created_at >= p_from and r.created_at < p_to) rating
        from invoices i join profiles pr on pr.id = i.barber_id where i.created_at >= p_from and i.created_at < p_to group by pr.id, pr.full_name, pr.commission_pct order by 3 desc) x),
   'assistants', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'svc',svc,'val',val,'cut',cut,'sal',sal)),'[]'::jsonb) from (
        select pr.full_name n, count(ii.id) svc, coalesce(sum(ii.unit_price * ii.qty),0) val, coalesce(sum(ii.assistant_cut),0) cut, (salary_part_for(pr.id, pr.salary, p_from, p_to) + coalesce((select sum(w.amount) from staff_transactions w where w.staff_id = pr.id and w.kind = 'bonus' and coalesce(w.note,'') like 'أجر يوم%' and w.created_at >= p_from and w.created_at < p_to), 0)) sal
        from profiles pr left join invoice_items ii on ii.assistant_id = pr.id and ii.invoice_id in (select id from invoices where created_at >= p_from and created_at < p_to)
        where pr.role = 'assistant' group by pr.id, pr.full_name, pr.salary order by pr.full_name) x),
   'attendance', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'days',days,'hrs',hrs,'late',late)),'[]'::jsonb) from (
        select pr.full_name n, count(*) days, round(sum(extract(epoch from coalesce(a.check_out, now()) - a.check_in)) / 3600, 1) hrs, sum(a.late_min) late
        from attendance a join profiles pr on pr.id = a.staff_id where a.check_in >= p_from and a.check_in < p_to group by pr.id, pr.full_name) x),
   'customers', jsonb_build_object(
        'total', (select count(*) from customers), 'new', (select count(*) from customers where created_at >= p_from and created_at < p_to),
        'active', (select count(distinct customer_id) from invoices where created_at >= p_from and created_at < p_to and customer_id is not null),
        'top', (select coalesce(jsonb_agg(jsonb_build_object('n',n,'ph',ph,'v',v,'t',t)),'[]'::jsonb) from (select c.name n, c.phone ph, count(i.id) v, sum(i.total) t from invoices i join customers c on c.id = i.customer_id where i.created_at >= p_from and i.created_at < p_to group by c.id, c.name, c.phone order by 4 desc limit 10) x)),
   'tickets', (select coalesce(jsonb_agg(jsonb_build_object('s',s,'n',n)),'[]'::jsonb) from (select status::text s, count(*) n from appointments where created_at >= p_from and created_at < p_to group by 1) x),
   'periods', (select coalesce(jsonb_agg(jsonb_build_object('p',p,'n',n)),'[]'::jsonb) from (select period p, count(*) n from appointments where created_at >= p_from and created_at < p_to and period is not null and status <> 'cancelled' group by 1) x),
   'ratings', (select jsonb_build_object('n',count(*),'barber',round(avg(rating),2),'service',round(avg(service_rating),2),'place',round(avg(place_rating),2)) from reviews where created_at >= p_from and created_at < p_to),
   'loyalty', jsonb_build_object(
        'issued', (select coalesce(sum(points),0) from loyalty_ledger where points > 0 and created_at >= p_from and created_at < p_to),
        'redeemed', (select coalesce(-sum(points),0) from loyalty_ledger where reason = 'redeem' and created_at >= p_from and created_at < p_to),
        'active', (select count(*) from loyalty_redemptions where status = 'active'),
        'used', (select count(*) from loyalty_redemptions where status = 'used' and used_at >= p_from and used_at < p_to)),
   'stock', jsonb_build_object('cost_value',(select coalesce(sum(stock * cost),0) from products),'retail_value',(select coalesce(sum(stock * price),0) from products),
        'low', (select coalesce(jsonb_agg(jsonb_build_object('n',name,'q',stock,'min',min_stock)),'[]'::jsonb) from products where active and stock <= min_stock)),
   'expenses', (select coalesce(jsonb_agg(jsonb_build_object('c',c,'t',t)),'[]'::jsonb) from (select category c, sum(amount) t from expenses where spent_on >= d1 and spent_on < d2 group by 1 order by 2 desc) x)
  );
end $function$
;

CREATE OR REPLACE FUNCTION public.request_discount(p_chair integer, p_pct numeric, p_subtotal numeric, p_reason text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v bigint;
begin
  if not can_use_pos() then raise exception 'غير مصرح'; end if;
  if p_pct <= 0 or p_pct > p11_cfg_num('disc_global_max_pct', 20) then raise exception 'الخصم ده فوق الحد الأقصى في النظام'; end if;
  insert into discount_requests(chair, pct, subtotal, reason) values (p_chair, p_pct, p_subtotal, left(coalesce(p_reason, ''), 200)) returning id into v;
  begin perform autopilot_try_discount(v);
  exception when others then insert into autopilot_log(kind, ref, decision, detail) values ('discount', v::text, 'error', jsonb_build_object('err', sqlerrm));
  end;
  return v;
end $function$
;

CREATE OR REPLACE FUNCTION public.request_late_booking(p_name text, p_phone text, p_barber uuid, p_day date, p_period text, p_services bigint[] DEFAULT NULL::bigint[], p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_n text := btrim(coalesce(p_name,''));
  v_c bigint; v_b uuid := p_barber; v_e time; v_tz text := my_tz(); v_today date := biz_today();
  v_ahead int := greatest(coalesce((setting('days_ahead','5'::jsonb) #>> '{}')::int, 5), 1);
  v_off int := coalesce((setting('weekly_off','5'::jsonb) #>> '{}')::int, -1);
  lc jsonb; v_ex record; v_id bigint;
begin
  if not coalesce((setting('booking_open','true'::jsonb) #>> '{}')::boolean, true) then raise exception 'الحجز متوقف حاليًا'; end if;
  if char_length(v_n) < 2 or char_length(v_n) > 60 then raise exception 'اكتب اسمك'; end if;
  if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح'; end if;
  if p_period is null or p_period not in ('morning','afternoon','evening','night') then raise exception 'اختار الفترة'; end if;
  if p_day is null or p_day < v_today or p_day > v_today + v_ahead - 1 then raise exception 'التاريخ ده مش متاح للحجز'; end if;
  if extract(dow from p_day)::int = v_off then raise exception 'الصالون إجازة في اليوم ده'; end if;
  select r2.e into v_e from period_range(p_period) r2;
  if p_day = v_today and (now() at time zone v_tz)::time >= v_e then raise exception 'الفترة دي خلصت'; end if;

  perform pg_advisory_xact_lock(hashtextextended('p14ph:' || v_ph, 0));
  select c.id into v_c from customers c where c.phone = v_ph;
  if v_c is null then
    insert into customers(name, phone) values (v_n, v_ph) on conflict (phone) where phone is not null do nothing;
    select c.id into v_c from customers c where c.phone = v_ph;
  end if;
  if exists (select 1 from appointments a where a.customer_id = v_c and a.status in ('upcoming','checked_in','in_service')) then
    raise exception 'عندك حجز نشط بالفعل'; end if;

  select * into v_ex from late_requests where customer_id = v_c and status = 'pending';
  if found then
    return jsonb_build_object('ok', true, 'existing', true, 'id', v_ex.id, 'status', 'pending', 'reason', v_ex.reason);
  end if;

  if v_b is null then
    select ab.id into v_b from available_barbers(p_day, p_period) ab order by ab.waiting, ab.est_min, ab.id limit 1;
  end if;
  if v_b is null or not exists (select 1 from available_barbers(p_day, p_period) ab where ab.id = v_b) then
    raise exception 'الحلاق مش متاح في الفترة دي'; end if;

  lc := late_check(v_b, p_day, p_period, p_services);
  if not coalesce((lc->>'needs_approval')::boolean, false) then
    raise exception 'الحجز مش محتاج موافقة، احجز عادي'; end if;

  insert into late_requests(customer_id, barber_id, day, period, services, est_start, est_end, shift_end, ahead, reason, customer_note)
  values (v_c, v_b, p_day, p_period, coalesce(p_services, '{}'::bigint[]),
          (lc->>'est_start')::timestamptz, (lc->>'est_end')::timestamptz, (lc->>'shift_end')::timestamptz,
          coalesce((lc->>'ahead')::int, 0), lc->>'reason', nullif(btrim(coalesce(p_note,'')), ''))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'existing', false, 'id', v_id, 'status', 'pending', 'reason', lc->>'reason',
                            'est_start_txt', lc->>'est_start_txt', 'shift_end_txt', lc->>'shift_end_txt');
end $function$
;

CREATE OR REPLACE FUNCTION public.request_redeem(p_reward text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; rw loyalty_rewards; v_held numeric; v_id bigint;
begin
  select * into c from customers where user_id = auth.uid();
  if not found then raise exception 'سجّل دخول الأول'; end if;
  execute format('select * from loyalty_rewards where id = %L and active', p_reward) into rw;
  if rw.id is null then raise exception 'المكافأة دي مش متاحة'; end if;
  select coalesce(sum((select r2.cost from loyalty_rewards r2 where r2.id::text = q.reward_id)), 0) into v_held
    from redeem_requests q where q.customer_id = c.id and q.status = 'pending';
  if coalesce(c.points, 0) - v_held < rw.cost then raise exception 'نقاطك مش كفاية (مع الطلبات المعلّقة)'; end if;
  if not p11_cfg_bool('redeem_needs_approval', true) then
    return 'كود:' || p17_core_redeem(c.id, p_reward);            -- الموافقة متوقفة: ينفّذ علطول
  end if;
  insert into redeem_requests(customer_id, reward_id) values (c.id, p_reward) returning id into v_id;
  return 'pending';
end $function$
;

CREATE OR REPLACE FUNCTION public.request_transfer(p_id bigint, p_to uuid, p_reason text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; v_id bigint; v_staff uuid[];
begin
  select a2.* into a from appointments a2 join customers c on c.id = a2.customer_id where a2.id = p_id and c.user_id = auth.uid();
  if a.id is null then raise exception 'مش تذكرتك'; end if;
  if a.status::text not in ('upcoming', 'checked_in') then raise exception 'مينفعش تطلب نقل في الحالة دي'; end if;
  if p_to is null or p_to = a.barber_id then raise exception 'اختار حلاق تاني'; end if;
  if not exists (select 1 from available_barbers(a.day, a.period) ab where ab.id = p_to) then
    raise exception 'الحلاق مش متاح في الفترة دي'; end if;
  begin
    insert into ticket_transfers(appointment_id, from_barber, to_barber, requested_by, reason, old_code)
    values (a.id, a.barber_id, p_to, auth.uid(), nullif(btrim(coalesce(p_reason, '')), ''), coalesce(a.ticket_code, '#' || a.ticket_no))
    returning id into v_id;
  exception when unique_violation then raise exception 'عندك طلب نقل معلّق بالفعل';
  end;
  perform p15_log(a.id, 'transfer_request', p_reason, jsonb_build_object('to_barber', p_to, 'request_id', v_id));
  begin
    perform push_send(array_remove(array[a.barber_id, p_to], null), 'طلب نقل تذكرة', 'عميل طلب النقل — راجع الطلبات', 'appts', 'tr-' || v_id, false);
  exception when others then null; end;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.request_urgent(p_barber uuid, p_services bigint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_c bigint; v_tz text := my_tz(); v_day date := biz_today(); r jsonb; v_id bigint; a appointments;
        v_mult numeric := p11_cfg_num('urgent_multiplier', 2);
begin
  if not p11_cfg_bool('urgent_enabled', true) then raise exception 'الحجز المستعجل متوقف دلوقتي'; end if;
  if not coalesce((setting('booking_open','true'::jsonb) #>> '{}')::boolean, true) then raise exception 'الحجز متوقف حاليًا'; end if;
  select c.id into v_c from customers c where c.user_id = auth.uid();
  if v_c is null then raise exception 'سجّل بياناتك الأول'; end if;
  if coalesce(array_length(p_services, 1), 0) = 0 then raise exception 'اختار خدمة واحدة على الأقل'; end if;
  if (select count(*) from appointments x where x.customer_id = v_c and x.status::text = 'no_show' and x.day >= v_day - 30) >= 2 then
    raise exception 'الحجز الأونلاين موقوف لحسابك بسبب غياب متكرر. كلّم الصالون'; end if;
  if exists (select 1 from appointments x where x.customer_id = v_c and x.urgent_state = 'requested' and x.status::text = 'upcoming') then
    raise exception 'طلبك المستعجل بالفعل في انتظار موافقة الإدارة'; end if;
  r := p14_make_ticket(v_c, p_barber, v_day, current_period(), p_services, 'upcoming'::appt_status, 'urgent_request');
  v_id := (r->>'id')::bigint;
  select * into a from appointments where id = v_id;
  if a.day <> v_day or a.status::text <> 'upcoming' then raise exception 'عندك حجز شغّال بالفعل ومينفعش يتحول لمستعجل'; end if;
  if a.is_urgent then raise exception 'حجزك مستعجل بالفعل'; end if;
  perform set_config('p17.urgent', '1', true);
  update appointments set urgent_state = 'requested', urgent_at = now() where id = v_id;
  perform p15_log(v_id, 'urgent_requested', null, '{}'::jsonb);
  return jsonb_build_object('id', v_id, 'no', a.ticket_no, 'code', a.ticket_code, 'existing', coalesce((r->>'existing')::boolean, false), 'multiplier', v_mult);
end $function$
;

CREATE OR REPLACE FUNCTION public.reset_data(p_scope text, p_confirm text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_owner() then raise exception 'للمالك فقط'; end if;
  if p_confirm <> 'تصفير' then raise exception 'كلمة التأكيد غلط'; end if;
  perform reset_scope(p_scope);
  return 'تم التصفير ✓';
end $function$
;

CREATE OR REPLACE FUNCTION public.reset_scope(p text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p = 'attendance' then delete from attendance where true;
  elsif p = 'staff_tx' then delete from staff_transactions where true;
  elsif p = 'queue' then delete from appointments where status <> 'done';
  elsif p = 'reviews' then delete from reviews where true;
  elsif p = 'appointments' then
    update invoices set appointment_id = null where appointment_id is not null;
    delete from reviews where appointment_id is not null;
    delete from appointments where true;
  elsif p = 'invoices' then
    update loyalty_redemptions set invoice_id = null where invoice_id is not null;
    update reviews set invoice_id = null where invoice_id is not null;
    delete from invoices where true;
  elsif p = 'stock' then update products set stock = 0 where true; delete from stock_movements where true;
  elsif p = 'loyalty' then
    delete from loyalty_redemptions where true; delete from loyalty_ledger where true;
    update customers set points = 0, lifetime_points = 0 where true;
  elsif p = 'expenses' then delete from expenses where true;
  elsif p = 'finance' then
    delete from cash_closings where true; delete from cash_moves where true; delete from salary_payments where true;
    delete from supplier_payments where true; delete from expenses where purchase_id is not null; delete from purchases where true; delete from suppliers where true;
  elsif p = 'customers' then
    perform reset_scope('appointments');
    update invoices set customer_id = null where customer_id is not null;
    delete from loyalty_redemptions where true; delete from reviews where true; delete from customers where true;
  elsif p = 'all' then
    perform reset_scope(x) from unnest(array['attendance','staff_tx','invoices','appointments','stock','loyalty','expenses','finance','reviews']) x;
    perform reset_scope('customers');
  else raise exception 'نطاق غير معروف';
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.restock_product(p_id bigint, p_qty integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not has_perm('restock') then raise exception 'غير مصرح بتوريد المخزون'; end if;
  update products set stock = stock + p_qty where id = p_id;
  insert into stock_movements(product_id,qty,reason) values (p_id,p_qty,'restock');
end $function$
;

CREATE OR REPLACE FUNCTION public.retention_report(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_days int := least(greatest(coalesce(p_days, 30), 7), 365); v_res jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  with v as (select customer_id, created_at, lag(created_at) over (partition by customer_id order by created_at) prev from invoices where customer_id is not null),
  per as (select customer_id, count(*) n, min(created_at) first_at, max(created_at) last_at from v group by customer_id),
  gaps as (select extract(epoch from (created_at - prev)) / 86400 g from v where prev is not null and created_at - prev >= interval '12 hours'),
  sec2 as (select p.customer_id, p.first_at, (select min(i.created_at) from invoices i where i.customer_id = p.customer_id and i.created_at > p.first_at + interval '12 hours') sec_at from per p),
  top as (select distinct on (i.customer_id) i.customer_id, ii.name from invoices i join invoice_items ii on ii.invoice_id = i.id and ii.item_type = 'service' and ii.item_id <> 0
           where i.customer_id is not null group by i.customer_id, ii.name order by i.customer_id, count(*) desc, ii.name),
  sp as (select customer_id, sum(total - coalesce(unpaid, 0)) spent from invoices where customer_id is not null group by 1),
  lap as (
    select c.id, c.name, c.phone, p.last_at, p.n, floor(extract(epoch from (now() - p.last_at)) / 86400)::int days_away, t.name top_service, coalesce(sp.spent, 0) spent,
           coalesce(cp.marketing_ok, true) marketing_ok,
           (select max(w.sent_at) from winback_log w where w.customer_id = c.id) last_contact,
           exists (select 1 from next_visit_reminders r where r.customer_id = c.id and r.status = 'pending') has_reminder
      from per p join customers c on c.id = p.customer_id left join top t on t.customer_id = c.id left join sp on sp.customer_id = c.id left join customer_prefs cp on cp.customer_id = c.id
     where p.last_at < now() - make_interval(days => v_days))
  select jsonb_build_object(
    'days', v_days,
    'customers', (select count(*) from per),
    'active', (select count(*) from per where last_at >= now() - make_interval(days => v_days)),
    'lapsed', (select count(*) from lap), 'lapsed_60', (select count(*) from per where last_at < now() - interval '60 days'),
    'avg_gap_days', (select round(avg(g)::numeric, 1) from gaps),
    'median_gap_days', (select round((percentile_cont(0.5) within group (order by g))::numeric, 1) from gaps),
    'return30', jsonb_build_object('base', (select count(*) from sec2 where first_at < now() - interval '30 days'),
        'returned', (select count(*) from sec2 where first_at < now() - interval '30 days' and sec_at <= first_at + interval '30 days')),
    'return60', jsonb_build_object('base', (select count(*) from sec2 where first_at < now() - interval '60 days'),
        'returned', (select count(*) from sec2 where first_at < now() - interval '60 days' and sec_at <= first_at + interval '60 days')),
    'winback', jsonb_build_object('sent', (select count(distinct customer_id) from winback_log where sent_at > now() - interval '90 days'),
        'returned', (select count(distinct w.customer_id) from winback_log w where w.sent_at > now() - interval '90 days'
            and exists (select 1 from invoices i where i.customer_id = w.customer_id and i.created_at > w.sent_at and i.created_at < w.sent_at + interval '30 days'))),
    'next_visit', jsonb_build_object('created', (select count(*) from next_visit_reminders), 'sent', (select count(*) from next_visit_reminders where status in ('sent', 'converted')),
        'converted', (select count(*) from next_visit_reminders where status = 'converted')),
    'data_since', (select min(created_at) from invoices where customer_id is not null),
    'list', coalesce((select jsonb_agg(to_jsonb(l) order by l.spent desc, l.last_at desc) from (select * from lap order by spent desc, last_at desc limit 150) l), '[]'::jsonb)
  ) into v_res;
  return v_res;
end $function$
;

CREATE OR REPLACE FUNCTION public.return_ticket(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; v_today date := biz_today();
begin
  if not p15_can_touch(p_id) then raise exception 'غير مصرح'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if a.status::text <> 'no_show' then raise exception 'التذكرة دي مش متخطّاة'; end if;
  if a.day <> v_today then raise exception 'مينفعش ترجّع تذكرة من يوم تاني'; end if;
  perform set_config('p15.return', '1', true);
  begin
    update appointments set status = 'upcoming', sort_at = clock_timestamp(), called_at = null, no_show_at = null,
           skip_reason = null, skipped_by = null where id = p_id;
  exception when unique_violation then
    perform set_config('p15.return', '', true);
    raise exception 'العميل ده عنده تذكرة نشطة تانية';
  end;
  perform set_config('p15.return', '', true);
end $function$
;

CREATE OR REPLACE FUNCTION public.role_perm_defaults()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object('cashier', perm_defaults('cashier'), 'barber', perm_defaults('barber'), 'assistant', perm_defaults('assistant')) $function$
;

CREATE OR REPLACE FUNCTION public.run_no_show_sweep()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_min numeric; v_n integer;
begin
  v_min := p11_cfg_num('no_show_after_minutes', 0);
  if v_min <= 0 then return 0; end if;
  with u as (
    update appointments a
       set status = 'no_show', no_show_at = now()
     where a.status::text = 'upcoming'
       and a.called_at is not null
       and a.called_at < now() - (v_min * interval '1 minute')
       and coalesce(a.eta::text, '') <> 'arrived'
    returning 1)
  select count(*) into v_n from u;
  return coalesce(v_n, 0);
end $function$
;

CREATE OR REPLACE FUNCTION public.salary_part(p_salary numeric, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS numeric
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select round(coalesce(p_salary,0) * greatest(((p_to at time zone my_tz())::date - (p_from at time zone my_tz())::date), 0)
    / extract(day from (date_trunc('month', p_from at time zone my_tz()) + interval '1 month' - interval '1 day'))::numeric, 2) $function$
;

CREATE OR REPLACE FUNCTION public.salary_part_for(p_staff uuid, p_salary numeric, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare pf record; a timestamptz; b timestamptz; r numeric := 0; tz text := my_tz(); dup int; dim numeric;
begin
  select att_from, att_to into pf from staff_pay_profile where staff_id = p_staff;
  if not found or pf.att_from is null then
    r := salary_part(p_salary, p_from, p_to);
  else
    a := pf.att_from::timestamp at time zone tz;
    b := case when pf.att_to is null then null else pf.att_to::timestamp at time zone tz end;
    if p_from < a then r := r + salary_part(p_salary, p_from, least(p_to, a)); end if;
    if b is not null and p_to > b then r := r + salary_part(p_salary, greatest(p_from, b), p_to); end if;
  end if; /* p24_dedupe */
  dup := p24_dup_days(p_staff, p_from, p_to);
  if dup > 0 then
    dim := extract(day from (date_trunc('month', p_from at time zone tz) + interval '1 month' - interval '1 day'))::numeric;
    r := greatest(r - round(coalesce(p_salary, 0) * dup / dim, 2), 0);
  end if;
  return r;
end $function$
;

CREATE OR REPLACE FUNCTION public.save_push_sub(p_endpoint text, p_p256dh text, p_auth text, p_app text, p_ua text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  if p_app not in ('admin','staff','customer') then raise exception 'نوع تطبيق غير صحيح'; end if;
  if coalesce(p_endpoint,'')='' or coalesce(p_p256dh,'')='' or coalesce(p_auth,'')='' then raise exception 'بيانات الاشتراك ناقصة'; end if;
  insert into push_subscriptions(user_id,endpoint,p256dh,auth_key,app,ua) values (auth.uid(),p_endpoint,p_p256dh,p_auth,p_app,left(p_ua,200))
  on conflict (endpoint) do update set user_id=excluded.user_id, p256dh=excluded.p256dh, auth_key=excluded.auth_key, app=excluded.app, ua=excluded.ua, last_seen=now();
end $function$
;

CREATE OR REPLACE FUNCTION public.send_feedback(p_message text, p_anonymous boolean DEFAULT false, p_contact text DEFAULT NULL::text, p_kind text DEFAULT 'feedback'::text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; v_mode text; m text := btrim(coalesce(p_message, '')); v_n int; v_anon boolean; v_sec text; v_ph text;
        v_kind text := case when p_kind in ('feedback','inquiry','complaint','request') then p_kind else 'feedback' end;
begin
  select * into c from customers where user_id = auth.uid();
  if c.id is null then raise exception 'مفيش حساب عميل'; end if;
  v_mode := coalesce((select value #>> '{}' from app_settings where key = 'feedback_mode'), 'choice');
  if v_mode = 'off' then raise exception 'استقبال الآراء متوقف دلوقتي'; end if;
  if length(m) < 3 or length(m) > 1000 then raise exception 'اكتب رسالة من 3 لـ 1000 حرف'; end if;
  insert into feedback_quota(customer_id, day, n) values (c.id, current_date, 1)
    on conflict (customer_id, day) do update set n = feedback_quota.n + 1 returning n into v_n;
  if v_n > 3 then raise exception 'وصلت للحد اليومي (3 رسائل). جرّب بكرة'; end if;
  v_anon := (v_mode = 'choice' and coalesce(p_anonymous, false));
  v_ph := nullif(regexp_replace(coalesce(p_contact, ''), '\D', '', 'g'), '');
  if v_ph is not null and v_ph !~ '^01\d{9}$' then raise exception 'رقم التواصل غلط'; end if;
  if v_anon then
    v_sec := replace(gen_random_uuid()::text, '-', '');
    insert into customer_feedback(customer_id, message, created_at, secret_hash, contact_phone, kind)
      values (null, m, date_trunc('day', now()), encode(sha256(convert_to(v_sec, 'UTF8')), 'hex'), v_ph, v_kind);
    return v_sec;
  end if;
  insert into customer_feedback(customer_id, message, contact_phone, kind) values (c.id, m, v_ph, v_kind);
  return null;
end $function$
;

CREATE OR REPLACE FUNCTION public.service_material_set(p_service bigint, p_material bigint, p_qty numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if coalesce(p_qty,0) <= 0 then
    delete from service_materials where service_id = p_service and material_id = p_material;
  else
    insert into service_materials(service_id, material_id, qty) values (p_service, p_material, p_qty)
    on conflict (service_id, material_id) do update set qty = excluded.qty;
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.service_profit(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); v_from timestamptz; v_to timestamptz; r jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then raise exception 'الفترة غير صحيحة'; end if;
  v_from := (p_from::timestamp) at time zone v_tz;
  v_to   := ((p_to + 1)::timestamp) at time zone v_tz;
  with lines as (
    select ii.id, ii.item_id, ii.name, ii.qty, ii.assistant_cut, ii.mat_cost,
           ii.unit_price * ii.qty as gross, ii.comm_pct as cpct, i.subtotal, i.discount,
           coalesce(ic.pct, pr.commission_pct, 0) as pct
      from invoice_items ii
      join invoices i on i.id = ii.invoice_id
      left join invoice_commissions ic on ic.invoice_id = i.id
      left join profiles pr on pr.id = i.barber_id
     where ii.item_type = 'service' and ii.item_id <> 0 and i.created_at >= v_from and i.created_at < v_to
  ), calc as (
    select l.*, case when l.subtotal > 0 then l.gross * (1 - coalesce(l.discount, 0) / l.subtotal) else 0 end as net from lines l
  ), mat as (
    select mm.invoice_item_id as id, sum(-mm.qty * m.cost) as cost
      from material_movements mm join materials m on m.id = mm.material_id
     where mm.invoice_item_id in (select id from calc) group by 1
  ), per as (
    select c.item_id, max(c.name) as name, count(*) as n, sum(c.qty) as qty, sum(c.gross) as gross, sum(c.net) as net,
           sum(greatest(c.net - coalesce(c.assistant_cut, 0) - coalesce(c.mat_cost, 0), 0) * coalesce(c.cpct, c.pct) / 100) as commission,
           sum(coalesce(c.assistant_cut, 0)) as assistant, coalesce(sum(mt.cost), 0) as mats
      from calc c left join mat mt on mt.id = c.id group by c.item_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'service_id', per.item_id, 'name', coalesce(s.name, per.name), 'category', s.category, 'price', s.price,
           'n', per.n, 'qty', per.qty, 'gross', round(per.gross, 2), 'net', round(per.net, 2),
           'commission', round(per.commission, 2), 'assistant', round(per.assistant, 2), 'materials', round(per.mats, 2),
           'profit', round(per.net - per.commission - per.assistant - per.mats, 2),
           'has_recipe', exists(select 1 from service_materials sm where sm.service_id = per.item_id))
         order by (per.net - per.commission - per.assistant - per.mats) desc), '[]'::jsonb)
    into r from per left join services s on s.id = per.item_id;
  return jsonb_build_object('from', p_from, 'to', p_to, 'rows', r);
end $function$
;

CREATE OR REPLACE FUNCTION public.set_absence_fine(p_staff uuid, p_fine numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_owner() then raise exception 'للمالك فقط'; end if;
  if p_fine is null or p_fine<0 then raise exception 'مبلغ غير صحيح'; end if;
  insert into staff_absence_cfg(staff_id,fine) values(p_staff,p_fine)
  on conflict(staff_id) do update set fine=excluded.fine, updated_at=now();
end $function$
;

CREATE OR REPLACE FUNCTION public.set_daily_pay(p_staff uuid, p_wage numeric, p_hours numeric DEFAULT 12, p_grace integer DEFAULT 10, p_enabled boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from profiles where id = p_staff and role::text in ('assistant','barber','cashier')) then
    raise exception 'الموظف مش موجود';
  end if;
  if p_enabled and (p_wage is null or p_wage <= 0) then raise exception 'اكتب أجر يومي أكبر من صفر'; end if;
  if p_hours is null or p_hours <= 0 or p_hours > 24 then raise exception 'ساعات اليوم لازم بين 1 و24'; end if;
  if p_grace is null or p_grace < 0 or p_grace > 600 then raise exception 'السماح لازم بين 0 و600 دقيقة'; end if;

  insert into staff_pay_profile(staff_id, daily_wage, standard_hours, pay_mode, late_grace_min, adjust_by_attendance, updated_at)
  values (p_staff, coalesce(p_wage, 0), p_hours, case when p_enabled then 'daily_attendance' else 'monthly' end, p_grace, false, now())
  on conflict (staff_id) do update set
    daily_wage = coalesce(p_wage, staff_pay_profile.daily_wage), standard_hours = p_hours,
    pay_mode = case when p_enabled then 'daily_attendance' else 'monthly' end,
    late_grace_min = p_grace,
    adjust_by_attendance = false,
    updated_at = now();
  return jsonb_build_object('staff_id', p_staff, 'enabled', p_enabled, 'wage', p_wage, 'hours', p_hours, 'grace', p_grace);
end $function$
;

CREATE OR REPLACE FUNCTION public.set_late_global(p_enabled boolean, p_grace integer, p_rate numeric, p_wage boolean DEFAULT true)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record;
begin
  if not exists (select 1 from profiles where id = auth.uid() and role = 'owner') then raise exception 'للمالك فقط'; end if;
  if p_grace < 0 or p_grace > 120 or p_rate < 0 then raise exception 'راجع الأرقام'; end if;
  perform p18_set_cfg('late_deduct_enabled', case when p_enabled then 'true' else 'false' end);
  perform p18_set_cfg('late_grace_min', p_grace::text);
  perform p18_set_cfg('late_rate_per_min', p_rate::text);
  perform p18_set_cfg('late_wage_on_checkin', case when p_wage then 'true' else 'false' end);
  for r in select id from profiles where role in ('barber','assistant','cashier') loop
    if p18_method(r.id) = 'flat' then
      begin perform p18_apply_method(r.id, 'flat'); exception when others then raise warning 'skip %: %', r.id, sqlerrm; end;
    end if;
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION public.set_late_method(p_staff uuid, p_method text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not exists (select 1 from profiles where id = auth.uid() and role = 'owner') then raise exception 'للمالك فقط'; end if;
  if exists (select 1 from profiles where id = p_staff and role in ('owner','manager')) then raise exception 'المالك والمدير مستثنيين'; end if;
  perform p18_apply_method(p_staff, p_method);
end $function$
;

CREATE OR REPLACE FUNCTION public.set_my_appt_status(p_id bigint, p_status appt_status)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not has_perm('view_own_schedule') then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from appointments where id = p_id and barber_id = auth.uid()) then raise exception 'مش تذكرتك'; end if;
  if p_status = 'checked_in' then perform confirm_arrival(p_id);
  elsif p_status = 'in_service' then raise exception 'الكاشير هو اللي يبدأ الخدمة';
  else raise exception 'حالة غير مسموحة'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.set_my_profile(p_avatar text DEFAULT NULL::text, p_birthday date DEFAULT NULL::date, p_remove_avatar boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers;
begin
  select * into c from customers where user_id = auth.uid() for update;
  if c.id is null then raise exception 'مفيش حساب عميل'; end if;
  if p_remove_avatar then update customers set avatar = null where id = c.id; end if;
  if p_avatar is not null then
    if p_avatar !~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$' or length(p_avatar) > 120000 then raise exception 'الصورة غير صالحة أو كبيرة'; end if;
    update customers set avatar = p_avatar where id = c.id;
  end if;
  if p_birthday is not null then
    if p_birthday < date '1930-01-01' or p_birthday > current_date - 5 * 365 then raise exception 'تاريخ الميلاد غير صحيح'; end if;
    update customers set birthday = p_birthday where id = c.id;
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.set_role_perms(p_role text, p_perms jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare k text; old jsonb; v jsonb := '{}'::jsonb;
begin
  if not is_owner() then raise exception 'للمالك فقط'; end if;
  if p_role not in ('cashier','barber','assistant') then raise exception 'دور غير صحيح'; end if;
  if p_perms is null or jsonb_typeof(p_perms) <> 'object' then raise exception 'صلاحيات غير صحيحة'; end if;
  for k in select jsonb_object_keys(p_perms) loop
    if not (k = any (p33_perm_keys())) then raise exception 'صلاحية مش معروفة: %', k; end if;
    if jsonb_typeof(p_perms->k) <> 'boolean' then raise exception 'قيمة غير صحيحة لـ %', k; end if;
    if (p_perms->k)::boolean or k = 'use_cafe' then v := v || jsonb_build_object(k, (p_perms->k)::boolean); end if;   -- use_cafe بيتخزّن true/false صراحة (غيابه = يتبع الكاشير)
  end loop;
  old := perm_defaults(p_role::user_role);
  insert into role_perms(role, perms, updated_at, updated_by) values (p_role::user_role, v, now(), auth.uid())
    on conflict (role) do update set perms = excluded.perms, updated_at = now(), updated_by = auth.uid();
  insert into settings_history(key, old_value, new_value, reason, changed_by) values ('role_perms:' || p_role, old, v, 'تعديل صلاحيات الدور من مركز التحكم', auth.uid());
  return v;
end $function$
;

CREATE OR REPLACE FUNCTION public.set_staff_profile(p_staff uuid DEFAULT NULL::uuid, p_avatar text DEFAULT NULL::text, p_birthday date DEFAULT NULL::date, p_remove_avatar boolean DEFAULT false, p_clear_birthday boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid := coalesce(p_staff, auth.uid());
begin
  if v_id is distinct from auth.uid() and not is_owner() then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from profiles where id = v_id) then raise exception 'الموظف مش موجود'; end if;
  if p_remove_avatar then update profiles set avatar = null where id = v_id; end if;
  if p_avatar is not null then
    if p_avatar !~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$' or length(p_avatar) > 120000 then raise exception 'الصورة غير صالحة أو كبيرة'; end if;
    update profiles set avatar = p_avatar where id = v_id;
  end if;
  if p_clear_birthday then update profiles set birthday = null where id = v_id; end if;
  if p_birthday is not null then
    if p_birthday < date '1930-01-01' or p_birthday > current_date - 5 * 365 then raise exception 'تاريخ الميلاد غير صحيح'; end if;
    update profiles set birthday = p_birthday where id = v_id;
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.set_ticket_bundle(p_id bigint, p_bundle bigint, p_phone text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; ok boolean; staff boolean; b bundles; v_ids bigint[];
begin
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  staff := is_mgr() or has_perm('manage_appts') or can_use_pos();
  ok := staff
     or exists (select 1 from customers c where c.id = a.customer_id and (c.user_id = auth.uid()
                or (p_phone is not null and c.phone = regexp_replace(p_phone, '\D', '', 'g'))));
  if not ok then raise exception 'غير مصرح'; end if;
  if a.status::text not in ('upcoming', 'checked_in')
     and not (staff and a.status::text = 'in_service')
     and not (staff and a.status::text = 'done' and not exists (select 1 from invoices i where i.appointment_id = a.id)) then
    raise exception 'مينفعش تغيّر الباقة دلوقتي'; end if;
  if p_bundle is null then update appointments set bundle_id = null where id = p_id; return; end if;
  select * into b from bundles where id = p_bundle and active;
  if not found then raise exception 'الباقة مش متاحة'; end if;
  select coalesce(array_agg(s.service_id), '{}') into v_ids from appointment_services s where s.appointment_id = p_id;
  if not staff and exists (select 1 from bundle_eff(p_bundle, v_ids) e where e.service_id is null or not (e.service_id = any(v_ids))) then
    raise exception 'خدمات الحجز مش مطابقة للباقة'; end if;
  update appointments set bundle_id = p_bundle where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.set_ticket_outside(p_id bigint, p_outside boolean, p_phone text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; ok boolean; staff boolean;
begin
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  staff := is_mgr() or has_perm('manage_appts') or can_use_pos();
  ok := staff or exists (select 1 from customers c where c.id = a.customer_id and (c.user_id = auth.uid()
          or (p_phone is not null and c.phone = regexp_replace(p_phone, '\D', '', 'g'))));
  if not ok then raise exception 'غير مصرح'; end if;
  if a.status::text not in ('upcoming', 'checked_in') and not (staff and a.status::text = 'in_service') then
    raise exception 'مينفعش تغيّر المكان دلوقتي'; end if;
  update appointments set outside = coalesce(p_outside, false) where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.set_ticket_services(p_id bigint, p_services bigint[], p_phone text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; ok boolean; staff boolean;
begin
  if p_services is null or coalesce(array_length(p_services, 1), 0) = 0 then raise exception 'اختار خدمة واحدة على الأقل'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  staff := is_mgr() or has_perm('manage_appts') or can_use_pos();
  ok := staff
     or exists (select 1 from customers c where c.id = a.customer_id and (c.user_id = auth.uid()
                or (p_phone is not null and c.phone = regexp_replace(p_phone, '\D', '', 'g'))));
  if not ok then raise exception 'غير مصرح'; end if;
  if a.status::text not in ('upcoming', 'checked_in') and not (staff and a.status::text = 'in_service') then raise exception 'مينفعش تغيّر الخدمات دلوقتي'; end if;
  if not exists (select 1 from services s where s.id = any(p_services) and s.active) then raise exception 'الخدمات مش متاحة'; end if;
  delete from appointment_services where appointment_id = p_id;
  insert into appointment_services(appointment_id, service_id)
    select p_id, s.id from services s where s.id = any(p_services) and s.active;
  update appointments set bundle_id = null where id = p_id and bundle_id is not null;
end $function$
;

CREATE OR REPLACE FUNCTION public.setaside_cfg_set(p_commission boolean, p_assistants boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  insert into setaside_cfg(id, commission, assistants) values (1, coalesce(p_commission, true), coalesce(p_assistants, true))
  on conflict (id) do update set commission = excluded.commission, assistants = excluded.assistants;
end $function$
;

CREATE OR REPLACE FUNCTION public.setaside_do(p_day date, p_commission numeric DEFAULT 0, p_from date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_dim int := extract(day from (date_trunc('month', p_day) + interval '1 month - 1 day'))::int; v_fixed numeric := 0; v_comm numeric := 0; v_asst numeric := 0; v_cc boolean := coalesce((select commission from setaside_cfg where id = 1), true); v_ca boolean := coalesce((select assistants from setaside_cfg where id = 1), true); v_from date := least(coalesce(p_from, p_day), p_day); d date; v_have numeric; v_move bigint; i record; v_logs bigint[] := '{}'; v_id bigint;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_day is null then raise exception 'اليوم مطلوب'; end if;
  if exists (select 1 from cash_closings c where c.day = p_day) then raise exception 'اليوم ده اتقفل. أعد فتحه الأول لو عايز تجنّب عليه'; end if;
  if date_trunc('month', v_from) <> date_trunc('month', p_day) then raise exception 'التجنيب من أول الشهر بس'; end if;
  for d in select g::date from generate_series(v_from, p_day, interval '1 day') g loop
    for i in select * from setaside_items where active and monthly > 0 and not exists (select 1 from setaside_log l where l.item_id = setaside_items.id and l.kind = 'fixed' and l.day = d) order by sort, id loop
      insert into setaside_log(day, kind, item_id, label, amount) values (d, 'fixed', i.id, i.name, round(i.monthly / v_dim, 2)) returning id into v_id;
      v_logs := v_logs || v_id; v_fixed := v_fixed + round(i.monthly / v_dim, 2);
    end loop;
  end loop;
  select coalesce(sum(l.amount), 0) into v_have from setaside_log l where l.kind = 'commission' and l.day between v_from and p_day;
  v_comm := round(greatest(coalesce(p_commission, 0), 0) - v_have, 2);
  if v_cc and v_comm > 0 then
    insert into setaside_log(day, kind, item_id, bucket, label, amount) values (p_day, 'commission', null, 'commission', 'عمولات الصنايعية', v_comm) returning id into v_id; v_logs := v_logs || v_id;
  else v_comm := 0; end if;
  for d in select g::date from generate_series(v_from, p_day, interval '1 day') g where v_ca loop
    if not exists (select 1 from setaside_log l where l.kind = 'assistant' and l.day = d) then
      select round(coalesce(sum(salary), 0) / v_dim, 2) into v_have from profiles where role::text = 'assistant' and coalesce(salary, 0) > 0;
      if v_have > 0 then
        insert into setaside_log(day, kind, item_id, bucket, label, amount) values (d, 'assistant', null, 'assistant', 'مرتبات المساعدين', v_have) returning id into v_id; v_logs := v_logs || v_id; v_asst := v_asst + v_have;
      end if;
    end if;
  end loop;
  if v_fixed + v_comm + v_asst <= 0 then raise exception 'مفيش جديد يتجنّب'; end if;
  insert into cash_moves(day, kind, amount, category, note) values (p_day, 'withdraw', v_fixed + v_comm + v_asst, 'setaside', case when v_from < p_day then 'تجنيب من ' || v_from || ' لحد ' || p_day else 'تجنيب يومي' end || ': ثابت ' || v_fixed || ' + عمولات ' || v_comm || ' + مساعدين ' || v_asst) returning id into v_move;
  update setaside_log set move_id = v_move where id = any (v_logs);
  return jsonb_build_object('fixed', v_fixed, 'commission', v_comm, 'assistants', v_asst, 'total', v_fixed + v_comm + v_asst, 'move_id', v_move);
end $function$
;

CREATE OR REPLACE FUNCTION public.setaside_do(p_day date, p_commission numeric DEFAULT 0, p_from date DEFAULT NULL::date, p_comm_today numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.setaside_item_delete(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if coalesce((select sum(amount) from setaside_log where item_id = p_id), 0) <> 0 then raise exception 'البند ده فيه رصيد مجنَّب. اصرفه أو أوقف البند بدل ما تمسحه'; end if;
  delete from setaside_items where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.setaside_item_save(p_id bigint, p_name text, p_monthly numeric, p_active boolean DEFAULT true)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.setaside_spend(p_item bigint, p_amount numeric, p_as_expense boolean DEFAULT false, p_note text DEFAULT NULL::text, p_day date DEFAULT NULL::date, p_bucket text DEFAULT 'commission'::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.setaside_status(p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.setaside_undo(p_day date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.setting(k text, d jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select coalesce((select value from app_settings where key = k), d) $function$
;

CREATE OR REPLACE FUNCTION public.settle_staff_account(p_staff uuid, p_amount numeric, p_reason text, p_record_payment boolean DEFAULT false, p_paid_from text DEFAULT 'drawer'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c jsonb; v_before numeric; v_id bigint; v_pay bigint;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'قيمة التسوية لازم تكون أكبر من صفر'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'سبب التسوية مطلوب'; end if;
  if not exists (select 1 from profiles where id = p_staff) then raise exception 'الموظف غير موجود'; end if;
  perform pg_advisory_xact_lock(hashtext('p11_settle_' || p_staff::text));
  c := p11_settle_calc(p_staff);
  v_before := (c->>'balance')::numeric;
  insert into staff_settlements(staff_id, amount, balance_before, balance_after, window_from, window_to, reason, paid_from)
  values (p_staff, p_amount, v_before, round(v_before - p_amount, 2),
          (c->>'from')::timestamptz, (c->>'to')::timestamptz, trim(p_reason),
          case when p_record_payment then p_paid_from end)
  returning id into v_id;
  if p_record_payment then
    insert into salary_payments(staff_id, period, amount, paid_from, note)
    values (p_staff, (date_trunc('month', now() at time zone p11_tz()))::date, p_amount,
            coalesce(p_paid_from, 'drawer'), 'تسوية حساب #' || v_id)
    returning id into v_pay;
    update staff_settlements set salary_payment_id = v_pay where id = v_id;
  end if;
  return jsonb_build_object('id', v_id, 'balance_before', v_before,
                            'balance_after', round(v_before - p_amount, 2), 'salary_payment_id', v_pay);
end $function$
;

CREATE OR REPLACE FUNCTION public.skip_move(p_id bigint, p_mode text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; n appointments; v_old timestamptz;
begin
  if not p15_can_touch(p_id) then raise exception 'غير مصرح'; end if;
  if p_mode not in ('one', 'end') then raise exception 'اختار تخطّي زبون واحد أو لآخر الدور'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if a.status::text not in ('upcoming', 'checked_in') then raise exception 'مينفعش تتخطّى التذكرة دي'; end if;

  if p_mode = 'end' then
    if not exists (select 1 from appointments x
                    where x.id <> a.id and x.barber_id is not distinct from a.barber_id and x.day = a.day
                      and x.status::text in ('upcoming', 'checked_in') and (x.sort_at, x.id) > (a.sort_at, a.id)) then
      raise exception 'التذكرة دي أصلاً آخر واحد في الدور';
    end if;
    update appointments set sort_at = clock_timestamp(), called_at = null where id = a.id;
  else
    select * into n from appointments x
     where x.id <> a.id and x.barber_id is not distinct from a.barber_id and x.day = a.day
       and x.status::text in ('upcoming', 'checked_in') and (x.sort_at, x.id) > (a.sort_at, a.id)
     order by x.sort_at, x.id limit 1 for update;
    if not found then raise exception 'مفيش حد بعده في الدور'; end if;
    v_old := a.sort_at;
    update appointments set sort_at = n.sort_at, called_at = null where id = a.id;
    update appointments set sort_at = v_old where id = n.id;
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.skip_ticket(p_id bigint, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; r text := btrim(coalesce(p_reason, ''));
begin
  if not p15_can_touch(p_id) then raise exception 'غير مصرح'; end if;
  if char_length(r) < 2 then raise exception 'اكتب سبب التخطّي'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if a.status::text not in ('upcoming', 'checked_in') then raise exception 'مينفعش تتخطّى التذكرة دي'; end if;
  update appointments set status = 'no_show', skip_reason = r, skipped_by = auth.uid() where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_absence_cancel(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_absence_record(p_staff uuid, p_day date, p_kind text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare nm text; sal numeric; dm int; amt numeric:=0; tx bigint; lv bigint; lbl text; daily boolean;
        fine numeric; old staff_absences; note text; tz text:=my_tz();
begin
  if not p11_cfg_bool('att_absence_enabled', true) then raise exception 'زرار الغياب متوقف من الإعدادات'; end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_bonus_add(p_staff uuid, p_amount numeric, p_note text DEFAULT NULL::text, p_paid_now boolean DEFAULT false, p_on date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tx bigint; v_pay bigint; v_on date; v_at timestamptz; v_tz text := my_tz(); v_name text;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'اكتب مبلغ صحيح'; end if;
  select full_name into v_name from profiles where id = p_staff and role::text <> 'customer';
  if not found then raise exception 'الموظف غير موجود'; end if;
  v_on := coalesce(p_on, (now() at time zone v_tz)::date);
  if v_on > (now() at time zone v_tz)::date then raise exception 'التاريخ لسه ماجاش'; end if;
  v_at := case when p_on is null or p_on = (now() at time zone v_tz)::date then now() else (p_on::timestamp + interval '12 hours') at time zone v_tz end;
  insert into staff_transactions(staff_id, kind, amount, note, created_by, created_at)
    values (p_staff, 'bonus', round(p_amount, 2), nullif(trim(coalesce(p_note, '')), ''), auth.uid(), v_at) returning id into v_tx;
  if p_paid_now then
    insert into salary_payments(staff_id, period, amount, paid_on, paid_from, note, created_by, created_at)
      values (p_staff, date_trunc('month', v_on)::date, round(p_amount, 2), v_on, 'drawer',
              'صرف مكافأة' || coalesce(' — ' || nullif(trim(coalesce(p_note, '')), ''), ''), auth.uid(), v_at) returning id into v_pay;
  end if;
  return jsonb_build_object('tx_id', v_tx, 'payment_id', v_pay, 'paid_from_drawer', p_paid_now);
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_ch_claim(p_def bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_role text; d staff_ch_defs; v_id bigint; v_day date := p_sw_day();
begin
  if not (p11_cfg_bool('staff_wheel_on', false) or p11_cfg_bool('daily_tasks_on', true)) then raise exception 'المهام اليومية مش شغّالة دلوقتي'; end if;
  select role::text into v_role from profiles where id = auth.uid();
  if v_role is null or v_role = 'customer' then raise exception 'غير مصرح'; end if;
  select * into d from staff_ch_defs where id = p_def;
  if not found or not p_sw_task_ok(d, auth.uid(), v_role, v_day) then raise exception 'المهمة دي مش ليك النهارده'; end if;
  if not exists (select 1 from attendance a where a.staff_id = auth.uid() and (a.check_in at time zone my_tz())::date = v_day) then
    raise exception 'سجّل حضورك الأول'; end if;
  insert into staff_ch_log(def_id, staff_id, title, day) values (d.id, auth.uid(), d.title, v_day)
    on conflict (def_id, staff_id, day) do nothing returning id into v_id;
  if v_id is null then raise exception 'سجّلت المهمة دي النهارده قبل كده'; end if;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_ch_decide(p_log bigint, p_ok boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare l staff_ch_log;
begin
  if not (coalesce(is_mgr(), false) or coalesce(can_use_pos(), false)) then raise exception 'غير مصرح'; end if;
  select * into l from staff_ch_log where id = p_log for update;
  if not found or l.status <> 'claimed' then raise exception 'التحدي ده اتراجع قبل كده'; end if;
  if l.staff_id = auth.uid() then raise exception 'مينفعش تأكّد تحدي بتاعك'; end if;
  update staff_ch_log set status = case when p_ok then 'confirmed' else 'rejected' end, decided_by = auth.uid(), decided_at = now() where id = p_log;
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_ch_me()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_role text; v_day date := p_sw_day(); v_left int; v_max int := p_ref_cfg('staff_wheel_day_max',2)::int;
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  select role::text into v_role from profiles where id = auth.uid();
  if v_role is null or v_role = 'customer' then raise exception 'غير مصرح'; end if;
  v_left := greatest(0, v_max - (select count(*) from staff_ch_log where staff_id = auth.uid() and day = v_day and status = 'spun'));
  return jsonb_build_object(
    'on', p11_cfg_bool('staff_wheel_on', false), 'tasks_on', p11_cfg_bool('daily_tasks_on', true),
    'role', v_role, 'points', p_sw_pts(auth.uid()), 'spins_left', v_left,
    'checked_in', exists (select 1 from attendance a where a.staff_id = auth.uid() and (a.check_in at time zone my_tz())::date = v_day),
    'list', coalesce((select jsonb_agg(jsonb_build_object('def_id', d.id, 'title', d.title, 'mine', d.staff_id is not null, 'log_id', l.id, 'status', l.status, 'prize', l.prize_label) order by d.sort, d.id)
       from staff_ch_defs d left join staff_ch_log l on l.def_id = d.id and l.staff_id = auth.uid() and l.day = v_day
       where p_sw_task_ok(d, auth.uid(), v_role, v_day)), '[]'::jsonb),
    'rewards', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'label', label, 'cost', cost) order by cost) from staff_rewards where active), '[]'::jsonb),
    'redeems', coalesce((select jsonb_agg(jsonb_build_object('label', label, 'cost', cost, 'status', status) order by id desc) from (select * from staff_redeems where staff_id = auth.uid() order by id desc limit 5) r), '[]'::jsonb),
    'slices', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'label', label, 'kind', kind) order by sort, id) from staff_wheel_slices where active), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_ch_pending()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (coalesce(is_mgr(), false) or coalesce(can_use_pos(), false)) then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'staff', coalesce(p.full_name, 'موظف'), 'role', p.role::text, 'title', l.title, 'at', l.created_at) order by l.created_at)
    from staff_ch_log l left join profiles p on p.id = l.staff_id
    where l.status = 'claimed' and l.day >= p_sw_day() - 1 and l.staff_id <> auth.uid()), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_ch_report(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_since date := p_sw_day() - greatest(1, least(coalesce(p_days,30), 365));
begin
  if not coalesce(is_mgr(), false) then raise exception 'غير مصرح'; end if;
  return jsonb_build_object(
    'done', (select count(*) from staff_ch_log where day >= v_since and status in ('confirmed','spun')),
    'rejected', (select count(*) from staff_ch_log where day >= v_since and status = 'rejected'),
    'cash', (select coalesce(sum(prize_value),0) from staff_ch_log where day >= v_since and prize_kind = 'cash'),
    'points', (select coalesce(sum(prize_value),0) from staff_ch_log where day >= v_since and prize_kind = 'points'),
    'by_staff', coalesce((select jsonb_agg(x order by (x->>'done')::int desc) from (select jsonb_build_object('name', coalesce(p.full_name,'موظف'), 'done', count(*) filter (where l.status in ('confirmed','spun'))) x
        from staff_ch_log l left join profiles p on p.id = l.staff_id where l.day >= v_since group by p.id, p.full_name) q), '[]'::jsonb),
    'redeems', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'staff', coalesce(p.full_name,'موظف'), 'label', r.label, 'cost', r.cost) order by r.id)
        from staff_redeems r left join profiles p on p.id = r.staff_id where r.status = 'pending'), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_ch_spin(p_log bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare l staff_ch_log; s staff_wheel_slices; v_tot int; v_pick int; v_acc int := 0; v_day date := p_sw_day();
        v_max int := p_ref_cfg('staff_wheel_day_max',2)::int; v_cap numeric := p_ref_cfg('staff_wheel_cash_month',500);
        v_month numeric; v_label text; v_kind text; v_val numeric; v_sid bigint;
begin
  if not p11_cfg_bool('staff_wheel_on', false) then raise exception 'عجلة الموظفين مش شغّالة دلوقتي'; end if;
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
  elsif v_kind = 'gift' then
    begin
      perform push_send(coalesce((select array_agg(pr.id) from profiles pr where pr.role in ('owner','manager')), '{}'::uuid[]), 'جايزة عينية للتسليم', coalesce((select full_name from profiles where id = auth.uid()),'موظف') || ' كسب: ' || v_label, null, 'swgift-' || l.id, false);
    exception when others then null; end;
  elsif v_kind = 'points' and v_val > 0 then
    insert into staff_points_ledger(staff_id, pts, reason) values (auth.uid(), v_val::int, 'عجلة التحديات: ' || l.title);
  end if;
  update staff_ch_log set status = 'spun', prize_label = v_label, prize_kind = v_kind, prize_value = v_val, spun_at = now() where id = l.id;
  return jsonb_build_object('label', v_label, 'kind', v_kind, 'value', v_val, 'points', p_sw_pts(auth.uid()), 'slice_id', v_sid);
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_cuts_list(p_staff uuid, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS TABLE(invoice_id bigint, at timestamp with time zone, customer text, services text, total numeric, commission numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_pct numeric; v_self boolean;
begin
  if not (auth.uid() = p_staff or is_mgr()) then raise exception 'غير مصرح'; end if;
  v_self := auth.uid() = p_staff and not is_mgr();
  select coalesce(pr.commission_pct, 0) into v_pct from profiles pr where pr.id = p_staff;
  return query
    select i.id, i.created_at, coalesce(c.name, 'عميل عابر')::text,
           coalesce((select string_agg(ii.name, ' + ' order by ii.id) from invoice_items ii where ii.invoice_id = i.id and ii.item_type = 'service'), '')::text,
           case when v_self and not has_perm('view_own_sales') then null else i.total end,
           case when v_self and not has_perm('view_own_commission') then null
                else (i.total - coalesce((select sum(ii.assistant_cut) from invoice_items ii where ii.invoice_id = i.id), 0)
                              - coalesce((select sum(ii.unit_price * ii.qty) from invoice_items ii where ii.invoice_id = i.id and ii.item_type = 'service' and ii.item_id = 0 and ii.name = 'خدمة خارج المحل'), 0) - coalesce((select sum(ii.mat_cost) from invoice_items ii where ii.invoice_id = i.id), 0)) * v_pct / 100 + inv_comm_adj(i.id, v_pct) end
      from invoices i left join customers c on c.id = i.customer_id
     where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to
     order by i.created_at desc limit 300;
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_daily_due(p_from date, p_to date)
 RETURNS TABLE(day date, staff_id uuid, name text, role text, cuts bigint, sales numeric, commission numeric, bonuses numeric, advances numeric, deductions numeric, salary numeric, net numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare d record; s record; r record;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to < p_from then raise exception 'راجع التاريخ'; end if;
  if p_to - p_from > 62 then raise exception 'الفترة أطول من 62 يوم'; end if;
  -- كل يوم في الفترة: لو ليه يوم عمل مسجّل بنستخدم نافذته، ولو لأ (أيام قبل ما نظام يوم العمل يشتغل) بنستخدم اليوم من 12 منتصف الليل
  for d in
    select g::date as day,
           case when b.day is not null then p24b_start(b.day) else (g::date::timestamp at time zone my_tz()) end as s0,
           case when b.day is not null then coalesce(b.closed_at, now())
                else least(((g::date + 1)::timestamp at time zone my_tz()),
                           coalesce((select min(p24b_start(b2.day)) from business_days b2 where b2.day > g::date), 'infinity'::timestamptz)) end as e0
      from generate_series(p_from, p_to, interval '1 day') g
      left join business_days b on b.day = g::date
     order by g loop
    for s in select p.id, p.full_name, p.role::text as role from profiles p where p.role::text in ('barber', 'assistant') order by (p.role::text = 'barber') desc, p.full_name loop
      select * into r from staff_summary(s.id, d.s0, d.e0) limit 1;
      day := d.day; staff_id := s.id; name := s.full_name; role := s.role;
      cuts := coalesce(r.cuts, 0); sales := coalesce(r.sales, 0); commission := coalesce(r.commission, 0);
      bonuses := coalesce(r.bonuses, 0); advances := coalesce(r.advances, 0); deductions := coalesce(r.deductions, 0);
      salary := coalesce(r.salary, 0); net := coalesce(r.net, 0);
      if cuts <> 0 or sales <> 0 or commission <> 0 or bonuses <> 0 or advances <> 0 or deductions <> 0 or salary <> 0 or net <> 0 then return next; end if;
    end loop;
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_issue_login_code(p_phone text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_code text;
begin
  if not (can_use_pos() or is_owner()) then raise exception 'غير مصرح'; end if;
  if p_phone !~ '^01[0-9]{9}$' then raise exception 'رقم غير صحيح'; end if;
  if not exists (select 1 from auth.users where email = p_phone||'@c.abu-yousef-salon.com') then
    raise exception 'مفيش حساب بالرقم ده'; end if;
  v_code := lpad((floor(random()*1000000))::int::text, 6, '0');
  insert into login_codes(phone, code_hash, attempts, expires_at)
  values (p_phone, crypt(v_code, gen_salt('bf')), 0, now() + interval '15 minutes')
  on conflict (phone) do update set code_hash=excluded.code_hash, attempts=0, expires_at=excluded.expires_at, created_by=auth.uid(), created_at=now();
  return v_code;
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_old_month(p_staff uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_performance(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_tz text := my_tz(); v_from timestamptz; v_to timestamptz; r jsonb;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then raise exception 'الفترة غير صحيحة'; end if;
  v_from := (p_from::timestamp) at time zone v_tz;
  v_to   := ((p_to + 1)::timestamp) at time zone v_tz;
  with inv as (
    select i.id, i.barber_id, i.customer_id, i.subtotal, coalesce(i.discount, 0) as discount, i.total,
           coalesce((select sum(ii.assistant_cut) from invoice_items ii where ii.invoice_id = i.id), 0) as acut,
           coalesce((select sum(ii.mat_cost) from invoice_items ii where ii.invoice_id = i.id), 0) as mc,
           coalesce(ic.pct, pr.commission_pct, 0) as pct, inv_comm_adj(i.id, coalesce(ic.pct, pr.commission_pct, 0)) as adj
      from invoices i
      left join invoice_commissions ic on ic.invoice_id = i.id
      left join profiles pr on pr.id = i.barber_id
     where i.created_at >= v_from and i.created_at < v_to and i.barber_id is not null
  ), per as (
    select barber_id, count(*) as invoices, count(distinct customer_id) as customers,
           sum(total) as collected, sum(subtotal) as gross, sum(discount) as discounts,
           sum(greatest(total - acut - mc, 0) * pct / 100 + adj) as commission
      from inv group by barber_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'staff_id', per.barber_id, 'name', coalesce(p.full_name, 'محذوف'), 'invoices', per.invoices, 'customers', per.customers,
           'collected', round(per.collected, 2), 'gross', round(per.gross, 2), 'discounts', round(per.discounts, 2),
           'discount_pct', case when per.gross > 0 then round(per.discounts / per.gross * 100, 1) else 0 end,
           'avg_invoice', case when per.invoices > 0 then round(per.collected / per.invoices, 2) else 0 end,
           'commission', round(per.commission, 2)) order by per.collected desc), '[]'::jsonb)
    into r from per left join profiles p on p.id = per.barber_id;
  return jsonb_build_object('from', p_from, 'to', p_to, 'rows', r);
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_profile(p_staff uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid := coalesce(p_staff, auth.uid()); p profiles;
begin
  if v_id is distinct from auth.uid() and not is_mgr() then raise exception 'غير مصرح'; end if;
  select * into p from profiles where id = v_id;
  if not found then raise exception 'الموظف مش موجود'; end if;
  return jsonb_build_object('name', p.full_name, 'avatar', p.avatar, 'birthday', p.birthday);
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_redeem_resolve(p_id bigint, p_ok boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r staff_redeems;
begin
  if not coalesce(is_mgr(), false) then raise exception 'غير مصرح'; end if;
  select * into r from staff_redeems where id = p_id for update;
  if not found or r.status <> 'pending' then raise exception 'الطلب ده اتراجع قبل كده'; end if;
  update staff_redeems set status = case when p_ok then 'done' else 'rejected' end, resolved_by = auth.uid(), resolved_at = now() where id = p_id;
  if not p_ok then insert into staff_points_ledger(staff_id, pts, reason) values (r.staff_id, r.cost, 'رجوع نقاط: ' || r.label); end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_reward_redeem(p_reward bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r staff_rewards;
begin
  if not p11_cfg_bool('staff_wheel_on', false) then raise exception 'عجلة الموظفين مش شغّالة دلوقتي'; end if;
  if (select role::text from profiles where id = auth.uid()) in ('customer') or auth.uid() is null then raise exception 'غير مصرح'; end if;
  select * into r from staff_rewards where id = p_reward and active;
  if not found then raise exception 'الجايزة مش متاحة'; end if;
  perform pg_advisory_xact_lock(hashtext('swp' || auth.uid()::text));
  if p_sw_pts(auth.uid()) < r.cost then raise exception 'نقاطك مش كفاية'; end if;
  insert into staff_points_ledger(staff_id, pts, reason) values (auth.uid(), -r.cost, 'استبدال: ' || r.label);
  insert into staff_redeems(staff_id, reward_id, label, cost) values (auth.uid(), r.id, r.label, r.cost);
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_schedule(p_staff uuid)
 RETURNS TABLE(id bigint, day date, period text, ticket_no integer, ticket_code text, status appt_status, called boolean, eta text, finished boolean, customer_name text, customer_phone text, services text, total numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (is_mgr() or has_perm('manage_appts') or (auth.uid() = p_staff and has_perm('view_own_schedule'))) then raise exception 'غير مصرح'; end if;
  return query
    select a.id, a.day, a.period, a.ticket_no, a.ticket_code, a.status, a.called_at is not null, a.eta, a.finished_at is not null, c.name,
      case when is_mgr() or has_perm('view_customer_phone') then c.phone else null end,
      coalesce((select string_agg(s.name, ' + ') from appointment_services x join services s on s.id = x.service_id where x.appointment_id = a.id), ''),
      coalesce((select sum(s.price) from appointment_services x join services s on s.id = x.service_id where x.appointment_id = a.id), 0)
    from appointments a join customers c on c.id = a.customer_id
    where a.barber_id = p_staff and a.day >= biz_today() and a.status::text not in ('cancelled','done','no_show')
    order by a.day, case a.period when 'night' then 0 when 'morning' then 1 when 'afternoon' then 2 else 3 end, a.ticket_no;
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_set_referrer(p_customer bigint, p_key text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; v_r bigint; v_n text;
begin
  if not (is_mgr() or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  if not p_ref_on() then raise exception 'برنامج الدعوات متوقف دلوقتي'; end if;
  select * into c from customers where id = p_customer for update;
  if c.id is null then raise exception 'العميل مش موجود'; end if;
  if c.referral_rewarded_at is not null then raise exception 'مكافأة الدعوة اتصرفت قبل كده'; end if;
  if c.visits > 0 or exists (select 1 from invoices i where i.customer_id = c.id) then raise exception 'الدعوة للعملاء الجداد بس: العميل ده زارنا قبل كده'; end if;
  v_r := p_ref_find(p_key, c.id);
  if v_r is null then raise exception 'الكود أو الرقم ده مش صحيح'; end if;
  if exists (select 1 from customers r where r.id = v_r and r.referred_by = c.id) then raise exception 'مينفعش'; end if;
  update customers set referred_by = v_r where id = c.id;
  select name into v_n from customers where id = v_r;
  return v_n;
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_settlement_preview(p_staff uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return p11_settle_calc(p_staff);
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_statement(p_staff uuid, p_from timestamp with time zone DEFAULT NULL::timestamp with time zone, p_to timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  tz text := my_tz(); pr record;
  v_to timestamptz := coalesce(p_to, now());
  v_from timestamptz := coalesce(p_from, '-infinity'::timestamptz);
  v_start date; v_end date;
  v_open numeric; v_cr numeric; v_db numeric; v_close numeric; v_rows jsonb;
begin
  if not (auth.uid() = p_staff or is_mgr()) then raise exception 'غير مصرح'; end if;
  if auth.uid() = p_staff and not is_mgr() and not has_perm('view_own_finance') then raise exception 'غير مصرح'; end if;
  select id, full_name, role, commission_pct, salary, created_at into pr from profiles where id = p_staff;
  if not found then raise exception 'الموظف غير موجود'; end if;
  v_start := (pr.created_at at time zone tz)::date;
  v_end := ((least(v_to, now())) at time zone tz)::date - 1;   -- نفس منطق الحساب الحالي: اليوم الجاري بيتحسب بكرة

  with e0 as (
    select (g.d at time zone tz) as ts, 'salary'::text as kind,
           ('راتب يوم ' || to_char(g.d, 'YYYY-MM-DD'))::text as label,
           round(coalesce(pr.salary, 0) / extract(day from (date_trunc('month', g.d) + interval '1 month' - interval '1 day')), 2) as credit,
           0::numeric as debit, null::bigint as ref
      from generate_series(v_start::timestamp, v_end::timestamp, interval '1 day') g(d)
     where coalesce(pr.salary, 0) > 0 and (g.d at time zone tz) < v_to /* p19_att_skip */
       and not exists (select 1 from staff_transactions w where w.staff_id = p_staff and w.kind::text = 'bonus' and w.note = 'أجر يوم ' || to_char(g.d, 'YYYY-MM-DD')) /* p24_dedupe */
       and not exists (select 1 from staff_pay_profile pp where pp.staff_id = p_staff and pp.att_from is not null and g.d::date >= pp.att_from and (pp.att_to is null or g.d::date < pp.att_to))
    union all
    select i.created_at, 'commission', 'عمولة فاتورة #' || i.no,
           round((i.total - coalesce((select sum(ii.assistant_cut) from invoice_items ii where ii.invoice_id = i.id), 0) - coalesce((select sum(ii.mat_cost) from invoice_items ii where ii.invoice_id = i.id), 0)) * coalesce(pr.commission_pct, 0) / 100 + inv_comm_adj(i.id, coalesce(pr.commission_pct, 0)), 2),
           0::numeric, i.id
      from invoices i
     where i.barber_id = p_staff and pr.role::text <> 'assistant' and i.created_at < v_to
    union all
    select t.created_at,
           case when t.note like 'أجر يوم%' then 'wage'
                when t.note like 'تسوية ساعات%' or t.note like 'تسوية حضور%' then 'adj'
                when t.kind = 'bonus' then 'deposit'
                when t.kind = 'advance' then 'withdraw' else 'deduction' end,
           coalesce(nullif(t.note, ''), case t.kind when 'bonus' then 'إيداع / مكافأة' when 'advance' then 'سحب' else 'خصم' end),
           case when t.kind = 'bonus' then t.amount else 0::numeric end,
           case when t.kind = 'bonus' then 0::numeric else t.amount end, t.id
      from staff_transactions t where t.staff_id = p_staff and t.amount > 0 and t.created_at < v_to
    union all
    select sp.created_at, 'payout', 'صرف راتب' || coalesce(' — ' || nullif(sp.note, ''), ''), 0::numeric, sp.amount, sp.id
      from salary_payments sp where sp.staff_id = p_staff and sp.created_at < v_to
    union all
    select ss.created_at, 'settle', 'تسوية حساب — ' || ss.reason, 0::numeric, ss.amount, ss.id
      from staff_settlements ss where ss.staff_id = p_staff and ss.salary_payment_id is null and ss.created_at < v_to
  ),
  e as (select e0.*, row_number() over (order by e0.ts, e0.kind, e0.ref) as ord from e0),
  s as (select e.*, sum(e.credit - e.debit) over (order by e.ts, e.ord) as bal from e)
  select coalesce(sum(credit - debit) filter (where ts < v_from), 0),
         coalesce(sum(credit) filter (where ts >= v_from), 0),
         coalesce(sum(debit) filter (where ts >= v_from), 0),
         coalesce(sum(credit - debit), 0),
         coalesce(jsonb_agg(jsonb_build_object('at', ts, 'kind', kind, 'label', label, 'credit', credit, 'debit', debit, 'balance', bal, 'ref', ref)
                            order by ts, ord) filter (where ts >= v_from), '[]'::jsonb)
    into v_open, v_cr, v_db, v_close, v_rows
    from s;

  return jsonb_build_object('staff', jsonb_build_object('id', pr.id, 'name', pr.full_name, 'role', pr.role::text),
    'from', p_from, 'to', v_to, 'opening', v_open, 'credits', v_cr, 'debits', v_db, 'closing', v_close, 'entries', v_rows);
end $function$
;

CREATE OR REPLACE FUNCTION public.staff_summary(p_staff uuid, p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS TABLE(sales numeric, cuts bigint, commission numeric, bonuses numeric, advances numeric, deductions numeric, net numeric, assistant_cuts numeric, salary numeric, who text, assisted bigint)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_s numeric; v_n bigint; v_p numeric; v_b numeric; v_a numeric; v_d numeric; v_c numeric; v_self boolean;
        v_role user_role; v_w numeric := 0; v_sal numeric; v_salp numeric; v_ac numeric; v_as bigint; v_created timestamptz;
begin
  if not (auth.uid() = p_staff or is_mgr()) then raise exception 'غير مصرح'; end if;
  v_self := auth.uid() = p_staff and not is_mgr();
  select pr.role, pr.commission_pct, pr.salary, pr.created_at into v_role, v_p, v_sal, v_created from profiles pr where pr.id = p_staff;
  select coalesce(sum(t.amount) filter (where t.kind='bonus' and coalesce(t.note,'') not like 'أجر يوم%'),0), coalesce(sum(t.amount) filter (where t.kind='advance'),0),
         coalesce(sum(t.amount) filter (where t.kind='deduction'),0), coalesce(sum(t.amount) filter (where t.kind='bonus' and coalesce(t.note,'') like 'أجر يوم%'),0) into v_b, v_a, v_d, v_w
    from staff_transactions t where t.staff_id = p_staff and t.created_at >= p_from and t.created_at < p_to;
  v_salp := case when v_role = 'assistant' then 0 else salary_part_for(p_staff, v_sal, greatest(p_from, v_created), p_to) end; /* p22_wage */
  v_salp := v_salp + v_w;
  if v_role = 'assistant' then
    select count(*) into v_as from invoice_items ii join invoices i on i.id = ii.invoice_id
      where ii.assistant_id = p_staff and i.created_at >= p_from and i.created_at < p_to;
    return query select null::numeric, null::bigint, null::numeric,
      case when v_self and not has_perm('view_own_finance') then null else v_b end,
      case when v_self and not has_perm('view_own_finance') then null else v_a end,
      case when v_self and not has_perm('view_own_finance') then null else v_d end,
      case when v_self and not has_perm('view_own_finance') then null else v_salp + v_b - v_a - v_d end,
      null::numeric,
      case when v_self and not has_perm('view_own_finance') then null else v_salp end,
      'assistant'::text, v_as;
    return;
  end if;
  select coalesce(sum(i.total),0), count(*) into v_s, v_n from invoices i
    where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to;
  select coalesce(sum(ii.assistant_cut),0) into v_ac from invoice_items ii join invoices i on i.id = ii.invoice_id
    where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to;
  v_c := (v_s - v_ac - coalesce((select sum(ii.unit_price * ii.qty) from invoice_items ii join invoices i on i.id = ii.invoice_id
        where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to and ii.item_type = 'service' and ii.item_id = 0 and ii.name = 'خدمة خارج المحل'), 0) - coalesce((select sum(ii.mat_cost) from invoice_items ii join invoices i on i.id = ii.invoice_id where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to), 0)) * coalesce(v_p,0) / 100 + coalesce((select sum(inv_comm_adj(i.id, coalesce(v_p,0))) from invoices i where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to), 0);
  return query select
    case when v_self and not has_perm('view_own_sales') then null else v_s end,
    case when v_self and not has_perm('view_own_sales') then null else v_n end,
    case when v_self and not has_perm('view_own_commission') then null else v_c end,
    case when v_self and not has_perm('view_own_finance') then null else v_b end,
    case when v_self and not has_perm('view_own_finance') then null else v_a end,
    case when v_self and not has_perm('view_own_finance') then null else v_d end,
    case when v_self and not (has_perm('view_own_finance') and has_perm('view_own_commission')) then null else v_c + v_salp + v_b - v_a - v_d end,
    case when v_self and not has_perm('view_own_commission') then null else v_ac end,
    case when v_self and not has_perm('view_own_finance') then null else v_salp end, v_role::text, null::bigint;
end $function$
;

CREATE OR REPLACE FUNCTION public.start_service(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; v_code text; v_day date;
begin
  if not (can_use_pos() or has_perm('manage_appts') or is_mgr() or (p11_cfg_bool('barber_can_start', true) and p15_can_touch(p_id))) then
    raise exception 'غير مصرح'; end if;
  select * into a from appointments where id = p_id for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if not (a.status::text = 'checked_in' or (a.status::text = 'upcoming' and a.called_at is not null)) then
    raise exception 'نادي على العميل الأول'; end if;
  begin
    update appointments set status = 'in_service' where id = p_id;
  exception when unique_violation then
    select coalesce(t.ticket_code, '#' || t.ticket_no::text), t.day into v_code, v_day
      from appointments t where t.barber_id = a.barber_id and t.status::text = 'in_service' and t.id <> p_id limit 1;
    raise exception 'الحلاق لسه معاه عميل على الكرسي (% — يوم %). اضغط «انتهت» أو «دفع» له الأول، وبعدها ابدأ اللي بعده', coalesce(v_code, '—'), coalesce(v_day::text, '—');
  end;
end $function$
;

CREATE OR REPLACE FUNCTION public.store_cancel(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers;
begin
  select * into c from customers where user_id = auth.uid();
  if not found then raise exception 'غير مصرح'; end if;
  update product_reserves set status = 'cancelled', updated_at = now() where id = p_id and customer_id = c.id and status in ('pending','ready');
  if not found then raise exception 'الحجز مش موجود أو اتقفل'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.store_list()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'price', price, 'stock', stock) order by name)
    from products where active and not coalesce(archived,false) and stock > 0 and price > 0), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.store_my()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers;
begin
  select * into c from customers where user_id = auth.uid();
  if not found then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', p.name, 'price', p.price, 'qty', r.qty, 'status', r.status, 'at', r.created_at) order by r.id desc)
    from (select * from product_reserves where customer_id = c.id order by id desc limit 20) r join products p on p.id = r.product_id), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.store_reserve(p_product bigint, p_qty integer DEFAULT 1, p_note text DEFAULT NULL::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; p products; v_id bigint;
begin
  if auth.uid() is null then raise exception 'غير مصرح'; end if;
  select * into c from customers where user_id = auth.uid();
  if not found then raise exception 'سجّل دخولك الأول'; end if;
  perform pg_advisory_xact_lock(hashtext('pr' || c.id::text));
  select * into p from products where id = p_product and active and not coalesce(archived,false);
  if not found then raise exception 'المنتج مش متاح'; end if;
  if p_qty is null or p_qty < 1 or p_qty > 5 then raise exception 'الكمية من 1 لـ 5'; end if;
  if p.stock < p_qty then raise exception 'المتاح % بس', p.stock; end if;
  if (select count(*) from product_reserves where customer_id = c.id and status in ('pending','ready')) >= 3 then
    raise exception 'عندك 3 حجوزات مفتوحة. استلمهم أو الغي واحد الأول'; end if;
  insert into product_reserves(customer_id, product_id, qty, note) values (c.id, p.id, p_qty, nullif(left(btrim(coalesce(p_note,'')),120),'')) returning id into v_id;
  begin
    perform push_send(coalesce((select array_agg(pr.id) from profiles pr where pr.role in ('owner','manager','cashier')), '{}'::uuid[]), 'حجز منتج جديد', c.name || ' حجز ' || p.name || ' × ' || p_qty, null, 'store-' || v_id, false);
  exception when others then null; end;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.store_reserve_set(p_id bigint, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (coalesce(is_mgr(),false) or coalesce(can_use_pos(),false)) then raise exception 'غير مصرح'; end if;
  if p_status not in ('ready','picked','cancelled') then raise exception 'حالة غير صحيحة'; end if;
  update product_reserves set status = p_status, updated_at = now(), updated_by = auth.uid() where id = p_id and status in ('pending','ready');
  if not found then raise exception 'الحجز مش موجود أو اتقفل'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.store_reserves_open()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (coalesce(is_mgr(),false) or coalesce(can_use_pos(),false)) then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'customer', c.name, 'phone', c.phone, 'product', p.name, 'price', p.price, 'stock', p.stock, 'qty', r.qty, 'status', r.status, 'note', r.note, 'at', r.created_at) order by r.id)
    from product_reserves r join customers c on c.id = r.customer_id join products p on p.id = r.product_id where r.status in ('pending','ready')), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.submit_pay_claim(p_appt bigint, p_ref text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; r text := nullif(btrim(coalesce(p_ref,'')), ''); b jsonb; v_amt numeric;
begin
  if auth.uid() is null then raise exception 'سجّل دخول الأول'; end if;
  select * into a from appointments where id = p_appt;
  if not found or not exists (select 1 from customers c where c.id = a.customer_id and c.user_id = auth.uid()) then
    raise exception 'التذكرة مش بتاعتك'; end if;
  if a.status::text not in ('checked_in','in_service','done') then raise exception 'الدفع بعد بدء الخدمة'; end if;
  if exists (select 1 from invoices where appointment_id = p_appt) then raise exception 'التذكرة دي اتدفعت بالفعل'; end if;
  if r is null or char_length(r) < 4 or char_length(r) > 40 then raise exception 'اكتب رقم العملية من رسالة فودافون كاش (4 خانات على الأقل)'; end if;
  if exists (select 1 from invoices where pay_channel = 'vodafone_cash' and lower(btrim(pay_ref)) = lower(r)) then
    raise exception 'رقم العملية ده اتسجّل قبل كده'; end if;
  b := ticket_bill(p_appt); v_amt := coalesce((b->>'total')::numeric, 0);
  if v_amt <= 0 then raise exception 'مفيش مبلغ مطلوب على التذكرة'; end if;
  delete from pay_claims where appointment_id = p_appt and status = 'rejected';
  begin
    insert into pay_claims(appointment_id, customer_id, amount, ref) values (p_appt, a.customer_id, v_amt, r)
    on conflict (appointment_id) where status = 'pending' do update set ref = excluded.ref, amount = excluded.amount, created_at = now();
  exception when unique_violation then
    raise exception 'رقم العملية ده مبلّغ عنه قبل كده';
  end;
  return jsonb_build_object('status','pending','ref',r,'amount',v_amt);
end $function$
;

CREATE OR REPLACE FUNCTION public.submit_pay_proof(p_appt bigint, p_customer bigint, p_total numeric, p_vf text, p_ref text, p_amount numeric, p_to text, p_paid_at timestamp with time zone, p_receipt_ok boolean, p_path text, p_hash text, p_ocr jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.taken_slots(p_day date)
 RETURNS TABLE(barber_id uuid, starts_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select barber_id, starts_at from appointments
   where status not in ('cancelled','done')
     and starts_at >= p_day and starts_at < p_day + 1 $function$
;

CREATE OR REPLACE FUNCTION public.targets_overview()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('staff_id', pr.id, 'name', pr.full_name,
                          'items', p13_progress(pr.id, true)) order by pr.full_name)
                     from profiles pr where pr.role::text = 'barber'), '[]'::jsonb);
end $function$
;

CREATE OR REPLACE FUNCTION public.ticket_bill(p_id bigint, p_phone text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; ok boolean; inv invoices; v_sum numeric; v_save numeric := 0; v_fee numeric := 0; v_mult numeric := p11_cfg_num('urgent_multiplier', 2);
begin
  select * into a from appointments where id = p_id;
  if not found then return null; end if;
  ok := is_mgr() or has_perm('manage_appts') or can_use_pos()
     or exists (select 1 from customers c where c.id = a.customer_id and (c.user_id = auth.uid()
                or (p_phone is not null and c.phone = regexp_replace(p_phone, '\D', '', 'g'))));
  if not ok then return null; end if;
  select * into inv from invoices where appointment_id = p_id order by id desc limit 1;
  if found then
    return jsonb_build_object('paid', true, 'subtotal', inv.subtotal, 'discount', inv.discount, 'extra', inv.extra_paid, 'total', inv.total);
  end if;
  select coalesce(sum(sv.price), 0) into v_sum from appointment_services s join services sv on sv.id = s.service_id where s.appointment_id = p_id;
  if a.bundle_id is not null then v_save := coalesce(bundle_saving(a.bundle_id), 0); end if;
  if a.is_urgent and a.urgent_state = 'approved' then v_fee := v_sum * (v_mult - 1); end if;
  return jsonb_build_object('paid', false, 'subtotal', v_sum + v_fee, 'discount', v_save, 'urgent_fee', v_fee, 'total', greatest(v_sum + v_fee - v_save, 0));
end $function$
;

CREATE OR REPLACE FUNCTION public.ticket_bundle(p_id bigint, p_phone text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a appointments; ok boolean; j jsonb;
begin
  select * into a from appointments where id = p_id;
  if not found or a.bundle_id is null then return null; end if;
  ok := is_mgr() or has_perm('manage_appts') or can_use_pos()
     or exists (select 1 from customers c where c.id = a.customer_id and (c.user_id = auth.uid()
                or (p_phone is not null and c.phone = regexp_replace(p_phone, '\D', '', 'g'))));
  if not ok then return null; end if;
  select jsonb_build_object('id', b.id, 'name', b.name, 'price', b.price, 'full', b.price + bundle_saving(b.id), 'saving', bundle_saving(b.id),
           'service_ids', coalesce((select jsonb_agg(bi.service_id order by bi.service_id) from bundle_items bi where bi.bundle_id = b.id), '[]'::jsonb),
           'slots', coalesce((select jsonb_agg(jsonb_build_object('group', bs.group_name,
                      'option_ids', (select coalesce(jsonb_agg(sv.id order by sv.id), '[]'::jsonb) from services sv where sv.group_name = bs.group_name and sv.active)) order by bs.group_name)
                      from bundle_slots bs where bs.bundle_id = b.id), '[]'::jsonb))
    into j from bundles b where b.id = a.bundle_id;
  return j;
end $function$
;

CREATE OR REPLACE FUNCTION public.ticket_eta(p_id bigint, p_state text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_state not in ('on_way','arrived') then raise exception 'حالة غير صحيحة'; end if;
  update appointments a set eta = p_state, status = a.status
   where a.id = p_id and a.called_at is not null and a.status in ('upcoming','checked_in')
     and a.customer_id in (select c.id from customers c where c.user_id = auth.uid());
  if not found then raise exception 'لسه ما اتنادش عليك'; end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.tickets_awaiting_payment(p_day date DEFAULT NULL::date)
 RETURNS TABLE(id bigint, ticket_code text, ticket_no integer, barber_id uuid, barber_name text, customer_id bigint, customer_name text, finished_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.id, coalesce(a.ticket_code, '#' || a.ticket_no), a.ticket_no, a.barber_id, p.full_name, a.customer_id, c.name, a.finished_at
    from appointments a left join profiles p on p.id = a.barber_id left join customers c on c.id = a.customer_id
   where (can_use_pos() or is_mgr()) and a.status = 'done'
     and a.day = coalesce(p_day, biz_today())
     and not exists (select 1 from invoices i where i.appointment_id = a.id)
   order by a.finished_at nulls last, a.id
$function$
;

CREATE OR REPLACE FUNCTION public.trg_adw_att()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare tz text := my_tz();
begin
  begin
    if TG_OP = 'DELETE' then
      perform adw_sync(OLD.staff_id, (OLD.check_in at time zone tz)::date);
    else
      perform adw_sync(NEW.staff_id, (NEW.check_in at time zone tz)::date);
      if TG_OP = 'UPDATE' and (OLD.check_in at time zone tz)::date <> (NEW.check_in at time zone tz)::date then
        perform adw_sync(OLD.staff_id, (OLD.check_in at time zone tz)::date);
      end if;
    end if;
  exception when others then
    raise warning 'adw attendance: %', sqlerrm;
  end;
  if TG_OP = 'DELETE' then return OLD; end if;
  return NEW;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_biz_stamp()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare sh int := biz_shift_days(); today date := (now() at time zone my_tz())::date; nat date := biz_natural_day(); od date; j jsonb; o jsonb; fresh boolean;
begin
  if sh = 0 then return new; end if;
  select day into od from business_days where closed_at is null limit 1;
  j := to_jsonb(new);
  fresh := (j->>'created_at') is null or ((j->>'created_at')::timestamptz between now() - interval '2 minutes' and now() + interval '2 minutes');
  if not fresh then return new; end if;
  o := jsonb_build_object('created_at', biz_stamp(coalesce(new.created_at, now())));
  if TG_TABLE_NAME = 'expenses' and (j->>'spent_on')::date in (today, nat) then o := o || jsonb_build_object('spent_on', od); end if;
  if TG_TABLE_NAME = 'cash_moves' and (j->>'day')::date in (today, nat) then o := o || jsonb_build_object('day', od); end if;
  if TG_TABLE_NAME = 'purchases' and (j->>'bought_on')::date in (today, nat) then o := o || jsonb_build_object('bought_on', od); end if;
  if TG_TABLE_NAME in ('supplier_payments','salary_payments') and (j->>'paid_on')::date in (today, nat) then o := o || jsonb_build_object('paid_on', od); end if;
  new := jsonb_populate_record(new, o);
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_cphones_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if exists (select 1 from customers c where c.phone = new.phone and c.id <> new.customer_id) then
    raise exception 'الرقم ده مسجل كعميل مستقل. ادمجه الأول';
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_customers_alias_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare v_n text;
begin
  if new.phone is not null and new.phone <> '' and exists (select 1 from customer_phones p where p.phone = new.phone and p.customer_id is distinct from new.id) then
    select c.name into v_n from customers c join customer_phones p on p.customer_id = c.id where p.phone = new.phone;
    raise exception 'الرقم ده رقم تاني للعميل %. استخدمه من حسابه', v_n;
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_customers_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if current_user in ('authenticated','anon')
     and (new.points is distinct from old.points or new.lifetime_points is distinct from old.lifetime_points or new.visits is distinct from old.visits) then
    raise exception 'النقاط والزيارات بتتعدّل من خلال العمليات (بيع / تعديل نقاط) بس';
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_customers_guard_ins()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if current_user in ('authenticated','anon') then
    if coalesce(new.points,0) <> 0 or coalesce(new.lifetime_points,0) <> 0 or coalesce(new.visits,0) <> 0 then
      raise exception 'العميل الجديد لازم يبدأ بصفر نقاط وزيارات';
    end if;
    if new.user_id is not null and new.user_id is distinct from auth.uid() then
      raise exception 'مينفعش تربط عميل بحساب مستخدم تاني';
    end if;
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_feedback_reply()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.customer_id is not null and new.reply is not null and btrim(new.reply) <> '' and new.reply is distinct from old.reply then
    insert into customer_notifications(customer_id, kind, title, body) values (new.customer_id, 'feedback_reply', 'رد من الإدارة 💬', left(new.reply, 140));
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_item_comm_snap()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.item_type = 'service' and new.comm_pct is null then
    select s.comm_pct into new.comm_pct from services s where s.id = new.item_id;
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_late_req_decided()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_bn text; v_uid uuid; v_t text; v_b text; a record;
begin
  begin
    if old.status <> 'pending' or new.status = 'pending' or new.status = 'cancelled' then return new; end if;
    select full_name into v_bn from profiles where id = new.barber_id;
    if new.status = 'approved' then
      select ticket_no, ticket_code into a from appointments where id = new.appointment_id;
      v_t := 'اتقبل طلبك ✅';
      v_b := 'الحلاق ' || coalesce(v_bn,'') || ' — ' || push_period(new.period) || ' ' || new.day || '. تذكرتك رقم ' || coalesce(a.ticket_code, a.ticket_no::text, '-')
             || '. الدور المتوقع ' || p20_fmt_time(new.est_start) || ' والحلاق بيخلّص ' || p20_fmt_time(new.shift_end)
             || coalesce('. ملاحظة المالك: ' || new.decision_note, '');
    elsif new.status = 'rejected' then
      v_t := 'اترفض طلبك ❌';
      v_b := 'السبب: ' || coalesce(new.decision_note, '-') || '. الحلاق ' || coalesce(v_bn,'') || ' بيخلّص الساعة ' || p20_fmt_time(new.shift_end)
             || ' والدور المتوقع ليك كان ' || p20_fmt_time(new.est_start) || '. تقدر تحجز في فترة تانية أو مع حلاق تاني.';
    else
      v_t := 'انتهى وقت طلبك';
      v_b := 'ما اتردّش على طلبك في الوقت المناسب. تقدر تحجز من جديد.';
    end if;
    insert into customer_notifications(customer_id, appointment_id, kind, title, body)
    values (new.customer_id, case when new.status = 'approved' then new.appointment_id end, 'late_' || new.status, v_t, v_b) on conflict do nothing;
    select user_id into v_uid from customers where id = new.customer_id;
    if v_uid is not null then perform push_send(array[v_uid], v_t, v_b, 'queue', 'late-' || new.id, true); end if;
  exception when others then raise warning 'late decided notify: %', sqlerrm;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_late_req_new()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c record; v_bn text;
begin
  begin
    select name, phone into c from customers where id = new.customer_id;
    select full_name into v_bn from profiles where id = new.barber_id;
    perform push_send(push_staff_ids('{}'::text[], 'approve_late_booking', null),
      'طلب حجز بعد نهاية الشغل ⏰',
      coalesce(c.name,'') || ' · ' || coalesce(c.phone,'') || ' — عند ' || coalesce(v_bn,'') || ' (' || push_period(new.period) || ' ' || new.day || '). '
        || new.reason || coalesce(' — ملاحظته: ' || new.customer_note, ''),
      'home', 'late-' || new.id, true);
  exception when others then null;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_material_apply()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare m materials; v_pstock int; v_need numeric; v_k int; v_avail int; v_open numeric;
begin
  -- استهلاك الخدمات: من بضاعة المحل (لو المفتاح القديم svc_deducts_stock شغّال بيخصم من المخزون زي الأول)
  if new.reason in ('service', 'service_option', 'service_void', 'service_option_void') and not p11_cfg_bool('svc_deducts_stock', true) then
    update materials set shop_qty = shop_qty + new.qty where id = new.material_id;
    return new;
  end if;
  if new.reason = 'shop_count' then
    update materials set shop_qty = shop_qty + new.qty where id = new.material_id;
    return new;
  end if;
  if new.reason = 'shop_issue' then
    update materials set shop_qty = shop_qty - new.qty where id = new.material_id;   -- qty سالب = زيادة في المحل
  end if;
  select * into m from materials where id = new.material_id for update;
  if m.product_id is null then
    update materials set stock = stock + new.qty where id = new.material_id;
    return new;
  end if;
  select stock into v_pstock from products where id = m.product_id for update;
  v_open := m.open_qty;
  if new.qty < 0 then
    v_need := -new.qty;
    if v_open >= v_need then
      v_open := v_open - v_need;
    else
      v_k := ceil((v_need - v_open) / m.pack_size)::int;
      v_avail := least(v_k, v_pstock);
      if v_avail > 0 then
        update products set stock = stock - v_avail where id = m.product_id;
        insert into stock_movements(product_id, qty, reason) values (m.product_id, -v_avail, 'service_open');
        v_pstock := v_pstock - v_avail;
      end if;
      v_open := greatest(v_open + v_avail * m.pack_size - v_need, 0);
    end if;
  else
    v_open := v_open + new.qty;
    if v_open >= m.pack_size then
      v_k := floor(v_open / m.pack_size)::int;
      update products set stock = stock + v_k where id = m.product_id;
      insert into stock_movements(product_id, qty, reason) values (m.product_id, v_k, 'service_void');
      v_pstock := v_pstock + v_k;
      v_open := v_open - v_k * m.pack_size;
    end if;
  end if;
  update materials set open_qty = v_open, stock = v_pstock * pack_size + v_open where id = m.id;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_material_immutable()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$ begin raise exception 'سجل حركة الخامات مايتعدّلش — سجّل حركة عكسية'; end $function$
;

CREATE OR REPLACE FUNCTION public.trg_material_linked_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.reason in ('restock', 'count', 'initial') and exists (select 1 from materials where id = new.material_id and product_id is not null) then
    raise exception 'الخامة دي مربوطة بصنف في المخزون: ورّد أو اجرد من شاشة المخزون';
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_material_return()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if old.item_type = 'service' then
    insert into material_movements(material_id, qty, reason, invoice_id, invoice_item_id, created_by)
    select mm.material_id, -sum(mm.qty), 'service_void', old.invoice_id, old.id, auth.uid()
      from material_movements mm where mm.invoice_item_id = old.id
     group by mm.material_id having sum(mm.qty) <> 0;
  end if;
  return old;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_material_use()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_cost numeric := 0; v_mult numeric; rg record; mr record; v_need numeric; v_take numeric; v_first bigint; v_shop boolean := not p11_cfg_bool('svc_deducts_stock', true);
begin
  if new.item_type = 'service' then
    v_mult := greatest(coalesce(new.qty, 1), 1);
    insert into material_movements(material_id, qty, reason, invoice_id, invoice_item_id, created_by)
    select sm.material_id, -(sm.qty * v_mult), 'service', new.invoice_id, new.id, auth.uid()
      from service_materials sm join materials m on m.id = sm.material_id and m.active
     where sm.service_id = new.item_id and coalesce(btrim(m.group_name), '') = '';
    select coalesce(sum(round(m.cost * sm.qty * v_mult, 2)), 0) into v_cost
      from service_materials sm join materials m on m.id = sm.material_id and m.active and m.cost_in_commission
     where sm.service_id = new.item_id and coalesce(btrim(m.group_name), '') = '';
    for rg in select btrim(m.group_name) as gn, max(sm.qty) * v_mult as need
               from service_materials sm join materials m on m.id = sm.material_id and m.active
              where sm.service_id = new.item_id and coalesce(btrim(m.group_name), '') <> '' group by btrim(m.group_name) loop
      v_need := rg.need; v_first := null;
      for mr in select id, greatest(case when v_shop then shop_qty else stock end, 0) as avail, cost, cost_in_commission from materials
                where active and not coalesce(archived, false) and btrim(group_name) = rg.gn
                order by ((case when v_shop then shop_qty else stock end) >= v_need) desc, ((case when v_shop then shop_qty else stock end) > 0) desc, id loop
        if v_first is null then v_first := mr.id; end if;
        exit when v_need <= 0;
        v_take := least(v_need, mr.avail);
        if v_take > 0 then
          insert into material_movements(material_id, qty, reason, invoice_id, invoice_item_id, created_by)
            values (mr.id, -v_take, 'service', new.invoice_id, new.id, auth.uid());
          if mr.cost_in_commission then v_cost := v_cost + round(mr.cost * v_take, 2); end if;
          v_need := v_need - v_take;
        end if;
      end loop;
      if v_need > 0 and v_first is not null then
        insert into material_movements(material_id, qty, reason, invoice_id, invoice_item_id, created_by)
          values (v_first, -v_need, 'service', new.invoice_id, new.id, auth.uid());
        select case when cost_in_commission then round(cost * v_need, 2) else 0 end into v_take from materials where id = v_first;
        v_cost := v_cost + coalesce(v_take, 0);
      end if;
    end loop;
    if v_cost > 0 then
      update invoice_items set mat_cost = mat_cost + least(v_cost, greatest(coalesce(new.unit_price, 0) * v_mult, 0)) where id = new.id;
    end if;
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_mm_unit_cost()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  if new.unit_cost is null then
    if new.reason in ('service_void', 'service_option_void') and new.invoice_id is not null then
      select o.unit_cost into new.unit_cost from material_movements o
       where o.invoice_id = new.invoice_id and o.material_id = new.material_id and o.reason in ('service', 'service_option')
       order by o.id desc limit 1;
    end if;
    if new.unit_cost is null then select m.cost into new.unit_cost from materials m where m.id = new.material_id; end if;
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_product_sync_material()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  update materials set stock = new.stock * pack_size + open_qty, cost = round(new.cost / pack_size, 3) where product_id = new.id;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_push_ann()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  begin
    if new.active is not false then
      perform push_send(array(select id from profiles where role::text<>'customer' and id is distinct from new.created_by and id is distinct from auth.uid()),
        '📢 '||new.title, left(coalesce(new.body,''),140), 'ann', 'ann-'||new.id, false);
    end if;
  exception when others then null;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_push_appt_new()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_name text; v_staff uuid[]; v_b uuid[]; v_msg text;
begin
  begin
    select name into v_name from customers where id=new.customer_id;
    v_msg := coalesce(v_name,'عميل')||' · دور #'||coalesce(new.ticket_no::text,'-')||' · '||push_period(new.period::text)||' '||coalesce(new.day::text,'');
    v_staff := push_staff_ids(array['cashier'], null, auth.uid());
    perform push_send(v_staff, 'حجز جديد 🔔', v_msg, 'appts', 'appt-'||new.id, true);
    v_b := push_barber_ids(new.barber_id, v_staff);
    perform push_send(v_b, 'حجز جديد عندك 🔔', v_msg, 'me', 'appt-'||new.id, true);
  exception when others then null;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_push_appt_upd()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_name text; v_uid uuid; v_staff uuid[]; v_b uuid[]; v_t text; v_by_customer boolean;
begin
  begin
    select name, user_id into v_name, v_uid from customers where id=new.customer_id;
    v_name := coalesce(v_name,'عميل');
    v_staff := push_staff_ids(array['cashier'], null, auth.uid());
    v_b := push_barber_ids(new.barber_id, v_staff);
    v_by_customer := auth.uid() is null or auth.uid() is not distinct from v_uid;

    if new.eta is distinct from old.eta and new.eta is not null then
      v_t := case when new.eta='arrived' then 'العميل وصل ✅' else 'العميل في الطريق 🚶' end;
      perform push_send(v_staff, v_t, v_name||' · دور #'||coalesce(new.ticket_no::text,'-'), 'appts', 'eta-'||new.id, new.eta='arrived');
      perform push_send(v_b, v_t, v_name||' · دور #'||coalesce(new.ticket_no::text,'-'), 'me', 'eta-'||new.id, new.eta='arrived');
    end if;

    if old.called_at is null and new.called_at is not null and v_uid is not null then
      perform push_send(array[v_uid], 'اتنادى عليك 🔔', 'تعالى دلوقتي، دورك #'||coalesce(new.ticket_no::text,'-')||' وصل', 'queue', 'called-'||new.id, true);
    end if;

    if old.finished_at is null and new.finished_at is not null then
      perform push_send(v_staff, 'خلّص وجاهز للدفع 💰', v_name||' · دور #'||coalesce(new.ticket_no::text,'-'), 'pos', 'fin-'||new.id, true);
    end if;

    if new.status is distinct from old.status then
      if new.status='no_show' and v_uid is not null then
        perform push_send(array[v_uid], 'اتلغى دورك', 'لأنك ما حضرتش في الميعاد. تقدر تحجز دور جديد.', 'queue', 'st-'||new.id, false);
      elsif new.status='cancelled' then
        if v_by_customer then
          perform push_send(v_staff, 'عميل ألغى حجزه', v_name||' · دور #'||coalesce(new.ticket_no::text,'-'), 'appts', 'st-'||new.id, false);
          perform push_send(v_b, 'عميل ألغى حجزه', v_name||' · دور #'||coalesce(new.ticket_no::text,'-'), 'me', 'st-'||new.id, false);
        elsif v_uid is not null then
          perform push_send(array[v_uid], 'اتلغى حجزك', 'لو ده بالغلط كلّم الصالون.', 'queue', 'st-'||new.id, false);
        end if;
      elsif new.status='done' and v_uid is not null then
        perform push_send(array[v_uid], 'شكرًا لزيارتك 🙏', 'قيّم تجربتك واكسب نقاط هدية.', 'queue', 'st-'||new.id, false);
      end if;
    end if;
  exception when others then null;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_push_disc_dec()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  begin
    if new.requested_by is distinct from auth.uid() then
      perform push_send(array[new.requested_by],
        case when new.status='approved' then 'اتوافق على الخصم ✅' else 'اترفض الخصم ❌' end,
        'كرسي '||coalesce(new.chair::text,'-')||' · '||round(new.pct,1)::text||'%', 'pos', 'disc-'||new.id, true);
    end if;
  exception when others then null;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_push_disc_new()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  begin
    perform push_send(push_staff_ids('{}'::text[], 'approve_discount', new.requested_by),
      'طلب خصم '||round(new.pct,1)::text||'% 🏷️',
      'كرسي '||coalesce(new.chair::text,'-')||coalesce(' · '||nullif(new.reason,''),''), 'home', 'disc-'||new.id, true);
  exception when others then null;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_push_stock()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  begin
    if old.stock > old.min_stock and new.stock <= new.min_stock then
      perform push_send(push_staff_ids('{}'::text[], 'restock', auth.uid()), 'مخزون قليل 📦', new.name||' — فاضل '||new.stock||' قطعة', 'stock', 'stock-'||new.id, false);
    end if;
  exception when others then null;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_referral_award()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; v_pts int := p_ref_cfg('referral_points',50)::int; v_rp int := p_ref_cfg('referral_referrer_points', p_ref_cfg('referral_points',50))::int;
        v_min numeric := p_ref_cfg('referral_min_total',0); v_max int := p_ref_cfg('referral_max_per_customer',0)::int;
begin
  begin
    if new.customer_id is null or coalesce(new.total,0) <= 0 or coalesce(old.total,0) > 0 then return new; end if;
    if not p_ref_on() or not p11_cfg_bool('ff_loyalty', true) then return new; end if;
    if new.total < v_min then return new; end if;
    select * into c from customers where id = new.customer_id for update;
    if c.referred_by is null or c.referral_rewarded_at is not null then return new; end if;
    -- عميل قديم (له فاتورة سابقة): مفيش نقاط
    if exists (select 1 from invoices i where i.customer_id = c.id and i.id <> new.id and i.settles_invoice is null and (i.total > 0 or i.unpaid > 0) and i.created_at <= new.created_at) then return new; end if;
    if not exists (select 1 from customers where id = c.referred_by) then return new; end if;
    if v_max > 0 and (select count(*) from customers x where x.referred_by = c.referred_by and x.referral_rewarded_at is not null) >= v_max then return new; end if;
    update customers set referral_rewarded_at = now() where id = c.id;
    if v_pts > 0 then perform add_points(c.id, v_pts, 'referral', new.id, 'هدية دعوة'); end if;
    if v_rp > 0 then perform add_points(c.referred_by, v_rp, 'referral', new.id, 'مكافأة دعوة ' || c.name); end if;
  exception when others then
    raise warning 'referral award: %', sqlerrm;
  end;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.trg_settings_log()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if tg_op='INSERT' or new.value is distinct from old.value then
    insert into settings_history(key,old_value,new_value,reason)
    values (new.key, case when tg_op='UPDATE' then old.value end, new.value, nullif(current_setting('app.reason', true), ''));
  end if;
  return new;
end $function$
;

CREATE OR REPLACE FUNCTION public.tryon_finish(p_id bigint, p_ok boolean, p_err text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  update tryon_log set ok = p_ok, err = left(p_err, 300) where id = p_id $function$
;

CREATE OR REPLACE FUNCTION public.tryon_reserve(p_customer bigint, p_style text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c customers; v_tz text := my_tz(); v_today date; v_lim_c int; v_lim_g int; v_nc int; v_ng int; v_id bigint;
begin
  select * into c from customers where id = p_customer;
  if not found then raise exception 'مفيش حساب عميل'; end if;
  if coalesce((select value #>> '{}' from app_settings where key = 'tryon_enabled'), 'true') = 'false' then raise exception 'تجربة القصة متوقفة دلوقتي'; end if;
  if c.guardian_id is not null or (c.birthday is not null and c.birthday > (current_date - interval '18 years')::date) then
    raise exception 'الخدمة دي للكبار (18+) بس';
  end if;
  v_lim_c := coalesce(nullif((select value #>> '{}' from app_settings where key = 'tryon_daily_customer'), '')::int, 2);
  v_lim_g := coalesce(nullif((select value #>> '{}' from app_settings where key = 'tryon_daily_global'), '')::int, 150);
  v_today := (now() at time zone v_tz)::date;
  perform pg_advisory_xact_lock(hashtext('tryon_reserve'));
  select count(*) filter (where customer_id = p_customer), count(*) into v_nc, v_ng
    from tryon_log where (created_at at time zone v_tz)::date = v_today and ok is distinct from false;
  if v_nc >= v_lim_c then raise exception 'وصلت للحد اليومي للتجربة (% مرات). جرّب بكرة', v_lim_c; end if;
  if v_ng >= v_lim_g then raise exception 'الخدمة وصلت للحد اليومي، جرّب بكرة'; end if;
  insert into tryon_log(customer_id, style) values (p_customer, left(coalesce(p_style, ''), 60)) returning id into v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.urgent_board()
 RETURNS TABLE(id bigint, ticket_code text, state text, status text, barber_id uuid, barber_name text, customer_name text, services text, urgent_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.id, a.ticket_code, a.urgent_state, a.status::text, a.barber_id, pr.full_name, c.name,
         coalesce((select string_agg(sv.name, ' + ') from appointment_services x join services sv on sv.id = x.service_id where x.appointment_id = a.id), ''),
         a.urgent_at
    from appointments a left join customers c on c.id = a.customer_id left join profiles pr on pr.id = a.barber_id
   where a.day = biz_today() and a.urgent_state in ('requested', 'approved')
     and a.status::text in ('upcoming', 'checked_in', 'in_service')
     and (is_mgr() or has_perm('manage_appts') or can_use_pos() or a.barber_id = auth.uid())
   order by (a.urgent_state = 'requested') desc, a.urgent_at
$function$
;

CREATE OR REPLACE FUNCTION public.violation_add(p_staff uuid, p_kind text, p_major boolean, p_date date, p_details text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id bigint;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if length(btrim(coalesce(p_details, ''))) < 5 then raise exception 'اكتب وقائع المخالفة'; end if;
  if p_date is null or p_date > (now() at time zone my_tz())::date then raise exception 'تاريخ المخالفة غلط'; end if;
  insert into staff_violations(staff_id, kind, major, occurred_on, details) values (p_staff, p_kind, coalesce(p_major, false), p_date, btrim(p_details)) returning id into v_id;
  return v_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.violation_decide(p_id bigint, p_decision text, p_amount numeric DEFAULT 0, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v staff_violations; v_tx bigint; v_cap numeric := nullif((select value #>> '{}' from app_settings where key = 'penalty_cap_monthly'), '')::numeric; v_month numeric;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  if p_decision not in ('none', 'warning', 'final_warning', 'financial', 'cancel_incentive') then raise exception 'قرار غير معروف'; end if;
  select * into v from staff_violations where id = p_id for update;
  if not found then raise exception 'المخالفة مش موجودة'; end if;
  if v.status = 'decided' then raise exception 'المخالفة اتحسمت قبل كده (جزاء واحد بس للواقعة)'; end if;
  if v.status <> 'heard' then raise exception 'لازم تسمع رد الحلاق الأول'; end if;
  if p_decision = 'cancel_incentive' and not v.major then raise exception 'إلغاء الحافز للمخالفات الكبيرة بس'; end if;
  if p_decision = 'financial' then
    if coalesce(p_amount, 0) <= 0 then raise exception 'اكتب مبلغ الجزاء'; end if;
    if v_cap is not null then
      select coalesce(sum(penalty_amount), 0) into v_month from staff_violations
       where staff_id = v.staff_id and decision = 'financial' and date_trunc('month', decided_at) = date_trunc('month', now());
      if v_month + p_amount > v_cap then raise exception 'الجزاء بيعدّي الحد الشهري المسموح (%)', v_cap; end if;
    end if;
    insert into staff_transactions(staff_id, kind, amount, note) values (v.staff_id, 'deduction', p_amount, 'جزاء مالي — مخالفة #' || p_id || coalesce(' — ' || nullif(btrim(p_note), ''), '')) returning id into v_tx;
  end if;
  update staff_violations set decision = p_decision, penalty_amount = case when p_decision = 'financial' then p_amount else 0 end,
         decision_note = nullif(btrim(coalesce(p_note, '')), ''), decided_by = auth.uid(), decided_at = now(), status = 'decided', tx_id = v_tx where id = p_id;
  return jsonb_build_object('ok', true, 'decision', p_decision, 'tx_id', v_tx);
end $function$
;

CREATE OR REPLACE FUNCTION public.violation_hear(p_id bigint, p_response text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v staff_violations;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select * into v from staff_violations where id = p_id for update;
  if not found then raise exception 'المخالفة مش موجودة'; end if;
  if v.status = 'decided' then raise exception 'المخالفة اتحسمت'; end if;
  if length(btrim(coalesce(p_response, ''))) < 2 then raise exception 'اكتب رد الحلاق (أو اكتب إنه رفض الرد)'; end if;
  update staff_violations set staff_response = btrim(p_response), heard_at = now(), status = 'heard' where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.void_purchase(p_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r record;
begin
  if not is_owner() then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from purchases p where p.id = p_id) then raise exception 'فاتورة الشراء مش موجودة'; end if;
  for r in select x.product_id, x.qty from purchase_items x where x.purchase_id = p_id and x.product_id is not null loop
    update products set stock = stock - r.qty::int where id = r.product_id;
    insert into stock_movements(product_id, qty, reason) values (r.product_id, -r.qty::int, 'purchase_void');
  end loop;
  for r in select x.material_id, x.qty from purchase_items x where x.purchase_id = p_id and x.material_id is not null loop
    insert into material_movements(material_id, qty, reason, note) values (r.material_id, -r.qty, 'purchase_void', 'إلغاء فاتورة شراء #' || p_id);
  end loop;
  delete from purchases where id = p_id;
end $function$
;

CREATE OR REPLACE FUNCTION public.walk_in_ticket(p_customer bigint, p_name text, p_barber uuid, p_services bigint[])
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare j jsonb;
begin
  j := walk_in_ticket_v2(p_customer, p_name, null, p_barber, p_services);
  return (j->>'id')::bigint;
end $function$
;

CREATE OR REPLACE FUNCTION public.walk_in_ticket_v2(p_customer bigint, p_name text, p_phone text, p_barber uuid, p_services bigint[] DEFAULT NULL::bigint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_c bigint := p_customer; v_day date := biz_today(); r jsonb; v_t record;
  v_ph text := regexp_replace(coalesce(p_phone,''), '\D', '', 'g'); v_n text := nullif(btrim(coalesce(p_name,'')), '');
begin
  if not (is_mgr() or has_perm('manage_appts') or has_perm('use_pos')) then raise exception 'غير مصرح'; end if;
  if v_c is null and v_ph <> '' then
    if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح'; end if;
    perform pg_advisory_xact_lock(hashtextextended('p14ph:' || v_ph, 0));
    select c.id into v_c from customers c where (c.phone = v_ph or c.id = public.phone_alias_customer(v_ph));
    if v_c is null then
      insert into customers(name, phone) values (coalesce(v_n, 'زبون'), v_ph) on conflict (phone) where phone is not null do nothing;
      select c.id into v_c from customers c where (c.phone = v_ph or c.id = public.phone_alias_customer(v_ph));
    end if;
  end if;
  if v_c is null then
    insert into customers(name) values (coalesce(v_n, 'زبون')) returning id into v_c;
  end if;
  r := p14_make_ticket(v_c, p_barber, v_day, current_period(), p_services, 'checked_in'::appt_status, 'walk_in');
  select a.id, a.ticket_no, a.status::text as st, a.booking_source as src, pr.full_name as bn into v_t
    from appointments a left join profiles pr on pr.id = a.barber_id where a.id = (r->>'id')::bigint;
  return jsonb_build_object('ok', true, 'existing', coalesce((r->>'existing')::boolean, false),
    'id', v_t.id, 'no', v_t.ticket_no, 'status', v_t.st, 'source', v_t.src, 'barber', v_t.bn);
end $function$
;

CREATE OR REPLACE FUNCTION public.wheel_report(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not coalesce(is_mgr(), false) then raise exception 'غير مصرح'; end if;
  return jsonb_build_object(
    'spins', (select count(*) from wheel_spins where created_at > now() - make_interval(days => p_days)),
    'free_spins', (select count(*) from wheel_spins where free and created_at > now() - make_interval(days => p_days)),
    'prizes', (select count(*) from wheel_spins where redemption_id is not null and created_at > now() - make_interval(days => p_days)),
    'points_collected', (select coalesce(sum(cost_points),0) from wheel_spins where created_at > now() - make_interval(days => p_days)),
    'by_label', (select coalesce(jsonb_agg(jsonb_build_object('label', label, 'n', n) order by n desc), '[]'::jsonb) from (select label, count(*) n from wheel_spins where created_at > now() - make_interval(days => p_days) group by label) q));
end $function$
;

CREATE OR REPLACE FUNCTION public.wheel_spin()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c customers; v_days int := p_ref_cfg('wheel_free_days',0)::int; v_cost int := p_ref_cfg('wheel_cost',50)::int; v_max int := p_ref_cfg('wheel_daily_max',3)::int;
        v_cap int := p_ref_cfg('wheel_month_prizes',30)::int; v_last timestamptz; v_free boolean; v_today int; v_tot int; v_pick int; v_acc int := 0;
        s wheel_slices; v_chosen wheel_slices; v_cur numeric; v_code text; v_red bigint; v_month int; v_idx int := 0; v_i int := 0; v_paid int := 0; v_chair bigint;
begin
  if not p11_cfg_bool('wheel_on', false) then raise exception 'عجلة الحظ مش شغّالة دلوقتي'; end if;
  select * into c from customers where user_id = auth.uid() for update;
  if not found then raise exception 'سجّل دخول الأول'; end if;
  if p11_cfg_bool('wheel_chair_free', true) then
    select a.id into v_chair from appointments a where a.customer_id = c.id and a.status::text = 'in_service' and not exists (select 1 from wheel_spins w where w.appointment_id = a.id) order by a.id limit 1;
  end if;
  select count(*) into v_today from wheel_spins where customer_id = c.id and created_at > now() - interval '1 day';
  if v_chair is null and v_today >= v_max then raise exception 'وصلت للحد الأقصى من اللفات النهارده، جرّب بكرة'; end if;
  select max(created_at) into v_last from wheel_spins where customer_id = c.id and free;
  v_free := v_last is null or (v_days > 0 and v_last < now() - make_interval(days => v_days));
  if v_chair is not null then v_free := false; v_paid := 0;
  elsif not v_free and v_cost > 0 then
    if c.points < v_cost then raise exception 'نقاطك مش كفاية للفة (محتاج % نقطة)', v_cost; end if;
    v_paid := v_cost;
  elsif not v_free and v_cost = 0 then v_paid := 0;
  end if;
  select coalesce(sum(weight),0) into v_tot from wheel_slices where active;
  if v_tot <= 0 then raise exception 'العجلة لسه متظبطتش'; end if;
  -- سقف الجوايز الشهري
  select count(*) into v_month from wheel_spins where redemption_id is not null and created_at >= date_trunc('month', now());
  v_pick := floor(random() * v_tot)::int;
  for s in select * from wheel_slices where active order by sort, id loop
    v_acc := v_acc + s.weight;
    if v_pick < v_acc then v_chosen := s; exit; end if;
  end loop;
  if v_chosen.reward_id is not null and v_cap > 0 and v_month >= v_cap then
    select * into v_chosen from wheel_slices where active and reward_id is null order by sort, id limit 1;
    if v_chosen.id is null then raise exception 'العجلة مقفولة لحد الشهر الجاي'; end if;
  end if;
  if v_paid > 0 then perform add_points(c.id, -v_paid, 'wheel', null, 'لفة عجلة الحظ'); end if;
  if v_chosen.reward_id is not null then
    v_code := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
    insert into loyalty_redemptions(customer_id, reward_id, code) values (c.id, v_chosen.reward_id, v_code) returning id into v_red;
  end if;
  insert into wheel_spins(customer_id, slice_id, label, reward_id, redemption_id, free, cost_points, appointment_id)
  values (c.id, v_chosen.id, v_chosen.label, v_chosen.reward_id, v_red, v_free, v_paid, v_chair);
  select count(*) into v_idx from wheel_slices where active and (sort, id) < (v_chosen.sort, v_chosen.id);
  return jsonb_build_object('index', v_idx, 'slice_id', v_chosen.id, 'label', v_chosen.label, 'win', v_chosen.reward_id is not null, 'code', v_code, 'free', v_free, 'chair', v_chair is not null, 'paid', v_paid,
    'points', (select points from customers where id = c.id));
end $function$
;

CREATE OR REPLACE FUNCTION public.wheel_status()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare c customers; v_on boolean := p11_cfg_bool('wheel_on', false); v_days int := p_ref_cfg('wheel_free_days',0)::int; v_cost int := p_ref_cfg('wheel_cost',50)::int;
        v_max int := p_ref_cfg('wheel_daily_max',3)::int; v_free boolean; v_today int; v_last timestamptz; v_chair bigint;
begin
  select * into c from customers where user_id = auth.uid();
  if not found then return jsonb_build_object('on', false); end if;
  if not v_on then return jsonb_build_object('on', false); end if;
  select max(created_at) into v_last from wheel_spins where customer_id = c.id and free;
  v_free := v_last is null or (v_days > 0 and v_last < now() - make_interval(days => v_days));
  select count(*) into v_today from wheel_spins where customer_id = c.id and created_at > now() - interval '1 day';
  if p11_cfg_bool('wheel_chair_free', true) then
    select a.id into v_chair from appointments a where a.customer_id = c.id and a.status::text = 'in_service' and not exists (select 1 from wheel_spins w where w.appointment_id = a.id) order by a.id limit 1;
  end if;
  return jsonb_build_object('on', true, 'chair', v_chair is not null, 'free', v_free, 'cost', v_cost, 'points', c.points,
    'left_today', greatest(v_max - v_today, 0),
    'slices', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'label', label, 'win', reward_id is not null) order by sort, id), '[]'::jsonb) from wheel_slices where active));
end $function$
;

CREATE OR REPLACE FUNCTION public.winback_mark(p_customer bigint, p_days integer DEFAULT NULL::integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  if not is_mgr() and not p11_perm('manage_appts') then raise exception 'غير مصرح'; end if;
  if not exists (select 1 from customers where id = p_customer) then raise exception 'العميل غير موجود'; end if;
  insert into winback_log(customer_id, sent_by, days_away) values (p_customer, auth.uid(), p_days);
end $function$
;

