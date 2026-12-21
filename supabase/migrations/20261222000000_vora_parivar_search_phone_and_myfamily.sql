-- Surface phone number in search results (Family Code was already returned,
-- just never displayed in the UI).
drop function if exists public.vp_search_members(uuid,text,text,text,text,text,text,boolean);
create or replace function public.vp_search_members(
  p_token uuid, p_branch text default null, p_country text default null,
  p_state text default null, p_city text default null, p_business_type text default null,
  p_name text default null, p_unmarried_only boolean default false
)
returns table(
  name text, branch text, family_code text, generation int, relation text,
  city text, country text, business_type text, occupation_status text, mobile_onfile text
)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if vp_session_member(p_token) is null then return; end if;
  return query
    select m.name, m.branch, m.family_code, m.generation, m.relation,
           m.city, m.country, m.business_type, m.occupation_status, m.mobile_onfile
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
grant execute on function public.vp_search_members(uuid,text,text,text,text,text,text,boolean) to anon;
