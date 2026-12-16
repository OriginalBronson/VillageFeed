-- Groups no longer match: no public listing in Discover, no self-join, no
-- merging. A group is created by a member, and grows only when a member adds
-- someone they've matched with (add_group_member). This also fixes 2-person
-- groups: the creator could only ever seat themselves, so the match never
-- actually joined server-side.

-- Nothing is listed publicly any more. Columns stay (expand/contract);
-- ponytail: drop seeking_members/open_to_merge once no installed build sends them.
alter table public.groups alter column seeking_members set default false;
alter table public.groups alter column open_to_merge set default false;
update public.groups set seeking_members = false, open_to_merge = false;

drop policy "groups visible when seeking or mine" on public.groups;
-- created_by: the creator must see their new group before seating themselves
-- (the app's retry-safe create checks for it first).
create policy "groups visible to members"
  on public.groups for select
  to authenticated
  using (public.is_group_member(id) or created_by = auth.uid());

drop policy "membership visible to fellow members and seekers" on public.group_members;
create policy "membership visible to fellow members"
  on public.group_members for select
  to authenticated
  using (member_id = auth.uid() or public.is_group_member(group_id));

-- Was: anyone could insert themselves into any group by id.
drop policy "users join groups themselves" on public.group_members;
create policy "creators seat themselves"
  on public.group_members for insert
  to authenticated
  with check (
    member_id = auth.uid()
    and exists (select 1 from public.groups g where g.id = group_id and g.created_by = auth.uid())
  );

revoke execute on function public.merge_groups(uuid, uuid) from authenticated;

-- Returns false instead of raising on a refusal: the app delivers this via
-- its outbox, which retries errors forever and would stall behind it.
create function public.add_group_member(g uuid, person uuid)
returns boolean
language plpgsql
security definer set search_path = public
as $$
begin
  if not public.is_group_member(g)
     or not exists (select 1 from matches
                    where a = least(auth.uid(), person) and b = greatest(auth.uid(), person))
     or public.is_blocked_either_way(person) then
    return false;
  end if;
  insert into group_members (group_id, member_id) values (g, person)
    on conflict do nothing;
  return true;
end;
$$;

revoke execute on function public.add_group_member(uuid, uuid) from public, anon;
grant execute on function public.add_group_member(uuid, uuid) to authenticated;
