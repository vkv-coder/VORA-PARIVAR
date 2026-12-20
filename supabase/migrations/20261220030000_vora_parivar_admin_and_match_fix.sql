-- 1) Admin role
alter table public.vp_members add column if not exists is_admin boolean not null default false;

update public.vp_members set is_admin = true where family_code='D019' and name='VORA VIJAYKUMAR KANTILAL';
update public.vp_members set is_admin = true where family_code='Z124' and name='SHAH CHINTAN ARVINDKUMAR';

-- 2) who-am-i (so the frontend can tell if the signed-in member is an admin)
create or replace function public.vp_whoami(p_token uuid)
returns table (member_id bigint, name text, family_code text, branch text, is_admin boolean)
language plpgsql
security definer
set search_path to 'public'
as $$
declare mid bigint;
begin
  mid := vp_session_member(p_token);
  if mid is null then return; end if;
  return query select m.id, m.name, m.family_code, m.branch, m.is_admin from vp_members m where m.id = mid;
end;
$$;
grant execute on function public.vp_whoami(uuid) to anon;

-- 3) relaxed sign-in matching: family code + mobile is the real gate; name is
--    only used as a lenient fallback when no mobile is on file to match against.
create or replace function public.vp_digits(p text)
returns text
language sql immutable
as $$
  select regexp_replace(coalesce(p,''), '[^0-9]', '', 'g');
$$;

create or replace function public.vp_name_loose_match(stored text, typed text)
returns boolean
language plpgsql
immutable
as $$
declare
  s text := vp_norm(stored);
  t text := vp_norm(typed);
  s_tokens text[];
  t_tokens text[];
  tok text;
  hit boolean;
begin
  if t = '' then return false; end if;
  -- drop the common surname tokens, they carry no identifying signal
  s_tokens := (select array_agg(x) from unnest(string_to_array(s,' ')) x where x not in ('VORA','SHAH'));
  t_tokens := (select array_agg(x) from unnest(string_to_array(t,' ')) x where x not in ('VORA','SHAH'));
  if t_tokens is null or array_length(t_tokens,1) is null then return false; end if;
  -- every meaningful typed word must appear as a prefix of some word in the stored name
  foreach tok in array t_tokens loop
    if length(tok) < 3 then continue; end if;
    hit := false;
    if s_tokens is not null then
      for i in 1..array_length(s_tokens,1) loop
        if s_tokens[i] like tok||'%' or tok like s_tokens[i]||'%' then hit := true; end if;
      end loop;
    end if;
    if not hit then return false; end if;
  end loop;
  return true;
end;
$$;

create or replace function public.vp_request_login_code(
  p_family_code text, p_name text, p_email text, p_phone text
)
returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  m record;
  code text;
  target_email text;
  admin_email text := 'unigoods2026@gmail.com';
  phone_digits text := vp_digits(p_phone);
