-- Deleting an account failed for anyone who had ever started a group:
-- groups.created_by has no ON DELETE action, so the profile couldn't go.
-- Hand the group to another member; delete it only if nobody else is in it.
-- A trigger rather than ON DELETE SET NULL because the app decodes created_by
-- as non-null, and rather than CASCADE because that would erase other
-- people's group and chat.
create or replace function public.hand_over_groups()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  update groups g
     set created_by = (select m.member_id from group_members m
                        where m.group_id = g.id and m.member_id <> old.id
                        order by m.member_id limit 1)
   where g.created_by = old.id
     and exists (select 1 from group_members m
                  where m.group_id = g.id and m.member_id <> old.id);
  delete from groups where created_by = old.id;
  return old;
end;
$$;

revoke execute on function public.hand_over_groups() from public, anon, authenticated;

create trigger hand_over_groups_before_delete
  before delete on public.profiles
  for each row execute function public.hand_over_groups();
