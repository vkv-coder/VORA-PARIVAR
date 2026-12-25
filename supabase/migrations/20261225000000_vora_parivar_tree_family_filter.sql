-- Performance fix: "My Family" view downloaded every member of the user's
-- entire branch (hundreds of rows) over the network, then filtered down to
-- just the household on the client -- the full-branch download is why the
-- header/tree felt slow/blank for a few seconds right after signing in.
-- Add an optional family-code-prefix filter so "My Family" only fetches the
-- handful of rows it actually needs. Dhrangadhra/Zinzuwada full-branch calls
-- are unaffected (they simply don't pass the new argument).

create or replace function public.vp_get_tree(
  p_token uuid, p_branch text, p_family_code_prefix text default null
)
returns table(id bigint, name text, family_code text, relation text, generation int,
  gender text, city text, dob date, mobile_onfile text, marital_status text,
  is_deceased boolean, lineage jsonb)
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
      and (p_family_code_prefix is null or upper(m.family_code) like upper(p_family_code_prefix)||'%')
    order by m.family_code, m.generation;
end;
$$;
grant execute on function public.vp_get_tree(uuid,text,text) to anon;
drop function if exists public.vp_get_tree(uuid,text);
