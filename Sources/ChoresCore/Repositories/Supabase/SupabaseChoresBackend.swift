import Foundation
import Supabase

/// The live `ChoresBackend`. Every call goes through `run`, so callers only see
/// `ChoresBackendError`.
public final class SupabaseChoresBackend: ChoresBackend, @unchecked Sendable {

    private let client: SupabaseClient

    /// - Parameter sessionStorage: The keychain by default; tests pass an
    ///   ephemeral store so two instances act as two devices.
    public init(url: URL, anonKey: String, sessionStorage: (any AuthLocalStorage)? = nil) {
        // Without this, supabase-swift reports a runtime issue on every launch.
        let auth: SupabaseClientOptions.AuthOptions =
            if let sessionStorage {
                .init(storage: sessionStorage, emitLocalSessionAsInitialSession: true)
            } else {
                .init(emitLocalSessionAsInitialSession: true)
            }
        let options = SupabaseClientOptions(
            db: .init(encoder: ChoresJSON.encoder, decoder: ChoresJSON.decoder),
            auth: auth)
        self.client = SupabaseClient(supabaseURL: url, supabaseKey: anonKey, options: options)
    }

    private func run<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            throw SupabaseErrorMapping.map(error)
        }
    }

    // MARK: Session

    public func currentIdentity() async throws -> DeviceIdentity {
        try await run {
            guard let session = client.auth.currentSession else { return .none }
            // A stored session can name a user the server has since lost (a reset
            // or a restore). Only asking the server tells.
            do {
                _ = try await client.auth.user()
            } catch {
                // Only a refusal counts; an offline device keeps its session.
                guard let authError = error as? AuthError,
                      Self.serverDisownsSession(authError) else {
                    return session.user.isAnonymous == true ? .anonymous : .signedIn
                }
                try? await client.auth.signOut()
                return .none
            }
            return session.user.isAnonymous == true ? .anonymous : .signedIn
        }
    }

    public func signInAnonymously() async throws {
        try await run { _ = try await client.auth.signInAnonymously() }
    }

    public func signInWithApple(idToken: String, nonce: String) async throws {
        try await run {
            _ = try await client.auth.signInWithIdToken(
                credentials: .init(provider: .apple, idToken: idToken, nonce: nonce))
        }
    }

    public func signOut() async throws {
        try await run { try await client.auth.signOut() }
    }

    /// The server was reached and refused the session.
    private static func serverDisownsSession(_ error: AuthError) -> Bool {
        [.userNotFound, .sessionNotFound, .sessionExpired, .badJWT,
         .refreshTokenNotFound, .refreshTokenAlreadyUsed].contains(error.errorCode)
    }

    public func currentProfile() async throws -> Profile? {
        try await run {
            guard let userID = client.auth.currentSession?.user.id else { return nil }
            let rows: [Profile] = try await client
                .from("profiles")
                .select()
                .eq("auth_user_id", value: userID)
                .limit(1)
                .execute()
                .value
            return rows.first
        }
    }

    // MARK: Bootstrap

    public func createFamily(familyName: String, parentName: String,
                             timezone: String) async throws -> UUID {
        try await run {
            try await client
                .rpc("create_family", params: [
                    "family_name": familyName,
                    "parent_name": parentName,
                    "family_timezone": timezone
                ])
                .execute()
                .value
        }
    }

    public func claimProfile(code: String) async throws -> UUID {
        try await run {
            try await client
                .rpc("claim_profile", params: ["p_code": code])
                .execute()
                .value
        }
    }

    // MARK: Reads

    public func fetchSnapshot(familyID: UUID,
                             weekOf day: CalendarDay) async throws -> FamilySnapshot {
        try await run {
            // The previous week too, for Monday's wrap-up.
            let week = WeekCalendar.isoWeek(containing: day)
            let firstDay = ChoresJSON.encodedDay(week.first!.adding(days: -7))
            let lastDay = ChoresJSON.encodedDay(week.last!)

            async let families: [Family] = client.from("families")
                .select().eq("id", value: familyID).execute().value
            async let profiles: [Profile] = client.from("profiles")
                .select().eq("family_id", value: familyID).execute().value
            async let chores: [Chore] = client.from("chores")
                .select().eq("family_id", value: familyID).execute().value
            // Closed rows too, so a past day resolves against its own template.
            async let template: [ScheduleEntry] = client.from("schedule_entries_all")
                .select().eq("family_id", value: familyID)
                .lte("valid_from", value: lastDay)
                .or("valid_until.is.null,valid_until.gt.\(firstDay)")
                .execute().value
            async let completions: [Completion] = client.from("completions")
                .select().eq("family_id", value: familyID)
                .gte("due_on", value: firstDay).lte("due_on", value: lastDay)
                .execute().value

            guard let family = try await families.first else {
                throw ChoresBackendError.underlying("family not found")
            }
            return FamilySnapshot(
                family: family,
                profiles: try await profiles,
                chores: try await chores,
                template: try await template,
                completions: try await completions,
                fetchedAt: Date())
        }
    }

    // MARK: Children

    public func addChild(familyID: UUID, name: String, color: String,
                         sortOrder: Int) async throws -> Profile {
        try await run {
            let payload = NewProfile(familyID: familyID, displayName: name,
                                     role: "child", color: color, sortOrder: sortOrder)
            let rows: [Profile] = try await client
                .from("profiles").insert(payload).select().execute().value
            guard let created = rows.first else {
                throw ChoresBackendError.underlying("insert returned no row")
            }
            return created
        }
    }

    public func addParent(familyID: UUID, name: String) async throws -> Profile {
        try await run {
            let payload = NewProfile(familyID: familyID, displayName: name,
                                     role: "parent", color: "#8E8E93", sortOrder: 0)
            let rows: [Profile] = try await client
                .from("profiles").insert(payload).select().execute().value
            guard let created = rows.first else {
                throw ChoresBackendError.underlying("insert returned no row")
            }
            return created
        }
    }

    public func updateProfile(_ profile: Profile) async throws {
        try await run {
            let payload = ProfileUpdate(displayName: profile.displayName,
                                        color: profile.color,
                                        sortOrder: profile.sortOrder,
                                        afternoonReminderAt: profile.afternoonReminderAt,
                                        eveningReminderAt: profile.eveningReminderAt)
            _ = try await client
                .from("profiles").update(payload).eq("id", value: profile.id).execute()
        }
    }

    public func generateClaimCode(profileID: UUID) async throws -> String {
        try await run {
            try await client
                .rpc("generate_claim_code", params: ["p_profile_id": profileID])
                .execute()
                .value
        }
    }

    public func leaveFamily() async throws {
        try await run { _ = try await client.rpc("leave_family").execute() }
    }

    public func deleteAccount() async throws {
        try await run { _ = try await client.rpc("delete_account").execute() }
        try? await client.auth.signOut()
    }

    public func deleteChild(profileID: UUID) async throws {
        try await run {
            _ = try await client
                .rpc("delete_child", params: ["p_profile_id": profileID])
                .execute()
        }
    }

    // MARK: Chores

    public func addChore(familyID: UUID, name: String, icon: String?) async throws -> Chore {
        try await run {
            let payload = NewChore(familyID: familyID, name: name, icon: icon)
            let rows: [Chore] = try await client
                .from("chores").insert(payload).select().execute().value
            guard let created = rows.first else {
                throw ChoresBackendError.underlying("insert returned no row")
            }
            return created
        }
    }

    public func updateChore(_ chore: Chore) async throws {
        try await run {
            let payload = ChoreUpdate(name: chore.name, icon: chore.icon,
                                      archivedOn: chore.archivedOn)
            _ = try await client
                .from("chores").update(payload).eq("id", value: chore.id).execute()
        }
    }

    // MARK: Schedule

    // RPCs, because each write is several statements; the rules live in the
    // database.

    public func addScheduleEntry(familyID: UUID, profileID: UUID, choreID: UUID,
                                 weekday: Int, from today: CalendarDay) async throws -> ScheduleEntry {
        try await run {
            try await client
                .rpc("schedule_entry_add", params: ScheduleEntryAddParams(
                    familyID: familyID, profileID: profileID, choreID: choreID,
                    weekday: weekday, today: today))
                .execute()
                .value
        }
    }

    public func removeScheduleEntry(id: UUID, on today: CalendarDay) async throws {
        try await run {
            _ = try await client
                .rpc("schedule_entry_remove", params: ScheduleEntryRemoveParams(id: id, today: today))
                .execute()
        }
    }

    public func copyDay(familyID: UUID, from fromWeekday: Int, to toWeekdays: [Int],
                        on today: CalendarDay) async throws {
        try await run {
            _ = try await client
                .rpc("schedule_copy_day", params: ScheduleCopyDayParams(
                    familyID: familyID, from: fromWeekday, to: toWeekdays, today: today))
                .execute()
        }
    }

    // MARK: Completions

    public func complete(familyID: UUID, profileID: UUID, choreID: UUID,
                         dueOn: CalendarDay, completedBy: UUID) async throws {
        try await run {
            let payload = NewCompletion(familyID: familyID, profileID: profileID,
                                        choreID: choreID, dueOn: dueOn,
                                        completedBy: completedBy)
            // Idempotent, so the outbox can replay blindly.
            _ = try await client
                .from("completions")
                .upsert(payload, onConflict: "profile_id,chore_id,due_on",
                        ignoreDuplicates: true)
                .execute()
        }
    }

    public func uncomplete(profileID: UUID, choreID: UUID, dueOn: CalendarDay) async throws {
        try await run {
            _ = try await client
                .from("completions").delete()
                .eq("profile_id", value: profileID)
                .eq("chore_id", value: choreID)
                .eq("due_on", value: ChoresJSON.encodedDay(dueOn))
                .execute()
        }
    }

    // MARK: Push

    public func registerDeviceToken(_ token: String, environment: PushEnvironment) async throws {
        try await run {
            _ = try await client
                .rpc("device_token_register",
                     params: ["p_token": token, "p_environment": environment.rawValue])
                .execute()
        }
    }

    public func forgetDeviceToken(_ token: String) async throws {
        try await run {
            _ = try await client
                .rpc("device_token_forget", params: ["p_token": token])
                .execute()
        }
    }
}

