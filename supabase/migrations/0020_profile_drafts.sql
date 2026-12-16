-- Drafts: edited profiles stay visible during re-review, showing only the
-- last APPROVED content.
--
-- profiles (name, bio, photo_path) and dishes now hold published content
-- only, which is what every reader (pull, who_liked_me, groups) already
-- reads. Owners write edits to profile_drafts, which no one else can see.
-- Approval (moderate-profile → apply_profile_draft) copies the draft over
-- the published rows. Clients lose direct write access to the published
-- content, so the draft step can't be skipped.
--
-- Replaces 0019's hide-on-edit triggers: an edit no longer flips an approved
-- profile back to pendingReview. pendingReview now means only "never
-- approved".

create table public.profile_drafts (
  id uuid primary key references public.profiles (id) on delete cascade,
  name text not null default '' check (char_length(name) <= 80),
  bio text not null default '' check (char_length(bio) <= 1000),
  photo_path text,
  -- [{id, name, emoji, blurb, portions, allergen_note, photo_path}, ...]
  dishes jsonb not null default '[]'::jsonb
    check (jsonb_typeof(dishes) = 'array' and jsonb_array_length(dishes) <= 20),
  -- Server-owned (no client column grant): pending | rejected | escalated.
  review_state text not null default 'pending'
    check (review_state in ('pending', 'rejected', 'escalated')),
  updated_at timestamptz not null default now()
);

alter table public.profile_drafts enable row level security;

create policy "owners manage own draft"
  on public.profile_drafts for all
  to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());

grant select, delete on public.profile_drafts to authenticated;
grant insert (id, name, bio, photo_path, dishes) on public.profile_drafts to authenticated;
grant update (id, name, bio, photo_path, dishes) on public.profile_drafts to authenticated;

-- ---------- Published content is server-written only ----------

revoke update (name, neighborhood, bio, photo_path) on public.profiles from authenticated;
revoke insert on public.profiles from authenticated; -- rows come from handle_new_user
revoke insert, update, delete on public.dishes from authenticated;
drop policy "owners manage own dishes" on public.dishes;

drop trigger on_profile_content_change on public.profiles;
drop trigger on_dish_content_change on public.dishes;
drop function public.handle_profile_content_change();
drop function public.handle_dish_content_change();

-- ---------- Review cases for drafts ----------

-- No status change any more: the approved version stays up while the edit
-- is reviewed. Superseding open content cases defeats the race where the AI
-- approves an older draft mid-edit (moderate-profile only acts on open cases).
create or replace function public.flag_for_review(subject uuid)
returns void
language plpgsql
security definer set search_path = public
as $$
begin
  if exists (select 1 from profiles where id = subject and status in ('frozen', 'banned')) then
    return;
  end if;
  update review_cases set resolved = true, resolved_by = 'superseded'
    where subject_id = subject and trigger_kind <> 'report' and not resolved;
  insert into review_cases (subject_id, trigger_kind) values (subject, 'edit');
end;
$$;

-- Dish lists compared by content, independent of order, key order, and UUID
-- case (Swift encodes UUIDs uppercase; Postgres prints them lowercase).
create function public.normalized_dishes(d jsonb)
returns jsonb
language sql immutable
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', lower(x->>'id'), 'name', x->>'name', 'emoji', x->>'emoji',
           'blurb', x->>'blurb', 'portions', x->>'portions',
           'allergen_note', x->>'allergen_note', 'photo_path', x->>'photo_path')
           order by lower(x->>'id')), '[]'::jsonb)
  from jsonb_array_elements(d) x;
$$;

create function public.draft_matches_published(d public.profile_drafts)
returns boolean
language sql stable
security definer set search_path = public
as $$
  select exists (
    select 1 from profiles p
    where p.id = d.id
      and p.name = d.name and p.bio = d.bio
      and p.photo_path is not distinct from d.photo_path
  ) and normalized_dishes(d.dishes) = normalized_dishes(coalesce(
    (select jsonb_agg(to_jsonb(x)) from dishes x where x.owner_id = d.id), '[]'::jsonb));
$$;

create function public.handle_draft_change()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  if draft_matches_published(new) then
    -- Nothing new to review (a re-save of approved content, or an edit
    -- reverted): drop the draft and any review of it.
    delete from profile_drafts where id = new.id;
    update review_cases set resolved = true, resolved_by = 'superseded'
      where subject_id = new.id and trigger_kind = 'edit' and not resolved;
  elsif tg_op = 'INSERT'
     or (new.name, new.bio, new.photo_path, normalized_dishes(new.dishes))
        is distinct from (old.name, old.bio, old.photo_path, normalized_dishes(old.dishes)) then
    update profile_drafts set review_state = 'pending', updated_at = now() where id = new.id;
    perform flag_for_review(new.id);
  end if;
  return null;
end;
$$;

-- AFTER, not BEFORE: the handler may delete or re-stamp the row itself.
-- "update of" the client columns only, so its own review_state/updated_at
-- write doesn't re-fire it.
create trigger on_draft_change
  after insert or update of name, bio, photo_path, dishes on public.profile_drafts
  for each row execute function public.handle_draft_change();

-- ---------- Publishing (moderate-profile only) ----------

-- Copies the draft over the published rows, but only the exact draft that
-- was reviewed (matched by updated_at). Returns false if it changed since.
create function public.apply_profile_draft(subject uuid, reviewed_at timestamptz)
returns boolean
language plpgsql
security definer set search_path = public
as $$
declare
  d profile_drafts;
begin
  select * into d from profile_drafts
    where id = subject and updated_at = reviewed_at
    for update;
  if not found then
    return false;
  end if;

  update profiles set name = d.name, bio = d.bio, photo_path = d.photo_path, updated_at = now()
    where id = subject;

  delete from dishes
    where owner_id = subject
      and id::text not in (select lower(x->>'id') from jsonb_array_elements(d.dishes) x);
  insert into dishes (id, owner_id, name, emoji, blurb, portions, allergen_note, photo_path)
    select (x->>'id')::uuid, subject, x->>'name', coalesce(x->>'emoji', '🍲'),
           coalesce(x->>'blurb', ''), coalesce((x->>'portions')::int, 6),
           coalesce(x->>'allergen_note', ''), x->>'photo_path'
    from jsonb_array_elements(d.dishes) x
  on conflict (id) do update
    set name = excluded.name, emoji = excluded.emoji, blurb = excluded.blurb,
        portions = excluded.portions, allergen_note = excluded.allergen_note,
        photo_path = excluded.photo_path
    -- A draft naming someone else's dish id can't overwrite it.
    where dishes.owner_id = subject;

  delete from profile_drafts where id = subject;
  return true;
end;
$$;

-- Helpers are not API (0017 convention).
revoke execute on function public.flag_for_review(uuid) from public, anon, authenticated;
revoke execute on function public.normalized_dishes(jsonb) from public, anon, authenticated;
revoke execute on function public.draft_matches_published(public.profile_drafts) from public, anon, authenticated;
revoke execute on function public.handle_draft_change() from public, anon, authenticated;
revoke execute on function public.apply_profile_draft(uuid, timestamptz) from public, anon, authenticated;
grant execute on function public.apply_profile_draft(uuid, timestamptz) to service_role;
