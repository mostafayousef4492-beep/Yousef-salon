-- المخزون ما ينقصش غير بالبيع (من الكاشير) وبـ«صرف للمحل» (والجرد/الإلغاء طبعًا).
-- استهلاك الخدمات (خامات الخدمة والاختيارية) بيفضل بيتسجّل في حركة الاستهلاك والتكلفة والتقارير،
-- بس مبيخصمش من المخزون ولا بيفتح علب. المفتاح: app_settings.svc_deducts_stock (الافتراضي القديم = شغّال، وهنا بنقفله).
-- ممكن ترجّعه من الإعدادات > المخزون. آمن للتشغيل أكتر من مرة.
create or replace function public.trg_material_apply() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare m materials; v_pstock int; v_need numeric; v_k int; v_avail int; v_open numeric;
begin
  if new.reason in ('service', 'service_option', 'service_void') and not p11_cfg_bool('svc_deducts_stock', true) then
    return new;   -- استهلاك خدمات: يتسجّل بس ومبيمسّش المخزون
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

insert into public.app_settings(key, value) values ('svc_deducts_stock', to_jsonb(false)) on conflict (key) do nothing;
notify pgrst, 'reload schema';
