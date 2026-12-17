-- RLS policy tests (plan 11-A2): the security claims, actually executed.
-- Run locally:  supabase start && supabase test db
-- CI: the pgtap job in .github/workflows/ci.yml runs the same command.
--
-- Seeds three users — A, B (blocked by A), C (frozen) — and asserts the
-- properties plans 01/02 rely on. Uses pgTAP + the standard trick of
-- impersonating users by setting request.jwt.claims.

begin;
create extension if not exists pgtap with schema extensions;

select plan(26);

-- ---------- Seed users ----------
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-00000000000a', 'a@test.local'),
  ('00000000-0000-0000-0000-00000000000b', 'b@test.local'),
  ('00000000-0000-0000-0000-00000000000c', 'c@test.local');
-- handle_new_user trigger created pending profiles; activate + arrange states.
update public.profiles set status = 'active', name = 'A'
  where id = '00000000-0000-0000-0000-00000000000a';
update public.profiles set status = 'active', name = 'B'
  where id = '00000000-0000-0000-0000-00000000000b';
update public.profiles set status = 'frozen', name = 'C'
  where id = '00000000-0000-0000-0000-00000000000c';

-- A blocks B.
insert into public.blocks (blocker_id, blocked_id) values
  ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000b');

-- A group owned by A, with A as its only member.
insert into public.groups (id, name, created_by) values
  ('00000000-0000-0000-0000-000000000e01', 'A''s table', '00000000-0000-0000-0000-00000000000a');
insert into public.group_members (group_id, member_id) values
  ('00000000-0000-0000-0000-000000000e01', '00000000-0000-0000-0000-00000000000a');
insert into public.group_messages (group_id, sender_id, text) values
  ('00000000-0000-0000-0000-000000000e01', '00000000-0000-0000-0000-00000000000a', 'members only');

-- ---------- Helper: impersonate ----------
create or replace function test_as(uid text) returns void language plpgsql as $$
begin
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true);
end;
$$;

-- ---------- Bidirectional blocks (migration 0008) ----------
select test_as('00000000-0000-0000-0000-00000000000b');
select is(
  (select count(*)::int from public.profiles where id = '00000000-0000-0000-0000-00000000000a'),
  0, 'B (blocked by A) cannot see A''s profile');

select test_as('00000000-0000-0000-0000-00000000000a');
select is(
  (select count(*)::int from public.profiles where id = '00000000-0000-0000-0000-00000000000b'),
  0, 'A cannot see B either — blocks are bidirectional');

-- ---------- Frozen exclusion (0001 select policy) ----------
select is(
  (select count(*)::int from public.profiles where id = '00000000-0000-0000-0000-00000000000c'),
  0, 'frozen C appears in no one''s pull');

select test_as('00000000-0000-0000-0000-00000000000c');
select is(
  (select count(*)::int from public.profiles where id = '00000000-0000-0000-0000-00000000000c'),
  1, 'C still sees their own frozen profile');

-- ---------- Frozen write lockout (0008) ----------
select throws_ok(
  $$ insert into public.group_messages (group_id, sender_id, text)
     values ('00000000-0000-0000-0000-000000000e01', '00000000-0000-0000-0000-00000000000c', 'hi') $$,
  '42501', null, 'frozen C cannot post chat messages');

-- ---------- Non-members can't read or write group chat ----------
select test_as('00000000-0000-0000-0000-00000000000b');
select is(
  (select count(*)::int from public.group_messages
   where group_id = '00000000-0000-0000-0000-000000000e01'),
  0, 'non-member B cannot read the group''s messages');
select throws_ok(
  $$ insert into public.group_messages (group_id, sender_id, text)
     values ('00000000-0000-0000-0000-000000000e01', '00000000-0000-0000-0000-00000000000b', 'let me in') $$,
  '42501', null, 'non-member B cannot write into the group');

-- ---------- Report rate limit (0008 trigger) ----------
-- Seeding needs superuser: drop the impersonation left over from the
-- previous section before touching auth.users / profiles.status.
select set_config('role', 'none', true);
-- 5 reports against C land (each auto-freezes + opens a case; duplicates are
-- no-ops, so spread across seeded synthetic subjects).
insert into auth.users (id, email)
  select ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid,
         'victim' || i || '@test.local'
  from generate_series(20, 24) i;
update public.profiles set status = 'active' where name = '';
select test_as('00000000-0000-0000-0000-00000000000b');
select lives_ok(
  $$ insert into public.reports (reporter_id, subject_id, reason)
     select '00000000-0000-0000-0000-00000000000b',
            ('00000000-0000-0000-0000-0000000000' || lpad(i::text, 2, '0'))::uuid,
            'Scam or spam'
     from generate_series(20, 24) i $$,
  'first five reports in 24h are accepted');
