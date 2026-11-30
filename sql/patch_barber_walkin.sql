-- الصنايعي يسجّل زبون وصل الصالون في دوره هو بس (من تابلت الصنايعية).
-- نفس خطوات walk_in_ticket_v2 (عميل بالموبايل أو جديد، تذكرة حاضر في الدور) بس الحلاق دايمًا هو نفسه
-- ومينفعش يسجّل لحلاق تاني. الخدمات مطلوبة عشان الحساب بعد كده.
-- إعداد التشغيل: app_settings.barber_can_register (الافتراضي شغّال).
create or replace function barber_walk_in(p_name text, p_phone text, p_services bigint[]) returns jsonb
language plpgsql security definer set search_path=public,pg_temp as $$
declare v_me uuid := auth.uid(); v_c bigint; v_ph text := regexp_replace(coalesce(p_phone,''),'\D','','g');
        v_n text := nullif(btrim(coalesce(p_name,'')),''); r jsonb;
begin
  if v_me is null or not exists(select 1 from profiles where id=v_me and role::text='barber') then raise exception 'للصنايعية بس'; end if;
  if not p11_cfg_bool('barber_can_register',true) then raise exception 'تسجيل الصنايعي للزبائن متوقف'; end if;
  if v_n is null or char_length(v_n)<2 or char_length(v_n)>60 then raise exception 'اكتب اسم الزبون (من حرفين لـ 60 حرف)'; end if;
  if coalesce(array_length(p_services,1),0)=0 then raise exception 'اختار الخدمة'; end if;
  if v_ph<>'' then
    if v_ph !~ '^01[0-9]{9}$' then raise exception 'رقم الموبايل غير صحيح (11 رقم ويبدأ بـ 01)'; end if;
    perform pg_advisory_xact_lock(hashtextextended('p14ph:'||v_ph,0));
    select c.id into v_c from customers c where (c.phone=v_ph or c.id=public.phone_alias_customer(v_ph));
    if v_c is null then
      insert into customers(name,phone) values (v_n,v_ph) on conflict (phone) where phone is not null do nothing;
      select c.id into v_c from customers c where (c.phone=v_ph or c.id=public.phone_alias_customer(v_ph));
    end if;
  end if;
  if v_c is null then insert into customers(name) values (v_n) returning id into v_c; end if;
  r := p14_make_ticket(v_c, v_me, biz_today(), current_period(), p_services, 'checked_in'::appt_status, 'walk_in');
  return jsonb_build_object('ok',true,'existing',coalesce((r->>'existing')::boolean,false),'id',(r->>'id')::bigint,
                            'no',r->>'no','code',r->>'code');
end $$;
revoke all on function barber_walk_in(text,text,bigint[]) from public, anon;
grant execute on function barber_walk_in(text,text,bigint[]) to authenticated;
