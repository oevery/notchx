import Foundation
import EventKit
import Combine
import CoreGraphics

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}

// Only value snapshots leave the service; EventKit objects and predicates stay isolated.
protocol CalendarEventServing: Sendable {
    func calendars() async -> [CalendarDisplayOption]
    func events(start: Date, end: Date) async -> [CalendarEventSnapshot]
}

private actor CalendarEventService: CalendarEventServing {
    private lazy var store = EKEventStore()

    func calendars() -> [CalendarDisplayOption] {
        guard !Task.isCancelled else { return [] }
        return store.calendars(for: .event).map(snapshot)
    }

    func events(start: Date, end: Date) -> [CalendarEventSnapshot] {
        guard !Task.isCancelled else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate)
        guard !Task.isCancelled else { return [] }
        return events.compactMap { event in
            guard let calendar = event.calendar else { return nil }
            return CalendarEventSnapshot(
                eventIdentifier: event.eventIdentifier,
                title: event.title,
                startDate: event.startDate,
                endDate: event.endDate,
                isAllDay: event.isAllDay,
                location: event.location,
                notes: event.notes,
                calendar: snapshot(calendar), meetingURL: event.url
            )
        }
    }

    private func snapshot(_ calendar: EKCalendar) -> CalendarDisplayOption {
        let rgb = calendar.cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)
        let components = rgb?.components ?? [0.5, 0.5, 0.5, 1]
        return CalendarDisplayOption(
            id: calendar.calendarIdentifier,
            title: calendar.title,
            sourceID: calendar.source.sourceIdentifier,
            sourceTitle: calendar.source.title,
            colorComponents: components.map { Double($0) },
            type: CalendarKind(rawValue: calendar.type.rawValue) ?? .unknown
        )
    }
}

extension CalendarDisplayOption {
    var color: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: colorComponents.map { CGFloat($0) })!
    }
}

@MainActor
final class CalendarManager: ObservableObject {
    static let shared = CalendarManager()
    var remindersEnabled: () -> Bool = { true }
    var onReminderPresented: (() -> Void)?
    var onReminderRestored: (() -> Void)?
    var onReminderCleared: (() -> Void)?
    var onReminderSnoozed: (() -> Void)?

    @Published private(set) var todayEvents: [CalendarEventSnapshot] = []
    @Published private(set) var nextEvent: CalendarEventSnapshot?
    @Published private(set) var currentEvent: CalendarEventSnapshot?
    @Published private(set) var reminderEvent: CalendarEventSnapshot?
    @Published private(set) var clockNow: Date
    private let currentTime: () -> Date
    private let sleepUntil: @MainActor (Date) async throws -> Void
    private var reminderCandidates: [CalendarEventSnapshot] = []
    private var todayReminder: CalendarEventSnapshot? {
        guard let reminderEvent, todayEvents.contains(reminderEvent) else { return nil }
        return reminderEvent
    }

    var featuredEvent: CalendarEventSnapshot? {
        todayReminder ?? currentEvent ?? nextEvent ?? todayEvents.first(where: \.isAllDay)
    }

    var summaryEvents: [CalendarEventSnapshot] {
        var events = [CalendarEventSnapshot]()
        var seen = Set<CalendarEventSnapshot.ID>()
        let priority = [todayReminder, currentEvent, nextEvent].compactMap { $0 }
        let remaining = todayEvents.filter { !$0.isAllDay && $0.endDate > clockNow }
        for event in priority + remaining + todayEvents.filter(\.isAllDay) where seen.insert(event.id).inserted {
            events.append(event)
            if events.count == 3 { break }
        }
        return events
    }

    var issue: CalendarIssue? {
        switch authorizationStatus {
        case .notDetermined: return .permission
        case .denied: return .denied
        case .restricted: return .restricted
        case .writeOnly: return .writeOnly
        case .fullAccess: break
        @unknown default: return .unknown
        }
        guard hasLoadedCalendars else { return .loadingCalendars }
        guard !calendarSourceGroups.isEmpty else { return .noCalendars }
        if hasCustomCalendarSelection && enabledCalendarIDs.isDisjoint(with: allCalendarIDs) { return .noSelection }
        return nil
    }

