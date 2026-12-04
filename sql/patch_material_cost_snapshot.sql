-- فصل استهلاك الخامات عن فاتورة الشراء: تكلفة كل استهلاك بتتثبّت وقت حصوله.
-- قبل كده تكلفة الاستهلاك كانت بتتحسب بسعر الخامة «الحالي»، فلما تسجّل فاتورة شراء بتحدّث التكلفة كانت تكلفة استهلاك الشهور اللي فاتت بتتغيّر وصافي الربح معاها.
-- دلوقتي فاتورة الشراء بتأثّر على الاستهلاك الجاي بس. الحركات القديمة بتتثبّت على تكلفة الخامة النهارده (مفيش تاريخ أدق متاح).
-- آمن للتكرار.
alter table public.material_movements add column if not exists unit_cost numeric;

-- سجل الحركات محمي من التعديل (trigger material_immutable)، فبنقفله لحظة التثبيت الأول بس جوه نفس العملية وبيرجع يتفتح تلقائي حتى لو حصل خطأ
do $$
begin
  alter table public.material_movements disable trigger material_immutable;
  update public.material_movements mm set unit_cost = m.cost
    from public.materials m where m.id = mm.material_id and mm.unit_cost is null;
  alter table public.material_movements enable trigger material_immutable;
end $$;

create or replace function public.trg_mm_unit_cost() returns trigger language plpgsql as $$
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
end $$;
drop trigger if exists trg_mm_unit_cost on public.material_movements;
create trigger trg_mm_unit_cost before insert on public.material_movements for each row execute function public.trg_mm_unit_cost();

create or replace function public.materials_cost_range(p_from timestamptz, p_to timestamptz) returns numeric
language sql stable security definer set search_path = public as $$
  select round(coalesce(sum(coalesce(mm.unit_cost, m.cost) * -mm.qty), 0), 2)  -- الاستهلاك qty سالب، والإلغاء qty موجب فبيخصم نفسه
    from material_movements mm join materials m on m.id = mm.material_id
   where mm.reason in ('service', 'service_option', 'issue', 'service_void', 'service_option_void')
     and mm.created_at >= p_from and mm.created_at < p_to $$;
revoke all on function public.materials_cost_range(timestamptz, timestamptz) from public, anon, authenticated;
notify pgrst, 'reload schema';
