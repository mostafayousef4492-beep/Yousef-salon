-- VIP promo at the cashier: a % off VIP bundles for a fixed window, applied by the checkout
-- itself and marked on invoices.promo, so it never looks like a staff discount.
-- Needs: sql/patch_vip_promo.sql already applied (invoices.promo + vip_promo_active + settings).
-- Safe to re-run. Rollback: sql/patch_vip_promo_checkout_rollback.sql
-- مراجَع على الدالة الحية (الجسم الأصلي مطابق للـrollback بايت ببايت) وجُرّب محليًا؛ اتصلّح أساس الخصم (كان v_sub - v_bd يشمل المنتجات).

begin;

-- which bundles count as VIP packages
alter table public.bundles add column if not exists vip boolean not null default false;
update public.bundles set vip = true where id = 3;  -- «باقة vip»

-- one place the cashier screen can ask: does this bundle get the promo today
create or replace function public.vip_promo_for(p_bundle bigint) returns jsonb
language plpgsql stable security definer set search_path=public as $$
declare v_vip boolean; v_pa jsonb;
begin
  select coalesce(b.vip, false) into v_vip from bundles b where b.id = p_bundle;
  v_pa := vip_promo_active();
  return jsonb_build_object(
    'eligible', coalesce(v_vip, false) and coalesce((v_pa->>'active')::boolean, false),
    'active', coalesce((v_pa->>'active')::boolean, false),
    'pct', coalesce((v_pa->>'pct')::numeric, 0));
end $$;
grant execute on function public.vip_promo_for(bigint) to anon, authenticated;

-- the checkout itself
CREATE OR REPLACE FUNCTION public.pos_checkout(p_customer bigint, p_barber uuid, p_items jsonb, p_discount_pct numeric, p_discount_fixed numeric, p_method text, p_appointment bigint DEFAULT NULL::bigint, p_redemption bigint DEFAULT NULL::bigint, p_request bigint DEFAULT NULL::bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_mat materials; v_msi bigint; it jsonb; v_inv bigint; v_sub numeric := 0; v_disc numeric; v_total numeric; v_name text; v_price numeric; v_qty int;
        v_rd loyalty_redemptions; v_rw loyalty_rewards; v_rdisc numeric := 0; v_c customers; v_mult numeric; v_pts int; v_every int; v_ass uuid; v_apct numeric;
        v_pct numeric := coalesce(p_discount_pct,0); v_fx numeric := coalesce(p_discount_fixed,0); v_eff numeric; r discount_requests; v_loy boolean := p11_cfg_bool('ff_loyalty',true); v_base numeric; v_bd numeric := 0; v_bid bigint; v_cd numeric := 0; v_cmp companies; v_cid bigint; v_elig numeric; v_pr numeric := 0; v_prpct numeric := 0;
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

commit;
