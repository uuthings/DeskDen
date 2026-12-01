import AppKit
import LauncherCore

/// Explicit foreground fixture for the mounted calendar only. All calendar,
/// reminder, notification and AI sources are disposable and service-disabled.
@MainActor enum CalendarLayoutNativeChecks {
    static func run() async -> (count: Int, failures: Int) {
        var count = 0, failures = 0
        func check(_ value: Bool, _ label: String) {
            count += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL") \(label)")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deskden-calendar-layout-\(UUID())")
        let previousApplication = NSWorkspace.shared.frontmostApplication, previousPolicy = NSApp.activationPolicy()
        let previousPalette = (Palette.workbenchTheme, Palette.isLight, Palette.glassOpacity)
        defer {
            Palette.workbenchTheme = previousPalette.0; Palette.isLight = previousPalette.1; Palette.glassOpacity = previousPalette.2
            NSApp.setActivationPolicy(previousPolicy)
            if previousApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApplication?.activate(options: []) }
            try? FileManager.default.removeItem(at: directory)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let owner = LauncherController(dataDirectory: directory.appendingPathComponent("Launcher"))
            owner.scanning = true
            owner.configuration.settings.workbenchHotKey = nil; owner.configuration.settings.applicationViewHotKey = nil
            owner.configuration.settings.launcherHotKey = nil; owner.configuration.settings.directLaunchPrefix = nil
            owner.configuration.bindingHotKeys = [:]
            owner.configuration.settings.backgroundMotionEnabled = false; owner.configuration.settings.reduceMotion = true
            try owner.store.save(owner.configuration)
            let aiDirectory = directory.appendingPathComponent("AI"), aiSources = aiDirectory.appendingPathComponent("AIUsage")
            try FileManager.default.createDirectory(at: aiSources, withIntermediateDirectories: true)
            try JSONEncoder().encode(AIProvider.allCases.map {
                AIUsageSourceConfiguration(provider: $0, enabled: false, sessionsPath: directory.appendingPathComponent("disabled-" + $0.rawValue).path)
            }).write(to: aiSources.appendingPathComponent("sources.json"))
            let calendarDirectory = directory.appendingPathComponent("Calendar")
            var snapshot = ReminderSnapshot()
            snapshot.preferences.calendarConnected = true; snapshot.preferences.remindersConnected = true
            try ReminderStore(directory: calendarDirectory).save(snapshot)
            let system = CalendarLayoutSystem(), notifier = CalendarLayoutNotifications()
            var openedSettings: [URL] = []
            let calendar = CalendarModel(dataDirectory: calendarDirectory, system: system, notifier: notifier,
                                         openSettingsURL: { openedSettings.append($0); return true })
            let ai = AIUsageModel(dataDirectory: aiDirectory, startServices: false, notifications: CalendarLayoutAINotifications(),
                                  claudeSettingsDirectory: directory.appendingPathComponent("DisabledClaude"))
            let model = WorkbenchAppModel(owner: owner, calendar: calendar, ai: ai, startServices: false)
            let controller = WorkbenchWindowController(owner: owner, model: model, autosavesFrame: false)
            owner.workbenchController = controller
            defer {
                model.modals.clear(); model.shutdown()
                controller.window?.orderOut(nil); controller.window?.delegate = nil
                controller.window?.contentView = nil; controller.window?.close()
                owner.workbenchController = nil
                owner.hotKey.unregister(); owner.bindingHotKeys.unregister(); owner.toastTask?.cancel()
            }
            guard let window = controller.window, let host = window.contentView else {
                check(false, "calendar fixture creates its production native window"); return (count, failures)
            }
            controller.present(route: .calendar)
            guard await NativeUIFixtureWindow.prepare(window: window, until: { frame("fc.calendar.workspace", in: host) != nil }) else {
                check(false, "calendar fixture mounts its real accessibility tree"); return (count, failures)
            }
            await calendar.refresh()
            _ = await settle(window) { frame("fc.calendar.new", in: host) != nil }
            try? await Task.sleep(for: .milliseconds(200))
            check(click("fc.calendar.new", in: host, window: window), "calendar new button accepts a pointer click")
            check(await settle(window) {
                calendar.editor?.deadlineMode == ReminderDeadlineMode.none && frame("fc.calendar.editor.kind.1", in: host) != nil
            }, "calendar New opens the task editor directly with no deadline")
            check(calendar.editor?.item.calendarID == "fixture-list" && system.permissionRequests == 0,
                  "a connected writable reminder list is selected without requesting calendar access")
            calendar.cancelEditor()
            _ = await settle(window) { !model.modals.isPresented }
            check(press("fc.calendar.empty.add-action", in: host), "the selected day opens its task editor")
            check(await settle(window) {
                guard let date = calendar.editor?.item.due?.date else { return false }
                return calendar.displayCalendar.isDate(date, inSameDayAs: calendar.selectedDay)
            }, "adding from the selected day preselects that civil date")
            calendar.cancelEditor()
            _ = await settle(window) { !model.modals.isPresented }
            check(press("fc.calendar.pending.add", in: host), "the long-term card offers direct creation")
            check(await settle(window) {
                calendar.editor?.deadlineMode == ReminderDeadlineMode.none && frame("fc.calendar.editor.title", in: host) != nil
            }, "the long-term card always opens an undated task")
            calendar.cancelEditor()
            _ = await settle(window) { !model.modals.isPresented }
            let display = calendar.displayCalendar
            func civil(_ year: Int, _ month: Int, _ day: Int) -> Date {
                display.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
            }
            let fiveWeekDay = civil(2026, 10, 15), sixWeekDay = civil(2026, 8, 15)
            calendar.displayedMonth = fiveWeekDay; calendar.selectedDay = fiveWeekDay; calendar.presentationMode = .month
            await calendar.refresh()
            for light in [true, false] {
            model.changeAppearance(light ? .light : .dark)
            for sample in [(1120, 758, "regular"), (960, 720, "narrow"), (1728, 993, "wide"), (1120, 758, "returned")] {
                window.setContentSize(.init(width: CGFloat(sample.0), height: CGFloat(sample.1)))
                let ready = await settle(window) { geometryFits(host) }
                check(ready, "calendar keeps bounded month, useful side width and readable dates in \(sample.0)×\(sample.1)")
                check(centered("fc.calendar.empty.add-action", in: "fc.calendar.selectedAgenda", host: host),
                      "empty-day add action is centered in \(sample.2)")
                check(centered("fc.calendar.pending.all-action", in: "fc.calendar.pendingReminders", host: host),
                      "empty-reminder all action is centered in \(sample.2)")
                if sample.2 != "returned" { try NativeUIFixtureAccessibility.saveView(host, name: "calendar-layout-\(sample.2)-\(light ? "light" : "dark").png") }
                print("DETAIL calendar layout \(sample.2) month=\(String(describing: frame("fc.calendar.monthCard", in: host))) side=\(String(describing: frame("fc.calendar.sideColumn", in: host))) upcoming=\(String(describing: frame("fc.calendar.upcomingAgenda", in: host)))")
            }
            }
            check(calendar.monthDays.count == 35, "calendar fixture covers an actual five-week month")
            let fiveTile = objects(in: host).filter { identifier($0).hasPrefix("fc.calendar.day.") }.compactMap(rect).first?.height
            calendar.displayedMonth = sixWeekDay; calendar.selectedDay = sixWeekDay
            await calendar.refresh()
            check(await settle(window, until: { calendar.monthDays.count == 42 && geometryFits(host) }),
                  "six-week calendar preserves bounded geometry without compressing its last row")
            let sixTile = objects(in: host).filter { identifier($0).hasPrefix("fc.calendar.day.") }.compactMap(rect).first?.height
            check(fiveTile.flatMap { five in sixTile.map { five >= $0 - 0.5 } } == true && frame("fc.calendar.monthCard", in: host).map { $0.height <= 600.5 } == true,
                  "five weeks give the same remaining height to taller tiles; six weeks stay within the maximum")
            try NativeUIFixtureAccessibility.saveView(host, name: "calendar-layout-six-weeks.png")

            let interval = calendar.overviewInterval
            check(calendar.overviewLoadedInterval.map { $0.start <= interval.start && $0.end >= interval.end } == true,
                  "recent agenda records the actual seven-day query coverage")
            let nextDay = display.date(byAdding: .day, value: 1, to: display.startOfDay(for: Date()))!
            let eventStart = display.date(byAdding: .hour, value: 14, to: nextDay)!
            system.eventsValue = [.init(id: "fixture-next", title: "隔离日程样本", start: eventStart,
                                        end: eventStart.addingTimeInterval(3600), calendarName: "隔离日历", calendarID: "fixture-calendar")]
            await calendar.refresh()
            check(await settle(window, until: { text("fc.calendar.upcomingAgenda", in: host).contains("隔离日程样本") }),
                  "recent agenda shows the loaded source event outside the month being browsed")
            check(!text("fc.calendar.upcoming.range", in: host).isEmpty, "recent agenda explicitly labels its seven-day range")
            calendar.setSourceVisible("fixture-calendar", false)
            check(await settle(window, until: { text("fc.calendar.upcomingAgenda", in: host).contains("暂无") }),
                  "hidden sources are excluded before a fully covered empty state is shown")
            calendar.setSourceVisible("fixture-calendar", true)
            system.failEvents = true
            await calendar.refresh(); calendar.errorMessage = nil; model.modals.clear()
            check(calendar.overviewLoadedInterval == nil && calendar.overviewReadError != nil,
                  "failed reads invalidate coverage instead of calling stale events a complete result")
            check(await settle(window, until: { text("fc.calendar.upcoming.status", in: host).contains("失败") }),
                  "recent agenda presents a read failure rather than an empty week")
            system.failEvents = false
            await calendar.refresh()
            let alternateZone = display.timeZone.identifier == "Pacific/Kiritimati" ? TimeZone(secondsFromGMT: -12 * 3600)! : TimeZone(identifier: "Pacific/Kiritimati")!
            await calendar.refreshMiniAgenda(timeZone: alternateZone)
            check(await settle(window, until: {
                let value = text("fc.calendar.upcoming.status", in: host)
                return value.contains("范围") || value.contains("完整") || value.contains("载入")
            }), "a differently bounded seven-day cache is reported as incomplete coverage")
            await calendar.refresh()

            // Exercise the shared records through the actual visible controls.
            let localItem=ReminderItem(id:"fixture-local-dated",title:"可完成的隔离待办",due:ReminderDue(date:nextDay,includesTime:false,calendar:display),notificationsEnabled:false)
            check(await calendar.saveDraft(CalendarReminderDraft(item:localItem,creating:true,defaultDate:nextDay,calendar:display)),"a dated local reminder is saved into the real model for the mounted workspace")
            _=await settle(window) {text("fc.calendar.selectedAgenda",in:host).contains(localItem.title) && text("fc.calendar.upcomingAgenda",in:host).contains(localItem.title)}
            if let source=objects(in:host).compactMap({$0 as? WBPopUpButton}).first(where:{$0.itemTitles.contains("全部来源")}),let index=source.itemTitles.firstIndex(of:"日程 · 隔离日历") {
                source.selectItem(at:index);_=source.sendAction(source.action,to:source.target)
                check(await settle(window) {text("fc.calendar.upcomingAgenda",in:host).contains("隔离日程样本") && !text("fc.calendar.upcomingAgenda",in:host).contains(localItem.title)},"actual global source selector filters the seven-day mixed list")
                check(text("fc.calendar.selectedAgenda",in:host).contains(localItem.title) && display.isDate(calendar.selectedDay,inSameDayAs:nextDay),"right source filtering leaves the selected day and its complete list unchanged")
                source.selectItem(at:0);_=source.sendAction(source.action,to:source.target)
                _=await settle(window) {text("fc.calendar.upcomingAgenda",in:host).contains(localItem.title)}
            } else {check(false,"the source selector is the actual shared native popup")}
            let completionID="fc.calendar.complete."+localItem.stableID
            check(press(completionID,in:host),"the real centered reminder checkbox accepts a completion action")
            check(await settle(window) {calendar.localReminders.first(where:{$0.id == localItem.id})?.isCompleted == true && !text("fc.calendar.upcomingAgenda",in:host).contains(localItem.title)},"completing a reminder removes it from upcoming while persisting its completed state")
            check(text("fc.calendar.selectedAgenda",in:host).contains(localItem.title),"the selected day retains the completed reminder for context and recovery")
            await calendar.undoLastChange()
            check(await settle(window) {text("fc.calendar.upcomingAgenda",in:host).contains(localItem.title) && calendar.localReminders.first(where:{$0.id == localItem.id})?.isCompleted == false},"undo restores the same reminder in both views")
            for index in 1...3 {
                let item=ReminderItem(id:"fixture-undated-\(index)",title:"长期待办 \(index)",notificationsEnabled:false)
                _=await calendar.saveDraft(CalendarReminderDraft(item:item,creating:true,defaultDate:nextDay,calendar:display))
            }
            _=await settle(window) {text("fc.calendar.pendingReminders",in:host).contains("长期待办 3")}
            check(!text("fc.calendar.upcomingAgenda",in:host).contains("长期待办 3") && text("fc.calendar.pendingReminders",in:host).contains("长期待办 3"),"undated reminders appear only in the lower long-term section")
            if let scroll=innerScroll("fc.calendar.upcomingAgenda",in:host) {
                check(scroll.scrollerStyle == .overlay && scroll.autohidesScrollers,"seven-day content uses the global overlay scrolling policy")
            } else {check(false,"seven-day shared scroller is mounted")}
            try NativeUIFixtureAccessibility.saveView(host,name:"calendar-layout-mixed-cards.png")

            system.remindersValue = (1...24).map { index in
                ReminderItem(id: "fixture-reminder-\(index)", origin: .system, calendarID: "fixture-list", calendarName: "隔离提醒",
                             title: String(format: "滚动待办 %02d", index), due: ReminderDue(date: nextDay, includesTime: false, calendar: display))
            }
            await calendar.refresh()
            check(await settle(window, until: { calendar.systemReminders.count == 24 && innerScroll("fc.calendar.upcomingAgenda", in: host).map { extent($0) > 100 } == true }),
                  "seven-day reminders keep more than three items in a real internal scrolling viewport")
            if let scroll = innerScroll("fc.calendar.upcomingAgenda", in: host) {
                let offset = scroll.contentView.bounds.origin.y
                let moved = moveToBottom(scroll)
                check(moved && abs(scroll.contentView.bounds.origin.y - offset) > 100,
                      "the reminder viewport scrolls its complete content independently")
                check(await settle(window, until: { text("fc.calendar.upcomingAgenda", in: host).contains("滚动待办 24") }),
                      "the last pending reminder is reachable instead of being truncated")
            } else { check(false, "pending reminder scroll has an actual native viewport") }

            system.remindersValue = []; await calendar.refresh()
            calendar.displayedMonth = fiveWeekDay; calendar.selectedDay = fiveWeekDay
            window.setContentSize(.init(width: 1120, height: 758))
            _ = await settle(window, until: { geometryFits(host) })
            let ordinarySize = host.bounds.size
            controller.requestToggleFullScreen()
            let entered = await settle(window, timeout: .seconds(10)) {
                window.styleMask.contains(.fullScreen) && !controller.isFullScreenTransitioning && model.isFullScreen && geometryFits(host)
            }
            check(entered, "calendar fits the actual native full-screen hosting viewport")
            if entered { try NativeUIFixtureAccessibility.saveView(host, name: "calendar-layout-fullscreen.png") }
            if window.styleMask.contains(.fullScreen) {
                controller.requestToggleFullScreen()
                check(await settle(window, timeout: .seconds(10)) {
                    !window.styleMask.contains(.fullScreen) && !controller.isFullScreenTransitioning && !model.isFullScreen
                        && abs(host.bounds.width - ordinarySize.width) < 1 && geometryFits(host)
                }, "native full-screen return restores the same calendar layout")
            } else { check(false, "calendar completes its native full-screen return boundary") }
            check(!model.device.isSampling && !ai.isRefreshing && model.providerUsage.refreshing.isEmpty && model.apiBalance.refreshing.isEmpty
                  && system.permissionRequests == 0 && system.writes == 0 && notifier.permissionRequests == 0 && notifier.nonemptyDeliveries == 0,
                  "calendar fixture never accesses real sources, requests permissions or schedules real notifications")

            // Retain the source of existing fixture events: CalendarModel also
            // infers source entries for loaded events missing from this directory.
            // Many source calendars remain a bounded, explicitly expanded list.
            system.sourceValues=(0..<100).map { CalendarSourceDescriptor(id: $0 == 0 ? "fixture-calendar" : "fixture-source-\($0)", title: "日历 \($0 + 1)", account: $0.isMultiple(of: 2) ? "个人账号" : "工作账号") }
            await calendar.refresh();calendar.openSources()
            check(await settle(window) {frame("calendar-source-disclosure",in:host) != nil && frame("calendar-source-list",in:host) == nil},
                  "one hundred connected calendars are initially collapsed")
            check(press("calendar-source-disclosure",in:host),"the source title expands its calendar list independently of its switch")
            check(await settle(window) {frame("calendar-source-list",in:host).map {$0.height > 0 && $0.height <= 302} == true && frame("calendar-source-search",in:host) != nil},
                  "expanded sources provide search and a bounded 300 pt scrolling viewport")
            check(calendar.preferences.calendarConnected && calendar.calendarSources.count == 100 && system.permissionRequests == 0,
                  "expanding connected sources never changes connection state or requests permission")
            check(press("calendar-source-disclosure",in:host),"the source title collapses the list again")
            check(await settle(window) {frame("calendar-source-list",in:host) == nil},"collapsed sources remove the long list from layout")

            // Permissions are rejected by the fixture provider; Settings URLs
            // are captured rather than opening or changing system preferences.
            await calendar.disconnect(reminders:false);await calendar.disconnect(reminders:true)
            system.calendarAccess = .notDetermined;system.remindersAccess = .denied
            await calendar.refresh();calendar.showSources=false
            _ = await settle(window) {frame("fc.calendar.new",in:host) != nil}
            check(click("fc.calendar.new", in: host, window: window), "disconnected New accepts a pointer click")
            check(await settle(window) {
                calendar.editor?.item.origin == .local && frame("fc.calendar.editor.title", in: host) != nil
            }, "disconnected New offers a local task without a permission dialog")
            let title = "新增事项授权草稿"
            check(await enterTitle(title, in: host, window: window), "the task title accepts native text input")
            check(press("fc.calendar.editor.kind.1", in: host), "the same editor can switch to an event")
            check(await settle(window) { frame("fc.calendar.event.connect", in: host) != nil } && system.permissionRequests == 0,
                  "event mode offers connection without requesting permission automatically")
            check(press("fc.calendar.event.connect", in: host), "the event connection accepts an explicit request")
            check(await settle(window) {
                frame("fc.calendar.event.settings", in: host) != nil && text("fc.calendar.editor.title", in: host).contains(title)
            }, "denied event access keeps the entered title and exposes the privacy action within the form")
            check(press("fc.calendar.editor.kind.0", in: host), "a denied event can switch back to a task")
            _ = await settle(window) { frame("fc.calendar.editor.deadline-mode", in: host) != nil }
            check(press("fc.calendar.editor.save", in: host), "the local task can be saved with calendar access denied")
            check(await settle(window) {
                calendar.editor == nil && text("fc.calendar.pendingReminders", in: host).contains(title)
            }, "the undated draft survives denial and appears in long-term tasks")
            calendar.openSources()
            check(await settle(window) {frame("calendar-source-system-events",in:host) != nil},
                  "source management mounts its actual calendar permission switch")
            for target in CalendarPermissionTarget.allCases {
                let toggleID=target.isReminders ? "calendar-source-system-reminders":"calendar-source-system-events"
                check(press(toggleID,in:host),"the actual \(target.rawValue) source switch accepts an enable action")
                let actionID="fc.calendar.permission.settings."+target.rawValue
                check(await settle(window) {frame("fc.calendar.error.dialog",in:host) != nil && frame(actionID,in:host) != nil},
                      "a denied \(target.rawValue) source switch shows its shared error dialog and Settings action")
                check(calendar.showSources && !calendar.preferences.calendarConnected && !calendar.preferences.remindersConnected
                      && text("fc.calendar.error.dialog",in:host).contains("未允许访问"+target.title),
                      "permission failure stays on the source page and does not report a connected source")
                if let dialog=frame("fc.calendar.error.dialog",in:host),let button=frame(actionID,in:host) {
                    check(dialog.insetBy(dx:-2,dy:-2).contains(button),"the permission Settings action fits inside its dialog")
                } else {check(false,"the permission dialog exposes readable action geometry")}
                if target == .calendar {try NativeUIFixtureAccessibility.saveView(host,name:"calendar-permission-denied.png")}
                check(press(actionID,in:host),"the \(target.rawValue) privacy button accepts a real UI action")
                check(await settle(window) {calendar.errorMessage == nil && openedSettings.last?.absoluteString.hasSuffix("?"+target.privacyPane) == true},
                      "the privacy button routes to the matching Settings pane without opening the real app")
            }
            check(system.permissionRequests == 3 && system.writes == 0 && openedSettings.count == 2
                  && notifier.permissionRequests == 0 && notifier.nonemptyDeliveries == 0,
                  "permission UI checks use only three synthetic requests and intercepted Settings links")

            calendar.showSources = false
            system.calendarAccess = .granted
            await calendar.connect(reminders: false)
            _ = await settle(window) { frame("fc.calendar.new", in: host) != nil }
            for light in [true, false] {
                model.changeAppearance(light ? .light : .dark)
                for (width, height) in [(1120, 758), (960, 720), (1728, 993)] {
                    window.setContentSize(.init(width: CGFloat(width), height: CGFloat(height)))
                    _ = await settle(window) { geometryFits(host) }
                    _ = press("fc.calendar.new", in: host)
                    _ = await settle(window) { frame("fc.calendar.editor.kind.1", in: host) != nil }
                    _ = press("fc.calendar.editor.kind.1", in: host)
                    let fits = await settle(window) {
                        guard let title = frame("fc.calendar.editor.title", in: host),
                              let action = frame("fc.calendar.editor.save", in: host),
                              let picker = frame("fc.calendar.event.destination", in: host) else { return false }
                        let content = window.convertToScreen(host.convert(host.bounds, to: nil))
                        return [title, action, picker].allSatisfy(content.contains)
                    }
                    check(fits, "event title, destination and save fit in \(width)×\(height), light=\(light)")
                    try NativeUIFixtureAccessibility.saveView(host, name: "calendar-event-\(width)x\(height)-\(light ? "light" : "dark").png")
                    calendar.cancelEditor()
                    _ = await settle(window) { !model.modals.isPresented }
                }
            }

            _ = press("fc.calendar.new", in: host)
            _ = await settle(window) { frame("fc.calendar.editor.kind.1", in: host) != nil }
            _ = press("fc.calendar.editor.kind.1", in: host)
            _ = await settle(window) { frame("fc.calendar.event.destination", in: host) != nil }
            let eventTitle = "隔离表单创建的日程"
            check(await enterTitle(eventTitle, in: host, window: window), "the event editor accepts the event title")
            check(press("fc.calendar.event.all-day", in: host), "the event editor exposes its all-day control")
            check(press("fc.calendar.editor.save", in: host), "saving the event uses the form submission control")
            check(await settle(window) {
                calendar.editor == nil && text("fc.calendar.selectedAgenda", in: host).contains(eventTitle)
            } && system.eventsValue.filter { $0.title == eventTitle && $0.isAllDay }.count == 1,
                  "saving adds exactly one event in the fake calendar and displays it on its selected day")

        } catch { check(false, "calendar layout fixture: \(error.localizedDescription)") }
        return (count, failures)
    }

    private static func geometryFits(_ host: NSView) -> Bool {
        let page = min(1360, max(0, host.bounds.width - 2 - 48))
        guard let month = frame("fc.calendar.monthCard", in: host),
              let selected = frame("fc.calendar.selectedAgenda", in: host),
              let recent = frame("fc.calendar.upcomingAgenda", in: host),
              let longTerm = frame("fc.calendar.pendingReminders", in: host),
              let workspace = frame("fc.calendar.workspace", in: host),
              month.width > 0, month.height <= 600.5 else { return false }
        let tiles = objects(in: host).filter { identifier($0).hasPrefix("fc.calendar.day.") }.compactMap(rect)
        // 现行规范 9.3 (K2): date tiles take 40–64 from the remaining height.
        guard !tiles.isEmpty, tiles.allSatisfy({ $0.height >= 39.5 && $0.height <= 64.5 && $0.width > 0 }) else { return false }
        if page < 760 {
            return abs(month.width-page) < 2 && abs(selected.width-page) < 2 && abs(recent.width-page) < 2
                && selected.maxY <= month.minY-10 && recent.maxY <= selected.minY-10 && longTerm.maxY <= recent.minY-10
        }
        let availableBottom = host.window.map { $0.convertToScreen(host.convert(host.bounds, to: nil)).minY + 16 } ?? 0
        return abs(month.width-(page-12)*0.45) < 2 && recent.width >= 400
            && abs(month.width+recent.width+12-page) < 3
            && abs(recent.maxY-month.maxY) < 2 && abs(selected.minY-longTerm.minY) < 2
            && selected.maxY <= month.minY-10 && longTerm.maxY <= recent.minY-10
            && workspace.minY <= availableBottom+24

    }
    private static func click(_ id: String, in host: NSView, window: NSWindow) -> Bool {
        guard let rect = frame(id, in: host) else { return false }
        return NativeUIFixtureWindow.click(atScreenPoint: CGPoint(x: rect.midX, y: rect.midY), in: window)
    }
    private static func enterTitle(_ title: String, in host: NSView, window: NSWindow) async -> Bool {
        guard click("fc.calendar.editor.title", in: host, window: window),
              await settle(window, until: { (window.firstResponder as? NSTextView)?.isFieldEditor == true }),
              let editor = window.firstResponder as? NSTextView else { return false }
        editor.selectAll(nil)
        editor.insertText(title, replacementRange: editor.selectedRange())
        return editor.string == title
    }
    private static func press(_ id:String,in host:NSView)->Bool {
        let selector=NSSelectorFromString("accessibilityPerformPress")
        guard let object=objects(in:host).first(where:{identifier($0)==id && $0.responds(to:selector)}) else {return false}
        typealias Press = @convention(c) (AnyObject,Selector)->Bool
        return unsafeBitCast(object.method(for:selector),to:Press.self)(object,selector)
    }
    private static func centered(_ action: String, in card: String, host: NSView) -> Bool {
        guard let button = frame(action, in: host), let container = frame(card, in: host) else { return false }
        return button.width < container.width - 40 && abs(button.midX - container.midX) < 2
            && container.insetBy(dx:14,dy:14).contains(button)
    }
    private static func objects(in root: NSObject) -> [NSObject] {
        var pending = [root], seen = Set<ObjectIdentifier>(), result: [NSObject] = []
        while let object = pending.popLast(), seen.count < 16_384 {
            guard seen.insert(ObjectIdentifier(object)).inserted else { continue }; result.append(object)
            if let view = object as? NSView { pending.append(contentsOf: view.subviews) }
            if object.responds(to: NSSelectorFromString("accessibilityChildren")), let children = object.value(forKey: "accessibilityChildren") as? [NSObject] { pending.append(contentsOf: children) }
        }
        return result
    }
    private static func identifier(_ object: NSObject) -> String {
        object.responds(to: NSSelectorFromString("accessibilityIdentifier")) ? object.value(forKey: "accessibilityIdentifier") as? String ?? "" : ""
    }
    private static func rect(_ object: NSObject) -> NSRect? {
        guard object.responds(to: NSSelectorFromString("accessibilityFrame")), let value = object.value(forKey: "accessibilityFrame") as? NSValue else { return nil }
        let rect = value.rectValue
        return rect.width > 0 && rect.height > 0 && rect.width.isFinite && rect.height.isFinite ? rect : nil
    }
    private static func frame(_ id: String, in host: NSView) -> NSRect? {
        objects(in: host).filter { identifier($0) == id }.compactMap(rect).max { $0.width * $0.height < $1.width * $1.height }
    }
    private static func text(_ id: String, in host: NSView) -> String {
        objects(in: host).filter { identifier($0) == id }.flatMap { objects(in: $0) }.flatMap { object in
            ["accessibilityLabel", "accessibilityValue"].compactMap { key in
                object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) as? String : nil
            }
        }.joined(separator: " ")
    }
    private static func innerScroll(_ card: String, in host: NSView) -> NSScrollView? {
        guard let area = frame(card, in: host), let window = host.window else { return nil }
        return objects(in: host).compactMap { $0 as? NSScrollView }.filter { scroll in
            guard scroll.window === window, !scroll.isHiddenOrHasHiddenAncestor, scroll.documentView != nil else { return false }
            let rect = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            return rect.width > area.width * 0.8 && rect.width <= area.width + 2 && rect.height < area.height && area.insetBy(dx: -2, dy: -2).contains(rect)
        }.max { $0.bounds.height < $1.bounds.height }
    }
    private static func extent(_ scroll: NSScrollView) -> CGFloat { max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentView.bounds.height) }
    private static func moveToBottom(_ scroll: NSScrollView) -> Bool {
        guard let document = scroll.documentView, extent(scroll) > 20 else { return false }
        let offset = document.isFlipped ? max(document.bounds.minY, document.bounds.maxY - scroll.contentView.bounds.height) : document.bounds.minY
        scroll.contentView.scroll(to: CGPoint(x: scroll.contentView.bounds.origin.x, y: offset)); scroll.reflectScrolledClipView(scroll.contentView)
        return abs(scroll.contentView.bounds.origin.y - offset) < 1
    }
    private static func settle(_ window: NSWindow, timeout: Duration = .seconds(2), until predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            if predicate() { try? await Task.sleep(for: .milliseconds(35)); window.contentView?.layoutSubtreeIfNeeded(); if predicate() { return true } }
            try? await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        return predicate()
    }
}

