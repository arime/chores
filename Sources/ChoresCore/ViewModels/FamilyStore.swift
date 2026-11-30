import Foundation
import Observation

/// The app's single read model. Cache, outbox and optimistic writes live here,
/// so no view has to know whether the device is online.
@MainActor
@Observable
public final class FamilyStore {

    private let backend: ChoresBackend
    private let cache: SnapshotCache
    private let outbox: Outbox
    private let familyID: UUID
    private let clock: @Sendable () -> Date

    public private(set) var snapshot: FamilySnapshot?
    /// True when what's on screen came from cache after a failed refresh.
    public private(set) var isStale: Bool = false
    /// Set once the first load has settled, whether it found data or not.
    public private(set) var hasLoaded: Bool = false
    /// Set only when there is nothing to show at all; a stale snapshot is shown
    /// with a banner instead of an error.
    public private(set) var errorMessage: String?
    /// When `refresh` last ran, on this store's clock, whether or not it
    /// reached the server.
    private var lastRefreshAt: Date?

    public init(backend: ChoresBackend,
                cache: SnapshotCache,
                outbox: Outbox,
                familyID: UUID,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.backend = backend
        self.cache = cache
        self.outbox = outbox
        self.familyID = familyID
        self.clock = clock
    }

    /// Nothing to draw yet: screens show a spinner rather than their empty state.
    public var isLoading: Bool { !hasLoaded && snapshot == nil }

    public var timeZone: TimeZone { snapshot?.family.timeZone ?? .current }

    /// The current day in the family's timezone — never a UTC day.
    public var today: CalendarDay { CalendarDay(clock(), in: timeZone) }

    /// Views read this rather than `Date()`, so a frozen fixture clock works.
    public var now: Date { clock() }

    // MARK: Loading

    public func start() async {
        // The cache is one file for the whole app; never adopt another family's.
        if let cached = await cache.load(), cached.family.id == familyID {
            snapshot = cached
            // Not marked stale until the refresh fails, or the banner would flash.
        }
        await refresh()
    }

    /// After deleting a child, so a tick queued for them cannot block the queue.
    public func dropQueuedOperations(for profileID: UUID) async {
        await outbox.drop(profileID: profileID)
    }

    public func refresh() async {
        await outbox.flush()
        do {
            let fresh = try await backend.fetchSnapshot(familyID: familyID, weekOf: today)
            // Writes still queued or in flight are laid over the fetch, or a tick
            // would undo itself on screen.
            let merged = fresh.applying(await outbox.pending, at: clock())
            snapshot = merged
            isStale = false
            errorMessage = nil
            await cache.save(merged)
        } catch {
            isStale = snapshot != nil
            errorMessage = snapshot == nil ? Self.message(for: error) : nil
        }
        hasLoaded = true
        lastRefreshAt = clock()
    }

    /// For returning to the foreground: refreshes once the last refresh is
    /// `staleAfter` old, or the day has turned. Does nothing before `start()`
    /// has refreshed once.
    public func refreshIfNeeded(staleAfter: TimeInterval) async {
        guard let lastRefreshAt else { return }
        let now = clock()
        let dayHasTurned = CalendarDay(lastRefreshAt, in: timeZone) != CalendarDay(now, in: timeZone)
        guard dayHasTurned || now.timeIntervalSince(lastRefreshAt) >= staleAfter else { return }
        await refresh()
    }

    public func reloadAfterEdit() async {
        await refresh()
    }

    // MARK: Reads

    public func chores(for profileID: UUID, on day: CalendarDay) -> [ChoreForDay] {
        guard let snapshot else { return [] }
        return ScheduleResolver.chores(
            for: profileID, on: day, template: snapshot.template,
            chores: snapshot.chores, completions: snapshot.completions)
    }

    public func progress(for profileID: UUID, on day: CalendarDay) -> (done: Int, total: Int) {
        guard let snapshot else { return (0, 0) }
        return ScheduleResolver.progress(
            for: profileID, on: day, template: snapshot.template,
            chores: snapshot.chores, completions: snapshot.completions)
    }

    /// `progress(for:on:)` summed over `days` — a week's worth for the wrap-up card.
    public func weekProgress(for profileID: UUID, in days: [CalendarDay]) -> (done: Int, total: Int) {
        days.reduce(into: (done: 0, total: 0)) { sum, day in
            let progress = progress(for: profileID, on: day)
            sum.done += progress.done
            sum.total += progress.total
        }
    }

    public func eligibility(for day: CalendarDay) -> CompletionEligibility {
        ScheduleResolver.eligibility(for: day, today: today)
    }

    // MARK: Writes

    /// Applies the change locally, then queues it; the outbox survives a relaunch.
    public func setCompleted(_ completed: Bool, chore: Chore, profileID: UUID,
                             on day: CalendarDay, actor actorProfileID: UUID) async {
        guard snapshot != nil else { return }

        let operation: OutboxOperation = completed
            ? .complete(familyID: familyID, profileID: profileID, choreID: chore.id,
                        dueOn: day, completedBy: actorProfileID)
            : .uncomplete(profileID: profileID, choreID: chore.id, dueOn: day)

        // The same rule refresh uses, so the two cannot drift apart.
        snapshot = snapshot?.applying([operation], at: clock())
        await outbox.enqueue(operation)

        if let snapshot { await cache.save(snapshot) }
        await outbox.flush()
    }

    private static func message(for error: Error) -> String {
        switch error as? ChoresBackendError {
        case .projectUnavailable:
            return "Can't reach the server."
        case .underlying(let detail):
            return detail
        case .some(let known):
            return String(describing: known)
        case nil:
            return error.localizedDescription
        }
    }
}
