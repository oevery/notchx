import EventKit
import SwiftUI
import XCTest
@testable import NotchX

private actor GatedCalendarService: CalendarEventServing {
    struct Request {
        let start: Date
        let end: Date
        let completion: CheckedContinuation<[CalendarEventSnapshot], Never>
    }
    var requests: [Int: Request] = [:]
    var count = 0
    var catalogReads = 0
    var cancelledReads = 0
    var holdCatalog = false
    var catalog: CheckedContinuation<[CalendarDisplayOption], Never>?
    let calendarsValue: [CalendarDisplayOption]
    init(_ calendars: [CalendarDisplayOption]) { calendarsValue = calendars }
    func delayCatalog() { holdCatalog = true }
    func catalogIsWaiting() -> Bool { catalog != nil }
    func calendars() async -> [CalendarDisplayOption] {
        catalogReads += 1
        if holdCatalog { return await withCheckedContinuation { catalog = $0 } }
        return calendarsValue
    }
    func completeCatalog() {
        holdCatalog = false
        catalog?.resume(returning: calendarsValue)
        catalog = nil
    }
    func events(start: Date, end: Date) async -> [CalendarEventSnapshot] {
        let result: [CalendarEventSnapshot] = await withCheckedContinuation {
            requests[count] = Request(start: start, end: end, completion: $0)
            count += 1
        }
        if Task.isCancelled { cancelledReads += 1 }
        return result
    }
    func complete(_ index: Int, _ events: [CalendarEventSnapshot]) {
        requests.removeValue(forKey: index)?.completion.resume(returning: events)
    }
    @discardableResult
    func completeAll(_ events: [CalendarEventSnapshot] = []) -> Int {
        completeCatalog()
        let pending = requests.values
        requests.removeAll()
        for request in pending { request.completion.resume(returning: events) }
        return pending.count
    }
    func request(start: Date, end: Date) -> Int? {
        requests.first { $0.value.start == start && $0.value.end == end }?.key
    }
    func containsStart(_ date: Date) -> Bool { requests.values.contains { $0.start == date } }
}

@MainActor
private final class CalendarTestClock {
    var now: Date
    private(set) var deadline: Date?
    private var sleeper: CheckedContinuation<Void, Never>?

    init(_ date: Date) { now = date }

    func sleep(until date: Date) async {
        guard !Task.isCancelled else { return }
        // A replacement task can start after the test has already advanced to its deadline.
        sleeper?.resume()
        sleeper = nil
        deadline = nil
        guard date > now else { return }
        deadline = date
        await withCheckedContinuation { sleeper = $0 }
    }

    func advance(to date: Date) {
        now = date
        if let deadline, deadline <= date {
            self.deadline = nil
            sleeper?.resume()
            sleeper = nil
        }
    }
}

