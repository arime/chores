import SwiftUI
import ChoresCore

enum ParentTab {
    case family
    case manage
}

/// The parent's app: the family's week on one tab, everything editable on the
/// other.
struct ParentRootView: View {
    let environment: AppEnvironment
    let profile: Profile
    /// Signed in with Apple, or joined with a code on an anonymous device.
    let identity: DeviceIdentity
    let onSessionChanged: () async -> Void

    @State private var store: FamilyStore
    @State private var tab: ParentTab = .family
    @State private var selectedDay: CalendarDay
    /// Held here so tapping the tab again pops back to the hub.
    @State private var managePath: [ManageDestination] = []

    init(environment: AppEnvironment, profile: Profile, identity: DeviceIdentity,
         onSessionChanged: @escaping () async -> Void) {
        self.environment = environment
        self.profile = profile
        self.identity = identity
        self.onSessionChanged = onSessionChanged
        let store = FamilyStore(
            backend: environment.backend,
            cache: environment.snapshotCache,
            outbox: environment.outbox,
            familyID: profile.familyID,
            clock: environment.clock)
        _store = State(initialValue: store)
        _selectedDay = State(initialValue: store.today)
    }

    var body: some View {
        TabView(selection: selection) {
            FamilyView(store: store, parent: profile, selectedDay: $selectedDay)
                .background(Theme.bg.ignoresSafeArea())
                .tabItem { Label("Family", systemImage: "checklist") }
                .tag(ParentTab.family)

            ManageView(store: store, environment: environment, parent: profile,
                       identity: identity, path: $managePath,
                       onSessionChanged: onSessionChanged)
                .background(Theme.bg.ignoresSafeArea())
                .tabItem { Label("Manage", systemImage: "slider.horizontal.3") }
                .tag(ParentTab.manage)
        }
        .tint(Theme.accent)
        .minimizingTabBar()
        .refreshingOnForeground(store: store, selectedDay: $selectedDay)
        .task {
            await store.start()
            // The permission alert would block UI tests.
            if !AppEnvironment.isUITesting {
                await Notifications.requestAuthorization()
                UIApplication.shared.registerForRemoteNotifications()
            }
            await environment.pushRegistrar.parentDidAppear(profile)
        }
    }

    /// Runs on every tab tap, including the current tab, so both return to their start.
    private var selection: Binding<ParentTab> {
        Binding {
            tab
        } set: { picked in
            if picked == tab && picked == .manage { managePath.removeAll() }
            tab = picked
            // Coming back to Family always lands on today.
            if picked == .family { selectedDay = store.today }
        }
    }
}

/// The four screens behind the hub.
enum ManageDestination: Hashable {
    case people
    case chores
    case schedule
    case reminder
}

/// The hub: four editing screens, the support pages, then the ways out.
struct ManageView: View {
    let store: FamilyStore
    let environment: AppEnvironment
    let parent: Profile
    let identity: DeviceIdentity
    @Binding var path: [ManageDestination]
    let onSessionChanged: () async -> Void

    @State private var isConfirmingLeave = false
    @State private var isConfirmingDelete = false
    @State private var errorMessage: String?

    /// From the snapshot, so a saved change shows at once.
    private var me: Profile { store.snapshot?.profiles.first { $0.id == parent.id } ?? parent }

    private var reminderMeta: Text {
        if let time = me.eveningReminderAt {
            return Text(time.date(on: store.today, in: store.timeZone), style: .time)
        }
        return Text("Off")
    }

    private var isLastParent: Bool { (store.snapshot?.parents.count ?? 1) <= 1 }
    private var childCount: Int { store.snapshot?.children.count ?? 0 }
    private var activeChoreCount: Int { store.snapshot?.activeChores.count ?? 0 }

    /// Joined with a code; the session is all that ties them to the family.
    private var hasNoAccount: Bool { identity == .anonymous }

    /// What each way out costs.
    private var leaveFooter: String {
        switch (hasNoAccount, isLastParent) {
        case (true, true):
            return String(localized: "You're the only parent, so leaving removes the whole family.")
        case (true, false):
            return String(localized: "Leaving gives up your place. Getting back in needs a new code from the other parent.")
        case (false, true):
            return String(localized: "You're the only parent, so leaving or deleting your account removes the whole family.")
        case (false, false):
            return String(localized: """
                Signing out keeps your place — sign back in with Apple to return. Leaving gives it \
                up, and deleting your account removes your sign-in with it.
                """)
        }
    }

    /// Typed, because a ternary inside `Text` can pick the `String` overload and
    /// skip the string catalog.
    private var leaveWarning: LocalizedStringKey {
        isLastParent
            ? "You're the only parent, so this deletes the family, the children, the chores and all their history. This cannot be undone."
            : "You'll be removed from this family. The other parent can give you a new code if you want back in."
    }

