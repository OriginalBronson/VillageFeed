// Server-side profile moderation: triages pending review_cases with the
// Claude API and auto-resolves clear approvals. Reject/escalate verdicts stay
// queued for a human moderator (resolve via SQL editor or future dashboard).
//
// Deploy:  supabase functions deploy moderate-profile
// Secrets: supabase secrets set ANTHROPIC_API_KEY=sk-ant-...
// Invoke:  service role: POST { "case_id": "<uuid>" }, or {} for the whole queue.
//          signed-in user: POST {} — triages the caller's own open content
//          case (opened by the 0020 draft trigger). The app calls this after
//          every profile save.
// Content: edits live in profile_drafts until approved (0020); approval
//          publishes exactly the reviewed draft via apply_profile_draft, so
//          neighbors only ever see approved content.
// Auth:    service role key, or a user JWT (which can only ever review itself).
// Humans:  cases the AI doesn't approve are emailed to MODERATOR_EMAIL (via
//          Resend, RESEND_API_KEY) with a one-line resolve_case to run (0024).

import { createClient } from "jsr:@supabase/supabase-js@2";
import { withCors } from "../_shared/cors.ts";

const PROJECT_REF = "swjnmgfyvagkyugsndiv";

// Best effort: a failed email must never fail or block the review itself.
// ponytail: one email per case; batch into a digest if volume makes it noisy.
async function notifyModerator(caseID: string, why: string, summary: string) {
  const key = Deno.env.get("RESEND_API_KEY");
  const to = Deno.env.get("MODERATOR_EMAIL");
  if (!key || !to) return;
  const text = `${why}

Profile:
${summary}

To decide, open the SQL editor:
https://supabase.com/dashboard/project/${PROJECT_REF}/sql/new

Approve:  select resolve_case('${caseID}', true);
Reject:   select resolve_case('${caseID}', false);`;
  await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { "content-type": "application/json", authorization: `Bearer ${key}` },
    body: JSON.stringify({
      from: "VillageFeed <onboarding@resend.dev>",
      to, subject: "VillageFeed: a profile needs your review", text,
    }),
  }).catch(() => {});
}

const MODEL = "claude-haiku-5-5"; // cheap classification tier — moderation cost control

const SYSTEM = `You are the trust & safety reviewer for VillageFeed, a neighborhood app where \
people trade portions of home-cooked meals. Review the profile and return a verdict:
- "approve": anything that isn't a clear violation below. This is the expected verdict for \
almost every profile. Short, vague, casual, or oddly worded text is fine.
- "reject": clear violation — sexual content, harassment, hate, selling non-food goods or \
services, soliciting money, contact-info harvesting, content dangerous to food safety, or \
prohibited foods (raw milk, home-canned low-acid goods, wild-harvested mushrooms, raw or \
undercooked meat preparations, alcohol — Terms of Service §5).
- "escalate": you can quote specific text or describe a specific image that plausibly \
violates a rule above, but can't tell for sure; or a report alleging real-world harm.
Judge only what is present. Fields are given as JSON; an empty field is just empty, never \
hidden or removed content. Mentioning a neighborhood, area, or city is not contact info; \
phone numbers, emails, handles, and addresses are. Never escalate on speculation.
Photos are attached when present. A profile photo need not show a face, but reject nudity or \
sexual content, gore, hate symbols, weapons, drugs, and images carrying contact details, QR \
codes, or prices for non-food goods. Dish photos should plausibly show food.
For reports only: the profile is already frozen and a wrong "approve" unfreezes it, so \
escalate rather than approve when the report's allegation is plausible.`;

const photoURL = (path: string) =>
  `${Deno.env.get("SUPABASE_URL")}/storage/v1/object/public/photos/${path}`;

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

