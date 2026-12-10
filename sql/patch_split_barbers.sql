-- patch_split_barbers.sql — فاتورة واحدة بأكتر من حلاق، وكل واحد بعمولته على خدمته

-- كل بند خدمة بياخد الحلاق اللي عمله. الفواتير القديمة (مفيش بند بحلاق) بتتحسب بالمعادلة القديمة بالحرف.



-- =====================================================================
-- نسخة احتياطية من الدوال الحالية قبل أي تغيير — سكربت الرجوع بيقرأ منها،
-- فبيرجّع اللي كان شغال فعلًا على قاعدة البيانات (مش نسخة من الريبو).
-- =====================================================================
create table if not exists public._rb_split_barbers(
  ord serial primary key, sig text, def text, taken_at timestamptz default now());
delete from public._rb_split_barbers;
insert into public._rb_split_barbers(sig, def)
select p.oid::regprocedure::text, pg_get_functiondef(p.oid)
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in ('pos_checkout','checkout_invoice','service_profit','barber_leaderboard','ai_invoices',
                     'staff_summary','staff_cuts_list','staff_performance','owner_dashboard','full_report_base',
                     'report_data_base','export_report','staff_statement','invoice_barber_commission');

-- مسودة الفاتورة المفتوحة بتحتفظ بحلاق كل بند كمان
alter table public.open_invoices add column if not exists barbers jsonb not null default '{}'::jsonb;

alter table public.invoice_items add column if not exists barber_id uuid;

create index if not exists invoice_items_barber_idx on public.invoice_items(barber_id) where barber_id is not null;


-- ================= محرّك العمولة على مستوى البند =================
-- كل بند بيتنسب لحلاقه هو (أو لحلاق الفاتورة لو البند مالوش حلاق).
-- line_net = قيمة البند بعد نصيبه من خصم الفاتورة (نفس توزيع الخصم الحالي).
create or replace function public.inv_line_comm(p_from timestamp with time zone, p_to timestamp with time zone)
returns table(invoice_id bigint, item_id bigint, barber_id uuid, line_net numeric, line_base numeric,
              assistant_cut numeric, mat_cost numeric, base numeric, pct numeric, comm numeric, is_outside boolean)
language sql
stable
security definer
set search_path to 'public'
as $f$
  select ii.invoice_id, ii.id, coalesce(ii.barber_id, i.barber_id),
         round(ii.unit_price * ii.qty * (case when i.subtotal > 0 then i.total / i.subtotal else 0 end), 6),
         round(ii.unit_price * ii.qty * (case when i.subtotal > 0 then coalesce(i.comm_base, i.total) / i.subtotal else 0 end), 6),
         coalesce(ii.assistant_cut, 0), coalesce(ii.mat_cost, 0),
         round(ii.unit_price * ii.qty * (case when i.subtotal > 0 then coalesce(i.comm_base, i.total) / i.subtotal else 0 end), 6)
           - coalesce(ii.assistant_cut, 0) - coalesce(ii.mat_cost, 0),
         coalesce(ii.comm_pct, pr.commission_pct, 0),
         (round(ii.unit_price * ii.qty * (case when i.subtotal > 0 then coalesce(i.comm_base, i.total) / i.subtotal else 0 end), 6)
           - coalesce(ii.assistant_cut, 0) - coalesce(ii.mat_cost, 0))
           * coalesce(ii.comm_pct, pr.commission_pct, 0) / 100,
         (ii.item_type = 'service' and ii.item_id = 0 and ii.name = 'خدمة خارج المحل')
    from invoice_items ii
    join invoices i on i.id = ii.invoice_id
    left join profiles pr on pr.id = coalesce(ii.barber_id, i.barber_id)
   where i.created_at >= p_from and i.created_at < p_to;
$f$;

