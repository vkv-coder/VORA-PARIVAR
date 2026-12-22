-- Corrective migration. The previous migration (...030000) recreated
-- vp_verify_login_code using its OLD 3-argument signature (family_code,
-- name, code), not realizing a LATER migration (...010000, commit d527b7d)
-- had already replaced it with a 4-argument phone-aware version and
-- explicitly dropped the 3-arg overload to prevent exactly this collision
-- (gotcha: CREATE OR REPLACE with a different signature creates a second
-- overload, it doesn't replace). That re-created the stale 3-arg overload
-- -- itself PUBLIC-executable by Postgres' function-creation default -- and
-- broke every real call with PGRST203 "ambiguous overload" (confirmed live).
--
-- This migration: (1) drops the wrongly-recreated 3-arg overload, and
-- (2) re-applies the unassigned-record fix (see ...030000's own comment)
-- to the CORRECT, current 4-arg version, preserving its phone-first /
-- exact-name / loose-name fallback matching exactly as commit d527b7d
-- left it.

drop function if exists public.vp_verify_login_code(text,text,text);

create or replace function public.vp_verify_login_code(
  p_family_code text, p_name text, p_code text, p_phone text default null
)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  m public.vp_members%rowtype;
  otp public.vp_otp_codes%rowtype;
  new_token uuid;
  phone_digits text := vp_digits(p_phone);
begin
  if phone_digits <> '' then
    select * into m from vp_members
      where upper(trim(family_code)) = upper(trim(p_family_code))
        and vp_digits(mobile_onfile) = phone_digits
      limit 1;
  end if;

  if m.id is null then
    select * into m from vp_members
      where upper(trim(family_code)) = upper(trim(p_family_code))
        and vp_norm(name) = vp_norm(p_name)
      order by id
      limit 1;
  end if;
  if m.id is null then
    select * into m from vp_members
      where upper(trim(family_code)) = upper(trim(p_family_code))
        and vp_name_loose_match(name, p_name)
      order by id
      limit 1;
  end if;
  if m.id is null then return null; end if;

  select * into otp from vp_otp_codes
    where member_id = m.id and code = p_code and used = false and expires_at > now()
    order by created_at desc limit 1;
  if otp.id is null then return null; end if;

  update vp_otp_codes set used = true where id = otp.id;
  update vp_members set email_verified_at = coalesce(email_verified_at, now()) where id = m.id;

  new_token := gen_random_uuid();
  insert into vp_sessions(member_id, token, expires_at)
    values (m.id, new_token, now() + interval '30 days');

  return new_token;
end;
$$;
grant execute on function public.vp_verify_login_code(text,text,text,text) to anon;