@MainActor
final class CalendarConcurrencyTests: XCTestCase {
    private func calendar(_ id: String = "work", source: String = "Account", kind: CalendarKind = .calDAV) -> CalendarDisplayOption {
        CalendarDisplayOption(id: id, title: id, sourceID: "account", sourceTitle: source,
                              colorComponents: [1, 0, 0, 1], type: kind)
    }
    private func event(_ id: String, title: String = " Meeting ", date: Date = Date(timeIntervalSince1970: 1000),
                       location: String? = "Office", calendar: CalendarDisplayOption? = nil) -> CalendarEventSnapshot {
        CalendarEventSnapshot(eventIdentifier: id, title: title, startDate: date, endDate: date.addingTimeInterval(60),
                              isAllDay: false, location: location, notes: "https://meet.google.com/abc-defg-hij",
                              calendar: calendar ?? self.calendar())
    }
    private func preferences() -> UserDefaults {
        let domain = "app.notchx.tests.calendar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        addTeardownBlock { defaults.removePersistentDomain(forName: domain) }
        return defaults
    }
    private func eventually(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            if ContinuousClock.now >= deadline { throw NSError(domain: "Calendar test timed out", code: 1) }
            await Task.yield()
        }
    }
    private func drainCallbacks() async {
        // Allow resumed service continuations to reach the real manager's stale-result guards.
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    private var noon: Date { Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600) }

    private func todayRequest(_ service: GatedCalendarService, at date: Date) async throws -> Int {
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: date))
        let end = day.end.addingTimeInterval(3600)
        try await eventually { await service.request(start: day.start, end: end) != nil }
        let id = await service.request(start: day.start, end: end)
        return try XCTUnwrap(id)
    }

    private func request(_ service: GatedCalendarService, for day: Date, days: Int = 1) async throws -> Int {
        let start = Calendar.current.startOfDay(for: day)
        let end = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: days, to: start))
        try await eventually { await service.request(start: start, end: end) != nil }
        let id = await service.request(start: start, end: end)
        return try XCTUnwrap(id)
    }

    func testFiltersSelectionDuplicateIdentityAndSnapshotChanges() {
        let a = event("a"), duplicate = event("b", title: "meeting", location: nil)
        let other = event("c", location: "Home")
        let holiday = event("h", calendar: calendar("holiday", source: "Public Holidays"))
        let birthday = event("bday", calendar: calendar("birthday", kind: .birthday))
        let all = CalendarEventFilter(enabledCalendarIDs: nil, hideBirthdays: false, hideHolidays: false, collapseDuplicates: false)
        XCTAssertEqual(all.visibleEvents(from: [a, duplicate]).count, 2)
        let filtered = CalendarEventFilter(enabledCalendarIDs: nil, hideBirthdays: true, hideHolidays: true, collapseDuplicates: true)
        XCTAssertEqual(filtered.visibleEvents(from: [a, duplicate, other, holiday, birthday]), [a, other])
        XCTAssertTrue(CalendarEventFilter(enabledCalendarIDs: [], hideBirthdays: false, hideHolidays: false, collapseDuplicates: false).visibleEvents(from: [a]).isEmpty)
        XCTAssertEqual(CalendarEventFilter(enabledCalendarIDs: ["work"], hideBirthdays: false, hideHolidays: false, collapseDuplicates: false).visibleEvents(from: [a, holiday]), [a])
        XCTAssertNotEqual(a, event("a", location: "Changed"))
    }

    func testRepeatedReadbackPreservesQueriesButStoreChangesAndReauthorizationReload() async throws {
        let service = GatedCalendarService([calendar()])
        let notifications = NotificationCenter()
        var access = EKAuthorizationStatus.fullAccess
        let defaults = preferences()
        let state = AppState(preferenceStore: defaults)
        for module in ModuleType.allCases { state.setModuleEnabled(module, enabled: module == .calendar) }
        let manager = CalendarManager(service: service, preferences: defaults, authorization: { access },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: notifications)
        let registry = NativeModuleRegistry(updateManager: { type, enabled in
            XCTAssertTrue(type == CalendarManager.self)
            manager.setEnabled(enabled)
            return true
        }, bluetoothAllowed: { false }, refreshCalendarAccess: { manager.refreshAccessStatus() })
        addTeardownBlock { @MainActor in registry.shutdown(); await service.completeAll() }
        registry.activateEnabledModules(in: state)
        try await eventually { await service.count == 2 }
        registry.activateEnabledModules(in: state, refreshPermissions: true)
        manager.refreshAccessStatus()
        registry.activateEnabledModules(in: state, refreshPermissions: true)
        await drainCallbacks()
        let catalogs = await service.catalogReads
        let events = await service.count
        XCTAssertEqual(catalogs, 1)
        XCTAssertEqual(events, 2)

        notifications.post(name: .EKEventStoreChanged, object: nil)
        try await eventually { await service.count >= 4 }
        await service.complete(0, [event("stale")])
        await service.complete(1, [event("stale")])
        try await eventually { await service.cancelledReads == 2 }
        XCTAssertTrue(manager.todayEvents.isEmpty && manager.datesWithEvents.isEmpty)
        access = .denied
        manager.refreshAccessStatus()
        XCTAssertFalse(manager.hasAccess)
        let revoked = await service.completeAll([event("revoked")])
        XCTAssertEqual(revoked, 2)
        access = .fullAccess
        manager.refreshAccessStatus()
        manager.refreshAccessStatus()
        try await eventually { await service.count >= 6 }
        let finalCatalogs = await service.catalogReads
        let finalReads = await service.count
        XCTAssertEqual(finalCatalogs, 3)
        XCTAssertEqual(finalReads, 6)
        XCTAssertTrue(manager.todayEvents.isEmpty && manager.datesWithEvents.isEmpty)
    }

    func testTimeZoneChangeReplacesRangesAndRetainsTheCatalog() async throws {
        let service = GatedCalendarService([calendar()])
        let notifications = NotificationCenter()
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let manager = CalendarManager(service: service, preferences: preferences(), authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: notifications,
                                      currentCalendar: { local }, currentTime: { Date(timeIntervalSince1970: 1700000000) })
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        let month = local.dateComponents([.year, .month], from: manager.displayedMonthStart)
        manager.selectDate(manager.displayedMonthStart)
        manager.setEnabled(true)
        try await eventually { await service.count == 2 }
        local.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -8 * 3600))
        notifications.post(name: .NSSystemTimeZoneDidChange, object: nil)
        try await eventually { await service.count == 4 }
        let first = try XCTUnwrap(local.date(from: month))
        XCTAssertEqual(manager.displayedMonthStart, first)
        XCTAssertEqual(manager.selectedDate, first)
        let start = try XCTUnwrap(local.date(byAdding: .day, value: -14, to: first))
        let coversMonth = await service.containsStart(start)
        XCTAssertTrue(coversMonth)
        manager.refreshAccessStatus()
        await service.complete(0, [event("old day")])
        await service.complete(1, [event("old month")])
        try await eventually { await service.cancelledReads == 2 }
        let catalogs = await service.catalogReads
        XCTAssertEqual(catalogs, 1)
        XCTAssertEqual(manager.calendarSourceGroups.count, 1)
        XCTAssertTrue(manager.todayEvents.isEmpty && manager.datesWithEvents.isEmpty)
    }

    func testLatestDateWinsAndDisableAndRevocationRejectPendingQueries() async throws {
        let service = GatedCalendarService([calendar()])
        var access = EKAuthorizationStatus.fullAccess
        let scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
        let manager = CalendarManager(service: service, preferences: preferences(), authorization: { access },
                                      scheduler: scheduler, notifications: NotificationCenter())
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        manager.setEnabled(true)
        try await eventually { await service.count == 2 }
        let dates = (1...4).compactMap { manager.calendar.date(byAdding: .day, value: $0, to: manager.displayedMonthStart) }
            .filter { !manager.calendar.isDateInToday($0) }
        let first = event("first", date: dates[0])
        manager.selectDate(dates[0])
        let a = try await request(service, for: dates[0])
        await service.complete(a, [first])
        try await eventually { manager.selectedDateEvents == [first] }
        let scope = CalendarManager.EventScope.selected(manager.selectionRevision)
        XCTAssertTrue(manager.allows(first, in: scope))
        manager.selectDate(dates[1])
        let b = try await request(service, for: dates[1])
        XCTAssertFalse(manager.selectionLoaded)
        XCTAssertTrue(manager.selectedDateEvents.isEmpty)
        XCTAssertFalse(manager.allows(first, in: scope))
        manager.selectDate(dates[2])
        let c = try await request(service, for: dates[2])
        XCTAssertTrue(manager.selectedDateEvents.isEmpty)
        let latest = event("latest", date: dates[2])
        await service.complete(c, [latest])
        try await eventually { manager.selectedDateEvents == [latest] }
        await service.complete(b, [event("stale", date: dates[1])])
        try await eventually { await service.cancelledReads == 1 }
        XCTAssertTrue(manager.selectionLoaded)
        XCTAssertEqual(manager.selectedDateEvents, [latest])
        XCTAssertTrue(manager.allows(latest, in: .selected(manager.selectionRevision)))
        XCTAssertFalse(manager.allows(latest, in: scope))
        XCTAssertEqual(CalendarEventLinks(latest).meeting?.host, "meet.google.com")
        manager.setEnabled(false)
        let lateDate = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let disabledReplies = await service.completeAll([event("late-after-disable", date: lateDate)])
        XCTAssertEqual(disabledReplies, 2, "Both today and month requests must actually be resumed")
        await drainCallbacks()
        XCTAssertTrue(manager.todayEvents.isEmpty && manager.selectedDateEvents.isEmpty && manager.datesWithEvents.isEmpty)
        XCTAssertEqual(scheduler.jobCountForTesting, 0)
        manager.setEnabled(true)
        try await eventually { await service.count == 7 }
        access = .denied
        manager.refreshAccessStatus()
        let revokedReplies = await service.completeAll([event("late-after-revocation", date: lateDate)])
        XCTAssertEqual(revokedReplies, 2, "Revocation must be tested with outstanding nonempty responses")
        await drainCallbacks()
        XCTAssertFalse(manager.hasAccess)
        XCTAssertTrue(manager.todayEvents.isEmpty && manager.datesWithEvents.isEmpty)
        XCTAssertEqual(scheduler.jobCountForTesting, 0)
    }

    func testDelayedCatalogPreservesSelectionAndReminderOptInDoesNotReplay() async throws {
        let now = noon
        let service = GatedCalendarService([calendar(), calendar("other")])
        await service.delayCatalog()
        let manager = CalendarManager(service: service, preferences: preferences(), authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: NotificationCenter(),
                                      currentTime: { now })
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        var reminders = false, presented = 0
        manager.remindersEnabled = { reminders }
        manager.onReminderPresented = { presented += 1 }
        manager.setEnabled(true)
        try await eventually { await service.catalogIsWaiting() }
        manager.selectDate(Date(timeIntervalSince1970: 300000))
        manager.fetchTodayEvents()
        manager.prefetchDatesWithEventsIfNeeded()
        let earlyCount = await service.count
        XCTAssertEqual(earlyCount, 0)
        XCTAssertTrue(manager.todayEvents.isEmpty && manager.selectedDateEvents.isEmpty)
        await service.completeCatalog()
        try await eventually { await service.count == 2 }
        let a = event("a")
        await service.complete(0, [a])
        await service.complete(1, [a])
        try await eventually { manager.todayEvents == [a] }
        let selected = Calendar.current.startOfDay(for: manager.selectedDate)
        try await eventually { await service.containsStart(selected) }
        manager.hideCalendar(for: a)
        XCTAssertEqual(manager.enabledCalendarIDs, ["other"])
        let soon = event("soon", date: now.addingTimeInterval(60), calendar: calendar("other"))
        let today = try await todayRequest(service, at: now)
        await service.complete(today, [soon, a])
        try await eventually { manager.todayEvents == [soon] }
        manager.refreshReminderSchedule()
        XCTAssertNil(manager.reminderEvent)
        XCTAssertEqual(presented, 0)
        reminders = true
        manager.refreshReminderSchedule()
        let enabled = try await todayRequest(service, at: now)
        await service.complete(enabled, [soon])
        try await eventually { manager.reminderEvent == soon }
        XCTAssertEqual(manager.featuredEvent, soon)
        XCTAssertEqual(presented, 1)
        reminders = false
        manager.refreshReminderSchedule()
        XCTAssertNil(manager.reminderEvent)
        manager.selectToday()
        reminders = true
        manager.refreshReminderSchedule()
        let reenabled = try await todayRequest(service, at: now)
        await service.complete(reenabled, [soon])
        try await eventually { manager.todayEvents == [soon] && !manager.refreshingSelection }
        XCTAssertEqual(presented, 1)
        let later = event("later", date: now.addingTimeInterval(120), calendar: calendar("other"))
        manager.fetchTodayEvents()
        let refresh = try await todayRequest(service, at: now)
        await service.complete(refresh, [later])
        try await eventually { manager.todayEvents == [later] }
        XCTAssertEqual(manager.reminderEvent, later)
        manager.updateClock(now: later.startDate)
        XCTAssertNil(manager.reminderEvent)
        XCTAssertEqual(manager.featuredEvent, later)
    }

    func testAccessSelectionUndoAndConfirmedEmptyRanges() async throws {
        let now = noon
        let service = GatedCalendarService([calendar()])
        var access = EKAuthorizationStatus.denied
        let manager = CalendarManager(service: service, preferences: preferences(), authorization: { access },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: NotificationCenter(),
                                      currentTime: { now })
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        manager.setEnabled(true)
        XCTAssertEqual(manager.issue, .denied)
        access = .fullAccess
        manager.refreshVisibleContent()
        XCTAssertEqual(manager.issue, .loadingCalendars)
        let today = try await todayRequest(service, at: now)
        XCTAssertNil(manager.issue)
        XCTAssertFalse(manager.selectionLoaded)
        await service.complete(today, [])
        try await eventually { manager.selectionLoaded }
        XCTAssertEqual(manager.todayMessage, L10n.text("No events scheduled today"))
        let tomorrow = try XCTUnwrap(manager.calendar.date(byAdding: .day, value: 1, to: now))
        let week = try await request(service, for: tomorrow, days: 7)
        manager.lookaheadDays = 1
        let single = try await request(service, for: tomorrow)
        await service.complete(single, [event("tomorrow", date: tomorrow)])
        try await eventually { manager.upcomingWeekEvents.count == 1 }
        manager.lookaheadDays = 30
        XCTAssertFalse(manager.loaded.contains(.upcoming))
        XCTAssertTrue(manager.upcomingWeekEvents.isEmpty)
        let month = try await request(service, for: tomorrow, days: 30)
        await service.complete(month, [])
        await service.complete(week, [event("obsolete", date: tomorrow)])
        try await eventually { manager.loaded.contains(.upcoming) }
        XCTAssertTrue(manager.upcomingWeekEvents.isEmpty)
        manager.fetchTodayEvents()
        let refresh = try await todayRequest(service, at: now)
        let soon = event("soon", date: now.addingTimeInterval(60))
        await service.complete(refresh, [soon])
        try await eventually { manager.reminderEvent == soon }
        manager.hideCalendar(for: soon)
        XCTAssertEqual(manager.issue, .noSelection)
        XCTAssertNil(manager.reminderEvent)
        XCTAssertFalse(manager.allows(soon, in: .today))
        XCTAssertFalse(manager.hasEvents(on: now))
        manager.undoHide()
        XCTAssertFalse(manager.hasCustomCalendarSelection)
        XCTAssertNil(manager.issue)
        XCTAssertFalse(manager.selectionLoaded)
        let restored = try await todayRequest(service, at: now)
        // Return a nonempty result before activation or a host permission notification.
        access = .denied
        await service.complete(restored, [soon])
        try await eventually { manager.issue == .denied }
        XCTAssertFalse(manager.loaded.contains(.today))
        XCTAssertTrue(manager.calendarSourceGroups.isEmpty)
        XCTAssertNil(manager.featuredEvent)
    }

    func testSummaryAndReminderRevalidateAgainstStoreChanges() async throws {
        let now = noon
        let service = GatedCalendarService([calendar()])
        let notifications = NotificationCenter()
        let defaults = preferences()
        let manager = CalendarManager(service: service, preferences: defaults, authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: notifications,
                                      currentTime: { now })
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        let state = AppState(preferenceStore: defaults)
        for module in ModuleType.allCases {
            state.setModuleEnabled(module, enabled: module == .calendar || module == .notifications)
        }
        state.calendarManager = manager
        let feed = NotificationManager(state: state)
        let bridge = ModulePresentationBridge(state: state)
        feed.setEnabled(true)
        bridge.connectEvents()
        defer {
            bridge.stop()
            feed.setEnabled(false)
        }
        manager.setEnabled(true)
        let today = try await todayRequest(service, at: now)
        let current = event("now", date: now.addingTimeInterval(-20))
        let next = event("soon", date: now.addingTimeInterval(45))
        let allDay = CalendarEventSnapshot(eventIdentifier: "day", title: "Holiday", startDate: now.addingTimeInterval(-600),
                                           endDate: now.addingTimeInterval(600), isAllDay: true, location: nil,
                                           notes: nil, calendar: calendar())
        await service.complete(today, [allDay, current, next])
        try await eventually { manager.reminderEvent == next }
        XCTAssertEqual(manager.summaryEvents, [next, current, allDay])
        XCTAssertEqual(next.countdown(at: now), L10n.text("Soon"))
        let notice = try XCTUnwrap(feed.presented)
        XCTAssertEqual(notice.action, .reminder(next.id))
        manager.snoozeReminder()
        XCTAssertNil(feed.presented)
        XCTAssertEqual(feed.latestNotification?.id, notice.id)
        XCTAssertEqual(manager.summaryEvents, [current, next, allDay])
        notifications.post(name: .EKEventStoreChanged, object: nil)
        try await eventually { await service.catalogReads == 2 }
        XCTAssertFalse(manager.allows(next, in: .reminder))
        let refreshed = try await todayRequest(service, at: now)
        await service.complete(refreshed, [allDay])
        try await eventually { manager.featuredEvent == allDay }
        XCTAssertNil(manager.reminderEvent)
        XCTAssertFalse(manager.allows(next, in: .today))
        feed.activateNotification(notice.id)
        XCTAssertEqual(feed.failureID, notice.id)
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.notifications)))
    }

    func testReminderStaysActionableWhenBrowsingAnotherMonth() async throws {
        let now = noon
        let service = GatedCalendarService([calendar()])
        let defaults = preferences()
        let manager = CalendarManager(service: service, preferences: defaults, authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: NotificationCenter(),
                                      currentTime: { now })
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        manager.setEnabled(true)
        let today = try await todayRequest(service, at: now)
        let soon = event("reminder", title: "Team check-in", date: now.addingTimeInterval(240))
        await service.complete(today, [soon])
        try await eventually { manager.reminderEvent == soon }
        let state = AppState(preferenceStore: defaults)
        let host = NSHostingView(rootView: CalendarExpandedView(manager: manager)
            .environmentObject(state)
            .environment(\.islandContentActive, true)
            .environment(\.islandPresentationState, .fullExpanded)
            .notchXLocalized())
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 600, height: 226))
        defer { window.close() }
        func button(_ label: String) -> AnyObject? {
            NativeUI.elements(in: host).first { $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == label }
        }
        let join = L10n.format("Join %@", soon.displayTitle)
        let forward = L10n.text("Next month")
        let start = manager.displayedMonthStart
        try await NativeUI.waitFor("month controls and reminder", in: host) {
            button(forward) != nil && button(join) != nil
        }
        let next = try XCTUnwrap(button(forward))
        XCTAssertEqual(next.accessibilityPerformPress?(), true)
        try await NativeUI.waitFor("next month with reminder", in: host) {
            manager.displayedMonthStart > start && button(join) != nil && manager.selectedDateEvents.isEmpty
        }
        let day = manager.selectedDate
        let dateLabel = CalendarPresentation.formatted(day, template: "yMMMMdEEEE", timeZone: manager.calendar.timeZone)
        try await NativeUI.waitFor("full date label and snooze", in: host) {
            button(dateLabel) != nil && button(L10n.text("Snooze")) != nil
        }
        let snooze = try XCTUnwrap(button(L10n.text("Snooze")))
        XCTAssertEqual(snooze.accessibilityPerformPress?(), true)
        try await NativeUI.waitFor("reminder removed without changing selected date", in: host) {
            manager.reminderEvent == nil && manager.selectedDate == day && button(join) == nil
        }
    }

    func testSnoozeSurvivesAnEarlierMeetingAndRechecksAtDeadline() async throws {
        let base = noon
        let clock = CalendarTestClock(base)
        let service = GatedCalendarService([calendar()])
        let notifications = NotificationCenter()
        let manager = CalendarManager(service: service, preferences: preferences(), authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: notifications,
                                      currentTime: { clock.now }, sleepUntil: clock.sleep)
        addTeardownBlock { @MainActor in
            manager.setEnabled(false)
            clock.advance(to: .distantFuture)
            await service.completeAll()
        }
        var presented: [CalendarEventSnapshot.ID] = []
        manager.onReminderPresented = { if let event = manager.reminderEvent { presented.append(event.id) } }
        let a = event("A", date: base.addingTimeInterval(600))
        let b = event("B", date: base.addingTimeInterval(180))
        manager.setEnabled(true)
        let first = try await todayRequest(service, at: base)
        await service.complete(first, [a])
        try await eventually { manager.reminderEvent == a }
        manager.snoozeReminder()
        let due = base.addingTimeInterval(300)
        try await eventually { clock.deadline == due }
        notifications.post(name: .EKEventStoreChanged, object: nil)
        let sync = try await todayRequest(service, at: base)
        await service.complete(sync, [a, b])
        try await eventually { manager.reminderEvent == b && clock.deadline == b.startDate }
        manager.ignoreReminder()
        clock.advance(to: b.startDate)
        let start = try await todayRequest(service, at: clock.now)
        await service.complete(start, [a, b])
        try await eventually { manager.currentEvent == b && clock.deadline == b.endDate }
        clock.advance(to: b.endDate)
        let end = try await todayRequest(service, at: clock.now)
        XCTAssertNil(manager.currentEvent)
        await service.complete(end, [a, b])
        try await eventually { clock.deadline == due }
        clock.advance(to: due)
        let wake = try await todayRequest(service, at: clock.now)
        XCTAssertEqual(presented, [a.id, b.id])
        await service.complete(wake, [a, b])
        try await eventually { manager.reminderEvent == a }
        XCTAssertEqual(presented, [a.id, b.id, a.id])

        manager.snoozeReminder()
        let final = a.startDate.addingTimeInterval(-1)
        try await eventually { clock.deadline == final }
        clock.advance(to: final)
        let cancelled = try await todayRequest(service, at: clock.now)
        manager.preEventMinutes = 5
        XCTAssertNil(manager.reminderEvent)
        XCTAssertEqual(presented, [a.id, b.id, a.id])
        await service.complete(cancelled, [])
        try await eventually { manager.todayEvents.isEmpty }
        XCTAssertNil(manager.reminderEvent)
        XCTAssertEqual(presented, [a.id, b.id, a.id])
    }

    func testMidnightReminderHasItsOwnDateAndPendingTarget() async throws {
        let midnight = Calendar.current.startOfDay(for: noon)
        let clock = CalendarTestClock(midnight.addingTimeInterval(-900))
        let service = GatedCalendarService([calendar()])
        let notifications = NotificationCenter()
        let defaults = preferences()
        let manager = CalendarManager(service: service, preferences: defaults, authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: notifications,
                                      currentTime: { clock.now }, sleepUntil: clock.sleep)
        let state = AppState(preferenceStore: defaults)
        state.currentState = .fullExpanded
        state.selectFullExpandedTab(.module(.builtIn(.weather)))
        state.calendarManager = manager
        manager.onReminderRestored = { [weak state] in state?.calendarReminderRestored() }
        manager.onReminderPresented = { [weak state] in state?.presentEvent(.calendarReminder) }
        manager.onReminderCleared = { [weak state] in state?.clearPendingEvents(for: .calendar) }
        addTeardownBlock { @MainActor in
            manager.setEnabled(false)
            state.endCompactControlInteraction()
            clock.advance(to: .distantFuture)
            await service.completeAll()
        }
        manager.setEnabled(true)
        let previous = event("previous", date: midnight.addingTimeInterval(-300))
        let tomorrow = event("midnight", date: midnight)
        let first = try await todayRequest(service, at: clock.now)
        await service.complete(first, [previous, tomorrow])
        try await eventually { manager.reminderEvent == previous }
        manager.ignoreReminder()
        let trigger = midnight.addingTimeInterval(-600)
        try await eventually { clock.deadline == trigger }
        clock.advance(to: trigger)
        let wake = try await todayRequest(service, at: clock.now)
        await service.complete(wake, [previous, tomorrow])
        try await eventually { manager.reminderEvent == tomorrow }
        XCTAssertEqual(manager.todayEvents, [previous])
        XCTAssertEqual(manager.featuredEvent, previous)
        XCTAssertEqual(state.pendingIslandEvents, [.calendarReminder])
        notifications.post(name: .EKEventStoreChanged, object: nil)
        let refresh = try await todayRequest(service, at: clock.now)
        state.viewPendingEvent(.calendarReminder)
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.weather)))
        XCTAssertEqual(state.pendingIslandEvents, [.calendarReminder])
        state.selectFullExpandedTab(.module(.builtIn(.calendar)))
        XCTAssertEqual(state.pendingIslandEvents, [.calendarReminder])
        state.presentFullExpandedModule(.calendar)
        XCTAssertEqual(state.pendingIslandEvents, [.calendarReminder])
        state.selectFullExpandedTab(.module(.builtIn(.weather)))
        await service.complete(refresh, [previous, tomorrow])
        try await eventually { manager.reminderEvent == tomorrow }
        XCTAssertEqual(state.pendingIslandEvents, [.calendarReminder])
        state.viewPendingEvent(.calendarReminder)
        XCTAssertEqual(manager.selectedDate, midnight)
        XCTAssertEqual(manager.targetEvent, tomorrow.id)
        XCTAssertTrue(state.pendingIslandEvents.isEmpty)
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.calendar)))
    }

    func testFailedSystemSettingsHandoffStaysOnCalendarAndAllowsRetry() async throws {
        let state = AppState(preferenceStore: preferences())
        state.currentState = .fullExpanded
        state.selectFullExpandedTab(.module(.builtIn(.calendar)))
        var attempts = 0
        let view = CalendarAccessView(issue: .denied, openSystemSettings: {
            attempts += 1
            return false
        })
        let host = NSHostingView(rootView: view.environmentObject(state).notchXLocalized())
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 360, height: 180))
        defer { window.close() }
        for key in ["Open System Settings", "Retry"] {
            func button() -> AnyObject? {
                NativeUI.elements(in: host).first {
                    $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == L10n.text(key)
                }
            }
            try await NativeUI.waitFor(key, in: host) { button() != nil }
            let action = try XCTUnwrap(button())
            XCTAssertEqual(action.accessibilityPerformPress?(), true)
            XCTAssertEqual(state.currentState, .fullExpanded)
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.calendar)))
        }
        XCTAssertEqual(attempts, 2)
    }

    func testDeniedCalendarTracksLocalDayAndOffersSettingsRetryWithoutReadingEvents() async throws {
        let service = GatedCalendarService([calendar()])
        let notifications = NotificationCenter()
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let clock = CalendarTestClock(Date(timeIntervalSince1970: 1700000000))
        let defaults = preferences()
        let manager = CalendarManager(service: service, preferences: defaults, authorization: { .denied },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: notifications,
                                      currentCalendar: { local }, currentTime: { clock.now })
        manager.setEnabled(true)
        defer { manager.setEnabled(false) }
        clock.advance(to: clock.now.addingTimeInterval(86400))
        notifications.post(name: .NSCalendarDayChanged, object: nil)
        try await eventually { manager.selectedDate == local.startOfDay(for: clock.now) }
        local.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        notifications.post(name: .NSSystemTimeZoneDidChange, object: nil)
        try await eventually { manager.selectedDate == local.startOfDay(for: clock.now) }
        let catalogReads = await service.catalogReads
        XCTAssertEqual(catalogReads, 0)

        var attempts = 0
        let view = VStack {
            CalendarSettingsDetail(navigation: SettingsNavigation(), calendarManager: manager, openSystemSettings: {
                attempts += 1
                return false
            })
        }.environmentObject(AppState(preferenceStore: defaults)).notchXLocalized()
        let host = NSHostingView(rootView: view)
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 700, height: 600))
        defer { window.close() }
        for key in ["Open Settings", "Retry"] {
            func button() -> AnyObject? {
                NativeUI.elements(in: host).first {
                    $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == L10n.text(key)
                }
            }
            try await NativeUI.waitFor(key, in: host) { button() != nil }
            let action = try XCTUnwrap(button())
            XCTAssertEqual(action.accessibilityPerformPress?(), true)
        }
        XCTAssertEqual(attempts, 2)
    }

    func testManageSourcesOpensTheFilterGroupEvenOnTheCurrentPane() async throws {
        let service = GatedCalendarService([calendar("Team Calendar")])
        let defaults = preferences()
        let manager = CalendarManager(service: service, preferences: defaults, authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: NotificationCenter())
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        manager.setEnabled(true)
        try await eventually { manager.hasLoadedCalendars }
        let navigation = SettingsNavigation()
        navigation.selectedPane = .module(.calendar)
        let view = VStack { CalendarSettingsDetail(navigation: navigation, calendarManager: manager) }
            .environmentObject(AppState(preferenceStore: defaults)).notchXLocalized()
        let host = NSHostingView(rootView: view)
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 700, height: 900))
        defer { window.close() }
        _ = try await NativeUI.waitForElement(in: host, id: "settings-disclosure-Calendars and filtering")
        XCTAssertNil(NativeUI.find(in: host, id: "settings-label-Team Calendar"))
        navigation.showCalendar(sources: true)
        _ = try await NativeUI.waitForElement(in: host, id: "settings-label-Team Calendar")
        navigation.selectedPane = .general
        XCTAssertNil(navigation.calendarSourcesRequest)
    }

    func testShortMonthSelectionKeepsThePressedDayVisibleAfterLoading() async throws {
        let service = GatedCalendarService([calendar()])
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 5, day: 10, hour: 12)))
        let last = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 5, day: 31)))
        let manager = CalendarManager(service: service, preferences: preferences(), authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: NotificationCenter(),
                                      currentCalendar: { cal }, currentTime: { now })
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        manager.setEnabled(true)
        let first = try await todayRequest(service, at: now)
        await service.complete(first, [])
        try await eventually { manager.selectionLoaded }
        let host = NSHostingView(rootView: CalendarExpandedView(manager: manager)
            .environmentObject(AppState(preferenceStore: preferences()))
            .environment(\.islandPresentationState, .fullExpanded).notchXLocalized())
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 600, height: 64))
        defer { window.close() }
        let label = CalendarPresentation.formatted(last, template: "yMMMMdEEEE", timeZone: cal.timeZone)
        func lastButton() -> AnyObject? {
            NativeUI.elements(in: host).first { $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == label }
        }
        let scroll = try XCTUnwrap(NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        func visible() -> Bool {
            let viewport = window.convertToScreen(scroll.convert(scroll.contentView.frame, to: nil))
            guard let frame = lastButton()?.accessibilityFrame?() else { return false }
            return !frame.isEmpty && viewport.contains(frame)
        }
        try await NativeUI.waitFor("sixth week", in: host) {
            document.scroll(NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentView.bounds.height)))
            return visible()
        }
        let button = try XCTUnwrap(lastButton())
        XCTAssertEqual(button.accessibilityPerformPress?(), true)
        let selected = try await request(service, for: last)
        await service.complete(selected, [event("last", date: last)])
        try await eventually { manager.selectionLoaded && manager.selectedDate == last }
        host.layoutSubtreeIfNeeded()
        await NativeUI.drainMainQueue()
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(visible())
    }

    func testMonthScrollFollowsRepeatedSelectionButNotStoreRefresh() async throws {
        let service = GatedCalendarService([calendar()])
        let notifications = NotificationCenter()
        let cal = Calendar(identifier: .gregorian)
        let first = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 5, day: 1)))
        let manager = CalendarManager(service: service, preferences: preferences(), authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: notifications,
                                      currentCalendar: { cal }, currentTime: { first })
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        manager.setEnabled(true)
        let initial = try await todayRequest(service, at: first)
        await service.complete(initial, [])
        try await eventually { manager.selectionLoaded }
        let host = NSHostingView(rootView: CalendarExpandedView(manager: manager)
            .environmentObject(AppState(preferenceStore: preferences()))
            .environment(\.islandPresentationState, .fullExpanded).notchXLocalized())
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 600, height: 110))
        defer { window.close() }
        func monthScroll() -> NSScrollView? {
            NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }.first {
                ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 32
            }
        }
        try await NativeUI.waitFor("independently scrolling month", in: host) { monthScroll() != nil }
        // Finish the initial selection scroll before manually browsing the month.
        await NativeUI.drainMainQueue()
        host.layoutSubtreeIfNeeded()
        let grid = try XCTUnwrap(monthScroll())
        let document = try XCTUnwrap(grid.documentView)
        document.scroll(NSPoint(x: 0, y: document.bounds.height - grid.contentView.bounds.height))
        try await NativeUI.waitFor("month scrolled past day one", in: host) { grid.contentView.bounds.minY > 32 }
        notifications.post(name: .EKEventStoreChanged, object: nil)
        let reload = try await todayRequest(service, at: first)
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(grid.contentView.bounds.minY, 32)
        await service.complete(reload, [])
        try await eventually { manager.selectionLoaded }
        host.layoutSubtreeIfNeeded()
        await NativeUI.drainMainQueue()
        XCTAssertTrue(grid === monthScroll())
        XCTAssertGreaterThan(grid.contentView.bounds.minY, 32)
        manager.selectDate(first)
        try await NativeUI.waitFor("same day explicitly selected again", in: host) {
            grid.contentView.bounds.minY < 1
        }
    }

    func testRebuiltAgendaReturnsToCurrentMeetingAfterStoreRefresh() async throws {
        let service = GatedCalendarService([calendar()])
        let notifications = NotificationCenter()
        let cal = Calendar(identifier: .gregorian)
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 5, day: 1, hour: 12)))
        let events = (0...8).map { index in
            event("meeting-\(index)", title: "Meeting \(index)", date: now.addingTimeInterval(Double(index - 8) * 600))
        }
        let manager = CalendarManager(service: service, preferences: preferences(), authorization: { .fullAccess },
                                      scheduler: ModuleRefreshScheduler(isolatedForTesting: true), notifications: notifications,
                                      currentCalendar: { cal }, currentTime: { now })
        addTeardownBlock { @MainActor in manager.setEnabled(false); await service.completeAll() }
        manager.setEnabled(true)
        let initial = try await todayRequest(service, at: now)
        await service.complete(initial, events)
        try await eventually { manager.selectionLoaded }
        XCTAssertEqual(manager.currentEvent, events.last)
        let host = NSHostingView(rootView: CalendarExpandedView(manager: manager)
            .environmentObject(AppState(preferenceStore: preferences()))
            .environment(\.islandPresentationState, .fullExpanded).notchXLocalized())
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 600, height: 160))
        defer { window.close() }
        // Only the agenda is tall enough to scroll an entire viewport. The current meeting is last.
        func agenda() -> NSScrollView? {
            NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }.first {
                ($0.documentView?.bounds.height ?? 0) > 2 * $0.contentView.bounds.height
            }
        }
        func currentMeetingVisible() -> Bool {
            guard let scroll = agenda(), let document = scroll.documentView else { return false }
            return scroll.documentVisibleRect.maxY >= document.bounds.maxY - 1
        }
        try await NativeUI.waitFor("current meeting on first load", in: host) { currentMeetingVisible() }
        await service.delayCatalog()
        notifications.post(name: .EKEventStoreChanged, object: nil)
        try await eventually { await service.catalogIsWaiting() }
        try await NativeUI.waitFor("agenda removed during catalog reload", in: host) { agenda() == nil }
        await service.completeCatalog()
        let reload = try await todayRequest(service, at: now)
        await service.complete(reload, events)
        try await eventually { manager.selectionLoaded }
        try await NativeUI.waitFor("current meeting after agenda rebuild", in: host) { currentMeetingVisible() }
    }

    func testMonthNavigationClampsAndSynchronizesTheSelectedDay() throws {
        let now = Date(timeIntervalSince1970: 1700000000)
        let manager = CalendarManager(preferences: preferences(), authorization: { .denied },
                                      currentCalendar: { Calendar(identifier: .gregorian) }, currentTime: { now })
        let cal = manager.calendar
        let january = try XCTUnwrap(cal.date(from: DateComponents(year: 2028, month: 1, day: 31)))
        manager.selectDate(january)
        manager.showNextMonth()
        XCTAssertEqual(cal.component(.day, from: manager.selectedDate), 29)
        XCTAssertEqual(cal.component(.month, from: manager.displayedMonthStart), 2)
        manager.showPreviousMonth()
        XCTAssertEqual(cal.component(.day, from: manager.selectedDate), 29)
        let tomorrow = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: now))
        let manual = manager.selectedDate
        manager.updateClock(now: tomorrow)
        XCTAssertEqual(manager.selectedDate, manual)
        manager.updateClock()
        manager.selectToday()
        XCTAssertTrue(manager.isTodaySelected)
        manager.updateClock(now: tomorrow)
        XCTAssertEqual(manager.selectedDate, cal.startOfDay(for: tomorrow))
    }

    func testConferenceLinksTakePriorityOverOrdinaryWebsites() throws {
        let page = try XCTUnwrap(URL(string: "https://example.org/agenda"))
        for address in ["https://us02web.zoom.us/j/123456?pwd=ab", "https://meet.google.com/abc-defg-hij",
                        "https://teams.microsoft.com/l/meetup-join/abc%3Adef/0?context=test",
                        "https://meeting.tencent.com/dm/abc123", "https://vc.feishu.cn/j/123456"] {
            let meeting = CalendarEventSnapshot(eventIdentifier: "test", title: "Test", startDate: Date(), endDate: Date(),
                                                isAllDay: false, location: "https://example.org/docs", notes: "Join: " + address,
                                                calendar: calendar(), meetingURL: page)
            let links = CalendarEventLinks(meeting)
            XCTAssertEqual(links.meeting?.absoluteString, address)
            XCTAssertEqual(links.webpage, page)
        }
        for address in ["https://zoom.us/j/not-a-meeting/help", "https://zoom.us/j/wrong",
                        "https://teams.microsoft.com/l/meetup-join/help/0",
                        "https://teams.microsoft.com/l/meetup-join/", "https://teams.microsoft.com/meet/help",
                        "https://vc.feishu.cn/j/help", "https://meeting.tencent.com/dm/abc123/help"] {
            let invalid = try XCTUnwrap(URL(string: address))
            let mixed = CalendarEventSnapshot(eventIdentifier: "mixed", title: "Meeting", startDate: noon, endDate: noon,
                                              isAllDay: false, location: nil, notes: "https://meet.google.com/abc-defg-hij",
                                              calendar: calendar(), meetingURL: invalid)
            XCTAssertEqual(CalendarEventLinks(mixed).meeting?.host, "meet.google.com", address)
            XCTAssertEqual(CalendarEventLinks(mixed).webpage, invalid)
        }
        let ordinary = CalendarEventSnapshot(eventIdentifier: "web", title: "Web", startDate: Date(), endDate: Date(),
                                             isAllDay: false, location: "https://zoom.us.example.org/j/123",
                                             notes: "https://meet.google.com/help", calendar: calendar(), meetingURL: page)
        XCTAssertNil(CalendarEventLinks(ordinary).meeting)
        XCTAssertEqual(CalendarEventLinks(ordinary).webpage, page)
    }
}
