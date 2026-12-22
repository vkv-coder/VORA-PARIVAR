-- vp_request_login_code and vp_verify_login_code declared their lookup
-- variable as a bare `record`, which Postgres leaves structurally
-- unassigned when the SELECT INTO matches zero rows. The very next line
-- (`if m.id is null`) then throws `55000: record "m" is not assigned yet`
-- instead of the intended clean rejection -- so every mistyped family
-- code/name crashed with a raw Postgres error, and (for the login-code
-- request path) skipped the admin-notification insert that's supposed to
-- fire on an unmatched attempt. Fix: type the variable as the table's own
-- rowtype, so a zero-row SELECT INTO yields an all-NULL row instead of an
-- unassigned record, and `m.id is null` works as originally intended.

create or replace function public.vp_request_login_code(
  p_family_code text, p_name text, p_email text, p_phone text
)
returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  m public.vp_members%rowtype;
  code text;
  target_email text;
  admin_email text := 'unigoods2026@gmail.com';
begin
  select * into m
    from vp_members
    where upper(trim(family_code)) = upper(trim(p_family_code))
      and vp_norm(name) = vp_norm(p_name)
    limit 1;

  if m.id is null then
    insert into vp_login_attempts(family_code_input, name_input, matched)
      values (p_family_code, p_name, false);
    perform net.http_post(
      url := 'https://telegram-notify.unigoods2026.workers.dev/',
      body := jsonb_build_object(
        'action','sendEmail','to', admin_email,
        'subject','Vora Parivar: unmatched sign-in attempt',
        'html','<p>Family No. <strong>'||coalesce(p_family_code,'')||'</strong> / name <strong>'||coalesce(p_name,'')||'</strong> did not match any record.</p>'
      ),
      headers := jsonb_build_object('Content-Type','application/json')
    );
    return false;
  end if;

  insert into vp_login_attempts(family_code_input, name_input, matched)
    values (p_family_code, p_name, true);

  if m.email is not null and m.email_verified_at is not null then
    -- returning member: code goes only to the email already on file
    target_email := m.email;
  else
    -- first-time claim: phone must match what's already on record, if we have one on file
    if m.mobile_onfile is not null and trim(m.mobile_onfile) <> ''
       and regexp_replace(m.mobile_onfile,'[^0-9]','','g') <> regexp_replace(coalesce(p_phone,''),'[^0-9]','','g')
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

create or replace function public.vp_verify_login_code(
  p_family_code text, p_name text, p_code text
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
begin
  select * into m from vp_members
    where upper(trim(family_code)) = upper(trim(p_family_code))
      and vp_norm(name) = vp_norm(p_name)
    limit 1;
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
