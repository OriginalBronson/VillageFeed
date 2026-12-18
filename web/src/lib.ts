// Data layer: mirrors VillageFeed/SyncService.swift. The iOS app is the spec;
// when the two disagree, iOS wins and this file follows.
import { createClient } from "@supabase/supabase-js";

export const supabase = createClient(
  import.meta.env.VITE_SUPABASE_URL,
  import.meta.env.VITE_SUPABASE_ANON_KEY, // publishable anon key only, never the service key
  { auth: { flowType: "pkce" } },
);

// Same constants as LegalDocs.swift and Models.swift.
export const TOS_VERSION = "1.0-draft";
export const TERMS_URL = "https://github.com/OriginalBronson/VillageFeed/blob/main/docs/terms-of-service.md";
export const PRIVACY_URL = "https://github.com/OriginalBronson/VillageFeed/blob/review/batch-1/docs/privacy-policy.md";
export const DIETARY_TAGS = ["Vegetarian", "Vegan", "Gluten-free", "Dairy-free", "Nut allergy", "Shellfish allergy",
  "Halal", "Kosher", "Pescatarian", "No pork", "Mild spice", "High protein", "Celiac", "Keto", "Sugar-free",
  "Low-sugar", "Organic", "Local"];
const ALWAYS_NEED = ["Nut allergy", "Shellfish allergy", "Celiac"];
export const REPORT_REASONS = ["Inappropriate photo", "Harassment or abuse", "Food safety concern",
  "Prohibited food (raw milk, home-canned, wild mushrooms…)", "Scam or spam", "Fake profile"];
export const FOOD_EMOJI = ["🍲", "🍝", "🍜", "🍛", "🥘", "🍳", "🥣", "🥗", "🌮", "🌯", "🍕", "🍔", "🥙", "🥪", "🍖",
  "🍗", "🥩", "🍤", "🐟", "🍚", "🍞", "🥖", "🥐", "🧆", "🥟", "🫓", "🫕", "🍎", "🥧", "🍰", "🍪", "🧁", "🍽️", "🫘", "🥦"];

export type Dish = { id: string; owner_id: string; name: string; emoji: string; blurb: string;
  allergen_note: string; photo_path: string | null };
export type Profile = { id: string; name: string; bio: string; dietary_tags: string[]; status: string;
  photo_path: string | null; area_code: string; dishes: Dish[] };
export type Me = Profile & { pendingEdit: string | null };
export type Group = { id: string; name: string; emoji: string; seeking_members: boolean; created_by: string;
  memberIDs: string[] };
export type Message = { id: string; group_id: string; sender_id: string; text: string; sent_at: string;
  is_system: boolean };
export type Snapshot = { people: Profile[]; groups: Group[]; swiped: Set<string>; blocked: Set<string>;
  matched: Set<string>; likedMeCount: number };

const PROFILE_COLS = "id,name,bio,dietary_tags,status,photo_path,area_code";
const DISH_COLS = "id,owner_id,name,emoji,blurb,allergen_note,photo_path";

export const isValidZIP = (z: string) => /^[0-9]{5}$/.test(z);
export const photoURL = (path: string | null) =>
  path ? supabase.storage.from("photos").getPublicUrl(path).data.publicUrl : null;

/** Supabase answers errors in the result; this turns them into throws. */
// ponytail: untyped rows (any); generate types with `supabase gen types` if the schema churns.
function ok(r: { data: any; error: { message: string } | null }): any {
  if (r.error) throw new Error(r.error.message);
  return r.data ?? [];
}

export async function myID() {
  const { data } = await supabase.auth.getSession();
  return data.session?.user.id ?? null;
}

/** My profile, with my unpublished draft winning (I see what I wrote). */
export async function fetchMe(uid: string): Promise<Me> {
  const row = ok(await supabase.from("profiles").select(PROFILE_COLS).eq("id", uid).single());
  let dishes: Dish[] = ok(await supabase.from("dishes").select(DISH_COLS).eq("owner_id", uid));
  const drafts = ok(await supabase.from("profile_drafts").select("name,bio,photo_path,dishes,review_state").eq("id", uid).limit(1));
  const d = drafts[0];
  const me = { ...row, dishes, pendingEdit: null as string | null };
  if (d) Object.assign(me, { name: d.name, bio: d.bio, photo_path: d.photo_path, dishes: d.dishes, pendingEdit: d.review_state });
  return me;
}

