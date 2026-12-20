-- vp_admin_search bug: vp_norm() strips digits, so a family-code query like
-- 'D019' normalized to just 'D' and the fuzzy name-LIKE branch then matched
-- almost every name containing that letter. Guard the fuzzy branch with a
-- minimum normalized length so short/digit-only queries fall through to the
-- exact family_code match only.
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
       or upper(m.family_code) = upper(trim(p_q))
       or (length(vp_norm(p_q)) >= 3 and vp_norm(m.name) like '%'||vp_norm(p_q)||'%')
    order by m.branch, m.family_code, m.generation
    limit 200;
end;
$$;
grant execute on function public.vp_admin_search(uuid,text) to anon;
