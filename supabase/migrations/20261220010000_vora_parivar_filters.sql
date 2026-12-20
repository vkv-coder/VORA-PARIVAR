create or replace function public.vp_get_filter_options(p_token uuid)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  result jsonb;
begin
  if vp_session_member(p_token) is null then return null; end if;
  select jsonb_build_object(
    'countries', (select coalesce(jsonb_agg(distinct country order by country), '[]'::jsonb) from vp_members where country is not null),
    'states', (select coalesce(jsonb_agg(distinct state order by state), '[]'::jsonb) from vp_members where state is not null),
    'cities', (select coalesce(jsonb_agg(distinct city order by city), '[]'::jsonb) from vp_members where city is not null),
    'business_types', (select coalesce(jsonb_agg(distinct business_type order by business_type), '[]'::jsonb) from vp_members where business_type is not null)
  ) into result;
  return result;
end;
$$;
grant execute on function public.vp_get_filter_options(uuid) to anon;

create or replace function public.vp_get_tree(p_token uuid, p_branch text)
returns table (
  name text, family_code text, relation text, generation int, gender text,
  city text, dob date
)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if vp_session_member(p_token) is null then return; end if;
  return query
    select m.name, m.family_code, m.relation, m.generation, m.gender, m.city, m.dob
    from vp_members m
    where m.branch = p_branch
    order by m.family_code, m.generation;
end;
$$;
grant execute on function public.vp_get_tree(uuid,text) to anon;
