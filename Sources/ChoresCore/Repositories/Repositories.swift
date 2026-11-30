import Foundation

public enum ChoresBackendError: Error, Equatable, Sendable {
    case notAuthenticated
    /// Signed in anonymously, but the operation needs a durable identity.
    case mustSignIn
    case alreadyClaimed
    case unknownClaimCode
    case claimCodeAlreadyUsed
    case claimCodeExpired
    /// Too many wrong codes recently; waiting is the remedy.
    case tooManyClaimAttempts
    /// A parent-only RPC refused the call. The UI never offers such a call, so
    /// this should not reach a person.
    case notPermitted
    /// The project is paused or unreachable: resume it rather than debug the app.
    case projectUnavailable
    case underlying(String)
}

/// What kind of identity this device holds, from the session's `is_anonymous`
/// claim.
public enum DeviceIdentity: Equatable, Sendable {
    case none
    case anonymous
    case signedIn
}

/// The app's data boundary. View models depend on this, never on Supabase, so
/// every one of them can be tested against the in-memory backend.
public protocol ChoresBackend: Sendable {

    // MARK: Session

    func currentIdentity() async throws -> DeviceIdentity
    func signInAnonymously() async throws
    func signInWithApple(idToken: String, nonce: String) async throws
    func signOut() async throws
    /// The profile bound to the current session, or nil if this device is unclaimed.
    func currentProfile() async throws -> Profile?

    // MARK: Bootstrap

    func createFamily(familyName: String, parentName: String, timezone: String) async throws -> UUID
    func claimProfile(code: String) async throws -> UUID

    // MARK: Reads

    /// The family plus two ISO weeks of schedule and completions: the week
    /// containing `day` and the one before it.
    func fetchSnapshot(familyID: UUID, weekOf day: CalendarDay) async throws -> FamilySnapshot

    // MARK: People

    func addChild(familyID: UUID, name: String, color: String, sortOrder: Int) async throws -> Profile
    func addParent(familyID: UUID, name: String) async throws -> Profile
    func updateProfile(_ profile: Profile) async throws
    func generateClaimCode(profileID: UUID) async throws -> String
    /// Removes the caller's profile, and the whole family when no other parent
    /// remains.
    func leaveFamily() async throws
    /// `leaveFamily()`, then removes the auth user.
    func deleteAccount() async throws
    /// Deletes a child and their whole history.
    func deleteChild(profileID: UUID) async throws

    // MARK: Chores

    func addChore(familyID: UUID, name: String, icon: String?) async throws -> Chore
    func updateChore(_ chore: Chore) async throws

    // MARK: Schedule

    /// Takes effect from `today`, the family's day. An entry closed today is
    /// reopened, so removing and re-adding within a day leaves no gap.
    func addScheduleEntry(familyID: UUID, profileID: UUID, choreID: UUID,
                          weekday: Int, from today: CalendarDay) async throws -> ScheduleEntry
    /// Closes the entry from `today`, keeping it for earlier days. An entry
    /// added today is deleted instead.
    func removeScheduleEntry(id: UUID, on today: CalendarDay) async throws
    /// Makes each day in `toWeekdays` look like `fromWeekday`, by the same rules.
    func copyDay(familyID: UUID, from fromWeekday: Int, to toWeekdays: [Int],
                 on today: CalendarDay) async throws

    // MARK: Completions

    func complete(familyID: UUID, profileID: UUID, choreID: UUID,
                  dueOn: CalendarDay, completedBy: UUID) async throws
    func uncomplete(profileID: UUID, choreID: UUID, dueOn: CalendarDay) async throws

    // MARK: Push

    /// Registers this phone's APNs token to the caller's profile, taking it over
    /// from whoever held it. Parents only.
    func registerDeviceToken(_ token: String, environment: PushEnvironment) async throws
    /// Removes the caller's own row for this token. Call it before ending the
    /// session: afterwards there is no identity left to delete with.
    func forgetDeviceToken(_ token: String) async throws
}
