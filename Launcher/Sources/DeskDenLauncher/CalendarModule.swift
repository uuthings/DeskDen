import AppKit
import Combine
import Foundation
import LauncherCore
@preconcurrency import EventKit
@preconcurrency import UserNotifications

@MainActor final class EventKitCalendarProvider:CalendarSystemProviding {
    private let store=EKEventStore()
    private var deletedTemplate:(id:String,reminder:EKReminder)?
    func access(reminders:Bool) -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for:reminders ? .reminder:.event) {
        case .fullAccess:return .granted
        case .notDetermined:return .notDetermined
        case .restricted:return .restricted
        default:return .denied
        }
    }
    func requestAccess(reminders:Bool) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            let completion:@Sendable (Bool,Error?) -> Void = { allowed,error in
                if let error { continuation.resume(throwing:error) } else { continuation.resume(returning:allowed) }
            }
            if reminders { store.requestFullAccessToReminders(completion:completion) }
            else { store.requestFullAccessToEvents(completion:completion) }
        }
    }
    func events(in interval:DateInterval) throws -> [CalendarEventItem] {
        try events(in: interval, calendar: .current)
    }
    func events(in interval: DateInterval, calendar: Calendar) throws -> [CalendarEventItem] {
        guard access(reminders:false) == .granted else { throw ReminderError.unavailable("尚未允许读取系统日历。") }
        var local = calendar
        local.timeZone = .current
        // Fetch both the absolute range (timed events) and its equivalent civil
        // days in EventKit's zone (floating events), then filter in the display zone.
        let localStart = CalendarEventItem.dayStart(interval.start, from: calendar, to: local)
        let endDay = CalendarEventItem.dayStart(interval.end, from: calendar, to: local)
        let endsAtMidnight = interval.end == calendar.startOfDay(for: interval.end)
        let localEnd = endsAtMidnight ? endDay : (local.dateInterval(of: .day, for: endDay)?.end ?? interval.end)
        let predicate = store.predicateForEvents(withStart: min(interval.start, localStart),
                                                  end: max(interval.end, localEnd), calendars: nil)
        return store.events(matching: predicate).map { value($0, local: local, display: calendar) }
            .filter { $0.start < interval.end && max($0.end, $0.start.addingTimeInterval(1)) > interval.start }
            .sorted { $0.start < $1.start }
    }
    private func value(_ event: EKEvent, local: Calendar, display: Calendar) -> CalendarEventItem {
        CalendarEventItem(id:"\(event.calendarItemIdentifier):\(event.startDate.timeIntervalSince1970)",title:event.title ?? "未命名日程",notes:event.notes ?? "",start:event.startDate,end:event.endDate,isAllDay:event.isAllDay,calendarName:event.calendar.title,location:event.location ?? "",calendarID:event.calendar.calendarIdentifier)
            .projected(from: local, to: display)
    }
    func writableEventCalendars() -> [CalendarSourceDescriptor] {
        guard access(reminders: false) == .granted else { return [] }
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).filter(\.allowsContentModifications).sorted { lhs, rhs in
            if (lhs.calendarIdentifier == defaultID) != (rhs.calendarIdentifier == defaultID) {
                return lhs.calendarIdentifier == defaultID
            }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }.map { CalendarSourceDescriptor(id: $0.calendarIdentifier, title: $0.title, account: $0.source.title) }
    }
    func createEvent(_ item: CalendarEventItem, in calendar: Calendar) throws -> CalendarEventItem {
        guard access(reminders: false) == .granted else {
            throw ReminderError.unavailable("日历权限已关闭，请重新接入系统日历。")
        }
        guard let id = item.calendarID, let destination = store.calendar(withIdentifier: id),
              destination.allowedEntityTypes.contains(.event), destination.allowsContentModifications else {
            throw ReminderError.unavailable("所选日历不可写入，请重新选择。")
        }
        var local = calendar
        local.timeZone = .current
        let dates = item.projected(from: calendar, to: local)
        let event = EKEvent(eventStore: store)
        event.calendar = destination
        event.title = item.title
        event.notes = item.notes.isEmpty ? nil : item.notes
        event.isAllDay = item.isAllDay
        event.timeZone = item.isAllDay ? nil : calendar.timeZone
        event.startDate = dates.start
        event.endDate = dates.end
        try store.save(event, span: .thisEvent, commit: true)
        return value(event, local: local, display: calendar)
    }
    func calendarSources() -> [CalendarSourceDescriptor] {
        guard access(reminders:false) == .granted else {return []}
        return store.calendars(for:.event).map {CalendarSourceDescriptor(id:$0.calendarIdentifier,title:$0.title,account:$0.source.title)}
            .sorted {$0.title.localizedStandardCompare($1.title) == .orderedAscending}
    }
    func reminders() async throws -> [ReminderItem] {
        guard access(reminders:true) == .granted else { throw ReminderError.unavailable("尚未允许读取系统提醒事项。") }
        let predicate=store.predicateForReminders(in:nil)
        return try await withCheckedThrowingContinuation { continuation in
            store.fetchReminders(matching:predicate) { reminders in
                guard let reminders else { continuation.resume(throwing:ReminderError.unavailable("系统提醒事项读取失败，请重试。")); return }
                continuation.resume(returning:reminders.map(Self.value))
            }
        }
    }
    nonisolated private static func value(_ reminder:EKReminder) -> ReminderItem {
        let due=reminder.dueDateComponents.flatMap { c -> ReminderDue? in
            guard let year=c.year,let month=c.month,let day=c.day else { return nil }
            return ReminderDue(year:year,month:month,day:day,hour:c.hour,minute:c.hour == nil ? nil:(c.minute ?? 0),timeZoneIdentifier:c.timeZone?.identifier ?? TimeZone.current.identifier)
        }
        return ReminderItem(id:reminder.calendarItemIdentifier,origin:.system,calendarID:reminder.calendar.calendarIdentifier,calendarName:reminder.calendar.title,title:reminder.title ?? "未命名提醒",notes:reminder.notes ?? "",due:due,isCompleted:reminder.isCompleted,completedAt:reminder.completionDate,createdAt:reminder.creationDate ?? Date(),updatedAt:reminder.lastModifiedDate ?? Date(),isWritable:reminder.calendar.allowsContentModifications)
    }
    func writableReminderCalendars() -> [ReminderCalendar] {
        guard access(reminders:true) == .granted else { return [] }
        let defaultID=store.defaultCalendarForNewReminders()?.calendarIdentifier
        return store.calendars(for:.reminder).filter(\.allowsContentModifications).sorted { lhs,rhs in
            if lhs.calendarIdentifier == defaultID { return true }; if rhs.calendarIdentifier == defaultID { return false }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }.map { ReminderCalendar(id:$0.calendarIdentifier,title:$0.title) }
    }
    func saveReminder(_ item:ReminderItem,creating:Bool) throws -> ReminderItem {
        guard access(reminders:true) == .granted else { throw ReminderError.unavailable("提醒事项访问已关闭，请重新接入。") }
        let reminder:EKReminder
        let restoring=creating && deletedTemplate?.id == item.id
        if creating {
            reminder=restoring ? deletedTemplate!.reminder:EKReminder(eventStore:store)
            let destination:EKCalendar?
            if let identifier=item.calendarID { destination=store.calendar(withIdentifier:identifier) }
            else { destination=store.defaultCalendarForNewReminders() }
            guard let calendar=destination, calendar.allowedEntityTypes.contains(.reminder),calendar.allowsContentModifications else {
                throw ReminderError.unavailable("没有可写入的提醒列表。请先在系统提醒事项中创建一个列表。")
            }
            reminder.calendar=calendar
        } else {
            guard let current=store.calendarItem(withIdentifier:item.id) as? EKReminder else { throw ReminderError.unavailable("这条系统提醒已被删除或移动，请刷新后重试。") }
            guard current.calendar.allowsContentModifications else { throw ReminderError.unavailable("这个系统提醒列表为只读。") }
            reminder=current
        }
        reminder.title=item.title; reminder.notes=item.notes.isEmpty ? nil:item.notes
        let dueChanged=(creating && !restoring) || Self.value(reminder).due != item.due
        if dueChanged {
            reminder.dueDateComponents=item.due?.components
            if item.due == nil { reminder.startDateComponents=nil }
        }
        reminder.isCompleted=item.isCompleted; reminder.completionDate=item.isCompleted ? (item.completedAt ?? Date()):nil
        // Existing location/custom alarms survive ordinary title edits and completion changes.
        // For a newly supplied due time, Reminders itself owns the alarm, not DeskDen's notification queue.
        if dueChanged {
            let locationAlarms=(reminder.alarms ?? []).filter { $0.structuredLocation != nil }
            reminder.alarms=locationAlarms
            if let due=item.due,due.hasTime,let date=due.date { reminder.addAlarm(EKAlarm(absoluteDate:date)) }
        }
        try store.save(reminder,commit:true)
        if restoring { deletedTemplate=nil }
        return Self.value(reminder)
    }
    func deleteReminder(_ item:ReminderItem) throws {
        guard access(reminders:true) == .granted else { throw ReminderError.unavailable("提醒事项访问已关闭，无法删除。") }
        guard let reminder=store.calendarItem(withIdentifier:item.id) as? EKReminder else { throw ReminderError.unavailable("这条系统提醒已不存在，请刷新列表。") }
        guard reminder.calendar.allowsContentModifications else { throw ReminderError.unavailable("这个系统提醒列表为只读。") }
        let copy=EKReminder(eventStore:store)
        copy.calendar=reminder.calendar; copy.title=reminder.title; copy.notes=reminder.notes
        copy.startDateComponents=reminder.startDateComponents; copy.dueDateComponents=reminder.dueDateComponents
        copy.isCompleted=reminder.isCompleted; copy.completionDate=reminder.completionDate
        copy.priority=reminder.priority; copy.url=reminder.url; copy.alarms=reminder.alarms; copy.recurrenceRules=reminder.recurrenceRules
        try store.remove(reminder,commit:true)
        deletedTemplate=(item.id,copy)
    }
}

