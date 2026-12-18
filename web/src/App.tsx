import { useCallback, useEffect, useRef, useState } from "react";
import type { Session } from "@supabase/supabase-js";
import * as api from "./lib";
import type { Dish, Group, Me, Message, Profile, Snapshot } from "./lib";

const TOS_KEY = "tosAcceptedVersion";

export default function App() {
  const [session, setSession] = useState<Session | null | undefined>(undefined);
  const [resetting, setResetting] = useState(() => new URLSearchParams(location.search).has("reset"));
  useEffect(() => {
    api.supabase.auth.getSession().then(({ data }) => setSession(data.session));
    const { data } = api.supabase.auth.onAuthStateChange((event, s) => {
      setSession(s);
      if (event === "PASSWORD_RECOVERY") setResetting(true);
    });
    if (location.pathname === "/auth/callback") history.replaceState(null, "", "/" + location.search);
    return () => data.subscription.unsubscribe();
  }, []);
  if (session === undefined) return <p className="center muted">Loading…</p>;
  if (!session) return <AuthScreen />;
  if (resetting) return <NewPassword done={() => { setResetting(false); history.replaceState(null, "", "/"); }} />;
  return <Signed uid={session.user.id} />;
}

function AuthScreen() {
  const [mode, setMode] = useState<"in" | "up" | "forgot">("in");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [msg, setMsg] = useState("");
  const redirect = `${location.origin}/auth/callback`;
  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setMsg("");
    const a = api.supabase.auth;
    const { error } = mode === "in" ? await a.signInWithPassword({ email, password })
      : mode === "up" ? await a.signUp({ email, password, options: { emailRedirectTo: redirect } })
      : await a.resetPasswordForEmail(email, { redirectTo: `${redirect}?reset=1` });
    setMsg(error ? error.message : mode === "forgot" ? "Check your email for a reset link." : "");
  }
  return (
    <main className="auth">
      <div className="hero">🍲</div>
      <h1>VillageFeed</h1>
      <p className="muted">Cook one big batch, trade portions with neighbors, eat a different dinner every night.</p>
      <form onSubmit={submit}>
        <input type="email" required placeholder="Email" autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} />
        {mode !== "forgot" && <input type="password" required minLength={6} placeholder="Password"
          autoComplete={mode === "up" ? "new-password" : "current-password"} value={password} onChange={(e) => setPassword(e.target.value)} />}
        <button className="primary">{mode === "in" ? "Sign in" : mode === "up" ? "Create account" : "Send reset link"}</button>
      </form>
      {msg && <p className="note">{msg}</p>}
      <button onClick={() => api.supabase.auth.signInWithOAuth({ provider: "google", options: { redirectTo: redirect } })}>Continue with Google</button>
      <p className="links">
        {mode !== "in" && <a onClick={() => setMode("in")}>Sign in</a>}
        {mode !== "up" && <a onClick={() => setMode("up")}>Create account</a>}
        {mode !== "forgot" && <a onClick={() => setMode("forgot")}>Forgot password?</a>}
      </p>
    </main>
  );
}

function NewPassword({ done }: { done: () => void }) {
  const [password, setPassword] = useState("");
  const [msg, setMsg] = useState("");
  return (
    <main className="auth">
      <h1>New password</h1>
      <form onSubmit={async (e) => {
        e.preventDefault();
        const { error } = await api.supabase.auth.updateUser({ password });
        error ? setMsg(error.message) : done();
      }}>
        <input type="password" required minLength={6} placeholder="New password" autoComplete="new-password" value={password} onChange={(e) => setPassword(e.target.value)} />
        <button className="primary">Save password</button>
      </form>
      {msg && <p className="note">{msg}</p>}
    </main>
  );
}

