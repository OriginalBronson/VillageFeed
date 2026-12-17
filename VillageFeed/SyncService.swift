import Foundation
import CryptoKit
import Supabase

// Row DTOs mirror supabase/migrations/0001_init.sql column names exactly.
// ponytail: profiles.neighborhood is unused since 2026-12; drop the column (and its
// entry in the 0019 trigger) once no installed build still reads it.
struct ProfileRow: Codable, Equatable {
    var id: UUID
    var name: String
    var bio: String
    var dietary_tags: [String]
    // Must-haves among dietary_tags (0022); optional for older select lists.
    var dietary_needs: [String]?
    var status: String
    var photo_path: String?
    // Coarse area (plan 06-B); optional for pre-0010 schemas.
    var area_code: String?
    // Tenure signal (plan 10); optional for select lists that omit it.
    var created_at: Date?

    init(id: UUID, name: String, bio: String,
         dietary_tags: [String], status: String, photo_path: String?,
         area_code: String? = nil, created_at: Date? = nil) {
        self.id = id
        self.name = name
        self.bio = bio
        self.dietary_tags = dietary_tags
        self.status = status
        self.photo_path = photo_path
        self.area_code = area_code
        self.created_at = created_at
    }
}

struct DishRow: Codable, Equatable {
    var id: UUID
    var owner_id: UUID
    var name: String
    var emoji: String
    var blurb: String
    var allergen_note: String
    var photo_path: String?
}

struct GroupRow: Codable, Equatable {
    var id: UUID
    var name: String
    var emoji: String
    var created_by: UUID
}

struct GroupMemberRow: Codable, Equatable {
    var group_id: UUID
    var member_id: UUID
    // Unread model (plan 07); optional so pushes can omit it and pre-0009
    // schemas still decode.
    var last_read_at: Date?

    init(group_id: UUID, member_id: UUID, last_read_at: Date? = nil) {
        self.group_id = group_id
        self.member_id = member_id
        self.last_read_at = last_read_at
    }
}

struct SwipeRow: Codable, Equatable {
    var swiper_id: UUID
    var target_id: UUID
    var target_kind: String
    var liked: Bool
}

struct ReportRow: Codable, Equatable {
    var reporter_id: UUID
    var subject_id: UUID
    var reason: String
    // Message reports attach the message text (plan 07-§3); optional so the
    // insert also works against a pre-0009 schema.
    var detail: String?

    init(reporter_id: UUID, subject_id: UUID, reason: String, detail: String? = nil) {
        self.reporter_id = reporter_id
        self.subject_id = subject_id
        self.reason = reason
        self.detail = detail
    }
}

struct MatchRow: Codable, Equatable {
    var a: UUID
    var b: UUID
}

struct MessageRow: Codable, Equatable {
    var id: UUID
    var group_id: UUID
    var sender_id: UUID
    var text: String
    var sent_at: Date
    var is_system: Bool?

    init(id: UUID, group_id: UUID, sender_id: UUID, text: String,
         sent_at: Date, is_system: Bool? = nil) {
        self.id = id
        self.group_id = group_id
        self.sender_id = sender_id
        self.text = text
        self.sent_at = sent_at
        self.is_system = is_system
    }
}

struct BlockRow: Codable, Equatable {
    var blocker_id: UUID
    var blocked_id: UUID
}

// Handoff planner rows (plan 05). week_start is a Postgres `date` — it
// travels as "yyyy-MM-dd", which is exactly the client's WeekClock format.
struct PledgeRow: Codable, Equatable {
    var id: UUID
    var group_id: UUID
    var member_id: UUID
    var dish_id: UUID?
    var dish_name: String
    var dish_emoji: String
    var week_start: String

    // Writes dish_id even when nil: an omitted column keeps its old value on
    // upsert, which would leave a re-pledge pointing at the previous dish.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(group_id, forKey: .group_id)
        try c.encode(member_id, forKey: .member_id)
        try c.encode(dish_id, forKey: .dish_id)
        try c.encode(dish_name, forKey: .dish_name)
        try c.encode(dish_emoji, forKey: .dish_emoji)
        try c.encode(week_start, forKey: .week_start)
    }
}

struct HandoffRow: Codable, Equatable {
    var id: UUID
    var group_id: UUID
    var spot: String
    var at: Date
    var proposed_by: UUID
    var week_start: String
}

struct RSVPRow: Codable, Equatable {
    var handoff_id: UUID
    var member_id: UUID
    var status: String
    var checkin: String?
    var no_show_member: UUID?