    var todayMessage: String? {
        if let issue { return issue.message }
        guard loaded.contains(.today) else { return L10n.text("Fetching events…") }
        guard featuredEvent == nil else { return nil }
        return todayEvents.isEmpty ? L10n.text("No events scheduled today") : L10n.text("Today’s events have ended")
    }

    @Published private(set) var authorizationStatus: EKAuthorizationStatus
    var hasAccess: Bool { authorizationStatus == .fullAccess }
    // Navigation selects a local month and day. Event timestamps remain absolute.
    private let currentCalendar: () -> Calendar
    var calendar: Calendar { currentCalendar() }
    @Published private var selectedDay: DateComponents
    private var followsToday = true
    private var localToday: DateComponents
    var displayedMonthStart: Date { calendar.dateInterval(of: .month, for: selectedDate)?.start ?? selectedDate }
    var selectedDate: Date { calendar.date(from: selectedDay) ?? clockNow }
    var isTodaySelected: Bool { selectedDay == localToday }
    @Published private var selectedEvents: [CalendarEventSnapshot] = []
    var selectedDateEvents: [CalendarEventSnapshot] { isTodaySelected ? todayEvents : selectedEvents }
    var selectionLoaded: Bool { loaded.contains(isTodaySelected ? .today : .selectedDate) }
    @Published private(set) var upcomingWeekEvents: [(date: Date, events: [CalendarEventSnapshot])] = []
    @Published private(set) var calendarSourceGroups: [CalendarSourceGroup] = []
    @Published private(set) var targetEvent: CalendarEventSnapshot.ID?
    // Reloads invalidate action targets without requesting a new scroll position.
    @Published private(set) var selectionRevision = UUID()
    @Published private(set) var navigationRevision = UUID()
    @Published private(set) var hiddenCalendar: CalendarDisplayOption?
    private var selectionBeforeHide: [String]?
    private var interruptedReminder: CalendarEventSnapshot.ID?

    @Published var hideBirthdays: Bool {
        didSet {
            preferences.set(hideBirthdays, forKey: SettingsDefaults.Calendar.hideBirthdays.key)
            refreshEventsAfterPreferenceChange()
        }
    }
    @Published var hideHolidays: Bool {
        didSet {
            preferences.set(hideHolidays, forKey: SettingsDefaults.Calendar.hideHolidays.key)
            refreshEventsAfterPreferenceChange()
        }
    }
    @Published var collapseDuplicates: Bool {
        didSet {
            preferences.set(collapseDuplicates, forKey: SettingsDefaults.Calendar.collapseDuplicates.key)
            refreshEventsAfterPreferenceChange()
        }
    }

    private let service: any CalendarEventServing
    private let preferences: UserDefaults
    private let authorization: () -> EKAuthorizationStatus
    private let injectedScheduler: ModuleRefreshScheduler?
    private var scheduler: ModuleRefreshScheduler { injectedScheduler ?? .shared }
    private let notifications: NotificationCenter
    private var refreshToken: ModuleRefreshToken?
    private var clockRefreshToken: ModuleRefreshToken?
    private var snoozedUntil: [CalendarEventSnapshot.ID: Date] = [:]
    @Published private(set) var isEnabled = false
    private var requestGeneration = UUID()
    private var boundaryTask: Task<Void, Never>?
    private var reminderLedger = CalendarReminderLedger()
    enum Query: Hashable { case calendars, today, selectedDate, upcoming, month }
    private var fetchTasks: [Query: Task<Void, Never>] = [:]
    @Published private var fetchIDs: [Query: UUID] = [:]
    var refreshingSelection: Bool {
        selectionLoaded && fetchIDs[isTodaySelected ? .today : .selectedDate] != nil
    }
    private var isObservingStoreChanges = false
    @Published private(set) var loaded: Set<Query> = []
    @Published private(set) var hasLoadedCalendars = false
    private let enabledCalendarIDsKey = SettingsDefaults.Calendar.enabledCalendarIDsKey
    @Published private(set) var datesWithEvents: Set<Date> = []

