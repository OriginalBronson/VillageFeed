# Launch gates

The one list of what must be true before more people get the app. Each stage
includes the ones above it. Run `scripts/launch-check.sh <friends|beta|public>`:
it checks the live server where it can, prints the unticked boxes below, and
fails if anything is missing. Found something that can wait? Add it here, under
the stage where it can't wait any longer.

## friends — people you can text (TestFlight)

- [x] App record exists in App Store Connect (bundle ID `com.bronsongarcia.VillageFeed`)
- [ ] Build uploaded, installed on your own iPhone from TestFlight: sign up (email, Google, Apple), add a photo, swipe, match, chat
- [ ] On two iPhones: chat still updates after locking the phone for a few minutes; deleting an account that started a group works
- [ ] Test profiles (Testianna, any others) removed
- [ ] Friends know: no notifications yet, no password reset, tell you directly if anything is stuck

## beta — people you can't text

From the readiness review (2026-12-17), most important first:

- [ ] Photos: the `photos` bucket can be listed by anyone with the public key, including unreviewed images; no size or type limit. Own-folder SELECT policy, 5 MB, `image/jpeg`
- [ ] ZIPs: every signed-in user's app can read everyone's exact ZIP. Serve distance from the server, then revoke the column (client and server must change together)
- [ ] `anon` still holds table grants, so only RLS stands between the public key and the data; revoke them as 0017 intended
- [ ] AI reviews have no per-user limit: set a spend cap in the Anthropic console, then cap reviews per user per day in `moderate-profile`
- [ ] A dish paused by an incident report stays hidden even after `resolve_case` approves; also limit who can file incidents
- [ ] Deleted messages and changed pledges stay on other members' phones (`applyRemote` merges, never removes)
- [ ] Merge the corrected privacy policy to `main`: the app links to the `main` copy, which still says photos aren't sent to the AI and ZIPs are never shared
- [ ] Before turning push on: `send-push` compares against the old key format, and a second account on the same phone can't register its token (`device_tokens` RLS)
- [ ] Build number raised for every upload; changes to tables stay compatible with builds still installed

Set up earlier but unfinished:

- [ ] Reports reach a human: nothing invokes `moderate-profile` for report cases today, so a reported person stays frozen silently (webhook on `review_cases` INSERT)
- [ ] Review email received in a real test (DISPATCH-3 has no step for this; needs Resend account)
- [ ] Custom SMTP set in Supabase Auth, and a password reset completed from an outside address
- [ ] Push received on a TestFlight build (DISPATCH-3 phases 1c and 1d; TestFlight needs `APNS_ENV=production`)
- [ ] `docs/device-checklist.md` run on a physical iPhone
- [ ] CI green on this branch (it runs only on `main` and PRs; the `test` job asks for an iPhone 16 simulator the runner lacks)
- [ ] `review/batch-1` reviewed and merged to `main`
- [ ] Support mailbox that isn't a personal address (`LegalDocs.supportEmail`, privacy policy)

## public — App Store

- [ ] Food-law and terms review by counsel (`docs/counsel-checklist.md`)
- [ ] Plus subscription exists in App Store Connect; Paid Apps agreement, banking and tax done (takes days)
- [ ] Age rating, privacy label, screenshots, description (plan 01-B3)
- [ ] Pre-confirmed demo account and review notes (plan 01-B5)
- [ ] Legal docs on a stable hosted URL (DISPATCH-3 phase 2)
- [ ] Release built by `release.yml` from a tag (needs the three `ASC_*` GitHub secrets, a runner with Xcode 26, and build numbers offset past the hand-uploaded ones)
- [ ] Two likes landing in the same instant can lose the match (lock the pair in `handle_swipe_match`); `mutual_like` reveals likes without Plus
- [ ] Two beta users complete a real trade

## Web app (Android testers)
- [x] Add https://villagefeed.vercel.app/auth/callback to Supabase Auth redirect URLs (2026-12-18; localhost not added)
- [x] Deploy delete-account and moderate-profile with CORS (deployed 2026-12-18)
- [ ] Pin the origin in `supabase/functions/_shared/cors.ts`
- [ ] Remove the "Web Tester" test profile (web/.test-account) along with the other test profiles
- [ ] Remove the 4 demo profiles (Maya, Dev, Rosa, Sam; added 2026-12-18): `delete from auth.users where email like 'demo-%@villagefeed.invalid'`
- [ ] Web has no push and no handoff planner yet; tell web testers before they rely on it