// MARK: - Insert and update payloads
//
// Separate from the models: writes omit server-generated and protected columns.

private struct NewProfile: Encodable {
    let familyID: UUID
    let displayName: String
    let role: String
    let color: String
    let sortOrder: Int

    enum CodingKeys: String, CodingKey {
        case role, color
        case familyID = "family_id"
        case displayName = "display_name"
        case sortOrder = "sort_order"
    }
}

// Internal so tests can check its encoding.
struct ProfileUpdate: Encodable {
    let displayName: String
    let color: String
    let sortOrder: Int
    let afternoonReminderAt: TimeOfDay?
    let eveningReminderAt: TimeOfDay?

    enum CodingKeys: String, CodingKey {
        case color
        case displayName = "display_name"
        case sortOrder = "sort_order"
        case afternoonReminderAt = "afternoon_reminder_at"
        case eveningReminderAt = "evening_reminder_at"
    }

    /// Hand-written so nil is sent as null: PostgREST leaves an omitted column
    /// alone, so switching a reminder off would do nothing.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(color, forKey: .color)
        try container.encode(sortOrder, forKey: .sortOrder)
        try container.encode(afternoonReminderAt, forKey: .afternoonReminderAt)
        try container.encode(eveningReminderAt, forKey: .eveningReminderAt)
    }
}

