-- patch_notice_split_fix.sql
-- إشعار العمولة على فاتورة بحلاقين: الترigger القديم كان بيخرج من غير أي إشعار
-- لو رأس الفاتورة من غير حلاق، حتى لو كل بند في الفاتورة عليه حلاقه.
-- هنا الشرط اتشال: الدالة invoice_barber_commission أصلاً مش بترجّع غير الحلاقين الحقيقيين.
-- مفيش أي تغيير في الأرقام — بس الإشعار بقى بيطلع للحلاقين اللي على البنود.
begin;

create or replace function public.trg_staff_notice_commission()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $f$
declare r record; v_name text; v_cur text; v_body text;
begin
  -- فاتورة مكتملة ومش فاتورة تسوية آجل
  if new.total is null or new.total <= 0 or new.settles_invoice is not null then
    return null;
  end if;
  select c.name into v_name from customers c where c.id = new.customer_id;
  v_name := coalesce(nullif(btrim(v_name), ''), 'زبون');
  v_cur := coalesce((select s.value #>> '{}' from app_settings s where s.key = 'currency'), 'ج.م');
  for r in select * from invoice_barber_commission(new.id) loop
    if r.amount is null or r.amount <= 0 then continue; end if;
    insert into staff_notices(staff_id, invoice_id, invoice_no, customer_name, amount)
    values (r.staff_id, new.id, new.no, v_name, r.amount)
    on conflict (invoice_id, staff_id) where kind = 'commission' do nothing;
    if found then
      v_body := v_name || ' — ' || trim(to_char(r.amount, 'FM999999990.00')) || ' ' || v_cur;
      begin
        perform push_send(array[r.staff_id], 'تم إضافة عمولتك من الزبون', v_body, 'me', 'comm-' || new.id, false);
      exception when others then null;
      end;
    end if;
  end loop;
  return null;
end $f$;

commit;
