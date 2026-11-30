-- صافي الربح: إضافة تكلفة الخامات المستهلكة فعلاً (خدمات + اللي اتصرف للمحل) على تكلفة البضاعة.
-- قبل كده التقرير كان بيخصم تكلفة المنتجات المباعة بس، فاستهلاك الخامات (شامبو، جل، ...) مكانش داخل في الربح.
-- التكلفة = تكلفة وحدة الخامة × الكمية المستهلكة (خدمة + اختياري + صرف للمحل) − اللي اتلغى من فواتير.
-- بتتضاف على 'cogs' و تتخصم من 'profit' في report_data و full_report (وبالتالي monthly_profit والتقارير كلها بتتطابق).
do $$ begin
  if not exists (select 1 from pg_proc where proname='report_data_base' and pronamespace='public'::regnamespace) then
    alter function report_data(timestamptz,timestamptz) rename to report_data_base;
  end if;
  if not exists (select 1 from pg_proc where proname='full_report_base' and pronamespace='public'::regnamespace) then
    alter function full_report(timestamptz,timestamptz) rename to full_report_base;
  end if;
end $$;

create or replace function materials_cost_range(p_from timestamptz, p_to timestamptz) returns numeric
language sql stable security definer set search_path=public as $$
  select round(coalesce(sum(m.cost * -mm.qty),0),2)  -- الاستهلاك qty سالب، والإلغاء qty موجب فبيخصم نفسه
    from material_movements mm join materials m on m.id = mm.material_id
   where mm.reason in ('service','service_option','issue','service_void','service_option_void')
     and mm.created_at >= p_from and mm.created_at < p_to $$;

create or replace function report_data(p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql security definer set search_path=public as $$
declare r jsonb; m numeric;
begin
  r := report_data_base(p_from, p_to);
  m := materials_cost_range(p_from, p_to);
  return jsonb_set(r, '{totals}', (r->'totals')
    || jsonb_build_object('materials', m,
         'cogs',   coalesce((r->'totals'->>'cogs')::numeric,0) + m,
         'profit', coalesce((r->'totals'->>'profit')::numeric,0) - m));
end $$;

create or replace function full_report(p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql security definer set search_path=public as $$
declare r jsonb; m numeric;
begin
  r := full_report_base(p_from, p_to);
  m := materials_cost_range(p_from, p_to);
  return r || jsonb_build_object('materials', m,
         'cogs',   coalesce((r->>'cogs')::numeric,0) + m,
         'profit', coalesce((r->>'profit')::numeric,0) - m);
end $$;

revoke all on function report_data_base(timestamptz,timestamptz), full_report_base(timestamptz,timestamptz), materials_cost_range(timestamptz,timestamptz) from public, anon, authenticated;
grant execute on function report_data(timestamptz,timestamptz), full_report(timestamptz,timestamptz) to authenticated;
