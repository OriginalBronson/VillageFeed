-- One call for a human moderator to close a case the AI couldn't, with the
-- same effects as an AI approval. Run from the dashboard SQL editor:
--   select resolve_case('<case id>', true);   -- approve
--   select resolve_case('<case id>', false);  -- reject
-- Not callable from the app (service role / SQL editor only).
alter table public.review_cases add column human_verdict text
  check (human_verdict in ('approve', 'reject'));

create function public.resolve_case(case_id uuid, approve boolean)
returns text
language plpgsql
security definer set search_path = public
as $$
declare
  c review_cases;
  draft_at timestamptz;
begin
  select * into c from review_cases where id = case_id and not resolved for update;
  if not found then return 'no open case with that id'; end if;

  update review_cases
    set resolved = true, resolved_by = 'human',
        human_verdict = case when approve then 'approve' else 'reject' end
    where id = case_id;

  if not approve then
    -- Content case: the owner sees "not approved" and can edit. Report case:
    -- the report is upheld and the profile stays frozen.
    if c.trigger_kind <> 'report' then
      update profile_drafts set review_state = 'rejected' where id = c.subject_id;
    end if;
    return 'rejected';
  end if;

  if c.trigger_kind <> 'report' then
    select updated_at into draft_at from profile_drafts where id = c.subject_id;
    if found then perform apply_profile_draft(c.subject_id, draft_at); end if;
  end if;
  if not exists (select 1 from review_cases where subject_id = c.subject_id and not resolved) then
    update profiles set status = 'active'
      where id = c.subject_id and status <> 'banned'
        and (c.trigger_kind = 'report' or status = 'pendingReview');
  end if;
  return 'approved';
end;
$$;

revoke execute on function public.resolve_case(uuid, boolean) from public, anon, authenticated;
grant execute on function public.resolve_case(uuid, boolean) to service_role;