    private var deleteAccountWarning: LocalizedStringKey {
        isLastParent
            ? "You're the only parent, so this deletes your Apple sign-in for Chores along with the family, the children, the chores and all their history. This cannot be undone."
            : "This deletes your Apple sign-in for Chores and removes you from the family. This cannot be undone."
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.blockGap) {
                    ScreenHeader(kicker: Text("Parent"), title: Text("Manage"))

                    hub

                    about

                    account
                }
                .padding(.horizontal, Theme.screenInset)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
            .background(Theme.bg)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ManageDestination.self) { destination in
                Group {
                    switch destination {
                    case .people:
                        PeopleView(store: store, backend: environment.backend, me: parent)
                    case .chores:
                        ChoresView(store: store, backend: environment.backend)
                    case .schedule:
                        ScheduleEditorView(store: store, backend: environment.backend)
                    case .reminder:
                        EveningReminderView(store: store, backend: environment.backend, me: me)
                    }
                }
                // `dismiss()` does not pop from a List row; popping the path does.
                .environment(\.popAction) {
                    if !path.isEmpty { path.removeLast() }
                }
            }
            .confirmationDialog("Leave this family?",
                                isPresented: $isConfirmingLeave, titleVisibility: .visible) {
                Button("Leave", role: .destructive) {
                    Task {
                        await perform {
                            if hasNoAccount {
                                try await environment.backend.deleteAccount()
                            } else {
                                try await environment.backend.leaveFamily()
                            }
                        }
                    }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text(leaveWarning)
            }
            .confirmationDialog("Delete your account?",
                                isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    Task { await perform { try await environment.backend.deleteAccount() } }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text(deleteAccountWarning)
            }
            .alert("Something went wrong", isPresented: .constant(errorMessage != nil)) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var hub: some View {
        VStack(spacing: 0) {
            NavigationLink(value: ManageDestination.people) {
                HubRow(systemImage: "person.2", label: Text("People"),
                       meta: Text("\(childCount) children"))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("manage.people")

            NavigationLink(value: ManageDestination.chores) {
                HubRow(systemImage: "list.bullet", label: Text("Chores"),
                       meta: Text("\(activeChoreCount) active"))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("manage.chores")

            NavigationLink(value: ManageDestination.schedule) {
                HubRow(systemImage: "calendar.badge.clock", label: Text("Schedule"))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("manage.schedule")

            NavigationLink(value: ManageDestination.reminder) {
                HubRow(systemImage: "bell", label: Text("Evening reminder"),
                       meta: reminderMeta)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("manage.reminder")
        }
    }

    // Parent mode only: the child's side has no links out to the web.
    private var about: some View {
        VStack(alignment: .leading, spacing: 0) {
            linkRow(Text("Privacy policy"), to: AppLinks.privacyPolicy)
                .accessibilityIdentifier("manage.privacyPolicy")
            linkRow(Text("Help"), to: AppLinks.support)
                .accessibilityIdentifier("manage.help")
            // Version and build, to quote in a support email.
            Footnote(text: Text(verbatim: AppIdentity.summary))
                .monospacedDigit()
                .padding(.top, 8)
        }
    }

    private func linkRow(_ label: Text, to destination: URL) -> some View {
        Link(destination: destination) {
            HStack(spacing: 14) {
                label
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.neutral600)
            }
            .ruledRow(minHeight: 52, verticalPadding: 4)
            .contentShape(Rectangle())
        }
    }

    // A parent with no account only gets "Leave": signing out would strand them,
    // and it calls delete_account so the anonymous user goes too.
    private var account: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !hasNoAccount {
                accountRow(Text("Sign out"), color: Theme.text) {
                    Task { await perform { try await environment.backend.signOut() } }
                }
                .accessibilityIdentifier("manage.signOut")
            }

            accountRow(Text("Leave this family"), color: Theme.danger) {
                isConfirmingLeave = true
            }
            .accessibilityIdentifier("manage.leave")

            if !hasNoAccount {
                accountRow(Text("Delete account"), color: Theme.danger) {
                    isConfirmingDelete = true
                }
                .accessibilityIdentifier("manage.deleteAccount")
            }

            Footnote(text: Text(leaveFooter))
                .padding(.top, 8)
        }
    }

    private func accountRow(_ label: Text, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label
                .font(.system(size: 17))
                .foregroundStyle(color)
                .ruledRow(minHeight: 52, verticalPadding: 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Ends the session: clears the cache and outbox, which would otherwise leak
    /// into the next family on this device, and has the root re-read it.
    private func perform(_ action: @escaping () async throws -> Void) async {
        do {
            // Push registration first; if it cannot be removed, stop here.
            try await environment.pushRegistrar.sessionWillEnd()
            try await action()
            await environment.snapshotCache.clear()
            await environment.outbox.clear()
            await onSessionChanged()
        } catch {
            errorMessage = String(localized: "Couldn't do that. Check your connection and try again.")
            // Still here, still this parent: put the registration back.
            await environment.pushRegistrar.parentDidAppear(parent)
        }
    }
}
