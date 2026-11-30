-- الصنايعي يسجّل شغله لما الكاشير مش موجود: الطلب بيتعلّق في "الموافقات" والمالك يوافق أو يرفض.
-- الموافقة بتنفّذ نفس دالة الكاشير pos_checkout (خدمات التذكرة، الباقة، المستعجل، الولاء، العمولة) فمفيش حساب بديل.
-- الصنايعي مبيقدرش يعمل فاتورة بنفسه: بس بيبعت طلب بطريقة الدفع (كاش / كارت) على تذكرة خلّصها.
-- الفاتورة بتتسجّل بوقت الموافقة. المساعد والخصم اليدوي مش بيتسجلوا من هنا (الكاشير بيضيفهم لو لزم).
-- إعداد التشغيل: app_settings.barber_self_sale (الافتراضي شغّال).
alter table approval_requests add column if not exists payload jsonb;
alter table approval_requests drop constraint if exists approval_requests_kind_check;
alter table approval_requests add constraint approval_requests_kind_check check (kind in ('void_invoice','custom','barber_sale'));

create or replace function bs_total(p_appt bigint) returns numeric
language plpgsql stable security definer set search_path=public as $$
declare a appointments; v_sum numeric; v_save numeric:=0; v_fee numeric:=0; v_mult numeric:=p11_cfg_num('urgent_multiplier',2);
begin
  select * into a from appointments where id=p_appt; if not found then return null; end if;
  select coalesce(sum(sv.price),0) into v_sum from appointment_services s join services sv on sv.id=s.service_id where s.appointment_id=p_appt;
  if a.bundle_id is not null then v_save:=coalesce(bundle_saving(a.bundle_id),0); end if;
  if a.is_urgent and a.urgent_state='approved' then v_fee:=v_sum*(v_mult-1); end if;
  return greatest(v_sum+v_fee-v_save,0);
end $$;

create or replace function barber_sale_submit(p_appt bigint, p_method text) returns bigint
language plpgsql security definer set search_path=public,pg_temp as $$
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
end $$;

create or replace function barber_unpaid_tickets() returns jsonb
language plpgsql stable security definer set search_path=public as $$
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
end $$;

create or replace function barber_sale_execute(r approval_requests) returns jsonb
language plpgsql security definer set search_path=public,pg_temp as $$
declare a appointments; v_items jsonb; v_inv bigint;
begin
  select * into a from appointments where id=r.ref::bigint for update;
  if not found then raise exception 'التذكرة مش موجودة'; end if;
  if exists(select 1 from invoices where appointment_id=a.id) then raise exception 'التذكرة دي اتحاسبت بالفعل من الكاشير'; end if;
  select jsonb_agg(jsonb_build_object('type','service','id',s.service_id,'qty',1)) into v_items from appointment_services s where s.appointment_id=a.id;
  if v_items is null then raise exception 'مفيش خدمات على التذكرة'; end if;
  v_inv:=pos_checkout(null,a.barber_id,v_items,0,0,r.payload->>'method',a.id,null,null)::bigint;
  return jsonb_build_object('invoice',v_inv,'total',(select total from invoices where id=v_inv));
end $$;

create or replace function approval_decide(p_id bigint, p_ok boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path=public,pg_temp as $$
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
end $$;

revoke all on function bs_total(bigint), barber_sale_execute(approval_requests) from public, anon, authenticated;
revoke all on function barber_sale_submit(bigint,text), barber_unpaid_tickets() from public, anon;
grant execute on function barber_sale_submit(bigint,text), barber_unpaid_tickets() to authenticated;