-- عمولة حلاق واحد من فاتورة واحدة.
-- فاتورة مفيهاش أي بند لحلاق تاني => نفس معادلة النظام القديمة بالحرف (تطابق تام للفواتير القديمة).
-- فاتورة مقسومة => كل حلاق بياخد بنوده بنسبته هو.
create or replace function public.inv_barber_comm(p_inv bigint, p_barber uuid)
returns numeric
language plpgsql
stable
security definer
set search_path to 'public'
as $f$
declare i invoices; v_p numeric; v_comm numeric; v_split boolean;
begin
  select * into i from invoices where id = p_inv;
  if not found then return 0; end if;
  v_split := exists (select 1 from invoice_items x
                      where x.invoice_id = i.id and x.barber_id is not null
                        and x.barber_id is distinct from i.barber_id);
  if not v_split then
    if i.barber_id is distinct from p_barber then return 0; end if;
    select coalesce(pr.commission_pct, 0) into v_p from profiles pr where pr.id = p_barber;
    return (coalesce(i.comm_base, i.total)
      - coalesce((select sum(x.assistant_cut) from invoice_items x where x.invoice_id = i.id), 0)
      - coalesce((select sum(x.unit_price * x.qty) from invoice_items x
                   where x.invoice_id = i.id and x.item_type = 'service' and x.item_id = 0
                     and x.name = 'خدمة خارج المحل'), 0)
      - coalesce((select sum(x.mat_cost) from invoice_items x where x.invoice_id = i.id), 0)
    ) * coalesce(v_p, 0) / 100 + coalesce(inv_comm_adj(i.id, coalesce(v_p, 0)), 0);
  end if;
  select coalesce(sum(l.comm), 0) into v_comm
    from inv_line_comm(i.created_at - interval '1 second', i.created_at + interval '1 second') l
   where l.invoice_id = i.id and l.barber_id = p_barber and not l.is_outside;
  return v_comm;
end $f$;




