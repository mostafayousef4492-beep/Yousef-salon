-- مفاتيح تشغيل/إيقاف للمميزات الجديدة (من الإعدادات). كلها شغّالة افتراضيًا لو المفتاح مش موجود.
-- شغّل الملف ده بعد باقي الملفات: patch_attendance_absence / patch_target_commission_bonus / patch_profit_materials.
--   att_absence_enabled       زرار الغياب في الحضور
--   target_commission_bonus   مستوى زيادة نسبة العمولة في التارجت
--   profit_include_materials  تكلفة الخامات المستهلكة داخلة في صافي الربح
--   (barber_self_sale / barber_can_register بيتشيكوا جوه دوالهم بالفعل)
create or replace function materials_cost_range(p_from timestamptz, p_to timestamptz) returns numeric
language sql stable security definer set search_path=public as $$
  select case when not p11_cfg_bool('profit_include_materials', true) then 0 else
    (select round(coalesce(sum(m.cost * -mm.qty),0),2)
       from material_movements mm join materials m on m.id = mm.material_id
      where mm.reason in ('service','service_option','issue','service_void','service_option_void')
        and mm.created_at >= p_from and mm.created_at < p_to) end $$;

-- الغياب
do $$
declare d text;
begin
  select pg_get_functiondef('staff_absence_record(uuid,date,text)'::regprocedure) into d;
  if d not like '%att_absence_enabled%' then
    d := regexp_replace(d, E'\nbegin\n', E'\nbegin\n  if not p11_cfg_bool(''att_absence_enabled'', true) then raise exception ''زرار الغياب متوقف من الإعدادات''; end if;\n');
    execute d;
  end if;
end $$;

-- التارجت: زيادة العمولة (تسجيل الحافز)
do $$
declare d text;
begin
  select pg_get_functiondef('p13_progress(uuid,boolean)'::regprocedure) into d;
  if d not like '%target_commission_bonus%' then
    d := replace(d, 'x.reward_amount + case when x.bonus_pct>0 then', 'x.reward_amount + case when x.bonus_pct>0 and p11_cfg_bool(''target_commission_bonus'', true) then');
    d := replace(d, E'v_pct >= x.threshold_pct\n      on conflict', E'v_pct >= x.threshold_pct\n         and (x.bonus_pct = 0 or x.reward_amount > 0 or p11_cfg_bool(''target_commission_bonus'', true))\n      on conflict');
    execute d;
  end if;
end $$;

-- التارجت: زيادة العمولة (الصرف)
do $$
declare d text;
begin
  select pg_get_functiondef('pay_target_award(bigint)'::regprocedure) into d;
  if d not like '%target_commission_bonus%' then
    d := replace(d, 'if a.bonus_pct > 0 then', 'if a.bonus_pct > 0 and p11_cfg_bool(''target_commission_bonus'', true) then');
    execute d;
  end if;
end $$;