    var preEventMinutes: Int {
        get { preferences.integer(forKey: SettingsDefaults.Calendar.preEventMinutes.key).nonZero ?? SettingsDefaults.Calendar.preEventMinutes.value }
        set {
            preferences.set(max(1, min(60, newValue)), forKey: SettingsDefaults.Calendar.preEventMinutes.key)
            refreshReminderSchedule()
        }
    }

    var lookaheadDays: Int {
        get { preferences.integer(forKey: SettingsDefaults.Calendar.lookaheadDays.key).nonZero ?? SettingsDefaults.Calendar.lookaheadDays.value }
        set {
            let days = max(1, min(30, newValue))
            guard lookaheadDays != days else { return }
            preferences.set(days, forKey: SettingsDefaults.Calendar.lookaheadDays.key)
            loaded.remove(.upcoming)
            upcomingWeekEvents = []
            fetchUpcomingWeekEvents()
        }
    }

    init(service: (any CalendarEventServing)? = nil, preferences: UserDefaults = .standard,
         authorization: @escaping () -> EKAuthorizationStatus = { EKEventStore.authorizationStatus(for: .event) },
         scheduler: ModuleRefreshScheduler? = nil, notifications: NotificationCenter = .default,
         currentCalendar: @escaping () -> Calendar = { .current },
         currentTime: @escaping () -> Date = Date.init,
         sleepUntil: (@MainActor (Date) async throws -> Void)? = nil) {
        self.currentCalendar = currentCalendar
        let calendar = currentCalendar()
        self.currentTime = currentTime
        self.sleepUntil = sleepUntil ?? { date in
            try await Task.sleep(for: .seconds(max(0, date.timeIntervalSince(currentTime()))))
        }
        let now = currentTime()
        clockNow = now
        localToday = calendar.dateComponents([.year, .month, .day], from: now)
        selectedDay = calendar.dateComponents([.year, .month, .day], from: now)
        self.service = service ?? CalendarEventService()
        self.preferences = preferences
        self.authorization = authorization
        self.injectedScheduler = scheduler
        self.notifications = notifications
        hideBirthdays = SettingsDefaults.Calendar.hideBirthdays.read(from: preferences)
        hideHolidays = SettingsDefaults.Calendar.hideHolidays.read(from: preferences)
        collapseDuplicates = SettingsDefaults.Calendar.collapseDuplicates.read(from: preferences)
        // Constructing an inactive module (for example from Settings) is inert.
        // Activation owns fetches, subscriptions and host presentation changes.
        authorizationStatus = authorization()
    }

    /// Re-read only display preferences; refresh helpers remain gated on existing access/enablement.
    func reloadRestoredPreferences() {
        discardUndo()
        hideBirthdays = SettingsDefaults.Calendar.hideBirthdays.read(from: preferences)
        hideHolidays = SettingsDefaults.Calendar.hideHolidays.read(from: preferences)
        collapseDuplicates = SettingsDefaults.Calendar.collapseDuplicates.read(from: preferences)
        refreshEventsAfterPreferenceChange()
    }

