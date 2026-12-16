-- Preferences vs needs: dietary_tags is everything a user picked;
-- dietary_needs is the subset that's a must-have (allergy, strict diet).
-- A separate column rather than a marker inside dietary_tags, so every
-- existing reader of dietary_tags keeps working unchanged.
alter table public.profiles
  add column dietary_needs text[] not null default '{}'
  check (dietary_needs <@ dietary_tags);

-- Client-writable like dietary_tags (0005); not moderated content.
grant update (dietary_needs) on table public.profiles to authenticated;