/** The same gate as iOS OnboardingView: 17+ and the food-safety acknowledgment. */
function Gate({ done }: { done: () => void }) {
  const [age, setAge] = useState(false);
  const [risk, setRisk] = useState(false);
  return (
    <main className="auth">
      <div className="hero">🤝</div>
      <h1>A few house rules.</h1>
      <p className="muted">Home kitchens aren't inspected. Trade with people you come to trust, declare allergens honestly, and hand off in public places.</p>
      <label className="check"><input type="checkbox" checked={age} onChange={(e) => setAge(e.target.checked)} /> I'm 17 or older</label>
      <label className="check"><input type="checkbox" checked={risk} onChange={(e) => setRisk(e.target.checked)} /> I understand meals are home-cooked and uninspected, and I'll disclose allergens honestly</label>
      <p className="small muted">By continuing you agree to the <a href={api.TERMS_URL} target="_blank">Terms of Service</a> and <a href={api.PRIVACY_URL} target="_blank">Privacy Policy</a>.</p>
      <button className="primary" disabled={!age || !risk} onClick={() => { localStorage.setItem(TOS_KEY, api.TOS_VERSION); done(); }}>Find my village</button>
    </main>
  );
}

const complete = (m: Me) => m.name.trim() !== "" && api.isValidZIP(m.area_code) && m.dishes.length > 0;