    // MARK: - Access

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        refreshAccessStatus()
        if enabled {
            notifications.addObserver(self, selector: #selector(dayChanged), name: .NSCalendarDayChanged, object: nil)
            notifications.addObserver(self, selector: #selector(timeZoneChanged), name: .NSSystemTimeZoneDidChange, object: nil)
            updateClock()
        } else {
            notifications.removeObserver(self, name: .NSCalendarDayChanged, object: nil)
            notifications.removeObserver(self, name: .NSSystemTimeZoneDidChange, object: nil)
            selectToday()
            remindersEnabled = { true }
            onReminderPresented = nil
            onReminderRestored = nil
            onReminderCleared = nil
            onReminderSnoozed = nil
        }
    }

    func refreshAccessStatus() {
        reconcileAccess(storeChanged: false)
    }

    private func reconcileAccess(storeChanged: Bool) {
        let status = authorization()
        if authorizationStatus != status { authorizationStatus = status }
        let shouldObserve = isEnabled && hasAccess
        // App activation and permission readback can report the same grant
        // while the catalog or event ranges are still loading.
        guard shouldObserve != isObservingStoreChanges || (storeChanged && shouldObserve) else { return }
        requestGeneration = UUID()
        cancelFetches()
        if shouldObserve {
            invalidateRanges()
            reloadCalendars()
            registerRefresh()
            observeStoreChanges()
        } else {
            clearEvents()
            stopRefresh()
        }
    }

    func requestAccess() {
        Task { [weak self] in
            await PermissionState.shared.request(.calendar)
            self?.refreshAccessStatus()
        }
    }

    // MARK: - Calendar Sources

    var hasCustomCalendarSelection: Bool {
        preferences.object(forKey: enabledCalendarIDsKey) != nil
    }

    var enabledCalendarIDs: Set<String> {
        Set(preferences.stringArray(forKey: enabledCalendarIDsKey) ?? [])
    }

    func isCalendarEnabled(_ calendarID: String) -> Bool {
        guard hasCustomCalendarSelection else { return true }
        return enabledCalendarIDs.contains(calendarID)
    }

    func setCalendar(_ calendarID: String, enabled: Bool) {
        guard hasLoadedCalendars, allCalendarIDs.contains(calendarID) else { return }
        discardUndo()
        var selectedIDs = hasCustomCalendarSelection ? enabledCalendarIDs : Set(allCalendarIDs)
        if enabled {
            selectedIDs.insert(calendarID)
        } else {
            selectedIDs.remove(calendarID)
        }

        preferences.set(allCalendarIDs.filter { selectedIDs.contains($0) }, forKey: enabledCalendarIDsKey)
        refreshEventsAfterPreferenceChange()
    }

    func hideCalendar(for event: CalendarEventSnapshot) {
        guard hasLoadedCalendars, isCalendarEnabled(event.calendar.id), allCalendarIDs.contains(event.calendar.id) else { return }
        let previous = preferences.stringArray(forKey: enabledCalendarIDsKey)
        setCalendar(event.calendar.id, enabled: false)
        selectionBeforeHide = previous
        hiddenCalendar = event.calendar
    }

    func undoHide() {
        guard hiddenCalendar != nil else { return }
        preferences.set(selectionBeforeHide, forKey: enabledCalendarIDsKey)
        discardUndo()
        refreshEventsAfterPreferenceChange()
    }

    func discardUndo() {
        hiddenCalendar = nil
        selectionBeforeHide = nil
    }

    private func reloadCalendars() {
        hasLoadedCalendars = false
        let generation = requestGeneration
        let id = beginFetch(.calendars)
        fetchTasks[.calendars] = Task { [weak self, service] in
            let calendars = await service.calendars()
            guard !Task.isCancelled, let self, self.canPublish(.calendars, id: id, generation: generation) else { return }
            self.finishFetch(.calendars)
            let grouped = Dictionary(grouping: calendars, by: \.sourceID)
            self.calendarSourceGroups = grouped.map { sourceID, calendars in
                let sorted = calendars.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
                return CalendarSourceGroup(id: sourceID, title: sorted.first?.sourceTitle ?? "Calendars", calendars: sorted)
            }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            // Event actions construct a complete calendar selection. Publish events
            // only after that catalog exists, including when initial loading is slow.
            self.hasLoadedCalendars = true
            if self.issue != nil { self.clearReminders() }
            self.fetchTodayEvents()
        }
    }

    private var allCalendarIDs: [String] {
        calendarSourceGroups.flatMap { $0.calendars.map(\.id) }
    }

    // MARK: - Fetching

    func fetchTodayEvents() {
        guard hasAccess, isEnabled else { return }
        let cal = calendar
        let now = currentTime()
        synchronizeDay(now)
        guard let day = cal.dateInterval(of: .day, for: now) else { return }
        // Include the full allowed lead window even when the next meeting starts after midnight.
        fetch(.today, start: day.start, end: day.end.addingTimeInterval(3600)) { [weak self] events in
            guard let self else { return }
            let now = self.currentTime()
            guard now >= day.start, now < day.end else {
                self.fetchTodayEvents()
                return
            }
            let visible = self.visibleEvents(from: events)
            self.todayEvents = visible.filter { $0.startDate < day.end }
            self.reminderCandidates = visible.filter { !$0.isAllDay }
            self.updateClock(now: now)
            if self.remindersEnabled() {
                self.publishReminders(now: now)
            } else {
                self.clearReminders()
            }
            self.scheduleNextBoundary(now: now)
            if self.fetchIDs[.selectedDate] == nil { self.fetchEventsForSelectedDate() }
            if self.fetchIDs[.upcoming] == nil { self.fetchUpcomingWeekEvents() }
        }
        if !loaded.contains(.month) && fetchIDs[.month] == nil { prefetchDatesWithEventsIfNeeded() }
    }

    // MARK: - Meeting boundaries and reminders

    func refreshReminderSchedule() {
        refreshVisibleContent()
        if !remindersEnabled() { clearReminders() }
        guard fetchIDs[.today] == nil else { return }
        if remindersEnabled() {
            fetchTodayEvents()
        } else {
            scheduleNextBoundary(now: clockNow)
        }
    }

    private func scheduleNextBoundary(now: Date) {
        boundaryTask?.cancel()
        guard isEnabled, hasAccess, loaded.contains(.today) else { return }
        let future = reminderCandidates.filter { $0.startDate > now }
        var deadlines = reminderCandidates.map(\.endDate).filter { $0 > now }
        if let next = future.first { deadlines.append(next.startDate) }
        if remindersEnabled() {
            // Coalesce simultaneous alerts into the current slot until it is released.
            deadlines.append(contentsOf: snoozedUntil.values.filter { $0 > now || reminderEvent == nil })
            let lead = Double(preEventMinutes * 60)
            if let next = future.first(where: {
                !reminderLedger.hasDelivered($0) && (reminderEvent == nil || $0.startDate.timeIntervalSince(now) > lead)
            }) {
                deadlines.append(next.startDate.addingTimeInterval(-lead))
            }
        }
        let wake = deadlines.min()
        guard let wake else { return }
        boundaryTask = Task { @MainActor [weak self, sleepUntil] in
            do { try await sleepUntil(wake) } catch { return }
            guard !Task.isCancelled, let self, self.isEnabled else { return }
            // Update visible controls immediately. Only fresh data may fire an alert.
            self.updateClock()
            if self.fetchIDs[.today] == nil { self.fetchTodayEvents() }
        }
    }

    // Called only after the current query has revalidated each occurrence.
    private func publishReminders(now: Date) {
        let future = reminderCandidates.filter { $0.startDate > now }
        let valid = Set(future.map(\.id))
        snoozedUntil = snoozedUntil.filter { valid.contains($0.key) }
        if let existing = reminderEvent?.id ?? interruptedReminder {
            let restoring = interruptedReminder != nil
            interruptedReminder = nil
            reminderEvent = future.first { $0.id == existing }
            if reminderEvent == nil { onReminderCleared?() }
            else if restoring { onReminderRestored?() }
        }

        // One island slot. Prefer an explicit snooze when several alerts become due together.
        let limit = now.addingTimeInterval(Double(preEventMinutes * 60))
        let snooze = future.first { (snoozedUntil[$0.id] ?? .distantFuture) <= now }
        let next = future.first { $0.startDate <= limit && !reminderLedger.hasDelivered($0) }
        guard let due = snooze ?? next else { return }
        if snoozedUntil.removeValue(forKey: due.id) == nil {
            guard reminderLedger.claim(due, now: now) else { return }
        }
        reminderEvent = due
        onReminderPresented?()
    }

    func refreshVisibleContent() {
        refreshAccessStatus()
        updateClock()
    }

    func updateClock(now: Date? = nil) {
        let now = now ?? currentTime()
        if synchronizeDay(now) { fetchTodayEvents() }
        clockNow = now
        if let reminderEvent, reminderEvent.startDate <= now { dismissCurrentReminder() }
        let activity = CalendarActivity(events: todayEvents, now: now)
        currentEvent = activity.current
        nextEvent = activity.next
    }

    func focusReminder() -> Bool {
        guard let event = reminderEvent, allows(event, in: .reminder) else { return false }
        selectDate(event.startDate, event: event)
        return true
    }

    private func dismissCurrentReminder() {
        guard reminderEvent != nil || interruptedReminder != nil else { return }
        interruptedReminder = nil
        reminderEvent = nil
        onReminderCleared?()
    }

    private func clearReminders() {
        snoozedUntil.removeAll()
        dismissCurrentReminder()
    }

    func ignoreReminder() {
        guard let event = reminderEvent, allows(event, in: .reminder) else { return }
        dismissCurrentReminder()
        scheduleNextBoundary(now: currentTime())
    }

    func snoozeReminder() {
        guard let event = reminderEvent, allows(event, in: .reminder) else { return }
        let now = currentTime()
        let deadline = min(now.addingTimeInterval(300), event.startDate.addingTimeInterval(-1))
        guard deadline > now else { ignoreReminder(); return }
        snoozedUntil[event.id] = deadline
        dismissCurrentReminder()
        scheduleNextBoundary(now: now)
        onReminderSnoozed?()
    }

    // MARK: - Refresh

    private func registerRefresh() {
        guard isEnabled, refreshToken == nil else { return }

        refreshToken = scheduler.register(
            id: "calendar.refresh",
            name: "Calendar fallback refresh",
            module: .builtIn(.calendar),
            policy: .interval(600, tolerance: 120),
            enabled: { [weak self] in self?.isEnabled == true && self?.hasAccess == true }
        ) { [weak self] in
            guard let self else { return }
            self.fetchTodayEvents()
            if self.fetchIDs[.month] == nil { self.prefetchDatesWithEventsIfNeeded() }
        }
        clockRefreshToken = scheduler.register(
            id: "calendar.clock", name: "Visible calendar countdown", module: .builtIn(.calendar),
            policy: .visibleOnly(30, tolerance: 2), enabled: { [weak self] in self?.isEnabled == true && self?.hasAccess == true }
        ) { [weak self] in self?.updateClock() }
    }

    private func observeStoreChanges() {
        guard !isObservingStoreChanges else { return }
        isObservingStoreChanges = true

        notifications.addObserver(
            self,
            selector: #selector(eventStoreChanged),
            name: .EKEventStoreChanged,
            object: nil
        )
    }

    private func stopRefresh() {
        scheduler.unregister(refreshToken)
        refreshToken = nil
        scheduler.unregister(clockRefreshToken)
        clockRefreshToken = nil
        notifications.removeObserver(self, name: .EKEventStoreChanged, object: nil)
        isObservingStoreChanges = false
    }

    @objc nonisolated private func dayChanged() {
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled else { return }
            self.updateClock()
        }
    }