export async function pull(uid: string, zip: string): Promise<Snapshot> {
  const base = () => supabase.from("profiles").select(PROFILE_COLS + ",created_at").neq("id", uid)
    .order("created_at", { ascending: false }).limit(500);
  // Your area = the ZIP's 3-digit prefix; a thin area widens to everyone (as iOS).
  let profiles: Profile[] = isValidZIP(zip) ? ok(await base().like("area_code", `${zip.slice(0, 3)}%`)) : ok(await base());
  if (isValidZIP(zip) && profiles.length < 50) profiles = ok(await base());
  const ids = profiles.map((p: Profile) => p.id);
  const dishes: Dish[] = [];
  for (let i = 0; i < ids.length; i += 100)
    dishes.push(...ok(await supabase.from("dishes").select(DISH_COLS).in("owner_id", ids.slice(i, i + 100))));
  const [groups, members, swipes, blocks, matches, likes] = await Promise.all([
    supabase.from("groups").select("id,name,emoji,seeking_members,created_by"),
    supabase.from("group_members").select("group_id,member_id"),
    supabase.from("swipes").select("target_id").eq("swiper_id", uid),
    supabase.from("blocks").select("blocked_id").eq("blocker_id", uid),
    supabase.from("matches").select("a,b").or(`a.eq.${uid},b.eq.${uid}`),
    supabase.rpc("who_liked_me_count"),
  ]);
  const mem: { group_id: string; member_id: string }[] = ok(members);
  return {
    people: profiles.map((p) => ({ ...p, dishes: dishes.filter((d) => d.owner_id === p.id) })),
    groups: ok(groups).map((g: Group) => ({ ...g, memberIDs: mem.filter((m) => m.group_id === g.id).map((m) => m.member_id) })),
    swiped: new Set(ok(swipes).map((s: { target_id: string }) => s.target_id)),
    blocked: new Set(ok(blocks).map((b: { blocked_id: string }) => b.blocked_id)),
    matched: new Set(ok(matches).map((m: { a: string; b: string }) => (m.a === uid ? m.b : m.a))),
    likedMeCount: likes.data ?? 0,
  };
}

/** Downscale to 1200px JPEG, then upload under <uid>/ with a content-hash name
 *  (a new image gets a new path, which is how the server sees a photo edit). */
export async function uploadPhoto(uid: string, file: File, name: string): Promise<string> {
  const bmp = await createImageBitmap(file);
  const scale = Math.min(1, 1200 / Math.max(bmp.width, bmp.height));
  const canvas = document.createElement("canvas");
  canvas.width = Math.round(bmp.width * scale);
  canvas.height = Math.round(bmp.height * scale);
  canvas.getContext("2d")!.drawImage(bmp, 0, 0, canvas.width, canvas.height);
  const blob = await new Promise<Blob>((res, rej) => canvas.toBlob((b) => (b ? res(b) : rej(new Error("Couldn't read that image"))), "image/jpeg", 0.85));
  const hash = [...new Uint8Array(await crypto.subtle.digest("SHA-256", await blob.arrayBuffer()))]
    .slice(0, 8).map((b) => b.toString(16).padStart(2, "0")).join("");
  const path = `${uid}/${name}-${hash}.jpg`;
  ok(await supabase.storage.from("photos").upload(path, blob, { contentType: "image/jpeg", upsert: true, cacheControl: "3600" }));
  return path;
}

/** Last 8-hex-character run, as AppStore.referralCode(in:). */
export function referralCode(text: string): string | null {
  const all = text.toLowerCase().match(/[0-9a-f]{8}/g);
  return all ? all[all.length - 1] : null;
}

/** Same two writes as SyncService.pushProfile: plain columns on profiles,
 *  moderated content as a private draft the server reviews. Never sends
 *  status or is_plus (the server owns those). */
