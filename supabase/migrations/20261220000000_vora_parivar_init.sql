-- Vora Parivar: initial schema + RPCs
-- Tables are vp_-prefixed in public schema, matching the convention already used
-- by this project's other apps (e.g. family_trees for VORA-FAMILY-TREE).
-- RLS is enabled on every table with NO anon policies: all access goes through
-- SECURITY DEFINER RPCs granted to anon, never raw table access.

create table public.vp_members (
  id bigint generated always as identity primary key,
  family_code text not null,
  original_family_no text,
  branch text not null check (branch in ('dhrangadhra','zinzuwada')),
  name text not null,
  relation text,
  generation int,
  gender text,
  dob date,
  city text,
  state text,
  country text default 'India',
  pincode text,
  address text,
  mobile_onfile text,
  email text,
  email_verified_at timestamptz,
  education text,
  occupation_status text,
  business_type text,
  company_name text,
  lineage jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index vp_members_family_code_idx on public.vp_members (family_code);
create index vp_members_branch_idx on public.vp_members (branch);
create index vp_members_email_idx on public.vp_members (lower(email));

create table public.vp_otp_codes (
  id bigint generated always as identity primary key,
  member_id bigint not null references public.vp_members(id) on delete cascade,
  email text not null,
  code text not null,
  expires_at timestamptz not null,
  used boolean not null default false,
  created_at timestamptz not null default now()
);
create index vp_otp_codes_member_idx on public.vp_otp_codes (member_id, used, expires_at);

create table public.vp_sessions (
  id bigint generated always as identity primary key,
  member_id bigint not null references public.vp_members(id) on delete cascade,
  token uuid not null default gen_random_uuid(),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);
create unique index vp_sessions_token_idx on public.vp_sessions (token);

create table public.vp_login_attempts (
  id bigint generated always as identity primary key,
  family_code_input text,
  name_input text,
  matched boolean not null,
  created_at timestamptz not null default now()
);

alter table public.vp_members enable row level security;
alter table public.vp_otp_codes enable row level security;
alter table public.vp_sessions enable row level security;
alter table public.vp_login_attempts enable row level security;
-- No policies created: anon has zero direct table access. All reads/writes
-- happen through SECURITY DEFINER functions below, granted explicitly.

-- ---------- helpers ----------
create or replace function public.vp_norm(p text)
returns text
language sql immutable
as $$
  select trim(regexp_replace(upper(coalesce(p,'')), '[^A-Z ]', ' ', 'g'));
$$;

create or replace function public.vp_session_member(p_token uuid)
returns bigint
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  mid bigint;
begin
  select member_id into mid
    from vp_sessions
    where token = p_token and expires_at > now();
  return mid;
end;
$$;

-- ---------- signup / login (same flow every time) ----------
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
  m record;
  otp record;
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

-- ---------- self profile ----------
create or replace function public.vp_get_my_household(p_token uuid)
returns setof vp_members
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  mid bigint; my_code text;
begin
  mid := vp_session_member(p_token);
  if mid is null then return; end if;
  select family_code into my_code from vp_members where id = mid;
  return query select * from vp_members where family_code = my_code order by id;
end;
$$;

create or replace function public.vp_update_my_profile(
  p_token uuid, p_city text, p_state text, p_country text, p_address text,
  p_education text, p_occupation_status text, p_business_type text, p_company_name text
)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare mid bigint;
begin
  mid := vp_session_member(p_token);
  if mid is null then return false; end if;
  update vp_members set
    city = coalesce(p_city, city),
    state = coalesce(p_state, state),
    country = coalesce(p_country, country),
    address = coalesce(p_address, address),
    education = coalesce(p_education, education),
    occupation_status = coalesce(p_occupation_status, occupation_status),
    business_type = coalesce(p_business_type, business_type),
    company_name = coalesce(p_company_name, company_name),
    updated_at = now()
  where id = mid;
  return true;
end;
$$;

-- ---------- search (signed-in only; no PII like email/mobile/address returned) ----------
create or replace function public.vp_search_members(
  p_token uuid, p_branch text default null, p_country text default null,
  p_state text default null, p_city text default null, p_business_type text default null,
  p_name text default null, p_unmarried_only boolean default false
)
returns table (
  name text, branch text, family_code text, generation int, relation text,
  city text, country text, business_type text, occupation_status text
)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if vp_session_member(p_token) is null then return; end if;
  return query
    select m.name, m.branch, m.family_code, m.generation, m.relation,
           m.city, m.country, m.business_type, m.occupation_status
    from vp_members m
    where (p_branch is null or m.branch = p_branch)
      and (p_country is null or m.country = p_country)
      and (p_state is null or m.state = p_state)
      and (p_city is null or m.city = p_city)
      and (p_business_type is null or m.business_type = p_business_type)
      and (p_name is null or vp_norm(m.name) like '%'||vp_norm(p_name)||'%')
      and (not p_unmarried_only or m.relation ilike '%unmarried%')
    order by m.branch, m.generation, m.name;
end;
$$;

-- ---------- tree (signed-in only) ----------
create or replace function public.vp_get_tree(p_token uuid, p_branch text)
returns table (
  name text, family_code text, relation text, generation int, gender text
)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if vp_session_member(p_token) is null then return; end if;
  return query
    select m.name, m.family_code, m.relation, m.generation, m.gender
    from vp_members m
    where m.branch = p_branch
    order by m.family_code, m.generation;
end;
$$;

grant execute on function
  public.vp_request_login_code(text,text,text,text),
  public.vp_verify_login_code(text,text,text),
  public.vp_get_my_household(uuid),
  public.vp_update_my_profile(uuid,text,text,text,text,text,text,text,text),
  public.vp_search_members(uuid,text,text,text,text,text,text,boolean),
  public.vp_get_tree(uuid,text)
to anon;
