-- Critical bug: vp_verify_login_code re-finds the member using ONLY name
-- matching, ignoring phone entirely -- but vp_request_login_code (which
-- actually issued the code) matches on PHONE first. A common first name
-- like "Vijay" loosely matches every household member whose name contains
-- it as a prefix (husband, and anyone named "...kumar" after him, e.g. his
-- own wife "Usha VIJAYKUMAR" and son "Aditya VIJAYKUMAR"), and the fallback
-- query had no tie-break -- so verify could silently resolve to a
-- completely different person than the one the code was actually sent to,
-- making a 100% correctly-typed code always report "incorrect or expired".
-- Reproduced live: family D019, name "Vijay Vora" resolved to Usha (id 84)
-- instead of Vijay (id 83) with the old, unordered query.
create or replace function public.vp_verify_login_code(
  p_family_code text, p_name text, p_code text, p_phone text default null
)
returns uuid
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  m record;
  otp record;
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
-- Drop the old 3-arg overload so the client always hits the phone-aware version.
drop function if exists public.vp_verify_login_code(text,text,text);
