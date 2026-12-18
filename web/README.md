# VillageFeed web (Android testers)

A mobile web app for testers without an iPhone. It talks to the same Supabase backend as the iOS app; `../VillageFeed/SyncService.swift` is the spec, and `src/lib.ts` mirrors it.

## Run it

    cp .env.example .env.local   # fill in the anon key (the same publishable key the iOS app ships)
    npm install
    npm run dev                  # http://localhost:5173
    npm run build                # static files in dist/

Env vars: `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`. Only ever the anon key, never the service-role key.

## What's in v1

Email/password sign-in, Google sign-in and password reset. The house-rules gate (17+, food safety, ToS). Profile setup and editing (name, ZIP, photo, bio, diet tags, dishes); edits go through the same moderation draft as iOS. Discover (like/pass, matches made by the server). Groups: start a group with a match, add matches, look for members, leave, and live chat (delete your own messages, report others'). The Likes count. Report, block and unblock. Delete account. It installs to the home screen (Chrome menu > Add to Home screen).

Not yet: handoff planner, push notifications, Sign in with Apple, Plus.

## Backend checklist (each needs your OK before it's applied)

1. **Auth redirect URLs**: in Supabase (Authentication > URL Configuration), add `https://villagefeed.vercel.app/auth/callback` and `http://localhost:5173/auth/callback`. Google sign-in and reset links need these; email/password works without them.
2. **CORS for delete-account and moderate-profile**: both now answer the browser's preflight (`_shared/cors.ts`); their JWT checks are unchanged. Deployed 2026-12-18; redeploy both with `supabase functions deploy delete-account moderate-profile --project-ref swjnmgfyvagkyugsndiv` after changing either.
3. Once the host is known, pin the CORS origin in `_shared/cors.ts` (it's `*` for now).

## Hosting (free, static)

Cloudflare Pages, Netlify or Vercel all work. Connect the GitHub repo, then set:
- root directory `web`, build command `npm run build`, output `dist`
- the two env vars above
- SPA fallback so `/auth/callback` serves `index.html`: `public/_redirects` handles Netlify and Cloudflare Pages; Vercel does this automatically for Vite.

Then add the site's URL to backend checklist item 1.

## Live

https://villagefeed.vercel.app (Vercel project `villagefeed`). Redeploy from `web/` with:

    set -a; . ./.env.local; set +a
    vercel deploy --prod --yes --build-env VITE_SUPABASE_URL="$VITE_SUPABASE_URL" --build-env VITE_SUPABASE_ANON_KEY="$VITE_SUPABASE_ANON_KEY"
