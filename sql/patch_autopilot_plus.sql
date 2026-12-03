-- التشغيل الذاتي (جزء ٢): ٧ مزايا بتشيل شغل المدير اليومي. كلها «اقتراح وتنبيه» ومفيش أي حركة فلوس ولا خصم بيتم لوحده.
--   ١) متابعة المهام اليومية   ٢) أوامر شراء جاهزة للخامات   ٣) غياب وتأخير الموظفين   ٤) تحضير قفل اليوم
--   ٥) تقرير الصبح والمساء      ٦) تذكير العملاء اللي اختفوا ٧) كشف الحاجات الغريبة (خصومات / مصروفات)
-- بيحتاج patch_autopilot.sql و patch_autopilot_areas.sql (ويفضّل patch_staff_tasks.sql). كل ميزة مقفولة افتراضيًا ولها مفتاحها،
-- وبتشتغل بس لو المفتاح الرئيسي «enabled» شغّال. آمن لو اتشغّل أكتر من مرة.

alter table public.autopilot_policy
  add column if not exists tasks_on boolean not null default false,
  add column if not exists tasks_late_hour int not null default 18 check (tasks_late_hour between 1 and 23),
  add column if not exists tasks_confirm_min int not null default 60 check (tasks_confirm_min between 10 and 600),
  add column if not exists purch_on boolean not null default false,
  add column if not exists purch_cover numeric not null default 2 check (purch_cover >= 1 and purch_cover <= 10),
  add column if not exists att_on boolean not null default false,
  add column if not exists att_absent_min int not null default 60 check (att_absent_min between 15 and 480),
  add column if not exists att_late_min int not null default 15 check (att_late_min between 5 and 180),
  add column if not exists prep_on boolean not null default false,
  add column if not exists prep_hour int not null default 22 check (prep_hour between 0 and 23),
  add column if not exists rep_on boolean not null default false,
  add column if not exists rep_morning_hour int not null default 9 check (rep_morning_hour between 0 and 23),
  add column if not exists rep_evening_hour int not null default 22 check (rep_evening_hour between 0 and 23),
  add column if not exists ret_on boolean not null default false,
  add column if not exists ret_days int not null default 45 check (ret_days between 14 and 180),
  add column if not exists anom_on boolean not null default false,
  add column if not exists anom_disc_n int not null default 4 check (anom_disc_n between 2 and 50),
  add column if not exists anom_exp_mult numeric not null default 3 check (anom_exp_mult >= 1.5 and anom_exp_mult <= 20),
  add column if not exists anom_exp_min numeric not null default 200 check (anom_exp_min >= 0);

-- مجالات الاقتراحات: بنحافظ على أي مجال موجود فعلًا ونضيف الجداد
do $$
declare a text[];
begin
  select array_agg(distinct area) into a from public.autopilot_suggestions;
  a := coalesce(a, '{}'::text[]) || array['book','members','stock','cash','team','cust','debt','cafe','sec','tasks','purchase','attend','close','report','retain','anomaly'];
  alter table public.autopilot_suggestions drop constraint if exists autopilot_suggestions_area_check;
  execute format('alter table public.autopilot_suggestions add constraint autopilot_suggestions_area_check check (area = any(%L::text[]))', a);
end $$;

create table if not exists public.autopilot_reports (
  day date not null,
  kind text not null check (kind in ('morning', 'evening')),
  body text not null,
  created_at timestamptz not null default now(),
  primary key (day, kind)
);
alter table public.autopilot_reports enable row level security;
revoke all on public.autopilot_reports from public, anon, authenticated;

create or replace function public.autopilot_scan_plus()
returns int language plpgsql security definer set search_path = public, pg_temp as $$
declare pol autopilot_policy; v_tz text := my_tz(); v_today date; v_hr int; v_min int; n int := 0; k int; r record; f jsonb;
        v_open int; v_off int; v_txt text; v_sales numeric; v_cnt int; v_exp numeric; v_done int; v_tot int; v_new int;
