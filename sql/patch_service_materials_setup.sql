-- ضبط استهلاك الخامات للخدمات (حسب كلامك). آمن للتشغيل أكتر من مرة.
-- ملحوظات:
--  • الخامات الجديدة بتتعمل بتكلفة 0 (ماعرفناش سعرها) — لازم تكتب تكلفة الجرام من شاشة الأصناف/الخامات عشان التكلفة والربح يتحسبوا صح.
--  • «فوطة قص طبية»: متسجّلة قبل كده كخامة اختيارية بتتخصم تلقائي مع كل فاتورة فيها خدمة، فمش بنضيفها على الخدمة تاني (عشان متتحسبش مرتين).
--  • «موس»: اخترت «مواس دوركو» (0.65 للقطعة). لو بتستخدم البلاستيك سوفت بدّلها من الخدمة.
do $$
declare
  v_just bigint; v_krila bigint; v_dand bigint; v_topic bigint; v_powder bigint; v_dye bigint; v_bijen bigint;
  v_razor bigint; v_neck bigint; v_tiss bigint; v_hairfix bigint; v_oxy bigint; v_demo bigint;
begin
  -- خامات جديدة (لو مش موجودة)
  insert into materials(name, unit, stock, cost, active, pack_size, open_qty) select 'شامبو جاستن بلو', 'جرام', 0, 0, true, 1, 0 where not exists (select 1 from materials where name = 'شامبو جاستن بلو');
  insert into materials(name, unit, stock, cost, active, pack_size, open_qty) select 'كريلا محلول', 'جرام', 0, 0, true, 1, 0 where not exists (select 1 from materials where name = 'كريلا محلول');
  insert into materials(name, unit, stock, cost, active, pack_size, open_qty) select 'تركيبة قشرة', 'جرام', 0, 0, true, 1, 0 where not exists (select 1 from materials where name = 'تركيبة قشرة');
  insert into materials(name, unit, stock, cost, active, pack_size, open_qty) select 'توبيك', 'جرام', 0, 0, true, 1, 0 where not exists (select 1 from materials where name = 'توبيك');
  insert into materials(name, unit, stock, cost, active, pack_size, open_qty) select 'بودرة تفتيح', 'جرام', 0, 0, true, 1, 0 where not exists (select 1 from materials where name = 'بودرة تفتيح');
  insert into materials(name, unit, stock, cost, active, pack_size, open_qty) select 'صبغة شعر ألوان', 'جرام', 0, 0, true, 1, 0 where not exists (select 1 from materials where name = 'صبغة شعر ألوان');
  insert into materials(name, unit, stock, cost, active, pack_size, open_qty) select 'علبة صبغة بايجن', 'قطعة', 0, 100, true, 1, 0 where not exists (select 1 from materials where name = 'علبة صبغة بايجن');

  select id into v_just from materials where name = 'شامبو جاستن بلو' order by id limit 1;
  select id into v_krila from materials where name = 'كريلا محلول' order by id limit 1;
  select id into v_dand from materials where name = 'تركيبة قشرة' order by id limit 1;
  select id into v_topic from materials where name = 'توبيك' order by id limit 1;
  select id into v_powder from materials where name = 'بودرة تفتيح' order by id limit 1;
  select id into v_dye from materials where name = 'صبغة شعر ألوان' order by id limit 1;
  select id into v_bijen from materials where name = 'علبة صبغة بايجن' order by id limit 1;
  v_hairfix := 34; v_oxy := 41; v_razor := 44; v_neck := 82; v_tiss := 88; v_demo := 28;

  -- مسك صنفرة: نوع واحد بس (ديموليش 5 جم) — وتنضيف البشرة بيفضل بالتلات أنواع
  delete from service_materials where service_id = 9 and material_id in (21, 22, 42);
  insert into service_materials(service_id, material_id, qty) select 9, v_demo, 5 where not exists (select 1 from service_materials where service_id = 9 and material_id = v_demo);

  -- بنوك الخدمة: (خدمة، خامة، كمية)
  insert into service_materials(service_id, material_id, qty)
  select s, m, q from (values
    (21, v_just, 10), (21, v_krila, 3), (21, v_dand, 2),     -- علاج القشرة
    (23, v_topic, 10),                                        -- ملء فراغات
    (32, v_hairfix, 20),                                      -- فرد شعر
    (1, v_razor, 1), (1, v_neck, 1), (1, v_tiss, 5),          -- قصة شعر
    (41, v_razor, 1), (41, v_neck, 1), (41, v_tiss, 5),       -- حلاقة أطفال — حلاقة فقط
    (42, v_razor, 1), (42, v_neck, 1), (42, v_tiss, 5),       -- حلاقة أطفال + سشوار
    (20, v_powder, 200), (20, v_oxy, 300), (20, v_dye, 10),   -- صبغة شعر ألوان
    (34, v_bijen, 1)                                          -- صبغة بايجن
  ) t(s, m, q)
  where exists (select 1 from services where id = t.s)
    and not exists (select 1 from service_materials x where x.service_id = t.s and x.material_id = t.m);

  -- صبغة الألوان: الأكسجين كان 300 أصلًا، نضمن إنه 300 (مش 600 لو اتضاف قبل كده)
  update service_materials set qty = 300 where service_id = 20 and material_id = v_oxy;
end $$;
notify pgrst, 'reload schema';
