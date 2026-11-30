import Foundation

/// Everything the app renders from, fetched in one pass (a family is ~100 rows).
public struct FamilySnapshot: Codable, Equatable, Sendable {
    public var family: Family
    public var profiles: [Profile]
    public var chores: [Chore]
    public var template: [ScheduleEntry]
    /// Only the requested week's completions. History stays on the server.
    public var completions: [Completion]
    public var fetchedAt: Date

    public init(family: Family, profiles: [Profile], chores: [Chore],
                template: [ScheduleEntry], completions: [Completion], fetchedAt: Date) {
        self.family = family
        self.profiles = profiles
        self.chores = chores
        self.template = template
        self.completions = completions
        self.fetchedAt = fetchedAt
    }

    public var children: [Profile] {
        profiles.filter { $0.role == .child }
            .sorted { ($0.sortOrder, $0.displayName) < ($1.sortOrder, $1.displayName) }
    }

    /// A family may have several, with equal powers.
    public var parents: [Profile] {
        profiles.filter { $0.role == .parent }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    public var activeChores: [Chore] {
        chores.filter { !$0.isArchived }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

extension FamilySnapshot {

    /// This snapshot with writes the server has not accepted yet laid on top, in
    /// queue order, so a queued tick never disappears from the screen. `now`
    /// stands in for the server's `completed_at`.
    func applying(_ operations: [OutboxOperation], at now: Date) -> FamilySnapshot {
        guard !operations.isEmpty else { return self }
        var merged = self
        for operation in operations {
            switch operation {
            case let .complete(familyID, profileID, choreID, dueOn, completedBy):
                merged.setCompletion(Completion(
                    id: UUID(), familyID: familyID, profileID: profileID, choreID: choreID,
                    dueOn: dueOn, completedAt: now, completedBy: completedBy))
            case let .uncomplete(profileID, choreID, dueOn):
                merged.clearCompletion(profileID: profileID, choreID: choreID, dueOn: dueOn)
            }
        }
        return merged
    }

    /// Replaces any row for the same (child, chore, date), like the database.
    mutating func setCompletion(_ completion: Completion) {
        clearCompletion(profileID: completion.profileID, choreID: completion.choreID,
                        dueOn: completion.dueOn)
        completions.append(completion)
    }

    mutating func clearCompletion(profileID: UUID, choreID: UUID, dueOn: CalendarDay) {
        completions.removeAll {
            $0.profileID == profileID && $0.choreID == choreID && $0.dueOn == dueOn
        }
    }
}
