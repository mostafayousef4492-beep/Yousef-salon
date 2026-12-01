-- الخامات الاختيارية بتتخصم تلقائي مع كل فاتورة (مرة واحدة للفاتورة بالكمية اللي ظابطها للخامة)،
-- وتمنها بيتخصم من المبلغ قبل نسبة الصنايعي زي الاختيارية العادية، والعميل مش بيدفع زيادة.
-- ملحوظات:
--  • مفتاح لكل خامة: materials.opt_auto (الافتراضي شغّال) — اقفله لو عايز الخامة تفضل اختيار يدوي من الكاشير.
--  • مفتاح عام: app_settings.optional_materials_auto (الافتراضي شغّال).
--  • الفاتورة لازم فيها خدمة (فاتورة منتجات بس مفيهاش خصم خامات).
--  • لو الكاشير اختار الخامة يدوي في نفس الفاتورة مبتتخصمش مرتين.
--  • إلغاء الفاتورة بيرجّع الخامة زي أي استهلاك تاني.
alter table materials add column if not exists opt_auto boolean not null default true;

drop function if exists material_set_optional(bigint, boolean, numeric);
create or replace function material_set_optional(p_id bigint, p_optional boolean, p_qty numeric default 1, p_auto boolean default null) returns void
language plpgsql security definer set search_path=public as $$
begin
  if not (is_mgr() or has_perm('restock')) then raise exception 'غير مصرح'; end if;
  if coalesce(p_qty, 1) <= 0 or coalesce(p_qty, 1) > 100000 then raise exception 'الكمية غلط'; end if;
  update materials set optional = coalesce(p_optional, false), opt_qty = coalesce(p_qty, 1), opt_auto = coalesce(p_auto, opt_auto) where id = p_id;
  if not found then raise exception 'الخامة مش موجودة'; end if;
end $$;
revoke all on function material_set_optional(bigint, boolean, numeric, boolean) from public, anon;
grant execute on function material_set_optional(bigint, boolean, numeric, boolean) to authenticated;

do $$
declare d text; blk text;
begin
  select pg_get_functiondef('pos_checkout(bigint,uuid,jsonb,numeric,numeric,text,bigint,bigint,bigint)'::regprocedure) into d;
  if d like '%optional_materials_auto%' then return; end if;
  blk := E'v_sub := v_sub + v_price * v_qty;\n  end loop;\n\n' ||
  E'  -- الخامات الاختيارية التلقائية: مرة لكل فاتورة (لو فيها خدمة)\n' ||
  E'  if p11_cfg_bool(''optional_materials_auto'', true) then\n' ||
  E'    select min(x.id) into v_msi from invoice_items x where x.invoice_id = v_inv and x.item_type = ''service'' and x.item_id <> 0;\n' ||
  E'    if v_msi is not null then\n' ||
  E'      for v_mat in select m.* from materials m where m.active and m.optional and m.opt_auto\n' ||
  E'          and not exists (select 1 from jsonb_array_elements(p_items) e where e->>''type'' = ''material'' and (e->>''id'')::bigint = m.id) loop\n' ||
  E'        insert into material_movements(material_id, qty, reason, invoice_id, invoice_item_id, created_by) values (v_mat.id, -v_mat.opt_qty, ''service_option'', v_inv, v_msi, auth.uid());\n' ||
  E'        update invoice_items set mat_cost = mat_cost + round(v_mat.cost * v_mat.opt_qty, 2) where id = v_msi;\n' ||
  E'      end loop;\n' ||
  E'    end if;\n' ||
  E'  end if;\n\n  declare v_ur numeric;';
  if position(E'v_sub := v_sub + v_price * v_qty;\n  end loop;\n\n  declare v_ur numeric;' in d) = 0 then
    raise exception 'pos_checkout اتغيّر — مفيش نقطة التعديل. ابعتلي الملف ده';
  end if;
  d := replace(d, E'v_sub := v_sub + v_price * v_qty;\n  end loop;\n\n  declare v_ur numeric;', blk);
  execute d;
end $$;

-- تقرير الاستهلاك: يحسب الخامات الاختيارية كمان
create or replace function items_consumption(p_from date, p_to date) returns jsonb
language plpgsql security definer set search_path=public as $$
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
end $$;