Deno.serve(withCors(async (req) => {
  const authHeader = req.headers.get("Authorization") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, serviceKey);

  // The gateway verifies the JWT signature (verify_jwt = true), so its role
  // claim is trustworthy. Matching the env key alone broke when the platform
  // switched SUPABASE_SERVICE_ROLE_KEY to the new sb_secret_ format.
  const jwt = authHeader.replace(/^Bearer\s+/i, "");
  let role = "";
  try {
    const b64 = jwt.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    role = JSON.parse(atob(b64.padEnd(Math.ceil(b64.length / 4) * 4, "="))).role ?? "";
  } catch (_) { /* not a JWT */ }

  let query;
  if (role === "service_role" || authHeader.includes(serviceKey)) {
    const { case_id } = await req.json().catch(() => ({}));
    query = supabase.from("review_cases").select("*").eq("resolved", false);
    if (case_id) query = query.eq("id", case_id);
  } else {
    const { data: { user } } = await supabase.auth.getUser(jwt);
    if (!user) return json({ error: "sign in required" }, 401);

    const { data: me } = await supabase
      .from("profiles").select("status, name, area_code").eq("id", user.id).single();
    const { data: draft } = await supabase
      .from("profile_drafts").select("name, dishes").eq("id", user.id).maybeSingle();
    // Non-error replies for "nothing to do": the app's outbox retries on
    // errors, and a permanent no-op must not wedge it. Work exists for a
    // never-approved profile, or any profile with an unpublished draft.
    if (!me || me.status === "frozen" || me.status === "banned" ||
        (me.status !== "pendingReview" && !draft)) {
      return json({ triaged: [], status: me?.status ?? null });
    }
    const { count: publishedDishes } = await supabase
      .from("dishes").select("id", { count: "exact", head: true }).eq("owner_id", user.id);
    // Same bar as AppStore.isProfileComplete — the server is the enforcer.
    const name = draft?.name ?? me.name;
    const dishCount = draft ? (draft.dishes as unknown[]).length : (publishedDishes ?? 0);
    const complete = name.trim() !== "" && /^[0-9]{5}$/.test(me.area_code) && dishCount > 0;
    if (!complete) return json({ triaged: [], status: me.status, reason: "profile incomplete" });

    // The draft trigger opens a case on every content change (0020); this
    // only backfills a profile that predates it. Repeat calls just retry a
    // case the AI hasn't judged yet (e.g. the API was down).
    // ponytail: check-then-insert can race into a duplicate case; harmless, the extra one is triaged too.
    const { data: existing } = await supabase.from("review_cases").select("id")
      .eq("subject_id", user.id).neq("trigger_kind", "report").limit(1);
    if (!existing?.length) {
      await supabase.from("review_cases").insert({ subject_id: user.id, trigger_kind: "new_profile" });
    }
    query = supabase.from("review_cases").select("*")
      .eq("subject_id", user.id).neq("trigger_kind", "report")
      .eq("resolved", false).is("ai_verdict", null);
  }

  const { data: cases, error } = await query.limit(20);
  if (error) return json({ error: error.message }, 500);

  const results = [];
  for (const c of cases ?? []) {
    // Reports judge what neighbors saw (published); content cases judge the
    // draft when there is one, else a never-approved profile's rows.
    const { data: published } = await supabase
      .from("profiles").select("name, bio, photo_path").eq("id", c.subject_id).single();
    const { data: publishedDishes } = await supabase
      .from("dishes").select("name, blurb, allergen_note, photo_path").eq("owner_id", c.subject_id);
    const { data: draft } = c.trigger_kind === "report" ? { data: null } : await supabase
      .from("profile_drafts").select("name, bio, photo_path, dishes, updated_at")
      .eq("id", c.subject_id).maybeSingle();
    type DishContent = { name: string; blurb: string; allergen_note: string; photo_path: string | null };
    const profile = draft ?? published;
    const dishes: DishContent[] = draft ? (draft.dishes as DishContent[]) : (publishedDishes ?? []);

    // JSON, not prose: string templates turned an empty allergen note into
    // "()", which the model read as stripped contact info and escalated.
    const summary = JSON.stringify({
      name: profile?.name ?? "",
      bio: profile?.bio ?? "",
      dishes: (dishes ?? []).map(d => ({ name: d.name, description: d.blurb, allergen_note: d.allergen_note })),
    }, null, 2);
    const trigger = c.trigger_kind === "report"
      ? `This profile was reported by another user for: ${c.trigger_detail}.`
      : c.trigger_kind === "edit"
      ? "This profile was created or edited and is awaiting review of its current content."
      : "This is a newly submitted profile awaiting first review.";

    // Text first, then each photo labelled so verdicts can name the image.
    const content: unknown[] = [{ type: "text", text: `${trigger}\n\nProfile:\n${summary}` }];
    const photos: [string, string][] = [];
    if (profile?.photo_path) photos.push(["Profile photo", profile.photo_path]);
    for (const d of dishes ?? []) if (d.photo_path) photos.push([`Dish photo: ${d.name}`, d.photo_path]);
    for (const [label, path] of photos) {
      content.push({ type: "text", text: label });
      content.push({ type: "image", source: { type: "url", url: photoURL(path) } });
    }

    const apiResponse = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-api-key": Deno.env.get("ANTHROPIC_API_KEY")!,
        "anthropic-version": "2023-06-01",
      },
      body: JSON.stringify({
        model: MODEL,
        // A hard ceiling on thinking + answer, not a target: a typical review
        // uses a few hundred tokens. 300 risked truncating the JSON once
        // adaptive thinking and images were in play.
        max_tokens: 4096,
        system: SYSTEM,
        output_config: {
          effort: "medium",
          format: {
            type: "json_schema",
            schema: {
              type: "object",
              properties: {
                verdict: { type: "string", enum: ["approve", "reject", "escalate"] },
                rationale: { type: "string" },
              },
              required: ["verdict", "rationale"],
              additionalProperties: false,
            },
          },
        },
        messages: [{ role: "user", content }],
      }),
    });

    if (!apiResponse.ok) {
      // Record why, but leave ai_verdict null so the next call retries.
      const detail = `Claude API ${apiResponse.status}: ${(await apiResponse.text()).slice(0, 500)}`;
      await supabase.from("review_cases").update({ ai_rationale: detail }).eq("id", c.id);
      // Only the first failure: retries would otherwise email on every save.
      if (!c.ai_rationale?.startsWith("Claude API")) {
        await notifyModerator(c.id, `The AI reviewer couldn't run (${detail.slice(0, 200)}). ` +
          "This profile waits until it does or you decide.", summary);
      }
      results.push({ case: c.id, error: detail });
      continue;
    }

    const message = await apiResponse.json();
    const text = message.content?.find((b: { type: string }) => b.type === "text")?.text;
    let verdict = "escalate";
    let rationale = "unparseable model output";
    try {
      const parsed = JSON.parse(text);
      verdict = parsed.verdict;
      rationale = parsed.rationale;
    } catch (_) { /* keep escalate */ }

    const autoResolve = verdict === "approve";
    // Only a still-open case may record a verdict: if the user edited while
    // the AI was thinking, the draft trigger superseded this case and the approval would
    // be for content that no longer exists.
    const { data: claimed } = await supabase.from("review_cases").update({
      ai_verdict: verdict,
      ai_rationale: rationale,
      resolved: autoResolve,
      resolved_by: autoResolve ? "ai" : null,
    }).eq("id", c.id).eq("resolved", false).select("id");

    const { count: stillOpen } = await supabase.from("review_cases")
      .select("id", { count: "exact", head: true })
      .eq("subject_id", c.subject_id).eq("resolved", false);
    // Publish exactly the draft that was reviewed. False if it changed
    // since — its own newer case will be reviewed instead.
    let published_ok = !draft;
    if (autoResolve && claimed?.length && draft) {
      const { data: applied } = await supabase.rpc("apply_profile_draft",
        { subject: c.subject_id, reviewed_at: draft.updated_at });
      published_ok = applied === true;
    } else if (!autoResolve && claimed?.length && draft) {
      // Old version stays up; tell the owner why their edit isn't live.
      await supabase.from("profile_drafts")
        .update({ review_state: verdict === "reject" ? "rejected" : "escalated" })
        .eq("id", c.subject_id).eq("updated_at", draft.updated_at);
    }
    if (autoResolve && claimed?.length && published_ok && !stillOpen) {
      // A content approval never unfreezes; only a report case's approval does.
      let activate = supabase.from("profiles").update({ status: "active" })
        .eq("id", c.subject_id).neq("status", "banned");
      if (c.trigger_kind !== "report") activate = activate.eq("status", "pendingReview");
      await activate;
    }
    if (!autoResolve && claimed?.length) {
      await notifyModerator(c.id, `The AI reviewer said "${verdict}": ${rationale}`, summary);
    }
    results.push({ case: c.id, verdict });
  }

  return new Response(JSON.stringify({ triaged: results }), {
    headers: { "content-type": "application/json" },
  });
}));
