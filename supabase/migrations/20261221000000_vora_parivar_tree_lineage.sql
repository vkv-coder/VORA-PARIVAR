-- Expose lineage (ancestor-name chain, already captured at import time but
-- never surfaced) so the tree screen can show it when a name is tapped.
drop function if exists public.vp_get_tree(uuid,text);
create or replace function public.vp_get_tree(p_token uuid, p_branch text)
returns table (
  id bigint, name text, family_code text, relation text, generation int, gender text,
  city text, dob date, mobile_onfile text, marital_status text, is_deceased boolean, lineage jsonb
)
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if vp_session_member(p_token) is null then return; end if;
  return query
    select m.id, m.name, m.family_code, m.relation, m.generation, m.gender, m.city, m.dob,
           m.mobile_onfile, m.marital_status, m.is_deceased, m.lineage
    from vp_members m
    where m.branch = p_branch
    order by m.family_code, m.generation;
end;
$$;
grant execute on function public.vp_get_tree(uuid,text) to anon;
