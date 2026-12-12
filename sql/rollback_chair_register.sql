-- rollback_chair_register.sql — بيرجّع الدالة زي ما كانت (مفيش) وبيمسح أي تسجيل معلّق
-- ملاحظة: صفوف الفواتير المفتوحة العادية (status='open') مش بتتمسح.
drop function if exists public.chair_register(integer, text, text, bigint[]);
delete from open_invoices where status = 'pending';
