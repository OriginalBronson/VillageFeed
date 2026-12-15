// Server-side profile moderation: triages pending review_cases with the
// Claude API and auto-resolves clear approvals. Reject/escalate verdicts stay
// queued for a human moderator (resolve via SQL editor or future dashboard).
//
// Deploy:  supabase functions deploy moderate-profile
// Secrets: supabase secrets set ANTHROPIC_API_KEY=sk-ant-...
// Invoke:  service role: POST { "case_id": "<uuid>" }, or {} for the whole queue.
//          signed-in user: POST {} — opens (once) and triages the caller's own
//          new_profile case. The app calls this after submitting its profile.
// Auth:    service role key, or a user JWT (which can only ever review itself).

import { createClient } from "jsr:@supabase/supabase-js@2";

const MODEL = "claude-haiku-5-5"; // cheap classification tier — moderation cost control

const SYSTEM = `You are the trust & safety reviewer for VillageFeed, a neighborhood app where \
people trade portions of home-cooked meals. Review the profile and return a verdict:
- "approve": ordinary profile about food and meal trading, nothing unsafe.
- "reject": clear violation — sexual content, harassment, hate, selling non-food goods or \
services, soliciting money, contact-info harvesting, content dangerous to food safety, or \
prohibited foods (raw milk, home-canned low-acid goods, wild-harvested mushrooms, raw or \
undercooked meat preparations, alcohol — Terms of Service §5).
- "escalate": ambiguous, or a report alleging real-world harm that a human should judge.
Reported profiles are already frozen, so a wrong "approve" unfreezes them — be conservative.`;

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

Deno.serve(async (req) => {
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
      .from("profiles").select("status, name, neighborhood, area_code").eq("id", user.id).single();
    // Non-error replies for "nothing to do": the app's outbox retries on
    // errors, and a permanent no-op must not wedge it.
    if (me?.status !== "pendingReview") return json({ triaged: [], status: me?.status ?? null });
    const { count: dishCount } = await supabase
      .from("dishes").select("id", { count: "exact", head: true }).eq("owner_id", user.id);
    // Same bar as AppStore.isProfileComplete — the server is the enforcer.
    const complete = me.name.trim() !== "" && me.neighborhood.trim() !== "" &&
      /^[0-9]{5}$/.test(me.area_code) && (dishCount ?? 0) > 0;
    if (!complete) return json({ triaged: [], status: me.status, reason: "profile incomplete" });

    // One new_profile case per account, ever; repeat calls only retry a case
    // the AI hasn't judged yet (e.g. the Claude API was down).
    // ponytail: check-then-insert can race into a duplicate case; a partial unique index fixes it if that shows up.
    const { data: existing } = await supabase.from("review_cases").select("id")
      .eq("subject_id", user.id).eq("trigger_kind", "new_profile").limit(1);
    if (!existing?.length) {
      await supabase.from("review_cases").insert({ subject_id: user.id, trigger_kind: "new_profile" });
    }
    query = supabase.from("review_cases").select("*")
      .eq("subject_id", user.id).eq("trigger_kind", "new_profile")
      .eq("resolved", false).is("ai_verdict", null);
  }

  const { data: cases, error } = await query.limit(20);
  if (error) return json({ error: error.message }, 500);

  const results = [];
  for (const c of cases ?? []) {
    const { data: profile } = await supabase
      .from("profiles").select("name, neighborhood, bio, dietary_tags").eq("id", c.subject_id).single();
    const { data: dishes } = await supabase
      .from("dishes").select("name, blurb, allergen_note").eq("owner_id", c.subject_id);

    const summary = `Name: ${profile?.name}. Neighborhood: ${profile?.neighborhood}. ` +
      `Bio: ${profile?.bio}. Dishes: ${(dishes ?? []).map(d => `${d.name}: ${d.blurb} (${d.allergen_note})`).join("; ")}`;
    const trigger = c.trigger_kind === "report"
      ? `This profile was reported by another user for: ${c.trigger_detail}.`
      : "This is a newly submitted profile awaiting first review.";

    const apiResponse = await fetch("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-api-key": Deno.env.get("ANTHROPIC_API_KEY")!,
        "anthropic-version": "2023-06-01",
      },
      body: JSON.stringify({
        model: MODEL,
        max_tokens: 300,
        system: SYSTEM,
        output_config: {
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
        messages: [{ role: "user", content: `${trigger}\n\nProfile:\n${summary}` }],
      }),
    });

    if (!apiResponse.ok) {
      // Record why, but leave ai_verdict null so the next call retries.
      const detail = `Claude API ${apiResponse.status}: ${(await apiResponse.text()).slice(0, 500)}`;
      await supabase.from("review_cases").update({ ai_rationale: detail }).eq("id", c.id);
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
    await supabase.from("review_cases").update({
      ai_verdict: verdict,
      ai_rationale: rationale,
      resolved: autoResolve,
      resolved_by: autoResolve ? "ai" : null,
    }).eq("id", c.id);

    if (autoResolve) {
      await supabase.from("profiles").update({ status: "active" }).eq("id", c.subject_id);
    }
    results.push({ case: c.id, verdict });
  }

  return new Response(JSON.stringify({ triaged: results }), {
    headers: { "content-type": "application/json" },
  });
});