private struct NewChore: Encodable {
    let familyID: UUID
    let name: String
    let icon: String?

    enum CodingKeys: String, CodingKey {
        case name, icon
        case familyID = "family_id"
    }
}

/// Hand-written so a nil `archivedOn` is sent as null, which un-archives.
private struct ChoreUpdate: Encodable {
    let name: String
    let icon: String?
    let archivedOn: CalendarDay?

    enum CodingKeys: String, CodingKey {
        case name, icon
        case archivedOn = "archived_on"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(icon, forKey: .icon)
        try container.encode(archivedOn, forKey: .archivedOn)
    }
}

private struct ScheduleEntryAddParams: Encodable {
    let familyID: UUID
    let profileID: UUID
    let choreID: UUID
    let weekday: Int
    let today: CalendarDay

    enum CodingKeys: String, CodingKey {
        case familyID = "p_family_id"
        case profileID = "p_profile_id"
        case choreID = "p_chore_id"
        case weekday = "p_weekday"
        case today = "p_today"
    }
}

private struct ScheduleEntryRemoveParams: Encodable {
    let id: UUID
    let today: CalendarDay

    enum CodingKeys: String, CodingKey {
        case id = "p_id"
        case today = "p_today"
    }
}

private struct ScheduleCopyDayParams: Encodable {
    let familyID: UUID
    let from: Int
    let to: [Int]
    let today: CalendarDay

    enum CodingKeys: String, CodingKey {
        case familyID = "p_family_id"
        case from = "p_from"
        case to = "p_to"
        case today = "p_today"
    }
}

private struct NewCompletion: Encodable {
    let familyID: UUID
    let profileID: UUID
    let choreID: UUID
    let dueOn: CalendarDay
    let completedBy: UUID

    enum CodingKeys: String, CodingKey {
        case familyID = "family_id"
        case profileID = "profile_id"
        case choreID = "chore_id"
        case dueOn = "due_on"
        case completedBy = "completed_by"
    }
}
