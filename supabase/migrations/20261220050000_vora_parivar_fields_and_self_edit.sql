-- New fields present in the original Excel (MEMBER LIST "STATUS", GOOGLE FORM
-- "Marital Status") but never added to the live schema.
alter table public.vp_members add column if not exists marital_status text;
alter table public.vp_members add column if not exists is_deceased boolean not null default false;
alter table public.vp_members add column if not exists date_of_death date;

-- vp_get_tree now also carries phone/marital/deceased so the tree-profile
-- popup can show them (phone stays a tap-away, never printed on the node
-- itself) and so a deceased member can be styled differently on the chart.
drop function if exists public.vp_get_tree(uuid,text);
create or replace function public.vp_get_tree(p_token uuid, p_branch text)
returns table (
  id bigint, name text, family_code text, relation text, generation int, gender text,
  city text, dob date, mobile_onfile text, marital_status text, is_deceased boolean
)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if vp_session_member(p_token) is null then return; end if;
  return query
    select m.id, m.name, m.family_code, m.relation, m.generation, m.gender, m.city, m.dob,
           m.mobile_onfile, m.marital_status, m.is_deceased
    from vp_members m
    where m.branch = p_branch
    order by m.family_code, m.generation;
end;
$$;
grant execute on function public.vp_get_tree(uuid,text) to anon;

-- Single shared permission rule for "can this signed-in session touch this
-- member row": the site admins (D019, Z124) can touch anyone; everyone else
-- can touch anyone sharing their own Family Code (their household) — in
-- practice the head of household is the one filling in spouse/kids details.
create or replace function public.vp_can_edit_member(p_caller_mid bigint, p_target_mid bigint)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare caller_adm boolean; caller_code text; target_code text;
begin
  select is_admin, family_code into caller_adm, caller_code from vp_members where id = p_caller_mid;
  if coalesce(caller_adm,false) then return true; end if;
  select family_code into target_code from vp_members where id = p_target_mid;
  return caller_code is not null and caller_code = target_code;
end;
$$;

-- Fetch one full member row, gated by the same rule as the update function,
-- so the edit form (self or admin) can prefill every field.
create or replace function public.vp_get_member_full(p_token uuid, p_member_id bigint)
returns setof vp_members
language plpgsql
security definer
set search_path to 'public'
as $$
declare mid bigint;
begin
  mid := vp_session_member(p_token);
  if mid is null then return; end if;
  if not vp_can_edit_member(mid, p_member_id) then return; end if;
  return query select * from vp_members where id = p_member_id;
end;
$$;
grant execute on function public.vp_get_member_full(uuid,bigint) to anon;

-- Replaces vp_admin_update_member: same permission rule as above. Family
-- Code and Relation control where someone sits in the tree chart, so only
-- an admin may change those two; everyone else can fix every other field
-- for their own household.
drop function if exists public.vp_admin_update_member(uuid,bigint,jsonb);
create or replace function public.vp_update_member(p_token uuid, p_member_id bigint, p_fields jsonb)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $$
declare mid bigint; caller_adm boolean;
begin
  mid := vp_session_member(p_token);
  if mid is null then return false; end if;
  if not vp_can_edit_member(mid, p_member_id) then return false; end if;
  select is_admin into caller_adm from vp_members where id = mid;

  update vp_members set
    name = coalesce(p_fields->>'name', name),
    gender = coalesce(p_fields->>'gender', gender),
    dob = coalesce((p_fields->>'dob')::date, dob),
    marital_status = coalesce(p_fields->>'marital_status', marital_status),
    is_deceased = coalesce((p_fields->>'is_deceased')::boolean, is_deceased),
    date_of_death = coalesce((p_fields->>'date_of_death')::date, date_of_death),
    city = coalesce(p_fields->>'city', city),
    state = coalesce(p_fields->>'state', state),
    country = coalesce(p_fields->>'country', country),
    pincode = coalesce(p_fields->>'pincode', pincode),
    address = coalesce(p_fields->>'address', address),
    mobile_onfile = coalesce(p_fields->>'mobile_onfile', mobile_onfile),
    email = coalesce(p_fields->>'email', email),
    education = coalesce(p_fields->>'education', education),
    occupation_status = coalesce(p_fields->>'occupation_status', occupation_status),
    business_type = coalesce(p_fields->>'business_type', business_type),
    company_name = coalesce(p_fields->>'company_name', company_name),
    family_code = case when coalesce(caller_adm,false) then coalesce(p_fields->>'family_code', family_code) else family_code end,
    relation = case when coalesce(caller_adm,false) then coalesce(p_fields->>'relation', relation) else relation end,
    updated_at = now()
  where id = p_member_id;
  return true;
end;
$$;
grant execute on function public.vp_update_member(uuid,bigint,jsonb) to anon;

-- Add a new person into an EXISTING household (Family Code). Deliberately
-- does not create a brand-new split code (e.g. a married son moving out
-- into his own D019B) — that restructures the tree itself and stays a
-- manual/admin-assisted operation. This covers the common cases: a newborn,
-- or a spouse marrying into an existing head.
create or replace function public.vp_add_household_member(p_token uuid, p_family_code text, p_fields jsonb)
returns bigint
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  mid bigint; caller_adm boolean; caller_code text;
  v_branch text; v_gen int; new_id bigint;
begin
  mid := vp_session_member(p_token);
  if mid is null then return null; end if;
  select is_admin, family_code into caller_adm, caller_code from vp_members where id = mid;
  if not (coalesce(caller_adm,false) or upper(trim(caller_code)) = upper(trim(p_family_code))) then
    return null;
  end if;

  select branch, generation into v_branch, v_gen
    from vp_members where upper(trim(family_code)) = upper(trim(p_family_code)) limit 1;
  if v_branch is null then return null; end if;

  if p_fields->>'name' is null or p_fields->>'relation' is null or p_fields->>'gender' is null then
    return null;
  end if;

  insert into vp_members(
    family_code, branch, generation, name, relation, gender, dob,
    marital_status, is_deceased, date_of_death,
    city, state, country, pincode, address, mobile_onfile, email,
    education, occupation_status, business_type, company_name
  ) values (
    upper(trim(p_family_code)), v_branch, v_gen,
    p_fields->>'name', p_fields->>'relation', p_fields->>'gender',
    (p_fields->>'dob')::date,
    p_fields->>'marital_status', coalesce((p_fields->>'is_deceased')::boolean,false), (p_fields->>'date_of_death')::date,
    p_fields->>'city', p_fields->>'state', p_fields->>'country', p_fields->>'pincode', p_fields->>'address',
    p_fields->>'mobile_onfile', p_fields->>'email',
    p_fields->>'education', p_fields->>'occupation_status', p_fields->>'business_type', p_fields->>'company_name'
  ) returning id into new_id;

  return new_id;
end;
$$;
grant execute on function public.vp_add_household_member(uuid,text,jsonb) to anon;
