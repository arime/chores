import Foundation

extension InMemoryChoresBackend {
    /// Early enough that every fetched week falls inside seeded entries.
    static let seedValidFrom = CalendarDay(year: 2020, month: 1, day: 1)

    /// A family whose child is claimed by this device, since reaching kid mode
    /// for real takes two devices. Returns the child.
    @discardableResult
    public func seedClaimedChild(familyName: String = "Koti",
                                 childName: String,
                                 choreNames: [String],
                                 onISOWeekdays weekdays: [Int]) -> Profile {
        let userID = UUID()
        sessionUserID = userID

        let family = Family(id: UUID(), name: familyName)
        let parent = Profile(id: UUID(), familyID: family.id, displayName: "Parent",
                             role: .parent,
                             eveningReminderAt: TimeOfDay(hour: 21, minute: 0))
        let child = Profile(id: UUID(), familyID: family.id, authUserID: userID,
                            displayName: childName, role: .child,
                            afternoonReminderAt: TimeOfDay(hour: 15, minute: 0),
                            eveningReminderAt: TimeOfDay(hour: 20, minute: 0))
        let chores = choreNames.map { Chore(id: UUID(), familyID: family.id, name: $0) }

        withStore { store in
            store.families[family.id] = family
            store.profiles[parent.id] = parent
            store.profiles[child.id] = child
            for chore in chores { store.chores[chore.id] = chore }
            for weekday in weekdays {
                for chore in chores {
                    let entry = ScheduleEntry(id: UUID(), familyID: family.id,
                                              profileID: child.id, choreID: chore.id,
                                              weekday: weekday, validFrom: Self.seedValidFrom)
                    store.template[entry.id] = entry
                }
            }
        }
        return child
    }

    /// A lived-in family for the App Store screenshots: three chores per child
    /// per day, earlier days done, today finished, halfway and not started for
    /// the first three children, and a spread across last week for the wrap-up.
    /// `claimingChildAt` claims that child, or the parent when nil, and the
    /// claimed profile is returned.
    @discardableResult
    public func seedDemoFamily(familyName: String,
                               parentName: String,
                               childNames: [String],
                               childColors: [String],
                               choreNames: [String],
                               now: Date,
                               claimingChildAt claimedChildIndex: Int?) -> Profile {
        precondition(!childNames.isEmpty && !choreNames.isEmpty,
                     "a demo family needs at least one child and one chore")

        let userID = UUID()
        sessionUserID = userID
        sessionIsAnonymous = claimedChildIndex != nil

        let family = Family(id: UUID(), name: familyName)
        // The family's day, as `FamilyStore.today` reads it.
        let today = CalendarDay(now, in: family.timeZone)
        let parent = Profile(id: UUID(), familyID: family.id,
                             authUserID: claimedChildIndex == nil ? userID : nil,
                             displayName: parentName, role: .parent,
                             eveningReminderAt: TimeOfDay(hour: 21, minute: 0))
        let children = childNames.enumerated().map { index, name in
            Profile(id: UUID(), familyID: family.id,
                    authUserID: index == claimedChildIndex ? userID : nil,
                    displayName: name, role: .child,
                    color: childColors.isEmpty
                        ? "#4C8BF5"
                        : childColors[index % childColors.count],
                    sortOrder: index,
                    afternoonReminderAt: TimeOfDay(hour: 15, minute: 0),
                    eveningReminderAt: TimeOfDay(hour: 20, minute: 0))
        }
        let chores = choreNames.map { Chore(id: UUID(), familyID: family.id, name: $0) }

        /// Three chores per child, walking `chores` so children rarely share a list.
        func assignment(for childIndex: Int) -> [Chore] {
            (0..<min(3, chores.count)).map { chores[(childIndex * 3 + $0) % chores.count] }
        }

        let monday = today.adding(days: -(today.isoWeekday - 1))

        withStore { store in
            store.families[family.id] = family
            store.profiles[parent.id] = parent
            for child in children { store.profiles[child.id] = child }
            for chore in chores { store.chores[chore.id] = chore }

            for (childIndex, child) in children.enumerated() {
                let assigned = assignment(for: childIndex)
                for weekday in 1...7 {
                    for chore in assigned {
                        let entry = ScheduleEntry(id: UUID(), familyID: family.id,
                                                  profileID: child.id, choreID: chore.id,
                                                  weekday: weekday, validFrom: Self.seedValidFrom)
                        store.template[entry.id] = entry
                    }
                }

                for dayOffset in 0..<today.isoWeekday {
                    let day = monday.adding(days: dayOffset)
                    let isToday = day == today
                    let doneCount: Int
                    switch (isToday, childIndex) {
                    case (false, _): doneCount = assigned.count
                    case (true, 0): doneCount = assigned.count
                    case (true, 1): doneCount = 1
                    case (true, _): doneCount = 0
                    }

                    for chore in assigned.prefix(doneCount) {
                        store.completions.append(Completion(
                            id: UUID(), familyID: family.id, profileID: child.id,
                            choreID: chore.id, dueOn: day,
                            completedAt: day.date(in: family.timeZone),
                            completedBy: child.id))
                    }
                }

                // Last week: 21, 19 and 11 of 21 done.
                for dayOffset in 0..<7 {
                    let day = monday.adding(days: dayOffset - 7)
                    let doneCount: Int
                    switch childIndex {
                    case 0: doneCount = assigned.count
                    case 1: doneCount = (dayOffset == 2 || dayOffset == 5) ? assigned.count - 1 : assigned.count
                    default: doneCount = dayOffset.isMultiple(of: 2) ? 2 : 1
                    }
                    for chore in assigned.prefix(doneCount) {
                        store.completions.append(Completion(
                            id: UUID(), familyID: family.id, profileID: child.id,
                            choreID: chore.id, dueOn: day,
                            completedAt: day.date(in: family.timeZone),
                            completedBy: child.id))
                    }
                }
            }
        }

        return claimedChildIndex.map { children[$0] } ?? parent
    }

    /// An anonymous session with no profile, the state `LostSessionView` is
    /// for. Synchronous, unlike `signInAnonymously()`, for `AppEnvironment`.
    public func seedLostSession() {
        sessionUserID = UUID()
        sessionIsAnonymous = true
    }
}