function Signed({ uid }: { uid: string }) {
  const [me, setMe] = useState<Me | null>(null);
  const [error, setError] = useState("");
  const [gated, setGated] = useState(localStorage.getItem(TOS_KEY) === api.TOS_VERSION);
  const [tab, setTab] = useState<"discover" | "groups" | "likes" | "profile">("discover");
  const [snap, setSnap] = useState<Snapshot | null>(null);
  const loadMe = useCallback(() => api.fetchMe(uid).then(setMe, (e) => setError(e.message)), [uid]);
  const refresh = useCallback(async () => {
    if (!me) return;
    try { setSnap(await api.pull(uid, me.area_code)); setError(""); } catch (e) { setError((e as Error).message); }
  }, [uid, me?.area_code]);
  useEffect(() => { loadMe(); }, [loadMe]);
  useEffect(() => { refresh(); }, [refresh]);
  useEffect(() => { // pick up changes made on another device
    const f = () => document.visibilityState === "visible" && (loadMe(), refresh());
    document.addEventListener("visibilitychange", f);
    return () => document.removeEventListener("visibilitychange", f);
  }, [loadMe, refresh]);

  if (!gated) return <Gate done={() => setGated(true)} />;
  if (!me) return <p className="center muted">{error || "Loading…"}</p>;
  if (!complete(me)) return (
    <main className="page">
      <h1>Your profile</h1>
      <p className="muted">Neighbors see your name, photo, bio and dishes. Your ZIP finds nearby cooks; it isn't shown on your card.</p>
      <ProfileForm uid={uid} me={me} setup onSaved={loadMe} />
    </main>
  );

  const people = snap?.people ?? [];
  const byID = new Map(people.map((p) => [p.id, p]));
  const matches = people.filter((p) => snap?.matched.has(p.id) && !snap.blocked.has(p.id));
  return (
    <div className="shell">
      {me.status === "pendingReview" && <div className="banner">Your profile is being reviewed (usually under a minute). Neighbors can't see you until it's approved.</div>}
      {me.pendingEdit && me.status !== "pendingReview" && <div className="banner">Your latest edit is in review; neighbors still see the previous version.</div>}
      {error && <div className="banner warn">Couldn't reach VillageFeed: {error}</div>}
      <main className="page">
        {tab === "discover" && snap && <Discover uid={uid} me={me} snap={snap} refresh={refresh} />}
        {tab === "groups" && snap && <Groups uid={uid} me={me} groups={snap.groups} matches={matches} byID={byID} refresh={refresh} />}
        {tab === "likes" && snap && <Likes count={snap.likedMeCount} />}
        {tab === "profile" && <ProfileTab uid={uid} me={me} blocked={[...(snap?.blocked ?? [])]} reload={() => { loadMe(); refresh(); }} />}
      </main>
      <nav className="tabs">
        {(["discover", "groups", "likes", "profile"] as const).map((t) => (
          <button key={t} className={tab === t ? "on" : ""} onClick={() => { setTab(t); refresh(); }}>
            {{ discover: "🔍", groups: "🍽️", likes: "💛", profile: "👤" }[t]}<span>{t[0].toUpperCase() + t.slice(1)}</span>
          </button>
        ))}
      </nav>
    </div>
  );
}

// MARK: Discover

function proximity(mine: string, theirs: string) {
  if (!mine || !theirs) return { rank: 3, label: "" };
  if (mine === theirs) return { rank: 0, label: "your area" };
  if (mine.slice(0, 3) === theirs.slice(0, 3)) return { rank: 1, label: "nearby" };
  return { rank: 2, label: "farther out" };
}

function Discover({ uid, me, snap, refresh }: { uid: string; me: Me; snap: Snapshot; refresh: () => void }) {
  const [gone, setGone] = useState<Set<string>>(new Set());
  const [toast, setToast] = useState("");
  const deck = snap.people
    .filter((p) => !snap.swiped.has(p.id) && !snap.blocked.has(p.id) && !snap.matched.has(p.id) && !gone.has(p.id))
    .sort((a, b) => proximity(me.area_code, a.area_code).rank - proximity(me.area_code, b.area_code).rank);
  const p = deck[0];
  async function decide(liked: boolean) {
    setGone((g) => new Set(g).add(p.id));
    try {
      if (await api.swipe(uid, p.id, liked)) { setToast(`It's a match with ${p.name}! Start a group from the Groups tab.`); refresh(); }
    } catch (e) { setToast((e as Error).message); }
  }
  return (
    <>
      <h1>Discover</h1>
      {toast && <p className="note" onClick={() => setToast("")}>{toast}</p>}
      {!p ? <p className="muted center">No more cooks nearby right now. Check back soon, or invite a neighbor.</p> : (
        <>
          <PersonCard p={p} label={proximity(me.area_code, p.area_code).label} />
          <div className="row decide">
            <button aria-label="Pass" onClick={() => decide(false)}>✕ Pass</button>
            <button aria-label="Like" className="primary" onClick={() => decide(true)}>♥ Like</button>
          </div>
          <SafetyActions uid={uid} person={p} after={() => { setGone((g) => new Set(g).add(p.id)); refresh(); }} />
        </>
      )}
    </>
  );
}

function PersonCard({ p, label }: { p: Profile; label?: string }) {
  const photo = api.photoURL(p.photo_path);
  return (
    <article className="card">
      {photo ? <img className="photo" src={photo} alt="" /> : <div className="photo placeholder">🧑‍🍳</div>}
      <h2>{p.name} {label && <small className="muted">· {label}</small>}</h2>
      {p.bio && <p>{p.bio}</p>}
      {p.dietary_tags.length > 0 && <p className="tags">{p.dietary_tags.map((t) => <span key={t}>{t}</span>)}</p>}
      {p.dishes.map((d) => <DishRow key={d.id} d={d} />)}
    </article>
  );
}

function DishRow({ d }: { d: Dish }) {
  const photo = api.photoURL(d.photo_path);
  return (
    <div className="dish">
      {photo ? <img src={photo} alt="" /> : <span className="emoji">{d.emoji}</span>}
      <div><b>{d.name}</b>{d.blurb && <div className="small">{d.blurb}</div>}
        {d.allergen_note && <div className="small muted">Allergens: {d.allergen_note}</div>}</div>
    </div>
  );
}

/** Report (hides them pending review) and block, as on iOS. */
function SafetyActions({ uid, person, detail, startOpen, after }: { uid: string; person: { id: string; name: string }; detail?: string;
  startOpen?: boolean; after: () => void }) {
  const [open, setOpen] = useState(!!startOpen);
  const [msg, setMsg] = useState("");
  if (!open) return <button className="link" onClick={() => setOpen(true)}>Report or block {person.name}</button>;
  const run = (f: () => Promise<void>, done: string) => f().then(() => { setMsg(done); after(); }, (e) => setMsg(e.message));
  return (
    <div className="sheet">
      {msg ? <p className="note">{msg}</p> : <>
        <p><b>Report {person.name}</b> (they're hidden right away while we review)</p>
        {api.REPORT_REASONS.map((r) => <button key={r} onClick={() => run(() => api.report(uid, person.id, r, detail), "Thanks, we'll review it.")}>{r}</button>)}
        <button className="danger" onClick={() => run(() => api.block(uid, person.id), `Blocked ${person.name}.`)}>Block {person.name}</button>
        <button className="link" onClick={() => { setOpen(false); if (startOpen) after(); }}>Cancel</button>
      </>}
    </div>
  );
}

// MARK: Groups & chat

function Groups({ uid, me, groups, matches, byID, refresh }: { uid: string; me: Me; groups: Group[]; matches: Profile[];
  byID: Map<string, Profile>; refresh: () => void }) {
  const [openID, setOpenID] = useState<string | null>(null);
  const [msg, setMsg] = useState("");
  const open = groups.find((g) => g.id === openID);
  if (open) return <GroupView uid={uid} group={open} matches={matches} byID={byID} back={() => { setOpenID(null); refresh(); }} refresh={refresh} />;
  async function start(p: Profile) {
    try { setOpenID(await api.createGroupWith(uid, `${p.name} & ${me.name}`, p.id)); refresh(); }
    catch (e) { setMsg((e as Error).message); }
  }
  const unGrouped = matches.filter((m) => !groups.some((g) => g.memberIDs.includes(m.id)));
  return (
    <>
      <h1>Groups</h1>
      {msg && <p className="note">{msg}</p>}
      {groups.length === 0 && <p className="muted">No groups yet. When you match with a neighbor, start a supper group with them here.</p>}
      {groups.map((g) => (
        <button key={g.id} className="listrow" onClick={() => setOpenID(g.id)}>
          <span className="emoji">{g.emoji}</span><span><b>{g.name}</b><br /><small className="muted">{g.memberIDs.length} members</small></span>
        </button>
      ))}
      {unGrouped.length > 0 && <h2>Your matches</h2>}
      {unGrouped.map((p) => (
        <div key={p.id} className="listrow">
          <span><b>{p.name}</b></span>
          <button className="primary" onClick={() => start(p)}>Start group</button>
        </div>
      ))}
    </>
  );
}

function GroupView({ uid, group, matches, byID, back, refresh }: { uid: string; group: Group; matches: Profile[];
  byID: Map<string, Profile>; back: () => void; refresh: () => void }) {
  const [msgs, setMsgs] = useState<Message[]>([]);
  const [text, setText] = useState("");
  const [err, setErr] = useState("");
  const [reporting, setReporting] = useState<Message | null>(null);
  const end = useRef<HTMLDivElement>(null);
  const load = useCallback(() => api.messages(group.id).then(setMsgs, (e) => setErr(e.message)), [group.id]);
  useEffect(() => api.onMessages(load), [load]);
  useEffect(() => { end.current?.scrollIntoView(); api.markRead(uid, group.id); }, [msgs.length]);
  const name = (id: string) => (id === uid ? "You" : byID.get(id)?.name ?? "Neighbor");
  const addable = matches.filter((m) => !group.memberIDs.includes(m.id));
  const act = (f: () => Promise<unknown>) => f().then(refresh, (e) => setErr(e.message));
  async function submit(e: React.FormEvent) {
    e.preventDefault();
    const t = text.trim();
    if (!t) return;
    setText("");
    try { await api.send(uid, group.id, t); load(); } catch (e) { setText(t); setErr((e as Error).message); }
  }
  return (
    <div className="chat">
      <button className="link" onClick={back}>‹ Groups</button>
      <h1>{group.emoji} {group.name}</h1>
      <p className="small muted">{group.memberIDs.map(name).join(", ")}</p>
      <details>
        <summary>Group settings</summary>
        <label className="check"><input type="checkbox" checked={group.seeking_members}
          onChange={(e) => act(() => api.setSeeking(group.id, e.target.checked))} /> Looking for more members</label>
        {addable.map((m) => <button key={m.id} onClick={() => act(() => api.addMember(group.id, m.id))}>Add {m.name}</button>)}
        <button className="danger" onClick={() => api.leaveGroup(uid, group.id).then(back, (e) => setErr(e.message))}>Leave group</button>
      </details>
      {err && <p className="note">{err}</p>}
      <div className="messages">
        {msgs.map((m) => m.is_system ? <p key={m.id} className="system">{m.text}</p> : (
          <div key={m.id} className={m.sender_id === uid ? "msg mine" : "msg"}>
            {m.sender_id !== uid && <small>{name(m.sender_id)}</small>}
            <div>{m.text}</div>
            {m.sender_id === uid
              ? <button className="link small" onClick={() => api.deleteMessage(uid, m.id).then(load, (e) => setErr(e.message))}>Delete</button>
              : <button className="link small" onClick={() => setReporting(m)}>Report</button>}
          </div>
        ))}
        <div ref={end} />
      </div>
      {reporting && <SafetyActions uid={uid} person={{ id: reporting.sender_id, name: name(reporting.sender_id) }} detail={reporting.text} startOpen
        after={() => { setReporting(null); refresh(); }} />}
      <form className="compose" onSubmit={submit}>
        <input value={text} maxLength={2000} placeholder="Message" onChange={(e) => setText(e.target.value)} />
        <button className="primary">Send</button>
      </form>
    </div>
  );
}

function Likes({ count }: { count: number }) {
  return (
    <>
      <h1>Likes</h1>
      <p className="big">{count === 0 ? "No likes yet." : `${count} neighbor${count === 1 ? "" : "s"} liked you.`}</p>
      <p className="muted">Keep swiping in Discover: when you like them back, it's a match. Seeing who liked you is part of VillageFeed Plus, which isn't on sale yet.</p>
    </>
  );
}

// MARK: Profile

function ProfileTab({ uid, me, blocked, reload }: { uid: string; me: Me; blocked: string[]; reload: () => void }) {
  const [editing, setEditing] = useState(false);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [err, setErr] = useState("");
  if (editing) return <><h1>Edit profile</h1><ProfileForm uid={uid} me={me} onSaved={() => { setEditing(false); reload(); }} /></>;
  return (
    <>
      <h1>Profile</h1>
      <PersonCard p={me} />
      <button className="primary" onClick={() => setEditing(true)}>Edit profile</button>
      {/* Blocked people's profiles are hidden from you, so there's no name to show. */}
      {blocked.length > 0 && <><h2>Blocked</h2>{blocked.map((id, i) => (
        <div key={id} className="listrow"><span>Blocked neighbor {i + 1}</span>
          <button onClick={() => api.unblock(uid, id).then(reload, (e) => setErr(e.message))}>Unblock</button></div>))}</>}
      <h2>Account</h2>
      <p className="small"><a href={api.TERMS_URL} target="_blank">Terms of Service</a> · <a href={api.PRIVACY_URL} target="_blank">Privacy Policy</a></p>
      <button onClick={() => api.supabase.auth.signOut()}>Sign out</button>
      {!confirmDelete ? <button className="danger" onClick={() => setConfirmDelete(true)}>Delete account</button> : (
        <div className="sheet">
          <p>This permanently deletes your profile, dishes, photos and messages. It can't be undone.</p>
          <button className="danger" onClick={() => api.deleteAccount().catch((e) => setErr(`Couldn't delete your account: ${e.message}`))}>Delete forever</button>
          <button className="link" onClick={() => setConfirmDelete(false)}>Cancel</button>
        </div>
      )}
      {err && <p className="note">{err}</p>}
    </>
  );
}

const blankDish = (uid: string): Dish => ({ id: crypto.randomUUID(), owner_id: uid, name: "", emoji: "🍲", blurb: "", allergen_note: "", photo_path: null });

function ProfileForm({ uid, me, setup, onSaved }: { uid: string; me: Me; setup?: boolean; onSaved: () => void }) {
  const [name, setName] = useState(me.name);
  const [zip, setZip] = useState(me.area_code);
  const [bio, setBio] = useState(me.bio);
  const [photo, setPhoto] = useState(me.photo_path);
  const [tags, setTags] = useState(me.dietary_tags);
  const [dishes, setDishes] = useState<Dish[]>(me.dishes.length ? me.dishes : setup ? [blankDish(uid)] : []);
  const [referral, setReferral] = useState(new URLSearchParams(location.search).get("ref") ?? "");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const setDish = (i: number, patch: Partial<Dish>) => setDishes((ds) => ds.map((d, j) => (j === i ? { ...d, ...patch } : d)));
  const upload = async (file: File | undefined, name: string, set: (p: string) => void) => {
    if (!file) return;
    setBusy(true);
    try { set(await api.uploadPhoto(uid, file, name)); } catch (e) { setErr((e as Error).message); }
    setBusy(false);
  };
  const filled = dishes.filter((d) => d.name.trim());
  const valid = name.trim() && api.isValidZIP(zip) && filled.length > 0;
  async function save(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true); setErr("");
    try {
      await api.saveProfile(uid, { name, bio, photo_path: photo, dietary_tags: tags, area_code: zip,
        dishes: filled.map((d) => ({ ...d, name: d.name.trim() })), acceptTos: setup, referral });
      onSaved();
    } catch (e) { setErr((e as Error).message); }
    setBusy(false);
  }
  return (
    <form className="form" onSubmit={save}>
      <label>Name<input required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} /></label>
      <label>ZIP code<input required inputMode="numeric" pattern="[0-9]{5}" maxLength={5} value={zip} onChange={(e) => setZip(e.target.value.replace(/\D/g, ""))} /></label>
      <label>Photo
        {photo && <img className="thumb" src={api.photoURL(photo)!} alt="" />}
        <input type="file" accept="image/*" onChange={(e) => upload(e.target.files?.[0], "profile", setPhoto)} />
      </label>
      <label>About you<textarea maxLength={1000} rows={3} value={bio} onChange={(e) => setBio(e.target.value)} /></label>
      <fieldset><legend>Diet & allergies</legend>
        <p className="tags pick">{api.DIETARY_TAGS.map((t) => (
          <button type="button" key={t} className={tags.includes(t) ? "on" : ""}
            onClick={() => setTags((ts) => (ts.includes(t) ? ts.filter((x) => x !== t) : [...ts, t]))}>{t}</button>))}</p>
      </fieldset>
      <fieldset><legend>Dishes you cook</legend>
        {dishes.map((d, i) => (
          <div key={d.id} className="dishedit">
            <div className="row">
              <select value={d.emoji} onChange={(e) => setDish(i, { emoji: e.target.value })}>{api.FOOD_EMOJI.map((x) => <option key={x}>{x}</option>)}</select>
              <input placeholder="Dish name" maxLength={80} value={d.name} onChange={(e) => setDish(i, { name: e.target.value })} />
            </div>
            <input placeholder="A line about it" maxLength={280} value={d.blurb} onChange={(e) => setDish(i, { blurb: e.target.value })} />
            <input placeholder="Allergens (e.g. nuts, dairy)" maxLength={200} value={d.allergen_note} onChange={(e) => setDish(i, { allergen_note: e.target.value })} />
            <label className="small">Dish photo {d.photo_path && <img className="thumb" src={api.photoURL(d.photo_path)!} alt="" />}
              <input type="file" accept="image/*" onChange={(e) => upload(e.target.files?.[0], `dish-${d.id}`, (p) => setDish(i, { photo_path: p }))} /></label>
            {dishes.length > 1 && <button type="button" className="link" onClick={() => setDishes((ds) => ds.filter((_, j) => j !== i))}>Remove dish</button>}
          </div>
        ))}
        {dishes.length < 20 && <button type="button" onClick={() => setDishes((ds) => [...ds, blankDish(uid)])}>+ Add a dish</button>}
      </fieldset>
      {setup && <label>Invite code (optional)<input value={referral} onChange={(e) => setReferral(e.target.value)} /></label>}
      {err && <p className="note">{err}</p>}
      <button className="primary" disabled={busy || !valid}>{busy ? "Saving…" : setup ? "Join my village" : "Save"}</button>
      <p className="small muted">Each new or edited profile is checked before neighbors can see it.</p>
    </form>
  );
}
