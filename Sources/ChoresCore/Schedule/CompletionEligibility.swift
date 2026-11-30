/// Whether a chore on a day may be ticked off: earlier days of the current
/// week stay open, because children forget to tap.
public enum CompletionEligibility: Equatable, Sendable {
    case allowed
    /// The day has not happened yet.
    case future
    /// A real past day, but outside the current ISO week.
    case outsideCurrentWeek
}
