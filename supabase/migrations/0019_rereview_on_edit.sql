-- Re-review on edit. Approval used to be one-time: after passing review a
-- user could swap in any bio or photo, and since edits now autosave, nothing
-- stood in the way. Any real change to content other users see (name,
-- neighborhood, bio, profile photo, dish text/photos) now hides the profile
-- and opens a fresh review case. Enforced in the database so no client,
-- however old or modified, can skip it.
--
-- Photo changes are visible here because the app names uploads by content
-- hash (a new image → a new photo_path), not a fixed path.

alter table public.review_cases drop constraint review_cases_trigger_kind_check;
alter table public.review_cases add constraint review_cases_trigger_kind_check
  check (trigger_kind in ('report', 'new_profile', 'edit'));

create function public.flag_for_review(subject uuid)
returns void
language plpgsql
security definer set search_path = public
as $$
begin
  -- Frozen/banned accounts stay as they are; their open report cases rule.
  if exists (select 1 from profiles where id = subject and status in ('frozen', 'banned')) then
    return;
  end if;
  update profiles set status = 'pendingReview', updated_at = now()
    where id = subject and status = 'active';
  -- Any open content case judged content that no longer exists. Closing it
  -- also defeats the race where the AI approves the old version mid-edit:
  -- moderate-profile only acts on a case that is still open.
  update review_cases set resolved = true, resolved_by = 'superseded'
    where subject_id = subject and trigger_kind <> 'report' and not resolved;
  insert into review_cases (subject_id, trigger_kind) values (subject, 'edit');
end;
$$;

create function public.handle_profile_content_change()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  if (new.name, new.neighborhood, new.bio, new.photo_path)
     is distinct from (old.name, old.neighborhood, old.bio, old.photo_path) then
    perform public.flag_for_review(new.id);
  end if;
  return null;
end;
$$;

-- "update of" these columns only: flag_for_review's own update (status,
-- updated_at) can't re-fire it.
create trigger on_profile_content_change
  after update of name, neighborhood, bio, photo_path on public.profiles
  for each row execute function public.handle_profile_content_change();

create function public.handle_dish_content_change()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  -- The app upserts every dish on each save; unchanged rows are not edits.
  if tg_op = 'INSERT'
     or (new.name, new.emoji, new.blurb, new.allergen_note, new.photo_path)
        is distinct from (old.name, old.emoji, old.blurb, old.allergen_note, old.photo_path) then
    perform public.flag_for_review(new.owner_id);
  end if;
  return null;
end;
$$;

create trigger on_dish_content_change
  after insert or update on public.dishes
  for each row execute function public.handle_dish_content_change();

-- Trigger helpers, not API: keep them off the Data API (see 0017).
revoke execute on function public.flag_for_review(uuid) from public, anon, authenticated;
revoke execute on function public.handle_profile_content_change() from public, anon, authenticated;
revoke execute on function public.handle_dish_content_change() from public, anon, authenticated;