CREATE OR REPLACE FUNCTION public.pos_checkout(p_customer bigint, p_barber uuid, p_items jsonb, p_discount_pct numeric, p_discount_fixed numeric, p_method text, p_appointment bigint DEFAULT NULL::bigint, p_redemption bigint DEFAULT NULL::bigint, p_request bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_mat materials; v_msi bigint; it jsonb; v_inv bigint; v_sub numeric := 0; v_disc numeric; v_total numeric; v_name text; v_price numeric; v_qty int;
        v_rd loyalty_redemptions; v_rw loyalty_rewards; v_rdisc numeric := 0; v_c customers; v_mult numeric; v_pts int; v_every int; v_ass uuid; v_apct numeric;
        v_pct numeric := coalesce(p_discount_pct,0); v_fx numeric := coalesce(p_discount_fixed,0); v_eff numeric; r discount_requests; v_loy boolean := p11_cfg_bool('ff_loyalty',true); v_base numeric; v_bd numeric := 0; v_bid bigint; v_cd numeric := 0; v_cmp companies; v_cid bigint; v_elig numeric; v_pr numeric := 0; v_prpct numeric := 0; v_bar uuid;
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
    v_bar := null;
    if it->>'type' = 'service' and nullif(it->>'barber','') is not null then
      select pr.id into v_bar from profiles pr where pr.id = (it->>'barber')::uuid and pr.role::text in ('barber','owner','manager');
      if v_bar is null then raise exception 'الحلاق غير صالح'; end if;
    end if;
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
    insert into invoice_items(invoice_id,item_type,item_id,name,qty,unit_price,assistant_id,assistant_pct,barber_id) values (v_inv,it->>'type',(it->>'id')::bigint,v_name,v_qty,v_price,v_ass,v_apct,v_bar);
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
  -- خصم باقات VIP: نسبة على سعر الباقة بعد خصم الباقة (الخدمات المطابقة للباقة بس، مش المنتجات ولا الرسوم ولا الخدمات الزيادة)،
  -- وبيتطبق بس لو الباقة اتطبّقت فعلًا (v_bd > 0). بيتسجل في invoices.promo (مش خصم موظف).
  if v_bid is not null and v_bd > 0 then
    declare v_pa jsonb; v_pb numeric;
    begin
      if coalesce((select b.vip from bundles b where b.id = v_bid), false) then
        v_pa := vip_promo_active();
        if coalesce((v_pa->>'active')::boolean, false) then
          v_prpct := coalesce((v_pa->>'pct')::numeric, 0);
          select coalesce(sum(ii.unit_price), 0) into v_pb
            from bundle_eff(v_bid, (select coalesce(array_agg(x.item_id), '{}') from invoice_items x where x.invoice_id = v_inv and x.item_type = 'service')) bi
            join invoice_items ii on ii.invoice_id = v_inv and ii.item_type = 'service' and ii.item_id = bi.service_id;
          v_pr := round(greatest(v_pb - v_bd, 0) * v_prpct / 100, 2);
        end if;
      end if;
    end;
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
  v_disc := least(v_sub, v_disc + v_rdisc + v_bd + v_cd + v_pr); v_total := v_sub - v_disc;
  update invoices set subtotal = v_sub, discount = v_disc, total = v_total, company_id = case when v_cd > 0 then v_cid end, company_discount = v_cd, company_approved_by = case when v_cd > 0 then auth.uid() end, promo = case when v_pr > 0 then 'vip_promo:' || v_prpct::text end where id = v_inv;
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
end $function$;

CREATE OR REPLACE FUNCTION public.checkout_invoice(p_customer bigint, p_barber uuid, p_items jsonb, p_discount_pct numeric, p_method text, p_appointment bigint DEFAULT NULL::bigint, p_redemption bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare it jsonb; v_inv bigint; v_sub numeric := 0; v_disc numeric; v_total numeric; v_name text; v_price numeric; v_qty int; v_max numeric;
        v_rd loyalty_redemptions; v_rw loyalty_rewards; v_rdisc numeric := 0; v_c customers; v_mult numeric; v_pts int; v_every int; v_ass uuid; v_apct numeric; v_bar uuid;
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
    v_bar := null;
    if it->>'type' = 'service' and nullif(it->>'barber','') is not null then
      select pr.id into v_bar from profiles pr where pr.id = (it->>'barber')::uuid and pr.role::text in ('barber','owner','manager');
      if v_bar is null then raise exception 'الحلاق غير صالح'; end if;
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
    insert into invoice_items(invoice_id,item_type,item_id,name,qty,unit_price,assistant_id,assistant_pct,barber_id) values (v_inv,it->>'type',(it->>'id')::bigint,v_name,v_qty,v_price,v_ass,v_apct,v_bar);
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
  select coalesce((select sum(i.total) from invoices i where i.barber_id = p_staff and i.created_at >= p_from and i.created_at < p_to), 0),
         (select count(*) from invoices i
           where (i.barber_id = p_staff or exists (select 1 from invoice_items x where x.invoice_id = i.id and x.barber_id = p_staff))
             and i.created_at >= p_from and i.created_at < p_to) into v_s, v_n;
  select coalesce(sum(l.assistant_cut),0) into v_ac
    from inv_line_comm(p_from, p_to) l where l.barber_id = p_staff;
  select coalesce(sum(inv_barber_comm(i.id, p_staff)),0) into v_c
    from invoices i
   where (i.barber_id = p_staff or exists (select 1 from invoice_items x where x.invoice_id = i.id and x.barber_id = p_staff))
     and i.created_at >= p_from and i.created_at < p_to;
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
           coalesce((select string_agg(ii.name, ' + ' order by ii.id) from invoice_items ii
                      where ii.invoice_id = i.id and ii.item_type = 'service'
                        and coalesce(ii.barber_id, i.barber_id) = p_staff), '')::text,
           case when v_self and not has_perm('view_own_sales') then null
                else case when not exists (select 1 from invoice_items x where x.invoice_id = i.id
                                             and x.barber_id is not null and x.barber_id is distinct from i.barber_id)
                          then i.total
                          else round(coalesce((select sum(l.line_net) from inv_line_comm(p_from, p_to) l
                                                where l.invoice_id = i.id and l.barber_id = p_staff), 0), 2) end end,
           case when v_self and not has_perm('view_own_commission') then null
                else inv_barber_comm(i.id, p_staff) end
      from invoices i left join customers c on c.id = i.customer_id
     where (i.barber_id = p_staff or exists (select 1 from invoice_items x where x.invoice_id = i.id and x.barber_id = p_staff))
       and i.created_at >= p_from and i.created_at < p_to
     order by i.created_at desc limit 300;
end $function$
;

-- لو Build 1 متسطب: خلي إشعار العمولة يحسب لكل حلاق بنوده هو
create or replace function public.invoice_barber_commission(p_inv bigint)
returns table(staff_id uuid, amount numeric)
language sql
stable
security definer
set search_path to 'public'
as $f$
  with b as (
    select distinct coalesce(ii.barber_id, i.barber_id) as bid
      from invoice_items ii join invoices i on i.id = ii.invoice_id
     where ii.invoice_id = p_inv)
  select b.bid, round(inv_barber_comm(p_inv, b.bid), 2)
    from b join profiles pr on pr.id = b.bid
   where b.bid is not null and pr.role::text in ('barber','owner','manager')
     and round(inv_barber_comm(p_inv, b.bid), 2) > 0;
$f$;


-- ================= دوال التقارير بعد التقسيم =================


-- ================= مساعدات التقسيم =================

-- عمولة فاتورة واحدة كاملة (كل الحلاقين اللي عليهم بنود فيها)
create or replace function public.inv_comm_invoice(p_inv bigint)
returns numeric
language sql
stable
security definer
set search_path to 'public'
as $f$
  select coalesce(sum(inv_barber_comm(p_inv, b.bid)), 0)
    from (select coalesce(x.barber_id, i.barber_id) as bid
            from invoices i join invoice_items x on x.invoice_id = i.id
           where i.id = p_inv
          union
          select i.barber_id from invoices i where i.id = p_inv) b
   where b.bid is not null;
$f$;

-- عمولة كل حلاق في فترة: حلاق واحد لكل صف
create or replace function public.inv_comm_by_barber(p_from timestamp with time zone, p_to timestamp with time zone)
returns table(barber_id uuid, commission numeric, invoices bigint)
language sql
stable
security definer
set search_path to 'public'
as $f$
  with b as (
    select i.id as inv, coalesce(x.barber_id, i.barber_id) as bid
      from invoices i join invoice_items x on x.invoice_id = i.id
     where i.created_at >= p_from and i.created_at < p_to
    union
    select i.id, i.barber_id from invoices i
     where i.created_at >= p_from and i.created_at < p_to and i.barber_id is not null)
  select b.bid, sum(inv_barber_comm(b.inv, b.bid)), count(distinct b.inv)
    from b join profiles pr on pr.id = b.bid
   where pr.role::text in ('barber', 'owner', 'manager')
   group by b.bid;
$f$;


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
  ), agg as (
    select barber_id, count(*) as invoices, count(distinct customer_id) as customers,
           sum(total) as collected, sum(subtotal) as gross, sum(discount) as discounts
      from inv group by barber_id
  ), cb as (
    select c.barber_id, c.commission from inv_comm_by_barber(v_from, v_to) c
  ), ids as (select barber_id from agg union select barber_id from cb),
  per as (
    select ids.barber_id,
           coalesce(a.invoices, 0) as invoices, coalesce(a.customers, 0) as customers,
           coalesce(a.collected, 0) as collected, coalesce(a.gross, 0) as gross,
           coalesce(a.discounts, 0) as discounts, coalesce(cb.commission, 0) as commission
      from ids left join agg a on a.barber_id = ids.barber_id
                left join cb on cb.barber_id = ids.barber_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'staff_id', per.barber_id, 'name', coalesce(p.full_name, 'محذوف'), 'invoices', per.invoices, 'customers', per.customers,
           'collected', round(per.collected, 2), 'gross', round(per.gross, 2), 'discounts', round(per.discounts, 2),
           'discount_pct', case when per.gross > 0 then round(per.discounts / per.gross * 100, 1) else 0 end,
           'avg_invoice', case when per.invoices > 0 then round(per.collected / per.invoices, 2) else 0 end,
           'commission', round(per.commission, 2)::numeric(12,2)) order by per.collected desc), '[]'::jsonb)
    into r from per left join profiles p on p.id = per.barber_id;
  return jsonb_build_object('from', p_from, 'to', p_to, 'rows', r);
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
    'commissions', (select coalesce(round(sum(c.commission), 2), 0)::numeric(12,2) from inv_comm_by_barber(v_s, v_e) c),
    'net_revenue', coalesce(sum(total),0) - (select coalesce(round(sum(c.commission), 2), 0) from inv_comm_by_barber(v_s, v_e) c))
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
      (select coalesce(round(c.commission, 2), 0)::numeric(12,2) from inv_comm_by_barber(v_s, v_e) c where c.barber_id = p.id) as commission,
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
      case when pr.role = 'assistant' then 0 else (select coalesce(round(sum(c.commission), 2), 0)::numeric(12,2) from inv_comm_by_barber(p_from, p_to) c where c.barber_id = pr.id) end comm,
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
  select coalesce(sum(c.commission), 0) into v_comm from inv_comm_by_barber(p_from, p_to) c;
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
        select pr.full_name n, count(i.id) cuts, sum(i.total) sales,
               (select coalesce(round(sum(c.commission), 2), 0)::numeric(12,2) from inv_comm_by_barber(p_from, p_to) c where c.barber_id = pr.id) comm,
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
        case when b.role::text = 'assistant' then 0 else round(inv_comm_invoice(i.id), 2) end,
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
        case when b.role::text = 'assistant' then 0 else round(sum(inv_barber_comm(i.id, i.barber_id)), 2) end,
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
           round(inv_barber_comm(i.id, p_staff), 2),
           0::numeric, i.id
      from invoices i
     where (i.barber_id = p_staff or exists (select 1 from invoice_items x where x.invoice_id = i.id and x.barber_id = p_staff))
       and pr.role::text <> 'assistant' and i.created_at < v_to
       and round(inv_barber_comm(i.id, p_staff), 2) <> 0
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