@MainActor final class LocalReminderNotificationProvider:NSObject,ReminderNotificationProviding {
    private let center=UNUserNotificationCenter.current()
    override init() {super.init();DeskDenNotificationDelegate.shared.install()}
    func access() async -> CalendarAccess {
        let settings=await center.notificationSettings()
        switch settings.authorizationStatus { case .authorized,.provisional:return .granted; case .notDetermined:return .notDetermined; default:return .denied }
    }
    func requestAccess() async throws -> Bool { try await center.requestAuthorization(options:[.alert,.sound]) }
    func replacePending(_ notifications:[ReminderNotification]) async throws {
        let pending=await center.pendingNotificationRequests()
        let wanted=Set(notifications.map(\.id))
        let obsolete=pending.filter { $0.identifier.hasPrefix(ReminderNotificationPlan.prefix) && !wanted.contains($0.identifier) }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers:obsolete)
        for notification in notifications {
            let content=UNMutableNotificationContent(); content.title=notification.title; content.body=notification.notes
            content.sound = .default; content.threadIdentifier="deskden-reminders"; content.userInfo=["deskdenRoute":"calendar","reminderID":String(notification.id.dropFirst(ReminderNotificationPlan.prefix.count))]
            let trigger=UNCalendarNotificationTrigger(dateMatching:notification.due.components,repeats:false)
            try await center.add(UNNotificationRequest(identifier:notification.id,content:content,trigger:trigger))
        }
    }
}