@MainActor private final class CalendarLayoutSystem: CalendarSystemProviding {
    var permissionRequests = 0, writes = 0
    var calendarAccess: CalendarAccess = .granted, remindersAccess: CalendarAccess = .granted
    var failEvents = false
    var eventsValue: [CalendarEventItem] = [], remindersValue: [ReminderItem] = []
    func access(reminders: Bool) -> CalendarAccess { reminders ? remindersAccess:calendarAccess }
    func requestAccess(reminders: Bool) async throws -> Bool {
        permissionRequests += 1
        if !reminders && calendarAccess == .notDetermined { calendarAccess = .denied }
        return access(reminders: reminders) == .granted
    }
    var sourceValues:[CalendarSourceDescriptor]=[.init(id: "fixture-calendar", title: "隔离日历")]
    func calendarSources() -> [CalendarSourceDescriptor] { sourceValues }
    func writableEventCalendars() -> [CalendarSourceDescriptor] { sourceValues.filter { $0.id == "fixture-calendar" } }
    func createEvent(_ item: CalendarEventItem, in calendar: Calendar) throws -> CalendarEventItem {
        guard let target = writableEventCalendars().first(where: { $0.id == item.calendarID }) else {
            throw ReminderError.unavailable("Fixture calendar is read-only")
        }
        writes += 1
        var saved = item
        saved.id = UUID().uuidString
        saved.calendarName = target.title
        eventsValue.append(saved)
        return saved
    }
    func events(in interval: DateInterval) throws -> [CalendarEventItem] {
        if failEvents { throw ReminderError.unavailable("Isolated calendar read failure") }
        return eventsValue.filter { $0.start < interval.end && $0.end > interval.start }
    }
    func reminders() async throws -> [ReminderItem] { remindersValue }
    func writableReminderCalendars() -> [ReminderCalendar] { [.init(id: "fixture-list", title: "隔离提醒")] }
    func saveReminder(_ item: ReminderItem, creating: Bool) throws -> ReminderItem { writes += 1; throw ReminderError.unavailable("Isolated fixture does not write system reminders") }
    func deleteReminder(_ item: ReminderItem) throws { writes += 1; throw ReminderError.unavailable("Isolated fixture does not delete system reminders") }
}
@MainActor private final class CalendarLayoutNotifications: ReminderNotificationProviding {
    var permissionRequests = 0, nonemptyDeliveries = 0
    func access() async -> CalendarAccess { .denied }
    func requestAccess() async throws -> Bool { permissionRequests += 1; return false }
    func replacePending(_ notifications: [ReminderNotification]) async throws { if !notifications.isEmpty { nonemptyDeliveries += 1 } }
}
@MainActor private final class CalendarLayoutAINotifications: AIQuotaNotificationProviding {
    func permission() async -> AIQuotaNotificationPermission { .denied }
    func requestPermission() async throws -> Bool { false }
    func deliver(_ event: AIQuotaAlertEvent) async throws { throw AIUsageError.invalid("Isolated calendar fixture") }
}
