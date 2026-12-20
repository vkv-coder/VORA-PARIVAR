-- vp_add_household_member previously copied an arbitrary existing member's
-- generation ("limit 1", no ordering) onto every new row regardless of
-- relation. That's wrong for Mother/Father (one generation ABOVE the head,
-- not the same) and unreliable in general. Compute it properly from the
-- household's actual head, offset by the new member's relation -- the same
-- rule already used for the one-off generation recomputation and for the
-- MOTHER/FATHER tree-rendering case.
create or replace function public.vp_add_household_member(p_token uuid, p_family_code text, p_fields jsonb)
returns bigint
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  mid bigint; caller_adm boolean; caller_code text;
  v_branch text; head_gen int; v_gen int; new_id bigint; new_rel text;
begin
  mid := vp_session_member(p_token);
  if mid is null then return null; end if;
  select is_admin, family_code into caller_adm, caller_code from vp_members where id = mid;
  if not (coalesce(caller_adm,false) or upper(trim(caller_code)) = upper(trim(p_family_code))) then
    return null;
  end if;

  select branch into v_branch
    from vp_members where upper(trim(family_code)) = upper(trim(p_family_code)) limit 1;
  if v_branch is null then return null; end if;

  select generation into head_gen from vp_members
    where upper(trim(family_code)) = upper(trim(p_family_code))
      and (relation = 'HEAD' or relation ~* '\(married\)')
    order by (relation = 'HEAD') desc
    limit 1;
  if head_gen is null then
    select generation into head_gen
      from vp_members where upper(trim(family_code)) = upper(trim(p_family_code)) limit 1;
  end if;

  if p_fields->>'name' is null or p_fields->>'relation' is null or p_fields->>'gender' is null then
    return null;
  end if;
  new_rel := p_fields->>'relation';

  v_gen := case
    when head_gen is null then null
    when new_rel ~* '^(MOTHER|FATHER)' then head_gen - 1
    when new_rel = 'HEAD' or new_rel ~* '^WIFE' then head_gen
    else head_gen + 1
  end;

  insert into vp_members(
    family_code, branch, generation, name, relation, gender, dob,
    marital_status, is_deceased, date_of_death,
    city, state, country, pincode, address, mobile_onfile, email,
    education, occupation_status, business_type, company_name
  ) values (
    upper(trim(p_family_code)), v_branch, v_gen,
    p_fields->>'name', new_rel, p_fields->>'gender',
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