begin
  -- 1) try to match on family code + mobile on file (the real gate)
  if phone_digits <> '' then
    select * into m from vp_members
      where upper(trim(family_code)) = upper(trim(p_family_code))
        and vp_digits(mobile_onfile) = phone_digits
      limit 1;
  end if;

  -- 2) no mobile on file for anyone in that code, or none provided: fall back to a lenient name match
  if m.id is null then
    select * into m from vp_members
      where upper(trim(family_code)) = upper(trim(p_family_code))
        and vp_name_loose_match(name, p_name)
      order by (vp_norm(name) = vp_norm(p_name)) desc  -- prefer an exact hit if there is one
      limit 1;
  end if;

  if m.id is null then
    insert into vp_login_attempts(family_code_input, name_input, matched)
      values (p_family_code, p_name, false);
    perform net.http_post(
      url := 'https://telegram-notify.unigoods2026.workers.dev/',
      body := jsonb_build_object(
        'action','sendEmail','to', admin_email,
        'subject','Vora Parivar: unmatched sign-in attempt',
        'html','<p>Family No. <strong>'||coalesce(p_family_code,'')||'</strong> / name <strong>'||coalesce(p_name,'')||'</strong> / phone <strong>'||coalesce(p_phone,'')||'</strong> did not match any record.</p>'
      ),
      headers := jsonb_build_object('Content-Type','application/json')
    );
    return false;
  end if;

  insert into vp_login_attempts(family_code_input, name_input, matched)
    values (p_family_code, p_name, true);

  if m.email is not null and m.email_verified_at is not null then
    target_email := m.email;
  else
    if m.mobile_onfile is not null and trim(m.mobile_onfile) <> ''
       and vp_digits(m.mobile_onfile) <> phone_digits
    then
      return false;
    end if;
    if p_email is null or p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      return false;
    end if;
    update vp_members set email = p_email, updated_at = now() where id = m.id;
    target_email := p_email;
  end if;

  code := lpad(floor(random()*1000000)::text, 6, '0');
  insert into vp_otp_codes(member_id, email, code, expires_at)
    values (m.id, target_email, code, now() + interval '15 minutes');

  perform net.http_post(
    url := 'https://telegram-notify.unigoods2026.workers.dev/',
    body := jsonb_build_object(
      'action','sendEmail','to', target_email,
      'subject','Your Vora Parivar verification code',
      'html','<p>Your verification code is <strong>'||code||'</strong>. It expires in 15 minutes.</p>'
    ),
    headers := jsonb_build_object('Content-Type','application/json')
  );
  return true;
end;
$function$;

-- vp_verify_login_code must use the SAME matching logic to find the right member row
create or replace function public.vp_verify_login_code(
  p_family_code text, p_name text, p_code text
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
  phone_digits text;
begin
  select * into m from vp_members
    where upper(trim(family_code)) = upper(trim(p_family_code))
      and vp_norm(name) = vp_norm(p_name)
    limit 1;
  if m.id is null then
    select * into m from vp_members
      where upper(trim(family_code)) = upper(trim(p_family_code))
        and vp_name_loose_match(name, p_name)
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

-- 4) admin-only search + edit
create or replace function public.vp_admin_search(p_token uuid, p_q text default null)
returns setof vp_members
language plpgsql
security definer
set search_path to 'public'
as $$
declare mid bigint; is_adm boolean;
begin
  mid := vp_session_member(p_token);
  if mid is null then return; end if;
  select is_admin into is_adm from vp_members where id = mid;
  if not coalesce(is_adm,false) then return; end if;
  return query
    select * from vp_members m
    where p_q is null or p_q = ''
       or vp_norm(m.name) like '%'||vp_norm(p_q)||'%'
       or upper(m.family_code) = upper(trim(p_q))
    order by m.branch, m.family_code, m.generation
    limit 200;
end;
$$;
grant execute on function public.vp_admin_search(uuid,text) to anon;

create or replace function public.vp_admin_update_member(
  p_token uuid, p_member_id bigint, p_fields jsonb
)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare mid bigint; is_adm boolean;
begin
  mid := vp_session_member(p_token);
  if mid is null then return false; end if;
  select is_admin into is_adm from vp_members where id = mid;
  if not coalesce(is_adm,false) then return false; end if;

  update vp_members set
    name = coalesce(p_fields->>'name', name),
    family_code = coalesce(p_fields->>'family_code', family_code),
    relation = coalesce(p_fields->>'relation', relation),
    gender = coalesce(p_fields->>'gender', gender),
    city = coalesce(p_fields->>'city', city),
    state = coalesce(p_fields->>'state', state),
    country = coalesce(p_fields->>'country', country),
    mobile_onfile = coalesce(p_fields->>'mobile_onfile', mobile_onfile),
    email = coalesce(p_fields->>'email', email),
    education = coalesce(p_fields->>'education', education),
    occupation_status = coalesce(p_fields->>'occupation_status', occupation_status),
    business_type = coalesce(p_fields->>'business_type', business_type),
    company_name = coalesce(p_fields->>'company_name', company_name),
    updated_at = now()
  where id = p_member_id;
  return true;
end;
$$;
grant execute on function public.vp_admin_update_member(uuid,bigint,jsonb) to anon;