    init(handoff_id: UUID, member_id: UUID, status: String, checkin: String? = nil,
         no_show_member: UUID? = nil) {
        self.handoff_id = handoff_id
        self.member_id = member_id
        self.status = status
        self.checkin = checkin
        self.no_show_member = no_show_member
    }
}

struct TradeCountRow: Codable, Equatable {
    var member_id: UUID
    var trades: Int
}

struct IncidentRow: Codable, Equatable {
    var dish_id: UUID
    var reporter_id: UUID
    var detail: String
}

extension UserProfile {
    init(row: ProfileRow, dishes: [DishRow], photoURL: URL? = nil,
         dishPhotoURLs: [UUID: URL] = [:]) {
        self.init(
            id: row.id,
            name: row.name,
            bio: row.bio,
            photo: photoURL.map(Photo.remote)
                ?? .placeholder(emoji: "🧑‍🍳", hue: Double(abs(row.id.hashValue % 100)) / 100.0),
            dietaryTags: row.dietary_tags.compactMap(DietaryTag.init(rawValue:)),
            dietaryNeeds: (row.dietary_needs ?? []).compactMap(DietaryTag.init(rawValue:)),
            dishes: dishes.map {
                Dish(id: $0.id, name: $0.name, emoji: $0.emoji, blurb: $0.blurb, allergenNote: $0.allergen_note,
                     photo: dishPhotoURLs[$0.id].map(Photo.remote))
            },
            likesYou: false, // "who liked you" is entitlement-gated server data (edge function, later)
            status: ProfileStatus(rawValue: row.status) ?? .active,
            areaCode: (row.area_code?.isEmpty ?? true) ? nil : row.area_code,
            memberSince: row.created_at
        )
    }
}

// The store's writes flow through the Outbox (plan 08): AppStore enqueues
// PendingOps and the drainer calls perform(_:), so a dead spot can no longer
// silently drop a swipe, message, block, or report. Reads (pull/fetch) stay
// direct. Ops are idempotent so retries are safe.
@MainActor
final class SyncService: SyncBackend {
    private let client: SupabaseClient
    private let userID: UUID

    init(client: SupabaseClient, userID: UUID) {
        self.client = client
        self.userID = userID
    }

    // MARK: - Pull

    struct RemoteSnapshot {
        var people: [UserProfile]
        var groups: [MealGroup]
        var swipedIDs: [UUID]
        var blockedIDs: [UUID]
        // Server-truth matches so they survive reinstall / appear cross-device.
        var matchedIDs: [UUID] = []
        var likedMeCount: Int
        var messages: [GroupMessage]
        // My server-side read markers per group (plan 07 unread model).
        var lastReadAt: [UUID: Date] = [:]
        // Handoff planner (plan 05); empty against a pre-0012 schema.
        var pledges: [WeekPledge] = []
        var handoffs: [Handoff] = []
        var rsvps: [HandoffRSVP] = []
    }

