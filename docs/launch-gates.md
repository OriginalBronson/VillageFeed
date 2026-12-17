# Launch gates

The one list of what must be true before more people get the app. Each stage
includes the ones above it. Run `scripts/launch-check.sh <friends|beta|public>`:
it checks the live server where it can, prints the unticked boxes below, and
fails if anything is missing. Found something that can wait? Add it here, under
the stage where it can't wait any longer.

## friends — people you can text (TestFlight)

- [ ] App record exists in App Store Connect (bundle ID `com.bronsongarcia.VillageFeed`)
- [ ] Build uploaded, installed on your own iPhone from TestFlight: sign up (email, Google, Apple), add a photo, swipe, match, chat
- [ ] Friends know: no notifications yet, no password reset, tell you directly if anything is stuck

## beta — people you can't text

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
- [ ] Release built by `release.yml` from a tag (needs the three `ASC_*` GitHub secrets)
- [ ] Two beta users complete a real trade