-- ===== الحزمة 2: باقي المستهلكين اللي لسه بيحسبوا على مستوى الفاتورة (service_profit / barber_leaderboard / ai_invoices) =====
-- ربح الخدمة: كل بند لصاحبه (coalesce(بند, فاتورة)) — على فاتورة حلاق واحد الناتج زي الأول بالحرف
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
           case when coalesce(ii.barber_id, i.barber_id) is not distinct from i.barber_id then coalesce(ic.pct, pr.commission_pct, 0) else coalesce(pr.commission_pct, 0) end as pct
      from invoice_items ii
      join invoices i on i.id = ii.invoice_id
      left join invoice_commissions ic on ic.invoice_id = i.id
      left join profiles pr on pr.id = coalesce(ii.barber_id, i.barber_id)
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
-- لوحة الحلاقين: فاتورة الحلاق الواحد زي الأول بالحرف، والفاتورة المقسومة بنود كل حلاق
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
    inv as (select barber_id, sum(cuts)::bigint cuts, sum(sales) sales, sum(customers)::bigint customers from (
              select i.barber_id, count(*) cuts, coalesce(sum(i.total), 0) sales, count(distinct i.customer_id) customers
                from invoices i
               where i.barber_id is not null and (i.created_at at time zone tz)::date between p_from and p_to
                 and not exists (select 1 from invoice_items x where x.invoice_id = i.id and x.barber_id is not null and x.barber_id is distinct from i.barber_id)
               group by 1
              union all
              select l.barber_id, count(distinct l.invoice_id) cuts, coalesce(sum(l.line_net), 0) sales, count(distinct i.customer_id) customers
                from inv_line_comm(p_from::timestamp at time zone tz, (p_to + 1)::timestamp at time zone tz) l
                join invoices i on i.id = l.invoice_id
               where l.barber_id is not null
                 and exists (select 1 from invoice_items x where x.invoice_id = i.id and x.barber_id is not null and x.barber_id is distinct from i.barber_id)
               group by 1) z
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
-- فواتير الذكاء الاصطناعي: الحلاق يشوف الفاتورة لو ليه بند فيها (مش بس لو هو صاحب الفاتورة)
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
   where i.created_at >= p_from and i.created_at < p_to and (p_barber is null or i.barber_id = p_barber or exists (select 1 from invoice_items x where x.invoice_id = i.id and x.barber_id = p_barber))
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
        where i.created_at >= p_from and i.created_at < p_to and (p_barber is null or i.barber_id = p_barber or exists (select 1 from invoice_items x where x.invoice_id = i.id and x.barber_id = p_barber))
          and (p_method is null or i.payment_method = p_method)
          and (p_service is null or exists (select 1 from invoice_items x where x.invoice_id = i.id and x.name = p_service))
        order by i.created_at desc limit v_lim) q));
end $function$
;
