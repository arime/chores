import SwiftUI
import ChoresCore

extension View {
    /// On returning to the foreground, refreshes the snapshot if stale and moves
    /// the selected day along if the day has turned.
    func refreshingOnForeground(store: FamilyStore, selectedDay: Binding<CalendarDay>) -> some View {
        modifier(ForegroundRefresh(store: store, selectedDay: selectedDay))
    }
}

private struct ForegroundRefresh: ViewModifier {
    let store: FamilyStore
    @Binding var selectedDay: CalendarDay

    @Environment(\.scenePhase) private var scenePhase
    /// Only a change of day moves the selection, so a picked day stays picked.
    @State private var lastKnownDay: CalendarDay

    /// A banner or the app switcher passes through `.inactive` and back within
    /// seconds; a real return is longer than this.
    private static let staleAfter: TimeInterval = 60

    init(store: FamilyStore, selectedDay: Binding<CalendarDay>) {
        self.store = store
        _selectedDay = selectedDay
        _lastKnownDay = State(initialValue: store.today)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                let today = store.today
                if lastKnownDay != today {
                    selectedDay = today
                    lastKnownDay = today
                }
                Task { await store.refreshIfNeeded(staleAfter: Self.staleAfter) }
            }
    }
}
