-- rollback_look_photo_and_code.sql — بيرجّع كل حاجة زي ما كانت
-- تحذير: مسح عمود الصورة بيمسح صور القصص اللي اتحفظت. لو فيه صور مهمة، اعمل نسخة احتياطية الأول:
--   create table customer_looks_photo_backup as select customer_id, photo, photo_at from customer_looks where photo is not null;

drop function if exists public.look_by_code(text);
drop function if exists public.look_photo_set(bigint, text);
drop function if exists public.look_save_staff(bigint, text, text, text, text, text);

-- رجّع ملف اللوك زي ما كان (من غير الصورة)
create or replace function public.p_look_json(p_customer bigint)
returns jsonb
language sql
stable security definer
set search_path to 'public'
as $f$
  select coalesce((select jsonb_build_object('last_cut', l.last_cut, 'clipper', l.clipper, 'grade', l.grade, 'beard_style', l.beard_style, 'notes', l.notes, 'wish_style', l.wish_style, 'updated_at', l.updated_at)
                   from customer_looks l where l.customer_id = p_customer), '{}'::jsonb) $f$;

alter table public.customer_looks drop column if exists photo_at;
alter table public.customer_looks drop column if exists photo;