begin
  select * into pol from autopilot_policy where id = 1;
  if not found or not pol.enabled then return 0; end if;
  v_today := (now() at time zone v_tz)::date;
  v_hr := extract(hour from (now() at time zone v_tz))::int;
  v_min := v_hr * 60 + extract(minute from (now() at time zone v_tz))::int;
  v_open := coalesce(p11_cfg_num('open_hour', 10), 10)::int;
  v_off := coalesce(p11_cfg_num('weekly_off', -1), -1)::int;

  -- ١) متابعة المهام اليومية
  if pol.tasks_on and p11_cfg_bool('daily_tasks_on', true) then
    if v_hr >= pol.tasks_late_hour then
      for r in select p.id, p.full_name, count(*) tot, count(*) filter (where l.id is null) todo
                 from profiles p
                 join attendance a on a.staff_id = p.id and (a.check_in at time zone v_tz)::date = v_today
                 join staff_ch_defs d on p_sw_task_ok(d, p.id, p.role::text, v_today)
                 left join staff_ch_log l on l.def_id = d.id and l.staff_id = p.id and l.day = v_today
                group by p.id, p.full_name
               having count(*) filter (where l.id is null) > 0 loop
        insert into autopilot_suggestions(area, kind, ref, title, body, tab)
          values ('tasks', 'tasks_late', r.id::text || ':' || v_today, 'مهام ناقصة: ' || coalesce(r.full_name, 'موظف'),
                  'لسه ماسجّلش ' || r.todo || ' من ' || r.tot || ' مهمة النهارده (بعد الساعة ' || pol.tasks_late_hour || ':00).', 'tkm')
          on conflict (kind, ref) do nothing;
        get diagnostics k = row_count; n := n + k;
      end loop;
    end if;
    if not (pol.mgr_on and pol.mgr_ch) then
      for r in select l.staff_id, p.full_name, count(*) c from staff_ch_log l left join profiles p on p.id = l.staff_id
                where l.status = 'claimed' and l.day = v_today and l.created_at < now() - make_interval(mins => pol.tasks_confirm_min)
                group by l.staff_id, p.full_name loop
        insert into autopilot_suggestions(area, kind, ref, title, body, tab)
          values ('tasks', 'tasks_unconfirmed', r.staff_id::text || ':' || v_today, 'مهام مستنية تأكيدك: ' || coalesce(r.full_name, 'موظف'),
                  r.c || ' مهمة اتسجّلت من أكتر من ' || pol.tasks_confirm_min || ' دقيقة ولسه محدش أكّدها.', 'swh')
          on conflict (kind, ref) do nothing;
        get diagnostics k = row_count; n := n + k;
      end loop;
    end if;
  end if;

  -- ٢) أوامر شراء جاهزة للخامات اللي وصلت للحد الأدنى، متجمّعة على آخر مورد اشترينا منه
  if pol.purch_on then
    for r in
      with m as (
        select mt.id, mt.name, mt.unit, mt.stock, mt.min_stock,
               greatest(ceil(mt.min_stock * pol.purch_cover - mt.stock), 1) need,
               (select pu.supplier_id from purchase_items pi join purchases pu on pu.id = pi.purchase_id
                 where pi.material_id = mt.id and pu.supplier_id is not null order by pu.bought_on desc, pu.id desc limit 1) sup
          from materials mt
         where coalesce(mt.active, true) and not coalesce(mt.archived, false) and mt.min_stock > 0 and mt.stock <= mt.min_stock)
      select coalesce(s.id, 0) sid, coalesce(s.name, 'مورد غير محدد') sname, s.phone, count(*) c,
             string_agg(m.name || ' × ' || m.need || ' ' || coalesce(m.unit, '') || ' (الرصيد ' || m.stock || ')', E'\n' order by m.name) lines
        from m left join suppliers s on s.id = m.sup
       group by s.id, s.name, s.phone loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('purchase', 'purchase_order', r.sid || ':' || v_today, 'أمر شراء جاهز من ' || r.sname || ' (' || r.c || ' صنف)',
                r.lines || coalesce(E'\nتليفون المورد: ' || r.phone, '') || E'\nراجع الكميات وسجّل الشراء من «المشتريات».', 'fin')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
  end if;

  -- ٣) غياب وتأخير الموظفين (تنبيه بس: الخصم أو تسجيل الغياب بقرارك)
  if pol.att_on then
    v_new := 0;
    if v_min >= v_open * 60 + pol.att_absent_min and extract(dow from v_today)::int <> v_off then
      for r in select p.id, p.full_name from profiles p
                where p.role::text in ('barber', 'assistant', 'cashier')
                  and exists (select 1 from attendance a where a.staff_id = p.id and a.check_in > now() - interval '14 days' and (a.check_in at time zone v_tz)::date < v_today)
                  and not exists (select 1 from attendance a where a.staff_id = p.id and (a.check_in at time zone v_tz)::date = v_today)
                  and not exists (select 1 from staff_leaves sl where sl.staff_id = p.id and v_today between sl.from_date and sl.to_date) loop
        insert into autopilot_suggestions(area, kind, ref, title, body, tab)
          values ('attend', 'staff_absent', r.id::text || ':' || v_today, 'ماسجّلش حضور: ' || coalesce(r.full_name, 'موظف'),
                  'عدّى ' || pol.att_absent_min || ' دقيقة على فتح الصالون (' || v_open || ':00). لو غايب سجّله «غياب» من الحضور، ولو في إجازة سجّلها.', 'att')
          on conflict (kind, ref) do nothing;
        get diagnostics k = row_count; n := n + k; v_new := v_new + k;
      end loop;
    end if;
    for r in select a.id, p.full_name, a.late_min from attendance a join profiles p on p.id = a.staff_id
              where (a.check_in at time zone v_tz)::date = v_today and coalesce(a.late_min, 0) >= pol.att_late_min loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('attend', 'staff_late', r.id::text, 'اتأخر: ' || coalesce(r.full_name, 'موظف'), 'حضر متأخر ' || r.late_min || ' دقيقة النهارده.', 'att')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k; v_new := v_new + k;
    end loop;
    if v_new > 0 then
      begin perform push_send(push_staff_ids(array['owner', 'manager'], null, null), 'حضور الموظفين', 'فيه ' || v_new || ' تنبيه غياب أو تأخير. شوف «التشغيل الذاتي».',
                              'ap_att_' || to_char(now() at time zone v_tz, 'YYYYMMDDHH24'), false);
      exception when others then null; end;
    end if;
  end if;

  -- ٤) تحضير قفل اليوم: المتوقع في الدرج وكل اللي لسه معلّق، وإنت تدخل الجرد الفعلي بس
  if pol.prep_on and v_hr >= pol.prep_hour and not exists (select 1 from cash_closings c where c.day = v_today) then
    begin
      f := day_figures(v_today);
      select count(*) into v_cnt from invoices i where (i.created_at at time zone v_tz)::date = v_today and coalesce(i.unpaid, false);
      select count(*) into v_tot from appointments ap where ap.day = v_today and ap.status in ('upcoming', 'checked_in', 'in_service');
      v_txt := 'المتوقع في الدرج (كاش): ' || round(expected_cash_of(f, (f->>'opening')::numeric)) || ' ج'
        || E'\nرصيد أول اليوم: ' || round((f->>'opening')::numeric) || ' · مبيعات كاش: ' || round((f->>'cash_sales')::numeric)
        || ' · كارت: ' || round(coalesce((f->>'card_sales')::numeric, 0)) || ' · محفظة: ' || round(coalesce((f->>'wallet_sales')::numeric, 0))
        || E'\nمصروفات من الدرج: ' || round((f->>'exp_cash')::numeric) || ' · مشتريات كاش: ' || round((f->>'pur_cash')::numeric)
        || E'\nفواتير آجلة النهارده: ' || v_cnt || ' · تذاكر لسه مفتوحة: ' || v_tot
        || E'\nعدّ الدرج واكتب الجرد وقفّل اليوم.';
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('close', 'close_prep', v_today::text, 'جاهز لقفل اليوم', v_txt, 'cash')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    exception when others then null;
    end;
  end if;

  -- ٥) تقرير الصبح والمساء
  if pol.rep_on then
    if v_hr >= pol.rep_morning_hour and v_hr < pol.rep_evening_hour and not exists (select 1 from autopilot_reports where day = v_today and kind = 'morning') then
      select coalesce(sum(i.total) filter (where not coalesce(i.unpaid, false)), 0), count(*) into v_sales, v_cnt from invoices i where (i.created_at at time zone v_tz)::date = v_today - 1;
      select coalesce(sum(e.amount), 0) into v_exp from expenses e where e.spent_on = v_today - 1 and not coalesce(e.prev_day, false);
      select count(*) into v_tot from appointments ap where ap.day = v_today and ap.status in ('upcoming', 'checked_in', 'in_service', 'done');
      select count(*) into v_done from materials mt where coalesce(mt.active, true) and not coalesce(mt.archived, false) and mt.min_stock > 0 and mt.stock <= mt.min_stock;
      v_txt := 'امبارح: مبيعات ' || round(v_sales) || ' ج من ' || v_cnt || ' فاتورة · مصروفات ' || round(v_exp) || ' ج · الصافي ' || round(v_sales - v_exp) || ' ج'
        || E'\nالنهارده: ' || v_tot || ' حجز'
        || E'\nخامات على الحد الأدنى: ' || v_done
        || E'\nاقتراحات مفتوحة محتاجة قرارك: ' || (select count(*) from autopilot_suggestions where status = 'open');
      insert into autopilot_reports(day, kind, body) values (v_today, 'morning', v_txt) on conflict do nothing;
      get diagnostics k = row_count;
      if k > 0 then
        insert into autopilot_suggestions(area, kind, ref, title, body, tab) values ('report', 'daily_report', 'morning:' || v_today, 'تقرير الصبح', v_txt, 'day') on conflict (kind, ref) do nothing;
        begin perform push_send(push_staff_ids(array['owner'], null, null), 'تقرير الصبح', left(v_txt, 140), 'ap_rep_m_' || v_today, false); exception when others then null; end;
        n := n + 1;
      end if;
    end if;
    if v_hr >= pol.rep_evening_hour and not exists (select 1 from autopilot_reports where day = v_today and kind = 'evening') then
      select coalesce(sum(i.total) filter (where not coalesce(i.unpaid, false)), 0), count(*) into v_sales, v_cnt from invoices i where (i.created_at at time zone v_tz)::date = v_today;
      select coalesce(sum(e.amount), 0) into v_exp from expenses e where e.spent_on = v_today and not coalesce(e.prev_day, false);
      select count(*) filter (where l.status in ('confirmed', 'spun')), count(*) into v_done, v_tot from staff_ch_log l where l.day = v_today;
      v_txt := 'النهارده: مبيعات ' || round(v_sales) || ' ج من ' || v_cnt || ' فاتورة · مصروفات ' || round(v_exp) || ' ج · الصافي ' || round(v_sales - v_exp) || ' ج'
        || E'\nالحضور: ' || (select count(distinct a.staff_id) from attendance a where (a.check_in at time zone v_tz)::date = v_today) || ' موظف'
        || ' · غياب متنبَّه له: ' || (select count(*) from autopilot_suggestions where kind = 'staff_absent' and ref like '%:' || v_today)
        || E'\nالمهام: ' || v_done || ' اتأكّدت من ' || v_tot || ' اتسجّلت'
        || E'\nالقفل: ' || case when exists (select 1 from cash_closings c where c.day = v_today) then 'اتقفل ✓' else 'لسه ماتقفلش' end;
      insert into autopilot_reports(day, kind, body) values (v_today, 'evening', v_txt) on conflict do nothing;
      get diagnostics k = row_count;
      if k > 0 then
        insert into autopilot_suggestions(area, kind, ref, title, body, tab) values ('report', 'daily_report', 'evening:' || v_today, 'تقرير المساء', v_txt, 'day') on conflict (kind, ref) do nothing;
        begin perform push_send(push_staff_ids(array['owner'], null, null), 'تقرير المساء', left(v_txt, 140), 'ap_rep_e_' || v_today, false); exception when others then null; end;
        n := n + 1;
      end if;
    end if;
  end if;

  -- ٦) تذكير بالعملاء اللي اختفوا (مرة في الأسبوع، أحدث ١٠)
  if pol.ret_on then
    select count(*), string_agg(x.line, E'\n' order by x.last_v desc) into v_cnt, v_txt from (
      select c.name || coalesce(' · ' || c.phone, '') || ' · آخر زيارة ' || to_char(max(i.created_at) at time zone v_tz, 'YYYY-MM-DD') line, max(i.created_at) last_v
        from customers c join invoices i on i.customer_id = c.id
       group by c.id, c.name, c.phone
      having count(*) >= 2 and max(i.created_at) < now() - make_interval(days => pol.ret_days) and max(i.created_at) >= now() - make_interval(days => pol.ret_days * 4)
       order by max(i.created_at) desc limit 10) x;
    if v_cnt > 0 then
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('retain', 'customers_away', to_char(v_today, 'IYYY-IW'), 'عملاء ماجوش من ' || pol.ret_days || ' يوم', v_txt || E'\nكلّمهم أو ابعتلهم عرض.', 'ret')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end if;
  end if;

  -- ٧) كشف الحاجات الغريبة
  if pol.anom_on then
    for r in select i.cashier_id, p.full_name, count(*) c, sum(i.discount) tot from invoices i left join profiles p on p.id = i.cashier_id
              where (i.created_at at time zone v_tz)::date = v_today and coalesce(i.discount, 0) > 0 and i.cashier_id is not null
              group by i.cashier_id, p.full_name having count(*) >= pol.anom_disc_n loop
      insert into autopilot_suggestions(area, kind, ref, title, body, tab)
        values ('anomaly', 'many_discounts', r.cashier_id::text || ':' || v_today, 'خصومات كتير: ' || coalesce(r.full_name, 'موظف'),
                r.c || ' فاتورة بخصم النهارده بإجمالي ' || round(r.tot) || ' ج. راجعها.', 'inv')
        on conflict (kind, ref) do nothing;
      get diagnostics k = row_count; n := n + k;
    end loop;
    for r in select e.id, e.category, e.amount, e.note,
                    (select avg(x.amount) from expenses x where x.category = e.category and x.id <> e.id and x.spent_on >= v_today - 60 and x.spent_on < v_today) av,
                    (select count(*) from expenses x where x.category = e.category and x.id <> e.id and x.spent_on >= v_today - 60 and x.spent_on < v_today) cn
               from expenses e where e.spent_on = v_today and e.purchase_id is null and e.amount >= pol.anom_exp_min loop
      if r.cn >= 3 and r.amount >= pol.anom_exp_mult * r.av then
        insert into autopilot_suggestions(area, kind, ref, title, body, tab)
          values ('anomaly', 'big_expense', r.id::text, 'مصروف أكبر من العادة: ' || r.category,
                  round(r.amount) || ' ج وده ' || round(r.amount / nullif(r.av, 0), 1) || ' ضعف متوسط البند (' || round(r.av) || ' ج).' || coalesce(' ملاحظة: ' || nullif(r.note, ''), ''), 'rep')
          on conflict (kind, ref) do nothing;
        get diagnostics k = row_count; n := n + k;
      end if;
    end loop;
  end if;
  return n;