struct CalendarReminderDraft:Identifiable,Equatable {
    var id:UUID = UUID()
    var item:ReminderItem
    var creating:Bool
    var deadlineMode:ReminderDeadlineMode
    var deadlineDaysText="10"
    var countingRule=ReminderCountingRule()
    /// Keep the original civil start day even when the editor remains open overnight.
    var deadlineAnchor:Date
    var hasDate:Bool {
        get {deadlineMode != .none}
        set {if !newValue {deadlineMode = .none} else if deadlineMode == .none {deadlineMode = .date}}
    }
    var hasTime:Bool
    var date:Date
    var time:Date
    var calendar:Calendar
    init(item:ReminderItem,creating:Bool,defaultDate:Date,calendar:Calendar = .current,now:Date = Date()) {
        var editingCalendar=calendar
        if let due=item.due,let zone=TimeZone(identifier:due.timeZoneIdentifier) {editingCalendar.timeZone=zone}
        self.calendar=editingCalendar
        self.item=item; self.creating=creating; deadlineMode=item.due == nil ? .none:.date; hasTime=item.due?.hasTime ?? false
        deadlineAnchor=now
        date=item.due?.date ?? defaultDate; time=item.due?.date ?? now
    }
    func resolvedDeadline() throws -> Date? {
        switch deadlineMode {
        case .none:return nil
        case .date:return date
        case .days:return try ReminderDeadlineCalculator.resolve(daysText:deadlineDaysText,anchor:deadlineAnchor,rule:countingRule,calendar:calendar)
        }
    }
    func value() throws -> ReminderItem {
        var item=item
        if let date=try resolvedDeadline() {
            var due=ReminderDue(date:date,includesTime:false,calendar:calendar)
            if hasTime { due.hour=calendar.component(.hour,from:time); due.minute=calendar.component(.minute,from:time) }
            item.due=due
        } else { item.due=nil }
        item.updatedAt=Date(); return try item.validated()
    }
}

enum CalendarPresentationMode:String,CaseIterable,Identifiable {case month,week,agenda;var id:String {rawValue};var title:String {switch self {case .month:"月";case .week:"周";case .agenda:"日程"}}}
enum CalendarPermissionTarget:String,CaseIterable,Identifiable {
    case calendar,reminders
    var id:String {rawValue}
    var isReminders:Bool {self == .reminders}
    var title:String {isReminders ? "提醒事项":"日历"}
    var privacyPane:String {isReminders ? "Privacy_Reminders":"Privacy_Calendars"}
}

private struct CalendarDisplayPreferences:Codable {
    var hiddenSources:Set<String> = []
    var holidaysEnabled=true
    init(hiddenSources:Set<String> = [],holidaysEnabled:Bool=true) {self.hiddenSources=hiddenSources;self.holidaysEnabled=holidaysEnabled}
    private enum CodingKeys:String,CodingKey {case hiddenSources,holidaysEnabled}
    init(from decoder:Decoder) throws {
        let values=try decoder.container(keyedBy:CodingKeys.self)
        hiddenSources=try values.decodeIfPresent(Set<String>.self,forKey:.hiddenSources) ?? []
        holidaysEnabled=try values.decodeIfPresent(Bool.self,forKey:.holidaysEnabled) ?? true
    }
}

@MainActor final class CalendarModel:ObservableObject {
    @Published private(set) var localReminders:[ReminderItem] = []
    @Published private(set) var systemReminders:[ReminderItem] = []
    @Published private(set) var events:[CalendarEventItem] = []
    @Published private(set) var todayEvents:[CalendarEventItem] = []
    @Published private(set) var overviewEventValues:[CalendarEventItem] = []
    @Published private(set) var overviewLoadedInterval:DateInterval?
    @Published private(set) var overviewReadError:String?
    @Published private(set) var remindersReadError:String?
    @Published private(set) var calendarSources:[CalendarSourceDescriptor] = []
    @Published private(set) var hiddenSources:Set<String> = []
    @Published private(set) var holidaysEnabled=true
    @Published var presentationMode:CalendarPresentationMode = .month
    @Published var showReminderList=false
    @Published var reminderListSource="all"
    @Published var editorCloseRequest=0
    @Published var displayTimeZone:TimeZone = .current {
        didSet {
            guard oldValue != displayTimeZone else {return}
            overviewLoadedInterval=nil
            var previous=displayCalendar;previous.timeZone=oldValue
            let day=previous.dateComponents([.year,.month,.day],from:selectedDay)
            let month=previous.dateComponents([.year,.month,.day],from:displayedMonth)
            selectedDay=displayCalendar.date(from:day) ?? selectedDay
            displayedMonth=displayCalendar.date(from:month) ?? displayedMonth
            Task {await refresh()}
        }
    }
    @Published private(set) var preferences=ReminderPreferences()
    @Published private(set) var calendarAccess:CalendarAccess = .notDetermined
    @Published private(set) var remindersAccess:CalendarAccess = .notDetermined
    @Published private(set) var notificationAccess:CalendarAccess = .notDetermined
    @Published private(set) var writableCalendars:[ReminderCalendar] = []
    @Published private(set) var writableEventCalendars: [CalendarSourceDescriptor] = []
    @Published var selectedDay=Date()
    @Published var displayedMonth=Date()
    @Published var filter:ReminderFilter = .day
    @Published var search=""
    @Published var editor:CalendarReminderDraft?
    @Published var selectedEvent:CalendarEventItem?
    @Published var selectedReminder:ReminderItem?
    @Published var showSources=false
    @Published var sourcesReturnToPrivacy=false
    @Published var showNotifications=false
    @Published var errorMessage:String? {
        didSet {permissionSettingsTargets=[]}
    }
    @Published private(set) var permissionSettingsTargets:[CalendarPermissionTarget]=[]
    @Published private(set) var connectingSource:CalendarPermissionTarget?
    @Published private(set) var storageError:String?
    @Published private(set) var isLoading=false
    @Published private(set) var isWorking=false
    @Published private(set) var undoMessage:String?
    @Published private(set) var notificationMessage:String?
    private enum Undo { case changed(ReminderItem),deleted(ReminderItem) }
    private var undo:Undo?
    private let store:ReminderStore
    private let displayPreferencesURL:URL
    private var displayPreferencesError:String?
    private let system:any CalendarSystemProviding
    private let notifier:any ReminderNotificationProviding
    private let openSettingsURL:(URL)->Bool
    private var service:ReminderService?
    private var refreshVersion=0
    private struct MiniReadKey:Equatable {
        let timeZone:String
        let start:Date
        let calendarConnected:Bool
        let remindersConnected:Bool
    }
    private struct MiniReadResult:Sendable {
        var events:[CalendarEventItem]?
        var reminders:[ReminderItem]?
        var eventError:String?
        var reminderError:String?
        var notificationAccess:CalendarAccess = .notDetermined
    }
    private struct MiniReadFlight {
        let id:UUID
        let key:MiniReadKey
        let version:Int
        let task:Task<MiniReadResult,Never>
    }
    private var miniReadFlight:MiniReadFlight?
    private var observer:NSObjectProtocol?
    private var activationObserver:NSObjectProtocol?
    private var dayObserver:NSObjectProtocol?
    private var notificationTask:Task<Void,Never>?
    private(set) var ownNotificationsSuspendedForQuit=false
    private var notificationsNeedRefresh=false

