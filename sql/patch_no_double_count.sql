-- منع حساب نفس الخامة مرتين في المصروفات والربح:
--   بند «مستلزمات» (مشتريات المخزون) + «تكلفة الخامات المستهلكة» كانوا بيتجمعوا مع بعض.
--   دلوقتي واحد بس بيدخل في الإجمالي والصافي، والتاني بيظهر للمعلومة (supplies_purchased / materials_info).
--   الافتراضي: الاستهلاك هو اللي بيتحسب (التكلفة بتتحسب لما الخامة تتستخدم)، والمشتريات بتظهر منفصلة.
--   عايز العكس (المشتريات هي اللي تتحسب والاستهلاك للمعلومة)؟ app_settings: exp_count_purchases = true.
--   لو «تكلفة الخامات داخلة في الربح» مقفولة (profit_include_materials)، بتتحسب المشتريات تلقائي.
-- بيكمّل على patch_profit_materials.sql. آمن للتشغيل أكتر من مرة.
create or replace function public.report_data(p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql security definer set search_path = public as $$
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
end $$;

create or replace function public.full_report(p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql security definer set search_path = public as $$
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
end $$;
revoke all on function public.report_data(timestamptz, timestamptz), public.full_report(timestamptz, timestamptz) from public, anon;
grant execute on function public.report_data(timestamptz, timestamptz), public.full_report(timestamptz, timestamptz) to authenticated;
notify pgrst, 'reload schema';
