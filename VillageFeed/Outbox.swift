import Foundation

/// A mutation waiting to reach the server (plan 08). Every AppStore write
/// enqueues one of these instead of firing a lose-on-failure Task — blocks
/// and reports are safety actions, and those failing silently was the worst
/// version of the old behavior. Ops are idempotent server-side (upserts /
/// client-generated UUIDs), so retries are safe.
enum PendingOp: Codable, Equatable {
    case swipe(targetID: UUID, kind: String, liked: Bool)
    // Retired with group cards / merging; still decodable so an outbox
    // persisted by an older build loads. Performed as no-ops.
    case joinGroup(UUID)
    case leaveGroup(UUID)
    case createGroup(MealGroup)
    case updateGroup(MealGroup)
    case mergeGroups(source: UUID, dest: UUID)
    case sendMessage(GroupMessage)
    case deleteMessage(UUID)
    case markRead(groupID: UUID, at: Date)
    case block(UUID)
    case unblock(UUID)
    case unmatch(UUID)
    case deleteSwipe(UUID)
    case report(subjectID: UUID, reason: ReportReason, detail: String?)
    case pushProfile(UserProfile)
    case addMember(groupID: UUID, memberID: UUID)
    case requestReview
    case upsertPledge(WeekPledge)
    case deletePledge(groupID: UUID, weekStart: String)
    case createHandoff(Handoff)
    case upsertRSVP(HandoffRSVP)
    case incident(dishID: UUID, detail: String)
}

/// What happened to one queued op.
enum Delivery {
    case delivered
    /// Network, server trouble, rate limit: keep it queued and try again.
    case retryLater
    /// The server understood and said no; asking again can't change that.
    /// Dropped, so one bad write never blocks the good ones behind it.
    case refused
}

/// What AppStore needs from a backend — narrow enough to fake in tests
/// ("message sent while offline survives relaunch and reaches the backend
/// exactly once" is the test that proves the outbox).
@MainActor
protocol SyncBackend: AnyObject {
    func pull(near areaCode: String?) async throws -> SyncService.RemoteSnapshot
    func fetchMyProfile() async -> UserProfile?
    /// Forces a new access token. For when the server says ours expired
    /// even though the device's clock disagrees (clock skew).
    func refreshSession() async -> Bool
    /// Executes one queued op.
    func perform(_ op: PendingOp) async -> Delivery
    /// Direct-path swipe: the caller needs the mutual answer for the match
    /// sheet (bug 08-B3); a throw falls back to an enqueued .swipe op.
    func recordSwipe(targetID: UUID, kind: String, liked: Bool) async throws -> Bool
    func subscribeToMessages(onConnect: @escaping @MainActor () -> Void,
                             _ handler: @escaping @MainActor (MessageRow) -> Void) -> Task<Void, Never>
    func syncEntitlement(jws: String?) async
    func registerDeviceToken(_ token: String) async
}