    func pull(near areaCode: String?) async throws -> RemoteSnapshot {
        // Signed-out reads come back empty, not as errors; never apply those.
        _ = try await client.auth.session
        let profiles: [ProfileRow]
        var query = client.from("profiles")
            .select("id,name,bio,dietary_tags,dietary_needs,status,photo_path,area_code,created_at")
            .neq("id", value: userID)
        // Your area = your ZIP's 3-digit prefix (the USPS sectional center),
        // so the 500-row cap is spent on neighbors, not the whole country.
        // ponytail: prefix match, swap for a real ZIP-distance table if
        // neighbors across a prefix boundary need to see each other.
        var scoped = false
        if let areaCode, AppStore.isValidZIP(areaCode) {
            query = query.like("area_code", pattern: "\(areaCode.prefix(3))%")
            scoped = true
        }
        if var withArea: [ProfileRow] = try? await query
            // Blowup guard, not pagination (ux-review B9): newest cooks first,
            // bounded. The real fix — geofenced RLS + paging — is a deferred
            // design (see docs/ux-review.md); this stops one dense ZIP from
            // downloading the whole table meanwhile.
            .order("created_at", ascending: false)
            .limit(500)
            .execute().value {
            // A thin area (launch reality) widens to everyone; the deck
            // still ranks nearest first and labels distance honestly.
            // ponytail: one cutoff for "thin"; tune or page once areas fill up.
            if scoped, withArea.count < 50,
               let wider: [ProfileRow] = try? await client.from("profiles")
                .select("id,name,bio,dietary_tags,dietary_needs,status,photo_path,area_code,created_at")
                .neq("id", value: userID)
                .order("created_at", ascending: false)
                .limit(500)
                .execute().value {
                withArea = wider
            }
            profiles = withArea
        } else {
            // Pre-0010 schema fallback.
            profiles = try await client.from("profiles")
                .select("id,name,bio,dietary_tags,dietary_needs,status,photo_path")
                .neq("id", value: userID)
                .execute().value
        }
        // Dishes scoped to the cooks actually pulled (ux-review B9) — this was
        // an unbounded fetch of every dish in the database. Chunked so the
        // in-list can't outgrow URL length limits.
        var dishes: [DishRow] = []
        let ownerIDs = profiles.map { $0.id.uuidString.lowercased() }
        for start in stride(from: 0, to: ownerIDs.count, by: 100) {
            let chunk = Array(ownerIDs[start..<min(start + 100, ownerIDs.count)])
            let rows: [DishRow] = try await client.from("dishes")
                .select("id,owner_id,name,emoji,blurb,allergen_note,photo_path")
                .in("owner_id", values: chunk)
                .execute().value
            dishes.append(contentsOf: rows)
        }
        let groups: [GroupRow] = try await client.from("groups")
            .select("id,name,emoji,created_by")
            .execute().value
        // last_read_at tolerates a pre-0009 schema: fall back to the bare
        // column list rather than failing the whole pull.
        let members: [GroupMemberRow]
        if let withReadMarkers: [GroupMemberRow] = try? await client.from("group_members")
            .select("group_id,member_id,last_read_at")
            .execute().value {
            members = withReadMarkers
        } else {
            members = try await client.from("group_members")
                .select("group_id,member_id")
                .execute().value
        }
        let swipes: [SwipeRow] = try await client.from("swipes")
            .select("swiper_id,target_id,target_kind,liked")
            .eq("swiper_id", value: userID)
            .execute().value
        let blocks: [BlockRow] = try await client.from("blocks")
            .select("blocker_id,blocked_id")
            .eq("blocker_id", value: userID)
            .execute().value
        // Matches are stored one row per pair (a < b); either side may be me.
        let matches: [MatchRow] = try await client.from("matches")
            .select("a,b")
            .or("a.eq.\(userID),b.eq.\(userID)")
            .execute().value

        // Chat: RLS scopes rows to groups I'm a member of. Tolerate the table
        // not existing yet (migration 0003 may lag the app build).
        let messageRows: [MessageRow]
        if let withSystem: [MessageRow] = try? await client.from("group_messages")
            .select("id,group_id,sender_id,text,sent_at,is_system")
            .order("sent_at", ascending: false) // newest 500; messages(in:) sorts
            .limit(500)
            .execute().value {
            messageRows = withSystem
        } else {
            messageRows = (try? await client.from("group_messages")
                .select("id,group_id,sender_id,text,sent_at")
                .order("sent_at", ascending: false) // newest 500; messages(in:) sorts
                .limit(500)
                .execute().value) ?? []
        }

        // Handoff planner (plan 05): RLS scopes all three to my groups.
        // Empty against a pre-0012 schema.
        let pledgeRows: [PledgeRow] = (try? await client.from("week_pledges")
            .select("id,group_id,member_id,dish_id,dish_name,dish_emoji,week_start")
            .execute().value) ?? []
        let handoffRows: [HandoffRow] = (try? await client.from("handoffs")
            .select("id,group_id,spot,at,proposed_by,week_start")
            .execute().value) ?? []
        let rsvpRows: [RSVPRow] = (try? await client.from("handoff_rsvps")
            .select("handoff_id,member_id,status,checkin,no_show_member")
            .execute().value) ?? []
        // Trade counts (plan 10 v1) — the deliberate public window over the
        // members-only planner tables. Empty pre-0013.
        let tradeCounts: [TradeCountRow] = (try? await client.from("trade_counts")
            .select("member_id,trades")
            .execute().value) ?? []
        let tradesByMember = Dictionary(uniqueKeysWithValues: tradeCounts.map { ($0.member_id, $0.trades) })

        // Likes: count is free-tier; identities come back empty unless is_plus (RPC-gated).
        let likedMeCount: Int = (try? await client.rpc("who_liked_me_count").execute().value) ?? 0
        let likedMeIDs: [UUID] = (try? await client.rpc("who_liked_me").execute().value) ?? []
        let likedMe = Set(likedMeIDs)

        let dishesByOwner = Dictionary(grouping: dishes, by: \.owner_id)
        let membersByGroup = Dictionary(grouping: members, by: \.group_id)
        let nameByID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0.name) })

        let dishPhotoURLs: [UUID: URL] = dishes.reduce(into: [:]) { acc, dish in
            if let url = publicPhotoURL(dish.photo_path) { acc[dish.id] = url }
        }

        return RemoteSnapshot(
            people: profiles.map { row in
                var profile = UserProfile(row: row, dishes: dishesByOwner[row.id] ?? [],
                                          photoURL: publicPhotoURL(row.photo_path),
                                          dishPhotoURLs: dishPhotoURLs)
                profile.likesYou = likedMe.contains(row.id)
                profile.tradesCount = tradesByMember[row.id]
                return profile
            },
            groups: groups.map { g in
                MealGroup(id: g.id, name: g.name, emoji: g.emoji,
                          memberIDs: (membersByGroup[g.id] ?? []).map(\.member_id))
            },
            swipedIDs: swipes.map(\.target_id),
            blockedIDs: blocks.map(\.blocked_id),
            matchedIDs: matches.map { $0.a == userID ? $0.b : $0.a },
            likedMeCount: likedMeCount,
            messages: messageRows.map {
                GroupMessage(id: $0.id, groupID: $0.group_id, senderID: $0.sender_id,
                             senderName: $0.sender_id == userID ? "You" : (nameByID[$0.sender_id] ?? "Neighbor"),
                             text: $0.text, sentAt: $0.sent_at, isSystem: $0.is_system)
            },
            lastReadAt: members.reduce(into: [:]) { acc, row in
                if row.member_id == userID, let at = row.last_read_at { acc[row.group_id] = at }
            },
            pledges: pledgeRows.map {
                WeekPledge(id: $0.id, groupID: $0.group_id, memberID: $0.member_id,
                           dishID: $0.dish_id, dishName: $0.dish_name, dishEmoji: $0.dish_emoji, weekStart: $0.week_start)
            },
            handoffs: handoffRows.map {
                Handoff(id: $0.id, groupID: $0.group_id, spot: $0.spot, at: $0.at,
                        proposedBy: $0.proposed_by, weekStart: $0.week_start)
            },
            rsvps: rsvpRows.map {
                HandoffRSVP(handoffID: $0.handoff_id, memberID: $0.member_id,
                            going: $0.status == "going",
                            checkin: $0.checkin.flatMap(HandoffRSVP.Checkin.init(rawValue:)),
                            noShowMember: $0.no_show_member)
            }
        )
    }

    /// Fetches my own profile row (pull() deliberately excludes it). Returns
    /// nil on any failure so callers can fall back to local state.
    func refreshSession() async -> Bool {
        (try? await client.auth.refreshSession()) != nil
    }

    func fetchMyProfile() async -> UserProfile? {
        do {
            var row: ProfileRow
            if let withArea: ProfileRow = try? await client.from("profiles")
                .select("id,name,bio,dietary_tags,dietary_needs,status,photo_path,area_code")
                .eq("id", value: userID)
                .single()
                .execute().value {
                row = withArea
            } else {
                row = try await client.from("profiles")
                    .select("id,name,bio,dietary_tags,dietary_needs,status,photo_path")
                    .eq("id", value: userID)
                    .single()
                    .execute().value
            }
            var dishes: [DishRow] = try await client.from("dishes")
                .select("id,owner_id,name,emoji,blurb,allergen_note,photo_path")
                .eq("owner_id", value: userID)
                .execute().value
            // My unpublished edit wins locally: I see what I wrote, neighbors
            // see the approved version. A failed read throws (not "no draft"),
            // so a blip can't make the app re-save the published version over
            // a pending edit.
            let drafts: [DraftRead] = try await client.from("profile_drafts")
                .select("name,bio,photo_path,dishes,review_state")
                .eq("id", value: userID)
                .limit(1)
                .execute().value
            if let draft = drafts.first {
                row.name = draft.name
                row.bio = draft.bio
                row.photo_path = draft.photo_path
                dishes = draft.dishes
            }
            let dishPhotoURLs: [UUID: URL] = dishes.reduce(into: [:]) { acc, dish in
                if let url = publicPhotoURL(dish.photo_path) { acc[dish.id] = url }
            }
            var profile = UserProfile(row: row, dishes: dishes,
                                      photoURL: publicPhotoURL(row.photo_path),
                                      dishPhotoURLs: dishPhotoURLs)
            profile.pendingEdit = drafts.first.flatMap { PendingEdit(rawValue: $0.review_state) }
            return profile
        } catch {
            log(error)
            return nil
        }
    }

    // MARK: - Push

    // A nil photo_path is omitted from the payload (synthesized Codable uses
    // encodeIfPresent), so the server keeps the stored photo unless a new
    // upload succeeded — hydrated .remote photos survive re-pushes.
    /// Non-moderated profile columns, written directly. Moderated content
    /// (name, bio, photos, dishes) goes to profile_drafts instead (0020).
    private struct ProfileUpdate: Encodable {
        var dietary_tags: [String]
        var dietary_needs: [String]
        // ToS acceptance record (plan 09-C); omitted when never accepted.
        var tos_version: String?
        var tos_accepted_at: Date?
        // Coarse area (plan 06-B); omitted when unset (pre-0010 safe).
        var area_code: String?
        // Invite attribution (plan 12-B); omitted when never set.
        var referred_by: String?
    }

    private func publicPhotoURL(_ path: String?) -> URL? {
        guard let path else { return nil }
        return try? client.storage.from("photos").getPublicURL(path: path)
    }

    /// Recovers a storage path from a public photos-bucket URL. pushProfile
    /// rewrites dish rows wholesale, so a dish hydrated from the server (photo
    /// is .remote, not .data) must keep its photo_path instead of dropping it.
    nonisolated static func storagePath(fromPublicURL url: URL) -> String? {
        let path = url.path(percentEncoded: false)
        guard let range = path.range(of: "/object/public/photos/") else { return nil }
        return String(path[range.upperBound...])
    }

    /// Photo paths are named by content: a new image gets a new photo_path,
    /// which is how the database sees a photo change and re-reviews (0019).
    /// Re-saving the same image keeps its path, so it's not a new "edit".
    // ponytail: replaced images stay in storage; prune old paths if bucket size matters.
    static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private struct DraftRead: Decodable {
        var name: String
        var bio: String
        var photo_path: String?
        var dishes: [DishRow]
        var review_state: String
    }

    /// The owner's unpublished edit (0020). Encoded by hand so a removed
    /// photo is sent as null, not omitted (omitted = keep the old one).
    struct DraftWrite: Encodable {
        var id: UUID
        var name: String
        var bio: String
        var photo_path: String?
        var dishes: [DishRow]

        enum CodingKeys: String, CodingKey { case id, name, bio, photo_path, dishes }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(bio, forKey: .bio)
            try c.encode(photo_path, forKey: .photo_path)
            try c.encode(dishes, forKey: .dishes)
        }
    }

    /// Storage path for a photo as it should appear in the draft: uploaded
    /// (content-hashed) for new image data, kept for an already-stored one.
    private func draftPhotoPath(_ photo: Photo?, name: String) async throws -> String? {
        switch photo {
        case .data(let imageData)?:
            let path = "\(userID.uuidString.lowercased())/\(name)-\(Self.contentHash(imageData)).jpg"
            try await client.storage.from("photos").upload(
                path, data: imageData,
                options: FileOptions(cacheControl: "3600", contentType: "image/jpeg", upsert: true)
            )
            return path
        case .remote(let url)?:
            return Self.storagePath(fromPublicURL: url)
        default:
            return nil
        }
    }

    func pushProfile(_ me: UserProfile) async throws {
        try await client.from("profiles")
            .update(ProfileUpdate(dietary_tags: me.dietaryTags.map(\.rawValue),
                                  // Needs only count while still selected.
                                  dietary_needs: me.needs.filter(me.dietaryTags.contains).map(\.rawValue),
                                  tos_version: LegalDocs.acceptedVersion,
                                  tos_accepted_at: LegalDocs.acceptedAt,
                                  area_code: me.areaCode,
                                  referred_by: AppStore.referralCode(
                                      in: UserDefaults.standard.string(forKey: "referredBy") ?? "")))
            .eq("id", value: userID)
            .execute()
        // Moderated content: written as a draft that stays private until
        // approved. If it matches what's already published, the server drops
        // it (a plain re-save is not an edit). An upload failure throws, so
        // the op retries rather than publishing a draft without its photo.
        var dishRows: [DishRow] = []
        for dish in me.dishes {
            dishRows.append(DishRow(
                id: dish.id, owner_id: userID, name: dish.name, emoji: dish.emoji,
                blurb: dish.blurb, allergen_note: dish.allergenNote,
                photo_path: try await draftPhotoPath(dish.photo, name: "dish-\(dish.id.uuidString.lowercased())")))
        }
        try await client.from("profile_drafts")
            // Lengths mirror the profile_drafts checks (0020).
            .upsert(DraftWrite(id: userID, name: String(me.name.prefix(80)), bio: String(me.bio.prefix(1000)),
                               photo_path: try await draftPhotoPath(me.photo, name: "profile"),
                               dishes: dishRows))
            .execute()
    }

    /// Records the swipe; for right-swipes on people, returns true when the
    /// like is mutual. The match row itself is created by the server-side
    /// trigger (migration 0008); the RPC answer just drives the sheet.
    @discardableResult
    func recordSwipe(targetID: UUID, kind: String, liked: Bool) async throws -> Bool {
        try await client.from("swipes")
            .upsert(SwipeRow(swiper_id: userID, target_id: targetID, target_kind: kind, liked: liked))
            .execute()
        guard liked, kind == "person" else { return false }
        let mutual: Bool = try await client
            .rpc("mutual_like", params: ["other": targetID])
            .execute().value
        return mutual
    }

    func fileReport(subjectID: UUID, reason: ReportReason, detail: String? = nil) async throws {
        try await client.from("reports")
            .insert(ReportRow(reporter_id: userID, subject_id: subjectID,
                              reason: reason.rawValue, detail: detail))
            .execute()
    }

    func recordBlock(blockedID: UUID) async throws {
        try await client.from("blocks")
            .upsert(BlockRow(blocker_id: userID, blocked_id: blockedID))
            .execute()
    }

    func removeBlock(blockedID: UUID) async throws {
        try await client.from("blocks").delete()
            .eq("blocker_id", value: userID)
            .eq("blocked_id", value: blockedID)
            .execute()
    }

    /// Removes the match row (the table stores one row per pair with a < b).
    /// Requires the delete policy from migration 0015.
    func deleteMatch(otherID: UUID) async throws {
        let (a, b) = uuidOrder(userID, otherID) ? (userID, otherID) : (otherID, userID)
        try await client.from("matches").delete()
            .eq("a", value: a)
            .eq("b", value: b)
            .execute()
    }

    /// Undoes a swipe server-side so the card doesn't come back frozen out of the
    /// next pull's `swipedIDs` — used by undoLastSwipe, which only rescues cards
    /// before an outcome (matches/joins are never undone).
    func deleteSwipe(targetID: UUID) async throws {
        try await client.from("swipes").delete()
            .eq("swiper_id", value: userID)
            .eq("target_id", value: targetID)
            .execute()
    }

    private struct GroupUpdate: Encodable {
        var name: String
        var emoji: String
    }

    /// Syncs member-editable group settings (rename/emoji — plan 03-G4).
    func updateGroup(_ group: MealGroup) async throws {
        try await client.from("groups")
            .update(GroupUpdate(name: group.name, emoji: group.emoji))
            .eq("id", value: group.id)
            .execute()
    }

    func createGroup(_ group: MealGroup) async throws {
        // Insert is made retry-safe with an existence check (the id is
        // client-generated, so a retry after a half-applied create resumes).
        let existing: [GroupRow] = (try? await client.from("groups")
            .select("id,name,emoji,created_by")
            .eq("id", value: group.id)
            .execute().value) ?? []
        if existing.isEmpty {
            try await client.from("groups")
                .insert(GroupRow(id: group.id, name: group.name, emoji: group.emoji, created_by: userID))
                .execute()
        }
        try await client.from("group_members")
            .upsert(GroupMemberRow(group_id: group.id, member_id: userID))
            .execute()
    }

    /// Insert by client-generated UUID — a retry that races its own success
    /// hits the primary key and is treated as delivered.
    func sendMessage(_ message: GroupMessage) async throws {
        do {
            try await client.from("group_messages")
                .insert(MessageRow(id: message.id, group_id: message.groupID,
                                   sender_id: message.senderID, text: message.text,
                                   sent_at: message.sentAt, is_system: message.system ? true : nil))
                .execute()
        } catch {
            // Duplicate key = the earlier attempt actually landed.
            if error.localizedDescription.contains("duplicate key") { return }
            throw error
        }
    }

    /// RLS restricts deletion to the sender's own rows (plan 07-§3).
    func deleteMessage(id: UUID) async throws {
        try await client.from("group_messages").delete()
            .eq("id", value: id)
            .eq("sender_id", value: userID)
            .execute()
    }

    private struct ReadMarker: Encodable {
        var last_read_at: Date
    }

    /// Advances my read marker for a group (plan 07-§2 unread model; plan 04
    /// reuses it to suppress pushes for the chat you're looking at).
    func markRead(groupID: UUID, at date: Date) async throws {
        try await client.from("group_members")
            .update(ReadMarker(last_read_at: date))
            .eq("group_id", value: groupID)
            .eq("member_id", value: userID)
            .execute()
    }


    /// Adds one of my matches to a group I'm in. The server checks the
    /// membership, the match, and blocks (0023 add_group_member).
    func addGroupMember(groupID: UUID, memberID: UUID) async throws {
        try await client.rpc("add_group_member", params: ["g": groupID, "person": memberID]).execute()
    }

    func leaveGroup(groupID: UUID) async throws {
        try await client.from("group_members").delete()
            .eq("group_id", value: groupID)
            .eq("member_id", value: userID)
            .execute()
    }

    // MARK: - Handoff planner (plan 05)

    func upsertPledge(_ pledge: WeekPledge) async throws {
        func send(dishID: UUID?) async throws {
            try await client.from("week_pledges")
                .upsert(PledgeRow(id: pledge.id, group_id: pledge.groupID,
                                  member_id: pledge.memberID, dish_id: dishID,
                                  dish_name: pledge.dishName, dish_emoji: pledge.dishEmoji,
                                  week_start: pledge.weekStart),
                        onConflict: "group_id,member_id,week_start")
                .execute()
        }
        do {
            try await send(dishID: pledge.dishID)
        } catch let error as PostgrestError where error.code == "23503" {
            // A dish still in review isn't in `dishes` yet; the pledge carries
            // its own name and emoji, so it stands without the link.
            try await send(dishID: nil)
        }
    }

    func deletePledge(groupID: UUID, weekStart: String) async throws {
        try await client.from("week_pledges").delete()
            .eq("group_id", value: groupID)
            .eq("member_id", value: userID)
            .eq("week_start", value: weekStart)
            .execute()
    }

    func createHandoff(_ handoff: Handoff) async throws {
        do {
            try await client.from("handoffs")
                .insert(HandoffRow(id: handoff.id, group_id: handoff.groupID,
                                   spot: handoff.spot, at: handoff.at,
                                   proposed_by: handoff.proposedBy,
                                   week_start: handoff.weekStart))
                .execute()
        } catch {
            // Duplicate key (retry, or a concurrent proposal won) — resolved.
            if error.localizedDescription.contains("duplicate key") { return }
            throw error
        }
    }

    func upsertRSVP(_ rsvp: HandoffRSVP) async throws {
        try await client.from("handoff_rsvps")
            .upsert(RSVPRow(handoff_id: rsvp.handoffID, member_id: rsvp.memberID,
                            status: rsvp.going ? "going" : "cant",
                            checkin: rsvp.checkin?.rawValue,
                            no_show_member: rsvp.noShowMember))
            .execute()
    }

    /// Files a dish incident (plan 02-§9): pauses the dish server-side and
    /// opens a prioritized review case via trigger.
    func fileIncident(dishID: UUID, detail: String) async throws {
        try await client.from("incident_reports")
            .insert(IncidentRow(dish_id: dishID, reporter_id: userID, detail: detail))
            .execute()
    }

    // MARK: - Push tokens

    private struct DeviceTokenRow: Encodable {
        var token: String
        var user_id: UUID
        var updated_at: Date
    }

    /// Registers/refreshes this device's APNs token (plan 04); RLS keeps the
    /// registry owner-only.
    func registerDeviceToken(_ token: String) async {
        do {
            try await client.from("device_tokens")
                .upsert(DeviceTokenRow(token: token, user_id: userID, updated_at: .now))
                .execute()
        } catch {
            log(error)
        }
    }

    // MARK: - Entitlement

    private struct EntitlementPayload: Encodable {
        var jws: String?
    }

    /// Mirrors the StoreKit entitlement to profiles.is_plus via the
    /// sync-entitlement edge function — clients can't write the column, and the
    /// server re-verifies the signed transaction before granting it. nil
    /// reports a lapsed/absent subscription so the paid tier is dropped.
    func syncEntitlement(jws: String?) async {
        do {
            try await client.functions.invoke(
                "sync-entitlement",
                options: FunctionInvokeOptions(body: EntitlementPayload(jws: jws))
            )
        } catch {
            log(error)
        }
    }

    // MARK: - Realtime

    // Postgres timestamps arrive as ISO8601 with microseconds; plain .iso8601 chokes.
    private static let realtimeDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = fractional.date(from: raw) ?? plain.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "unparseable date \(raw)")
        }
        return decoder
    }()

    /// Streams inserted chat rows (RLS scopes them to my groups). Requires the
    /// table in the supabase_realtime publication (migration 0004). Cancel the
    /// returned task to unsubscribe.
    ///
    /// Reconnects by itself: after a dropped socket the SDK rejoins channels on
    /// its own, can join one twice, and the server then closes it, silently.
    /// So whenever the channel stops being subscribed, start over with a new
    /// one. Each gets a unique topic because the SDK returns the existing
    /// channel for a reused topic, and a joined channel takes no new listeners.
    func subscribeToMessages(onConnect: @escaping @MainActor () -> Void,
                             _ handler: @escaping @MainActor (MessageRow) -> Void) -> Task<Void, Never> {
        let client = client
        return Task {
            while !Task.isCancelled {
                let channel = client.channel("group-messages-\(UUID().uuidString)")
                let inserts = channel.postgresChange(InsertAction.self, schema: "public", table: "group_messages")
                if (try? await channel.subscribeWithError()) != nil {
                    onConnect()
                    let status = channel.statusChange
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask { @MainActor in
                            for await insert in inserts {
                                if let row = try? insert.decodeRecord(as: MessageRow.self, decoder: Self.realtimeDecoder) {
                                    handler(row)
                                }
                            }
                        }
                        group.addTask {
                            for await now in status where now != .subscribed { return }
                        }
                        await group.next()
                        group.cancelAll()
                    }
                }
                // Own task: ours may be cancelled, and cleanup must still finish.
                await Task { await client.removeChannel(channel) }.value
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: - Outbox dispatcher (plan 08)

    /// Executes one queued op and classifies the outcome.
    func perform(_ op: PendingOp) async -> Delivery {
        // Signed out, a delete or update matches no rows and "succeeds".
        guard (try? await client.auth.session) != nil else { return .retryLater }
        do {
            try await execute(op)
            return .delivered
        } catch {
            log(error, op)
            guard Self.isPermanentRefusal(error) else { return .retryLater }
            // When a token can't be renewed the SDK silently sends the request
            // signed out, which is refused exactly like a forbidden write.
            // Only believe the refusal if it repeats with a fresh token.
            guard await refreshSession() else { return .retryLater }
            do {
                try await execute(op)
                return .delivered
            } catch {
                log(error, op)
                return Self.isPermanentRefusal(error) ? .refused : .retryLater
            }
        }
    }

    /// Postgres said no for a reason time won't fix: constraint (23xxx), bad
    /// value (22xxx), not permitted (42501), or the daily report limit.
    static func isPermanentRefusal(_ error: Error) -> Bool {
        guard let error = error as? PostgrestError else { return false }
        let code = error.code ?? ""
        return code.hasPrefix("23") || code.hasPrefix("22") || code == "42501"
            || error.message.hasPrefix("report limit")
    }

    private func execute(_ op: PendingOp) async throws {
        switch op {
        case .swipe(let targetID, let kind, let liked):
            _ = try await recordSwipe(targetID: targetID, kind: kind, liked: liked)
        case .joinGroup, .mergeGroups: break // retired; see PendingOp
        case .addMember(let groupID, let memberID): try await addGroupMember(groupID: groupID, memberID: memberID)
        case .leaveGroup(let id): try await leaveGroup(groupID: id)
        case .createGroup(let group): try await createGroup(group)
        case .updateGroup(let group): try await updateGroup(group)
        case .sendMessage(let message): try await sendMessage(message)
        case .deleteMessage(let id): try await deleteMessage(id: id)
        case .markRead(let groupID, let at): try await markRead(groupID: groupID, at: at)
        case .block(let id): try await recordBlock(blockedID: id)
        case .unblock(let id): try await removeBlock(blockedID: id)
        case .unmatch(let id): try await deleteMatch(otherID: id)
        case .deleteSwipe(let id): try await deleteSwipe(targetID: id)
        case .report(let subjectID, let reason, let detail):
            try await fileReport(subjectID: subjectID, reason: reason, detail: detail)
        case .pushProfile(let profile): try await pushProfile(profile)
        case .requestReview: try await client.functions.invoke("moderate-profile")
        case .upsertPledge(let pledge): try await upsertPledge(pledge)
        case .deletePledge(let groupID, let weekStart):
            try await deletePledge(groupID: groupID, weekStart: weekStart)
        case .createHandoff(let handoff): try await createHandoff(handoff)
        case .upsertRSVP(let rsvp): try await upsertRSVP(rsvp)
        case .incident(let dishID, let detail):
            try await fileIncident(dishID: dishID, detail: detail)
        }
    }

    /// Reaches Console in TestFlight builds too. Op name, code and message
    /// only: a PostgrestError's detail can quote the user's content.
    private func log(_ error: Error, _ op: PendingOp? = nil) {
        let name = op.map { String(String(describing: $0).prefix { $0 != "(" }) } ?? "sync"
        let what = (error as? PostgrestError).map { "\($0.code ?? "-") \($0.message)" }
            ?? error.localizedDescription
        syncLog.error("\(name, privacy: .public) failed: \(what, privacy: .public)")
    }
}

// UUIDs need a stable total order for the matches (a < b) constraint.
func uuidOrder(_ lhs: UUID, _ rhs: UUID) -> Bool {
    lhs.uuidString < rhs.uuidString
}
