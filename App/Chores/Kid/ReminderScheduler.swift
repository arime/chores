import Foundation
import UserNotifications
import ChoresCore

/// Schedules the child's local notifications from `ReminderSchedule`'s plans.
@MainActor
enum ReminderScheduler {

    /// Every request this app owns starts with this, so a reschedule can clear
    /// exactly its own and nothing else.
    private static let identifierPrefix = "chores."

    /// Replaces everything scheduled, which keeps it idempotent.
    static func reschedule(plans: [ReminderPlan], timeZone: TimeZone) async {
        let center = UNUserNotificationCenter.current()

        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized ||
              settings.authorizationStatus == .provisional else { return }

        let existing = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(
            withIdentifiers: existing.map(\.identifier)
                .filter { $0.hasPrefix(identifierPrefix) })

        for plan in plans {
            let content = UNMutableNotificationContent()
            // Plural variations in the catalog handle Finnish's partitive.
            switch plan.slot {
            case .afternoon:
                content.title = String(localized: "Chores today")
                content.body = String(localized: "You have \(plan.remaining) chores today.")
            case .evening:
                content.title = String(localized: "Chores tonight")
                content.body = String(localized: "\(plan.remaining) chores still unticked. Done them? Tick them off.")
            }
            content.sound = .default

            var components = DateComponents()
            components.year = plan.day.year
            components.month = plan.day.month
            components.day = plan.day.day
            components.hour = plan.time.hour
            components.minute = plan.time.minute
            components.timeZone = timeZone

            let request = UNNotificationRequest(
                identifier: "\(identifierPrefix)reminder.\(plan.slot.rawValue).\(ChoresJSON.encodedDay(plan.day))",
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))

            try? await center.add(request)
        }
    }
}