select throws_like(
  $$ insert into public.reports (reporter_id, subject_id, reason)
     values ('00000000-0000-0000-0000-00000000000b',
             '00000000-0000-0000-0000-00000000000c', 'Scam or spam') $$,
  '%report limit%', 'report #6 in 24h is rejected server-side');

-- ---------- Paid-tier column lock (0005/0006) ----------
select test_as('00000000-0000-0000-0000-00000000000a');
select throws_ok(
  $$ update public.profiles set is_plus = true
     where id = '00000000-0000-0000-0000-00000000000a' $$,
  '42501', null, 'is_plus cannot be self-granted');
select throws_ok(
  $$ update public.profiles set status = 'active'
     where id = '00000000-0000-0000-0000-00000000000a' $$,
  '42501', null, 'status cannot be self-written');

-- ---------- ToS acceptance IS client-writable (0007) ----------
select lives_ok(
  $$ update public.profiles set tos_version = '1.0-draft', tos_accepted_at = now()
     where id = '00000000-0000-0000-0000-00000000000a' $$,
  'users can record their own ToS acceptance');

-- ---------- Drafts: approved content stays up during review (0020) ----------
-- Still impersonating A (active, published name 'A', bio '').
select throws_ok(
  $$ update public.profiles set bio = 'unreviewed'
     where id = '00000000-0000-0000-0000-00000000000a' $$,
  '42501', null, 'published bio cannot be written directly');
select throws_ok(
  $$ insert into public.dishes (owner_id, name)
     values ('00000000-0000-0000-0000-00000000000a', 'Mystery stew') $$,
  '42501', null, 'published dishes cannot be written directly');
select lives_ok(
  $$ insert into public.profile_drafts (id, name, bio)
     values ('00000000-0000-0000-0000-00000000000a', 'A', 'new bio') $$,
  'owners can save an edit as a draft');

select set_config('role', 'none', true);
select is(
  (select status || '/' || bio from public.profiles
   where id = '00000000-0000-0000-0000-00000000000a'),
  'active/', 'an edit keeps the approved version up, unchanged');
select is(
  (select count(*)::int from public.review_cases
   where subject_id = '00000000-0000-0000-0000-00000000000a'
     and trigger_kind = 'edit' and not resolved),
  1, 'an edit opens one review case');
select is(
  public.apply_profile_draft('00000000-0000-0000-0000-00000000000a', '2000-01-01'),
  false, 'a stale review cannot publish the current draft');
select is(
  public.apply_profile_draft('00000000-0000-0000-0000-00000000000a',
    (select updated_at from public.profile_drafts
     where id = '00000000-0000-0000-0000-00000000000a')),
  true, 'approval publishes the reviewed draft');
select is(
  (select bio from public.profiles where id = '00000000-0000-0000-0000-00000000000a')
    || '/' || (select count(*) from public.profile_drafts
               where id = '00000000-0000-0000-0000-00000000000a'),
  'new bio/0', 'published content updated and the draft cleared');

-- ---------- Groups grow only by adding matches (0023) ----------
select test_as('00000000-0000-0000-0000-00000000000b');
select throws_ok(
  $$ insert into public.group_members (group_id, member_id)
     values ('00000000-0000-0000-0000-000000000e01', '00000000-0000-0000-0000-00000000000b') $$,
  '42501', null, 'nobody can add themselves to someone else''s group');
select test_as('00000000-0000-0000-0000-00000000000a');
select is(
  public.add_group_member('00000000-0000-0000-0000-000000000e01', '00000000-0000-0000-0000-000000000020'),
  false, 'members cannot add people they have not matched with');
select set_config('role', 'none', true);
insert into public.matches (a, b) values
  ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000020');
select test_as('00000000-0000-0000-0000-00000000000a');
select is(
  public.add_group_member('00000000-0000-0000-0000-000000000e01', '00000000-0000-0000-0000-000000000020'),
  true, 'members can add someone they matched with');

-- ---------- Only humans (SQL editor / service role) resolve cases (0024) ----------
select test_as('00000000-0000-0000-0000-00000000000a');
select throws_ok(
  $$ select public.resolve_case(gen_random_uuid(), true) $$,
  '42501', null, 'app users cannot resolve review cases');

-- ---------- A group's creator can delete their account (0025) ----------
select set_config('role', 'none', true);
insert into public.groups (id, name, created_by) values
  ('00000000-0000-0000-0000-000000000e02', 'Just A', '00000000-0000-0000-0000-00000000000a');
select lives_ok(
  $$ delete from auth.users where id = '00000000-0000-0000-0000-00000000000a' $$,
  'someone who started a group can delete their account');
select is(
  (select string_agg(id || ':' || created_by, ',') from public.groups
   where id in ('00000000-0000-0000-0000-000000000e01', '00000000-0000-0000-0000-000000000e02')),
  '00000000-0000-0000-0000-000000000e01:00000000-0000-0000-0000-000000000020',
  'shared groups pass to another member; empty ones go');

select * from finish();
rollback;
