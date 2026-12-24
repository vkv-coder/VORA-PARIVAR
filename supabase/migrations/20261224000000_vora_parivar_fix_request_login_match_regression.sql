-- Regression fix. The 2026-12-22 crash fix (...030000, "fix_unmatched_login_crash")
-- rewrote vp_request_login_code to use the %rowtype fix for the unassigned-record
-- bug, but in doing so it dropped the phone-first / exact-name / loose-name-fallback
-- matching tiers that the ORIGINAL design (...030000 on 2026-12-20, "admin_and_match_fix")
-- had, silently regressing step 1 of login (request code) to exact-name-match ONLY --
-- ignoring the contact number entirely, even though it's shown as a required field.
-- vp_verify_login_code (step 2) was never regressed and still has all three tiers.
-- Reported live: family Z124, correct family no + correct contact no rejected unless
-- the name was typed to match the stored record exactly.
--
-- Fix: restore the same three-tier matching used by vp_verify_login_code --
-- (1) family code + contact number on file, (2) exact name, (3) lenient name match --
-- so step 1 and step 2 agree on who is logging in.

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
    -- returning member: code goes only to the email already on file
    target_email := m.email;
  else
    -- first-time claim: phone must match what's already on record, if we have one on file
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
