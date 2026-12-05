-- توحيد صنفين مكررين: «مسك صنفره ايماج» (id 22) و«ماسك صنفرة ايماج» (id 42) = نفس الصنف.
-- كل الخدمات تتربط على 42 (اللي رصيده الفعلي)، والخدمة اللي كانت مسجّلة الاتنين مع بعض (فكانت بتخصم مرتين) تفضل بسطر واحد.
-- 22 بيتقفل (مبيتمسحش، وحركاته القديمة تفضل في التقارير). آمن للتشغيل أكتر من مرة.
do $$
begin
  if exists (select 1 from materials where id = 22) and exists (select 1 from materials where id = 42) then
    delete from service_materials a using service_materials b
      where a.material_id = 22 and b.material_id = 42 and a.service_id = b.service_id;
    update service_materials set material_id = 42 where material_id = 22;
    update materials set active = false, optional = false where id = 22;
  end if;
end $$;
notify pgrst, 'reload schema';