    @objc nonisolated private func timeZoneChanged() {
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled else { return }
            // Month navigation also works without EventKit access.
            self.clockNow = self.currentTime()
            self.localToday = self.calendar.dateComponents([.year, .month, .day], from: self.clockNow)
            if self.followsToday && self.selectedDay != self.localToday {
                self.selectedDay = self.localToday
                self.navigationRevision = UUID()
            }
            self.invalidateRanges()
            self.fetchTodayEvents()
        }
    }

    @objc nonisolated private func eventStoreChanged() {
        Task { @MainActor [weak self] in self?.reconcileAccess(storeChanged: true) }
    }

    // MARK: - Helpers

    func showPreviousMonth() {
        changeDisplayedMonth(by: -1)
    }

    func showNextMonth() {
        changeDisplayedMonth(by: 1)
    }

    func selectToday() {
        selectDate(currentTime())
    }

    func selectDate(_ date: Date, event: CalendarEventSnapshot? = nil) {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        followsToday = day == localToday
        targetEvent = event?.id
        selectionRevision = UUID()
        navigationRevision = UUID()
        guard day != selectedDay else { return }
        let newMonth = !calendar.isDate(date, equalTo: selectedDate, toGranularity: .month)
        selectedDay = day
        fetchTasks.removeValue(forKey: .selectedDate)?.cancel()
        fetchIDs.removeValue(forKey: .selectedDate)
        selectedEvents = []
        loaded.remove(.selectedDate)
        fetchEventsForSelectedDate()
        if newMonth {
            loaded.remove(.month)
            datesWithEvents = []
            prefetchDatesWithEventsIfNeeded()
        }
    }

    @discardableResult
    private func synchronizeDay(_ now: Date) -> Bool {
        let day = calendar.dateComponents([.year, .month, .day], from: now)
        guard day != localToday else { return false }
        localToday = day
        clockNow = now
        if followsToday {
            selectedDay = day
            navigationRevision = UUID()
        }
        invalidateRanges()
        return true
    }

    enum EventScope {
        case today, reminder, selected(UUID), upcoming(Date)
    }

    func allows(_ event: CalendarEventSnapshot, in scope: EventScope) -> Bool {
        guard isEnabled, issue == nil, authorization() == .fullAccess else { return false }
        switch scope {
        case .today: return summaryEvents.contains(event)
        case .reminder: return event == reminderEvent && event.startDate > currentTime() && remindersEnabled()
        case .selected(let revision): return revision == selectionRevision && selectedDateEvents.contains(event)
        case .upcoming(let date): return upcomingWeekEvents.contains { $0.date == date && $0.events.contains(event) }
        }
    }

    private func fetchEventsForSelectedDate() {
        guard !isTodaySelected, hasAccess, isEnabled else { return }
        let cal = calendar
        let startOfDay = cal.startOfDay(for: selectedDate)
        let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay)!
        fetch(.selectedDate, start: startOfDay, end: endOfDay) { [weak self] events in
            guard let self else { return }
            self.selectedEvents = self.visibleEvents(from: events)
        }
    }

    func fetchUpcomingWeekEvents() {
        guard hasAccess, isEnabled else { return }
        let cal = calendar
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: currentTime()))!
        let weekEnd = cal.date(byAdding: .day, value: lookaheadDays, to: tomorrow)!
        fetch(.upcoming, start: tomorrow, end: weekEnd) { [weak self] allEvents in
            guard let self else { return }
            let visibleEvents = self.visibleEvents(from: allEvents)
            var eventsByDay: [Date: [CalendarEventSnapshot]] = [:]
            for event in visibleEvents {
                for day in event.occurringDays(from: tomorrow, to: weekEnd, calendar: cal) {
                    eventsByDay[day, default: []].append(event)
                }
            }
            self.upcomingWeekEvents = eventsByDay.keys.sorted().map { (date: $0, events: eventsByDay[$0] ?? []) }
        }
    }

    func hasEvents(on date: Date) -> Bool {
        let startOfDay = calendar.startOfDay(for: date)
        return datesWithEvents.contains(startOfDay)
    }

    func prefetchDatesWithEventsIfNeeded() {
        guard hasAccess, isEnabled else { return }
        let cal = calendar
        // Fetch a 9-week window centered on the displayed month to cover all calendar grid cells.
        let rangeStart = cal.date(byAdding: .day, value: -14, to: displayedMonthStart)!
        let rangeEnd = cal.date(byAdding: .day, value: 49, to: displayedMonthStart)!
        fetch(.month, start: rangeStart, end: rangeEnd) { [weak self] events in
            guard let self else { return }
            self.datesWithEvents = Set(self.visibleEvents(from: events).flatMap {
                $0.occurringDays(from: rangeStart, to: rangeEnd, calendar: cal)
            })
        }
    }

    private func beginFetch(_ query: Query) -> UUID {
        fetchTasks[query]?.cancel()
        let id = UUID()
        fetchIDs[query] = id
        return id
    }

    private func canPublish(_ query: Query, id: UUID, generation: UUID) -> Bool {
        guard isEnabled, hasAccess, requestGeneration == generation, fetchIDs[query] == id else { return false }
        // A system permission change can precede the next activation notification.
        refreshAccessStatus()
        return hasAccess
    }

    private func finishFetch(_ query: Query) {
        fetchTasks.removeValue(forKey: query)
        fetchIDs.removeValue(forKey: query)
    }

    private func fetch(_ query: Query, start: Date, end: Date, apply: @escaping @MainActor ([CalendarEventSnapshot]) -> Void) {
        guard issue == nil else { return }
        let generation = requestGeneration
        let id = beginFetch(query)
        fetchTasks[query] = Task { [weak self, service] in
            let events = await service.events(start: start, end: end)
            guard !Task.isCancelled, let self, self.canPublish(query, id: id, generation: generation) else { return }
            self.finishFetch(query)
            self.loaded.insert(query)
            apply(events)
        }
    }

    private func cancelFetches() {
        fetchTasks.values.forEach { $0.cancel() }
        fetchTasks.removeAll()
        fetchIDs.removeAll()
    }

    private func refreshEventsAfterPreferenceChange() {
        guard hasAccess, isEnabled else { return }
        invalidateRanges()
        fetchTodayEvents()
    }

    private func clearEvents() {
        hasLoadedCalendars = false
        calendarSourceGroups = []
        discardUndo()
        clearReminders()
        invalidateRanges()
    }

    private func invalidateRanges() {
        for query in [Query.today, .selectedDate, .upcoming, .month] {
            fetchTasks.removeValue(forKey: query)?.cancel()
            fetchIDs.removeValue(forKey: query)
        }
        selectionRevision = UUID()
        targetEvent = nil
        if let reminderEvent { interruptedReminder = reminderEvent.id }
        reminderEvent = nil
        if issue == .noSelection || issue == .noCalendars {
            clearReminders()
        } else if let interruptedReminder, !isCalendarEnabled(interruptedReminder.calendar) {
            dismissCurrentReminder()
        }
        snoozedUntil = snoozedUntil.filter { isCalendarEnabled($0.key.calendar) }
        reminderCandidates = []
        loaded.removeAll()
        todayEvents = []
        nextEvent = nil
        currentEvent = nil
        selectedEvents = []
        upcomingWeekEvents = []
        datesWithEvents = []
        boundaryTask?.cancel()
        boundaryTask = nil
    }

    private func visibleEvents(from events: [CalendarEventSnapshot]) -> [CalendarEventSnapshot] {
        CalendarEventFilter(
            enabledCalendarIDs: hasCustomCalendarSelection ? enabledCalendarIDs : nil,
            hideBirthdays: hideBirthdays,
            hideHolidays: hideHolidays,
            collapseDuplicates: collapseDuplicates
        ).visibleEvents(from: events)
    }

    private func changeDisplayedMonth(by offset: Int) {
        if let updated = calendar.date(byAdding: .month, value: offset, to: selectedDate) {
            selectDate(updated)
        }
    }

    deinit {
        let clockToken = clockRefreshToken
        fetchTasks.values.forEach { $0.cancel() }
        let token = refreshToken
        let scheduler = injectedScheduler
        Task { @MainActor in
            (scheduler ?? .shared).unregister(token)
            (scheduler ?? .shared).unregister(clockToken)
        }
        boundaryTask?.cancel()
        notifications.removeObserver(self)
    }
}
