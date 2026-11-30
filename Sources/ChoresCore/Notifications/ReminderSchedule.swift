import Foundation

/// One notification to schedule: which slot, on which day, at what time, and
/// how many of the child's chores are still open.
public struct ReminderPlan: Equatable, Sendable {
    public enum Slot: String, Sendable {
        /// "You have 2 chores today." — the heads-up.
        case afternoon
        /// "2 chores still unticked. Done them? Tick them off." — the nag.
        case evening
    }

    public let day: CalendarDay
    public let slot: Slot
    public let time: TimeOfDay
    public let remaining: Int

    public init(day: CalendarDay, slot: Slot, time: TimeOfDay, remaining: Int) {
        self.day = day
        self.slot = slot
        self.time = time
        self.remaining = remaining
    }
}

/// Which reminders a child's phone should have queued: a snapshot and a clock
/// in, dated plans out. A parent's tick on the child's behalf only counts once
/// the child's phone refreshes.
public enum ReminderSchedule {

    /// Two weeks: at most 28 notifications, under iOS's cap of 64.
    public static let horizonDays = 14

    /// A plan per enabled slot on each day with something still open, skipping
    /// times already passed. Ordered by day, then slot.
    public static func plans(for profileID: UUID,
                             snapshot: FamilySnapshot,
                             now: Date,
                             horizonDays: Int = horizonDays) -> [ReminderPlan] {
        guard let profile = snapshot.profiles.first(where: { $0.id == profileID }) else {
            return []
        }
        let timeZone = snapshot.family.timeZone
        let today = CalendarDay(now, in: timeZone)
        let wallClock = TimeOfDay(now, in: timeZone)
        let slots: [(ReminderPlan.Slot, TimeOfDay?)] = [
            (.afternoon, profile.afternoonReminderAt),
            (.evening, profile.eveningReminderAt),
        ]

        var plans: [ReminderPlan] = []
        for offset in 0..<horizonDays {
            let day = today.adding(days: offset)
            let remaining = ScheduleResolver.chores(
                for: profileID, on: day, template: snapshot.template,
                chores: snapshot.chores, completions: snapshot.completions)
                .filter { !$0.isCompleted }.count
            guard remaining > 0 else { continue }

            for (slot, time) in slots {
                guard let time else { continue }
                if offset == 0 && !(wallClock < time) { continue }
                plans.append(ReminderPlan(day: day, slot: slot, time: time, remaining: remaining))
            }
        }
        return plans
    }
}