    convenience init(dataDirectory:URL) { self.init(dataDirectory:dataDirectory,system:EventKitCalendarProvider(),notifier:LocalReminderNotificationProvider()) }
    init(dataDirectory:URL,system:any CalendarSystemProviding,notifier:any ReminderNotificationProviding,
         openSettingsURL:@escaping (URL)->Bool = {NSWorkspace.shared.open($0)}) {
        store=ReminderStore(directory:dataDirectory); self.system=system; self.notifier=notifier
        self.openSettingsURL=openSettingsURL
        displayPreferencesURL=dataDirectory.appendingPathComponent("calendar-display.json")
        if FileManager.default.fileExists(atPath:displayPreferencesURL.path) {
            do {
                let bytes=try Data(contentsOf:displayPreferencesURL)
                guard bytes.count <= 1_000_000 else {throw ReminderError.invalid("日历来源显示偏好过大。")}
                let saved=try JSONDecoder().decode(CalendarDisplayPreferences.self,from:bytes)
                guard saved.hiddenSources.count <= 5_000,saved.hiddenSources.allSatisfy({!$0.isEmpty && $0.count <= 1024}) else {throw ReminderError.invalid("日历来源显示偏好无效。")}
                hiddenSources=saved.hiddenSources;holidaysEnabled=saved.holidaysEnabled
            } catch {displayPreferencesError="日历显示偏好读取失败，原文件已保留。";errorMessage=displayPreferencesError}
        }
        do { service=try ReminderService(store:store,system:system); syncLocal() }
        catch { storageError="本机提醒读取失败，原文件已保留。\n\(error.localizedDescription)" }
        calendarAccess=system.access(reminders:false); remindersAccess=system.access(reminders:true)
        observer=NotificationCenter.default.addObserver(forName:.EKEventStoreChanged,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refresh() }
        }
        activationObserver=NotificationCenter.default.addObserver(forName:NSApplication.didBecomeActiveNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refresh() }
        }
        dayObserver=NotificationCenter.default.addObserver(forName:.NSCalendarDayChanged,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refresh() }
        }
        Task { [weak self] in await self?.refresh() }
    }
    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        if let dayObserver { NotificationCenter.default.removeObserver(dayObserver) }
        notificationTask?.cancel()
    }
    var displayCalendar:Calendar {var calendar=Calendar(identifier:.gregorian);calendar.timeZone=displayTimeZone;calendar.firstWeekday=2;return calendar}
    var reminders:[ReminderItem] { localReminders+systemReminders }
    var upcomingReminders:[ReminderItem] { ReminderQueries.upcoming(reminders) }
    var visibleCalendarEvents:[CalendarEventItem] {events.filter {isSourceVisible($0.calendarID ?? $0.calendarName)}}
    var overviewEvents:[CalendarEventItem] {overviewEventValues.filter {isSourceVisible($0.calendarID ?? $0.calendarName)}}
    var todayItems:[CalendarAgendaEntry] {ReminderQueries.entries(reminders:reminders,events:todayEvents.filter {isSourceVisible($0.calendarID ?? $0.calendarName)},filter:.day,day:Date(),calendar:displayCalendar)}
    var visibleEntries:[CalendarAgendaEntry] {ReminderQueries.entries(reminders:reminders,events:visibleCalendarEvents,filter:filter,day:selectedDay,search:search,calendar:displayCalendar)}
    var selectedEntries:[CalendarAgendaEntry] {ReminderQueries.entries(reminders:reminders,events:visibleCalendarEvents,filter:.day,day:selectedDay,calendar:displayCalendar)}
    var monthEntries:[CalendarAgendaEntry] {
        guard let interval=displayCalendar.dateInterval(of:.month,for:displayedMonth) else {return []}
        return ReminderQueries.entries(reminders:reminders,events:visibleCalendarEvents,filter:.all,day:selectedDay,calendar:displayCalendar).filter {
            if case .event(let event)=$0 {return event.start < interval.end && event.end > interval.start}
            return ReminderQueries.displayDate(for:$0,calendar:displayCalendar).map(interval.contains) ?? false
        }
    }
    var allReminderEntries:[CalendarAgendaEntry] {
        let items=reminders.filter {reminderListSource == "all" || (reminderListSource == "local" && $0.origin == .local) || (reminderListSource == "system" && $0.origin == .system)}
        return ReminderQueries.entries(reminders:items,events:[],filter:filter == .day ? .all:filter,day:selectedDay,search:search,calendar:displayCalendar)
    }
    var monthDays:[Date] {ReminderQueries.monthDays(containing:displayedMonth,calendar:displayCalendar)}
    var weekDays:[Date] {ReminderQueries.weekDays(containing:selectedDay,calendar:displayCalendar)}
    var eventInterval:DateInterval {
        let days=monthDays;let start=days.first ?? displayCalendar.startOfDay(for:displayedMonth)
        return DateInterval(start:start,end:displayCalendar.date(byAdding:.day,value:1,to:days.last ?? start)!)
    }
    var overviewInterval:DateInterval {
        let start=displayCalendar.startOfDay(for:Date())
        return DateInterval(start:start,end:displayCalendar.date(byAdding:.day,value:7,to:start)!)
    }
    var monthCount:Int {monthEntries.count}
    func isSourceVisible(_ id:String)->Bool {!hiddenSources.contains(id)}
    func setSourceVisible(_ id:String,_ visible:Bool) {
        var next=hiddenSources;if visible {next.remove(id)} else {next.insert(id)}
        if saveDisplayPreferences(hidden:next,holidays:holidaysEnabled) {hiddenSources=next}
    }
    func setHolidaysEnabled(_ enabled:Bool) {
        if saveDisplayPreferences(hidden:hiddenSources,holidays:enabled) {holidaysEnabled=enabled}
    }
    private func saveDisplayPreferences(hidden:Set<String>,holidays:Bool) -> Bool {
        guard displayPreferencesError == nil else {errorMessage=displayPreferencesError;return false}
        do {
            let data=try JSONEncoder().encode(CalendarDisplayPreferences(hiddenSources:hidden,holidaysEnabled:holidays))
            try FileManager.default.createDirectory(at:displayPreferencesURL.deletingLastPathComponent(),withIntermediateDirectories:true)
            try ProtectedAtomicFile.write(data,to:displayPreferencesURL)
            return true
        } catch {errorMessage="无法保存日历显示偏好：\(error.localizedDescription)";return false}
    }
    var connectedSourceCount:Int { (preferences.calendarConnected && calendarAccess == .granted ? 1:0)+(preferences.remindersConnected && remindersAccess == .granted ? 1:0) }
    var systemCalendarAvailable: Bool { preferences.calendarConnected && calendarAccess == .granted }
    var systemRemindersAvailable:Bool {preferences.remindersConnected && remindersAccess == .granted}
    var shouldPresentOperationError:Bool {errorMessage != nil && editor == nil && !showNotifications && !isWorking}
    var needsSystemConnection:Bool {!(preferences.calendarConnected && calendarAccess == .granted && systemRemindersAvailable)}
    var canRecoverBackup:Bool { (try? store.decode(Data(contentsOf:store.backupURL))) != nil }
    func count(on day:Date) -> Int { ReminderQueries.entries(reminders:reminders,events:visibleCalendarEvents,filter:.day,day:day,calendar:displayCalendar).count }
    func openNewReminder() {
        openNewReminder(on: filter == .undated ? nil : selectedDay)
    }
    func openNewReminder(on day: Date?) {
        guard storageError == nil else { errorMessage=storageError; return }
        errorMessage=nil
        let due = day.map { ReminderDue(date: $0, includesTime: false, calendar: displayCalendar) }
        // New content follows the connected system list. Existing local reminders
        // retain their identity and are never copied to EventKit implicitly.
        let destination=systemRemindersAvailable ? writableCalendars.first:nil
        let item=ReminderItem(origin:destination == nil ? .local:.system,calendarID:destination?.id,calendarName:destination?.title,title:"",due:due)
        editor=CalendarReminderDraft(item:item,creating:true,defaultDate:day ?? Date(),calendar:displayCalendar)
    }
    func makeEventDraft(for initial: CalendarReminderDraft) -> CalendarEventDraft {
        CalendarEventDraft(id: initial.id, title: initial.item.title, notes: initial.item.notes,
                           day: initial.date, calendar: initial.calendar, calendarID: writableEventCalendars.first?.id,
                           now: initial.deadlineAnchor)
    }
    func saveEventDraft(_ draft: CalendarEventDraft) async -> Bool {
        guard !isWorking, let active = editor, active.creating, active.id == draft.id else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let item = try draft.event()
            guard preferences.calendarConnected, refreshSourceAccess(reminders: false) == .granted else {
                writableEventCalendars = []
                throw ReminderError.unavailable("尚未接入可用的系统日历，请先允许访问。")
            }
            writableEventCalendars = system.writableEventCalendars()
            guard writableEventCalendars.contains(where: { $0.id == item.calendarID }) else {
                throw ReminderError.unavailable("所选日历已不可写入，请重新选择。")
            }
            let saved = try system.createEvent(item, in: draft.calendar)
            invalidateReadsAfterWriting(.system)
            let projected = saved.projected(from: draft.calendar, to: displayCalendar)
            selectedDay = projected.start
            displayedMonth = projected.start
            filter = .day
            errorMessage = nil
            editor = nil
            undo = nil
            undoMessage = nil
            // A source can be writable even when the user has hidden it. Show
            // the saved record without changing that display preference.
            if !isSourceVisible(saved.calendarID ?? saved.calendarName) { selectedEvent = projected }
            await refresh()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
    func openReminder(_ reminder:ReminderItem) { errorMessage=nil; editor=CalendarReminderDraft(item:reminder,creating:false,defaultDate:selectedDay,calendar:displayCalendar) }
    func cancelEditor() {
        guard !isWorking else { return }
        errorMessage=nil
        editor=nil
    }
    func openSources(fromSettingsPrivacy:Bool=false) {sourcesReturnToPrivacy=fromSettingsPrivacy;showSources=true}
    func selectDay(_ date:Date) { selectedDay=date; filter = .day; if !displayCalendar.isDate(date,equalTo:displayedMonth,toGranularity:.month) { displayedMonth=date; Task { await refresh() } } }
    func changeMonth(_ delta:Int) { if let date=displayCalendar.date(byAdding:.month,value:delta,to:displayedMonth) {displayedMonth=date;selectedDay=displayCalendar.dateInterval(of:.month,for:date)?.start ?? date;filter = .day;Task {await refresh()}} }
    func goToToday() { displayedMonth=Date(); selectedDay=Date(); filter = .day; Task { await refresh() } }
    private func syncLocal() { if let snapshot=service?.snapshot { localReminders=snapshot.reminders; preferences=snapshot.preferences } }
    private func requireService() throws -> ReminderService { guard let service else { throw ReminderError.unavailable(storageError ?? "本机提醒数据不可用。") }; return service }
    func refresh() async {
        guard !Task.isCancelled else {return}
        refreshVersion += 1; let version=refreshVersion; isLoading=true
        // Only the current read owns the loading state. An obsolete or cancelled
        // continuation cannot clear a newer read's indicator.
        defer {if version == refreshVersion {isLoading=false}}
        calendarAccess=system.access(reminders:false); remindersAccess=system.access(reminders:true)
        if preferences.calendarConnected && calendarAccess == .granted {
            do { events=try system.events(in:eventInterval, calendar:displayCalendar) } catch { errorMessage="系统日历读取失败：\(error.localizedDescription)" }
            // Overview and desktop cards must keep today's events even while the
            // calendar page browses a different month. Query a separate bounded day.
            if let today=displayCalendar.dateInterval(of:.day,for:Date()) {
                do { todayEvents=try system.events(in:today, calendar:displayCalendar) } catch { errorMessage="今日系统日历读取失败：\(error.localizedDescription)" }
            }
            let interval=overviewInterval
            do {overviewEventValues=try system.events(in:interval, calendar:displayCalendar);overviewLoadedInterval=interval;overviewReadError=nil}
            catch {overviewLoadedInterval=nil;overviewReadError="日程读取失败";errorMessage="首页七天日历读取失败：\(error.localizedDescription)"}
            calendarSources=system.calendarSources()
            writableEventCalendars = system.writableEventCalendars()
            let known=Set(calendarSources.map(\.id))
            let inferred=Dictionary(grouping:events+todayEvents+overviewEventValues,by:{$0.calendarID ?? $0.calendarName})
            calendarSources += inferred.filter {!known.contains($0.key)}.map {CalendarSourceDescriptor(id:$0.key,title:$0.value.first?.calendarName ?? "系统日历")}.sorted {$0.title < $1.title}
        } else {events=[];todayEvents=[];overviewEventValues=[];overviewLoadedInterval=nil;calendarSources=[];writableEventCalendars=[];overviewReadError=nil}
        if preferences.remindersConnected && remindersAccess == .granted {
            do {
                let loaded=try await system.reminders()
                guard !Task.isCancelled,version == refreshVersion else { return }
                if preferences.remindersConnected && system.access(reminders:true) == .granted { systemReminders=loaded; writableCalendars=system.writableReminderCalendars();remindersReadError=nil }
            } catch { if !Task.isCancelled,version == refreshVersion { remindersReadError="系统提醒读取失败";errorMessage="系统提醒事项读取失败：\(error.localizedDescription)" } }
        } else { systemReminders=[]; writableCalendars=[];remindersReadError=nil }
        guard !Task.isCancelled,version == refreshVersion else {return}
        let access=await notifier.access()
        guard !Task.isCancelled,version == refreshVersion else { return }
        notificationAccess=access; scheduleNotifications()
    }
    /// Mini reads only the existing seven-day overview and reminders. Hovering
    /// never loads the month currently being browsed or changes the selected day.
    func refreshMiniAgenda(timeZone:TimeZone) async {
        var miniCalendar=Calendar(identifier:.gregorian);miniCalendar.timeZone=timeZone
        while !Task.isCancelled {
            let key=MiniReadKey(timeZone:timeZone.identifier,start:miniCalendar.startOfDay(for:Date()),
                calendarConnected:preferences.calendarConnected,remindersConnected:preferences.remindersConnected)
            let flight:MiniReadFlight
            if let pending=miniReadFlight {flight=pending}
            else {
                refreshVersion += 1;isLoading=true
                let interval=DateInterval(start:key.start,end:miniCalendar.date(byAdding:.day,value:7,to:key.start)!)
                // EventKit's reminder continuation need not react to Task.cancel.
                // Keep this read alive and occupying its slot until the native
                // request actually completes. It never publishes model state.
                let system=system,notifier=notifier
                let task=Task { @MainActor in
                    var result=MiniReadResult()
                    if key.calendarConnected && system.access(reminders:false) == .granted {
                        do {result.events=try system.events(in:interval, calendar:miniCalendar)}
                        catch {result.eventError="日程读取失败"}
                    } else {result.events=[]}
                    if key.remindersConnected && system.access(reminders:true) == .granted {
                        do {result.reminders=try await system.reminders()}
                        catch {result.reminderError="系统提醒读取失败"}
                    } else {result.reminders=[]}
                    result.notificationAccess=await notifier.access()
                    return result
                }
                flight=MiniReadFlight(id:UUID(),key:key,version:refreshVersion,task:task)
                miniReadFlight=flight
            }
            let result=await flight.task.value
            if miniReadFlight?.id == flight.id {
                miniReadFlight=nil
                if flight.version == refreshVersion {isLoading=false}
            }
            guard !Task.isCancelled else {return}
            // A different zone/connection waits for the old native request,
            // then starts one fresh read. An intervening full refresh likewise
            // prevents its older result from overwriting newer model state.
            guard flight.key == key else {continue}
            guard flight.version == refreshVersion,
                  key.calendarConnected == preferences.calendarConnected,
                  key.remindersConnected == preferences.remindersConnected else {return}
            calendarAccess=system.access(reminders:false);remindersAccess=system.access(reminders:true)
            if preferences.calendarConnected && calendarAccess == .granted {
                if let events=result.events {
                    overviewEventValues=events
                    overviewLoadedInterval=DateInterval(start:key.start,end:miniCalendar.date(byAdding:.day,value:7,to:key.start)!)
                } else {overviewLoadedInterval=nil}
                overviewReadError=result.eventError
            } else {overviewEventValues=[];overviewLoadedInterval=nil;overviewReadError=nil}
            if preferences.remindersConnected && remindersAccess == .granted {
                if let reminders=result.reminders {systemReminders=reminders}
                writableCalendars=system.writableReminderCalendars();remindersReadError=result.reminderError
            } else {systemReminders=[];writableCalendars=[];remindersReadError=nil}
            notificationAccess=result.notificationAccess
            scheduleNotifications()
            return
        }
    }
    func connect(reminders:Bool) async {
        guard !isWorking else { return }; isWorking=true; defer { isWorking=false;connectingSource=nil }
        errorMessage=nil
        if let failure=await connectSource(reminders:reminders) {presentConnectionFailures([failure])}
    }
    private struct ConnectionFailure {
        var message:String
        var permissionTarget:CalendarPermissionTarget?
    }
    private func connectSource(reminders:Bool) async -> ConnectionFailure? {
        let target:CalendarPermissionTarget=reminders ? .reminders:.calendar
        connectingSource=target
        do {
            let allowed=try await system.requestAccess(reminders:reminders)
            let access=refreshSourceAccess(reminders:reminders)
            guard allowed && access == .granted else {return permissionFailure(target,access:access)}
        } catch {
            let access=refreshSourceAccess(reminders:reminders)
            if access == .denied || access == .restricted {return permissionFailure(target,access:access)}
            return ConnectionFailure(message:"无法完成\(target.title)授权：\(error.localizedDescription)\n本机提醒仍可正常使用，请稍后重试或检查系统隐私设置。",permissionTarget:target)
        }
        do {
            var next=preferences; if reminders { next.remindersConnected=true } else { next.calendarConnected=true }
            try requireService().setPreferences(next); syncLocal(); await refresh()
            return nil
        } catch {return ConnectionFailure(message:"无法保存\(target.title)连接设置：\(error.localizedDescription)",permissionTarget:nil)}
    }
    private func refreshSourceAccess(reminders:Bool)->CalendarAccess {
        let access=system.access(reminders:reminders)
        if reminders {remindersAccess=access} else {calendarAccess=access}
        return access
    }
    private func permissionFailure(_ target:CalendarPermissionTarget,access:CalendarAccess)->ConnectionFailure {
        let message:String
        if access == .restricted {
            message="此设备限制了\(target.title)访问，DeskDen 无法直接开启。请在系统设置中检查限制，或联系设备管理员。本机提醒仍可正常使用。"
        } else if access == .denied {
            message="未允许访问\(target.title)。本机提醒仍可正常使用。请在系统设置 → 隐私与安全性 → \(target.title)中允许 DeskDen 访问。"
        } else {
            message="\(target.title)授权尚未完成，连接未开启。请重试；如果系统没有显示授权提示，可前往系统设置检查权限。本机提醒仍可正常使用。"
        }
        return ConnectionFailure(message:message,permissionTarget:target)
    }
    private func presentConnectionFailures(_ failures:[ConnectionFailure]) {
        errorMessage=failures.map(\.message).joined(separator:"\n\n")
        permissionSettingsTargets=CalendarPermissionTarget.allCases.filter {target in failures.contains {$0.permissionTarget == target}}
    }
    /// An explicit user action requests the two separate macOS permissions.
    /// A denied source never disconnects the other source or migrates local data.
    func connectSystemSources() async {
        guard !isWorking else {return};isWorking=true;defer {isWorking=false;connectingSource=nil}
        errorMessage=nil
        var failures:[ConnectionFailure]=[]
        for reminders in [false,true] {
            if reminders ? systemRemindersAvailable:(preferences.calendarConnected && calendarAccess == .granted) {continue}
            if let failure=await connectSource(reminders:reminders) {failures.append(failure)}
        }
        if !failures.isEmpty {presentConnectionFailures(failures)}
    }
    func disconnect(reminders:Bool) async {
        guard !isWorking else { return }; isWorking=true; defer { isWorking=false }
        do {
            var next=preferences; if reminders { next.remindersConnected=false } else { next.calendarConnected=false }
            try requireService().setPreferences(next); syncLocal()
            // Invalidate an older asynchronous read before publishing the
            // disconnected state. Existing system items are never deleted.
            refreshVersion += 1
            if reminders {systemReminders=[];writableCalendars=[];if selectedReminder?.origin == .system {selectedReminder=nil}}
            else {events=[];todayEvents=[];overviewEventValues=[];overviewLoadedInterval=nil;calendarSources=[];writableEventCalendars=[];selectedEvent=nil}
            await refresh()
        } catch { errorMessage=error.localizedDescription }
    }
    func reminderDestinationAvailable(for draft:CalendarReminderDraft)->Bool {
        !draft.creating || draft.item.origin == .local || (systemRemindersAvailable
            && writableCalendars.contains{$0.id == draft.item.calendarID})
    }
    func saveDraft(_ draft:CalendarReminderDraft) async -> Bool {
        guard !isWorking else { return false }; isWorking=true; defer { isWorking=false }
        errorMessage=nil
        do {
            guard reminderDestinationAvailable(for:draft) else {
                throw ReminderError.unavailable("原提醒列表已不可用，请重新选择有效的系统列表；仅保存在本机需要明确选择。")
            }
            let result=try requireService().save(draft.value(),creating:draft.creating)
            invalidateReadsAfterWriting(result.origin)
            syncLocal(); updateSystem(result)
            if let date=ReminderQueries.displayDate(for:.reminder(result),calendar:displayCalendar) { selectedDay=date; displayedMonth=date; filter = .day } else { filter = .undated }
            errorMessage=nil; editor=nil; undo=nil; undoMessage=nil; scheduleNotifications(); await refresh(); return true
        } catch { errorMessage=error.localizedDescription; return false }
    }
    func toggle(_ item:ReminderItem) async {
        guard !isWorking,item.isWritable else { return }; isWorking=true; defer { isWorking=false }
        do {
            var next=item; next.isCompleted.toggle(); next.completedAt=next.isCompleted ? Date():nil; next.updatedAt=Date()
            let saved=try requireService().save(next,creating:false)
            invalidateReadsAfterWriting(saved.origin)
            syncLocal(); updateSystem(saved); undo = .changed(item); undoMessage=saved.isCompleted ? "已完成「\(item.title)」":"已移回待办"; scheduleNotifications()
        } catch { errorMessage=error.localizedDescription }
    }
    func delete(_ item:ReminderItem) async -> Bool {
        guard !isWorking else { return false }; isWorking=true; defer { isWorking=false }
        do {
            try requireService().delete(item); invalidateReadsAfterWriting(item.origin)
            syncLocal(); systemReminders.removeAll { $0.stableID == item.stableID }
            undo = .deleted(item); undoMessage="已删除「\(item.title)」"; editor=nil; scheduleNotifications(); return true
        } catch { errorMessage=error.localizedDescription; return false }
    }
    func undoLastChange() async {
        guard let undo,!isWorking else { return }; isWorking=true; defer { isWorking=false }
        do {
            let restored:ReminderItem
            switch undo {
            case .changed(let item):restored=try requireService().save(item,creating:false)
            case .deleted(let item):restored=try requireService().save(item,creating:item.origin == .system)
            }
            invalidateReadsAfterWriting(restored.origin)
            syncLocal(); updateSystem(restored); self.undo=nil; undoMessage=nil; scheduleNotifications()
        } catch { errorMessage="撤销失败，操作记录仍保留：\(error.localizedDescription)" }
    }
    private func updateSystem(_ item:ReminderItem) {
        guard item.origin == .system else { return }
        if let index=systemReminders.firstIndex(where:{$0.id == item.id}) { systemReminders[index]=item } else { systemReminders.append(item) }
    }
    private func invalidateReadsAfterWriting(_ origin:ReminderOrigin) {
        guard origin == .system else {return}
        // EventKit fetches may still return a pre-write snapshot. Retain their
        // native continuations, but revoke their right to publish over this write.
        // This synchronous actor turn owns the version being invalidated; every
        // eventual completion checks its own version before touching loading.
        refreshVersion += 1
        isLoading=false
    }
    func enableNotifications() async {
        guard !isWorking else { return }; isWorking=true; defer { isWorking=false }
        do {
            let allowed=try await notifier.requestAccess(); notificationAccess=await notifier.access()
            guard allowed else { errorMessage="通知未获允许。本机提醒仍会保存；可在系统设置的通知中允许 DeskDen。"; return }
            var next=preferences; next.notificationsEnabled=true
            try requireService().setPreferences(next); syncLocal(); scheduleNotifications(); showNotifications=false
        } catch { errorMessage="无法开启通知：\(error.localizedDescription)" }
    }
    func disableNotifications() {
        do { var next=preferences; next.notificationsEnabled=false; try requireService().setPreferences(next); syncLocal(); scheduleNotifications() }
        catch { errorMessage=error.localizedDescription }
    }
    /// Only this provider's namespaced local notifications are removed. EventKit
    /// reminder alarms remain owned by Reminders and are never touched here.
    /// Freeze before awaiting a cleaning file transaction. EventKit, activation,
    /// day-change and in-flight refreshes cannot create a replacement plan.
    func freezeOwnNotificationsForQuit() {
        ownNotificationsSuspendedForQuit=true
        notificationsNeedRefresh=false
        notificationTask?.cancel()
    }
    func suspendOwnNotificationsForQuit() async throws {
        freezeOwnNotificationsForQuit()
        if let task=notificationTask {await task.value}
        notificationTask=nil
        try await notifier.replacePending([])
    }
    func resumeOwnNotificationsAfterCancelledQuit() {
        guard ownNotificationsSuspendedForQuit else {return}
        ownNotificationsSuspendedForQuit=false
        scheduleNotifications()
    }
    private func scheduleNotifications() {
        guard !ownNotificationsSuspendedForQuit else {return}
        notificationsNeedRefresh=true
        guard notificationTask == nil else { return }
        notificationTask=Task { [weak self] in
            guard let self else { return }
            while self.notificationsNeedRefresh && !Task.isCancelled && !self.ownNotificationsSuspendedForQuit {
                self.notificationsNeedRefresh=false
                let active=self.preferences.notificationsEnabled && self.notificationAccess == .granted
                let all=ReminderNotificationPlan.pending(self.localReminders,limit:Int.max)
                do {
                    try await self.notifier.replacePending(active ? Array(all.prefix(60)):[])
                    self.notificationMessage=active && all.count > 60 ? "已安排最近 60 条通知，其余会在下次打开工作台时补充。":nil
                } catch { self.notificationMessage="提醒已保存，但通知安排失败：\(error.localizedDescription)" }
            }
            self.notificationTask=nil
        }
    }
    func recoverBackup() {
        do {
            _=try store.recoverBackup(); service=try ReminderService(store:store,system:system); storageError=nil; syncLocal()
            Task { await refresh() }
        } catch { errorMessage="无法恢复提醒备份：\(error.localizedDescription)" }
    }
    func openSystemCalendar() {NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/Calendar.app"))}
    func openPrivacySettings(reminders:Bool) {
        let target:CalendarPermissionTarget=reminders ? .reminders:.calendar
        let destinations=["x-apple.systempreferences:com.apple.preference.security?\(target.privacyPane)","x-apple.systempreferences:com.apple.preference.security"]
        if destinations.compactMap(URL.init(string:)).contains(where:openSettingsURL) {
            errorMessage=nil
        } else {
            errorMessage="无法打开系统设置。请手动打开「系统设置 → 隐私与安全性 → \(target.title)」，检查 DeskDen 的访问权限。"
        }
    }
    func openNotificationSettings() {
        if let url=URL(string:"x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
    }
}