end $$;

-- حفظ مفاتيح وحدود الجزء ده (المالك بس)
create or replace function public.autopilot_save_plus(p_policy jsonb)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not is_owner() then raise exception 'السياسة للمالك بس'; end if;
  update autopilot_policy set
    tasks_on = coalesce((p_policy->>'tasks_on')::boolean, tasks_on),
    tasks_late_hour = coalesce((p_policy->>'tasks_late_hour')::int, tasks_late_hour),
    tasks_confirm_min = coalesce((p_policy->>'tasks_confirm_min')::int, tasks_confirm_min),
    purch_on = coalesce((p_policy->>'purch_on')::boolean, purch_on),
    purch_cover = coalesce((p_policy->>'purch_cover')::numeric, purch_cover),
    att_on = coalesce((p_policy->>'att_on')::boolean, att_on),
    att_absent_min = coalesce((p_policy->>'att_absent_min')::int, att_absent_min),
    att_late_min = coalesce((p_policy->>'att_late_min')::int, att_late_min),
    prep_on = coalesce((p_policy->>'prep_on')::boolean, prep_on),
    prep_hour = coalesce((p_policy->>'prep_hour')::int, prep_hour),
    rep_on = coalesce((p_policy->>'rep_on')::boolean, rep_on),
    rep_morning_hour = coalesce((p_policy->>'rep_morning_hour')::int, rep_morning_hour),
    rep_evening_hour = coalesce((p_policy->>'rep_evening_hour')::int, rep_evening_hour),
    ret_on = coalesce((p_policy->>'ret_on')::boolean, ret_on),
    ret_days = coalesce((p_policy->>'ret_days')::int, ret_days),
    anom_on = coalesce((p_policy->>'anom_on')::boolean, anom_on),
    anom_disc_n = coalesce((p_policy->>'anom_disc_n')::int, anom_disc_n),
    anom_exp_mult = coalesce((p_policy->>'anom_exp_mult')::numeric, anom_exp_mult),
    anom_exp_min = coalesce((p_policy->>'anom_exp_min')::numeric, anom_exp_min),
    updated_by = auth.uid(), updated_at = now()
   where id = 1;
  insert into autopilot_log(kind, ref, decision, detail) values ('policy', null, 'changed', p_policy);
end $$;

do $$
begin
  revoke all on function public.autopilot_scan_plus() from public, anon, authenticated;
  grant execute on function public.autopilot_scan_plus() to service_role;
  revoke all on function public.autopilot_save_plus(jsonb) from public, anon;
  grant execute on function public.autopilot_save_plus(jsonb) to authenticated, service_role;
  if to_regclass('cron.job') is not null then
    if exists (select 1 from cron.job where jobname = 'autopilot-plus') then perform cron.unschedule('autopilot-plus'); end if;
    perform cron.schedule('autopilot-plus', '*/15 * * * *', 'select public.autopilot_scan_plus()');
  end if;
end $$;

notify pgrst, 'reload schema';
