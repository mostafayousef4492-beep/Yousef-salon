-- فصل «المخزون» (المخزن) عن «بضاعة المحل»:
--   • «صرف للمحل» = تنقل كمية من المخزون لبضاعة المحل (المخزون بينقص، وبضاعة المحل بتزيد).
--   • استهلاك الخدمات (والخامات الاختيارية) بيتخصم من بضاعة المحل بس، ومبيمسّش المخزون.
--   • لو مدوستش صرف، الكمية تفضل في المخزون ومحدش بيسحب منها. وبضاعة المحل لو خلصت بتطلع بالسالب (علامة إنك محتاج تصرف).
--   • «جرد المحل» بيظبط رصيد بضاعة المحل لو اختلف عن الواقع.
-- لازم patch_stock_manual_issue.sql يكون اتشغّل قبل الملف ده (الملف ده بيكمّل عليه). آمن للتشغيل أكتر من مرة.
alter table public.materials add column if not exists shop_qty numeric not null default 0;

-- مرة واحدة: العبوة المفتوحة (اللي كانت بتتستهلك في المحل) بتتحوّل لبضاعة المحل وتتشال من المخزون
do $$
begin
  if not exists (select 1 from app_settings where key = 'shop_stock_seeded') then
    update materials set shop_qty = shop_qty + open_qty, stock = stock - open_qty, open_qty = 0
     where product_id is not null and open_qty > 0;
    insert into app_settings(key, value) values ('shop_stock_seeded', to_jsonb(true)) on conflict (key) do nothing;
  end if;
  insert into app_settings(key, value) values ('svc_deducts_stock', to_jsonb(false)) on conflict (key) do nothing;
end $$;

create or replace function public.trg_material_apply() returns trigger
language plpgsql security definer set search_path to 'public' as $$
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
end $$;

-- اختيار نوع من المجموعة بيبص على رصيد المحل (مش المخزون) لما الخدمات بتستهلك من المحل
create or replace function public.trg_material_use() returns trigger
language plpgsql security definer set search_path to 'public' as $$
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
end $$;

-- صرف للمحل: من المخزون لبضاعة المحل (مش استهلاك، فمبيتحسبش تكلفة؛ التكلفة بتتحسب لما الخدمات تستهلكه)
create or replace function public.item_issue(p_material bigint, p_qty numeric, p_note text default null)
returns numeric language plpgsql security definer set search_path = public, pg_temp as $$
declare m materials;
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'اكتب كمية أكبر من صفر'; end if;
  select * into m from materials where id = p_material and not coalesce(archived, false);
  if not found then raise exception 'الصنف مش موجود'; end if;
  if m.stock < p_qty then raise exception 'رصيد المخزون (% %) مش كفاية', round(m.stock, 3), m.unit; end if;
  insert into material_movements(material_id, qty, reason, note, created_by) values (p_material, -p_qty, 'shop_issue', coalesce(nullif(btrim(coalesce(p_note, '')), ''), 'صرف للمحل'), auth.uid());
  return (select stock from materials where id = p_material);
end $$;

-- جرد المحل: يظبط بضاعة المحل على الرقم الحقيقي
create or replace function public.item_shop_count(p_material bigint, p_qty numeric, p_note text default null)
returns numeric language plpgsql security definer set search_path = public, pg_temp as $$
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
end $$;
revoke all on function public.item_issue(bigint, numeric, text), public.item_shop_count(bigint, numeric, text) from public, anon;
grant execute on function public.item_issue(bigint, numeric, text), public.item_shop_count(bigint, numeric, text) to authenticated;

-- المواس البلاستيك: اختياري (الكاشير يضيفه للفاتورة لو اتستخدم) بدل مواس دوركو الثابت على القصة والأطفال
update public.materials set optional = true, opt_qty = 1, opt_auto = false where id = 81;
delete from public.service_materials where material_id = 44 and service_id in (1, 41, 42);
notify pgrst, 'reload schema';