export async function saveProfile(uid: string, p: { name: string; bio: string; photo_path: string | null;
  dietary_tags: string[]; area_code: string; dishes: Dish[]; acceptTos?: boolean; referral?: string }) {
  const update: Record<string, unknown> = {
    dietary_tags: p.dietary_tags,
    dietary_needs: p.dietary_tags.filter((t) => ALWAYS_NEED.includes(t)), // ponytail: iOS lets you pick needs; web uses the always-needs default
    area_code: p.area_code,
  };
  if (p.acceptTos) Object.assign(update, { tos_version: TOS_VERSION, tos_accepted_at: new Date().toISOString() });
  const ref = p.referral ? referralCode(p.referral) : null;
  if (ref) update.referred_by = ref;
  ok(await supabase.from("profiles").update(update).eq("id", uid));
  ok(await supabase.from("profile_drafts").upsert({
    id: uid, name: p.name.trim().slice(0, 80), bio: p.bio.slice(0, 1000), photo_path: p.photo_path,
    dishes: p.dishes.map((d) => ({ ...d, owner_id: uid })),
  }));
  // Ask for review now, as iOS does (.requestReview). Best effort: if it
  // fails, the next save asks again.
  await supabase.functions.invoke("moderate-profile", { method: "POST" }).catch(() => {});
}

/** Records the swipe; true when the like is mutual (the server trigger makes the match). */
export async function swipe(uid: string, target: string, liked: boolean): Promise<boolean> {
  ok(await supabase.from("swipes").upsert({ swiper_id: uid, target_id: target, target_kind: "person", liked }));
  if (!liked) return false;
  return ok(await supabase.rpc("mutual_like", { other: target })) === true;
}

export async function report(uid: string, subject: string, reason: string, detail?: string) {
  ok(await supabase.from("reports").insert({ reporter_id: uid, subject_id: subject, reason, detail: detail ?? "" }));
}
export async function block(uid: string, other: string) {
  ok(await supabase.from("blocks").upsert({ blocker_id: uid, blocked_id: other }));
}
export async function unblock(uid: string, other: string) {
  ok(await supabase.from("blocks").delete().eq("blocker_id", uid).eq("blocked_id", other));
}

/** Creating seats only me; the match is added through add_group_member,
 *  which checks membership, the match and blocks server-side. */
export async function createGroupWith(uid: string, name: string, other: string) {
  const id = crypto.randomUUID();
  ok(await supabase.from("groups").insert({ id, name, emoji: "🍽️", created_by: uid }));
  ok(await supabase.from("group_members").upsert({ group_id: id, member_id: uid }));
  ok(await supabase.rpc("add_group_member", { g: id, person: other }));
  return id;
}
export async function addMember(group: string, person: string) {
  ok(await supabase.rpc("add_group_member", { g: group, person }));
}
export async function setSeeking(group: string, seeking: boolean) {
  ok(await supabase.from("groups").update({ seeking_members: seeking }).eq("id", group));
}
export async function leaveGroup(uid: string, group: string) {
  ok(await supabase.from("group_members").delete().eq("group_id", group).eq("member_id", uid));
}

export async function messages(group: string): Promise<Message[]> {
  const rows: Message[] = ok(await supabase.from("group_messages").select("id,group_id,sender_id,text,sent_at,is_system")
    .eq("group_id", group).order("sent_at", { ascending: false }).limit(500));
  return rows.reverse();
}
export async function send(uid: string, group: string, text: string) {
  const r = await supabase.from("group_messages").insert({ id: crypto.randomUUID(), group_id: group, sender_id: uid,
    text, sent_at: new Date().toISOString() });
  if (r.error && !r.error.message.includes("duplicate key")) throw new Error(r.error.message);
}
export async function deleteMessage(uid: string, id: string) {
  ok(await supabase.from("group_messages").delete().eq("id", id).eq("sender_id", uid));
}
export async function markRead(uid: string, group: string) {
  await supabase.from("group_members").update({ last_read_at: new Date().toISOString() })
    .eq("group_id", group).eq("member_id", uid);
}

/** Live chat: any insert/delete the user can see triggers a refetch. A fresh
 *  topic each time, so a re-subscribe never collides with a dying channel. */
export function onMessages(cb: () => void) {
  const ch = supabase.channel(`messages-${crypto.randomUUID()}`)
    .on("postgres_changes", { event: "*", schema: "public", table: "group_messages" }, cb)
    .subscribe((status) => { if (status === "SUBSCRIBED") cb(); });
  return () => { supabase.removeChannel(ch); };
}

export async function deleteAccount() {
  const { error } = await supabase.functions.invoke("delete-account", { method: "POST" });
  if (error) throw new Error(error.message);
  await supabase.auth.signOut();
}
