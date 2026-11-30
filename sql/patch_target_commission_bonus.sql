-- تارجت: مستوى "زيادة نسبة العمولة" (نقط مئوية) على الشهر اللي اتحقق فيه التارجت بس.
-- مثال: عمولة 40% + مستوى 5 = صافي الشهر × 45%. الزيادة بتتصرف كمكافأة (الفرق = صافي الشهر × 5%)
-- من غير ما تتغير نسبة العمولة الأساسية للموظف.
-- صافي الشهر = نفس معادلة العمولة في staff_summary: (المبيعات − حصة المساعد − خدمة خارج المحل − تكلفة الخامات).
-- المبلغ بيتحدّث مع كل فاتورة، والصرف بيتحسب نهائي ومبيتصرفش إلا بعد ما الفترة تخلص.
alter table staff_target_tiers  add column if not exists bonus_pct numeric not null default 0 check (bonus_pct>=0 and bonus_pct<=100);
alter table staff_target_awards add column if not exists bonus_pct numeric not null default 0;

create or replace function p13_pct_extra(p_staff uuid, p_s date, p_e date, p_pct numeric) returns numeric
language plpgsql stable security definer set search_path=public as $$
declare tz text:=p11_tz(); f timestamptz; t timestamptz; s numeric; ac numeric; outs numeric; mc numeric;
begin
  f:=(p_s::timestamp at time zone tz); t:=((p_e+1)::timestamp at time zone tz);
  select coalesce(sum(total),0) into s from invoices where barber_id=p_staff and created_at>=f and created_at<t;
  select coalesce(sum(ii.assistant_cut),0), coalesce(sum(ii.mat_cost),0) into ac, mc
    from invoice_items ii join invoices i on i.id=ii.invoice_id where i.barber_id=p_staff and i.created_at>=f and i.created_at<t;
  select coalesce(sum(ii.unit_price*ii.qty),0) into outs from invoice_items ii join invoices i on i.id=ii.invoice_id
    where i.barber_id=p_staff and i.created_at>=f and i.created_at<t and ii.item_type='service' and ii.item_id=0 and ii.name='خدمة خارج المحل';
  return round(greatest(s-ac-outs-mc,0)*coalesce(p_pct,0)/100,2);
end $$;

create or replace function p13_progress(p_staff uuid, p_record boolean) returns jsonb
language plpgsql security definer set search_path=public as $$
declare v_today date := biz_today();
        r record; w record; v_act numeric; v_pct numeric; v_tiers jsonb; v_next jsonb; v_out jsonb := '[]'::jsonb;
begin
  if not exists (select 1 from profiles where id = p_staff and role::text = 'barber') then
    return '[]'::jsonb;
  end if;
  for r in
    select distinct on (t.metric, t.period) t.*
      from staff_targets t
     where t.active and (t.staff_id = p_staff or t.staff_id is null)
     order by t.metric, t.period, (t.staff_id is null)
  loop
    select * into w from p13_window(r.period, v_today);
    v_act := p13_actual(p_staff, r.metric, w.s, w.e);
    v_pct := round(v_act / r.target_value * 100, 1);

    select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'pct', x.threshold_pct, 'label', x.label,
             'amount', x.reward_amount, 'bonus_pct', x.bonus_pct, 'reached', v_pct >= x.threshold_pct) order by x.threshold_pct), '[]'::jsonb)
      into v_tiers from staff_target_tiers x where x.target_id = r.id;

    if p_record then
      insert into staff_target_awards(target_id, tier_id, staff_id, period_start, period_end, metric, period, label, achieved_pct, amount, bonus_pct)
      select r.id, x.id, p_staff, w.s, w.e, r.metric, r.period, x.label, v_pct,
             x.reward_amount + case when x.bonus_pct>0 then p13_pct_extra(p_staff, w.s, w.e, x.bonus_pct) else 0 end, x.bonus_pct
        from staff_target_tiers x
       where x.target_id = r.id and v_pct >= x.threshold_pct
      on conflict (tier_id, staff_id, period_start) do update
        set amount = excluded.amount, achieved_pct = excluded.achieved_pct
        where staff_target_awards.status = 'earned' and staff_target_awards.bonus_pct > 0;
    end if;

    v_next := null;
    select jsonb_build_object('label', x.label, 'pct', x.threshold_pct,
             'remaining', round(greatest(x.threshold_pct / 100 * r.target_value - v_act, 0), 2), 'amount', x.reward_amount, 'bonus_pct', x.bonus_pct)
      into v_next
      from staff_target_tiers x where x.target_id = r.id and x.threshold_pct > v_pct
     order by x.threshold_pct limit 1;

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', r.id, 'title', coalesce(r.title, ''), 'metric', r.metric, 'period', r.period,
      'start', w.s, 'end', w.e, 'days_left', greatest(w.e - v_today + 1, 0),
      'target', r.target_value, 'actual', round(v_act, 2), 'pct', v_pct, 'tiers', v_tiers, 'next', v_next));
  end loop;
  return v_out;
end $$;

create or replace function pay_target_award(p_id bigint) returns jsonb
language plpgsql security definer set search_path=public as $$
declare a staff_target_awards%rowtype; v_tx bigint; v_extra numeric; v_base numeric;
begin
  if not is_mgr() then raise exception 'غير مصرح'; end if;
  select * into a from staff_target_awards where id = p_id for update;
  if not found then raise exception 'المكافأة غير موجودة'; end if;
  if a.status <> 'earned' then raise exception 'المكافأة دي اتصرفت أو اتلغت'; end if;
  if a.bonus_pct > 0 then
    if biz_today() <= a.period_end then
      raise exception 'زيادة العمولة بتتحسب على صافي الفترة كلها، استنى لحد ما تخلص (%)', a.period_end; end if;
    select coalesce(reward_amount,0) into v_base from staff_target_tiers where id = a.tier_id;
    v_extra := p13_pct_extra(a.staff_id, a.period_start, a.period_end, a.bonus_pct);
    a.amount := coalesce(v_base,0) + v_extra;
    update staff_target_awards set amount = a.amount where id = a.id;
  end if;
  if a.amount > 0 then
    insert into staff_transactions(staff_id, kind, amount, note)
    values (a.staff_id, 'bonus', a.amount, 'تحفيز تارجت: ' || coalesce(a.label, '') || case when a.bonus_pct>0 then ' (+'||a.bonus_pct||'% عمولة)' else '' end)
    returning id into v_tx;
  end if;
  update staff_target_awards set status = 'paid', paid_tx_id = v_tx, paid_by = auth.uid(), paid_at = now() where id = a.id;
  return jsonb_build_object('ok', true, 'amount', a.amount);
end $$;
