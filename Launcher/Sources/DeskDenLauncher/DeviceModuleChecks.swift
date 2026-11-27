import AppKit
import SwiftUI
import LauncherCore

@MainActor enum DeviceModuleChecks {
    static func run() async -> Int {
        let topEntry = await WorkbenchTopEntryChecks.run()
        var count = topEntry.count, failures = await DeviceMonitoringFormChecks.run() + topEntry.failures
        let sensorRecovery = DeviceSensorRecoveryChecks.run()
        count += sensorRecovery.count; failures += sensorRecovery.failures
        func check(_ condition: Bool, _ message: String) { count += 1; if !condition { failures += 1 }; print("\(condition ? "PASS" : "FAIL") \(message)") }
        check(DeviceTrafficDisplay.budget(100) == "100 GB" && DeviceTrafficDisplay.budget(0.01) == "0.01 GB", "traffic budget card keeps the exact decimal GB allowance")
        check(DeviceTrafficDisplay.adaptive(100_000_000_000) == "100.0 GB" && DeviceTrafficDisplay.adaptive(1_048_576) == "1 MB" && DeviceFormat.rate(3_300) == "3.3 KB/s" && DeviceFormat.rate(126_000) == "126 KB/s", "traffic and rates use decimal units with the disk precision (现行规范 9.3)")
        check(DeviceTrafficDisplay.adaptive(999) == "999 B" && DeviceTrafficDisplay.adaptive(1000) == "1 KB" && DeviceTrafficDisplay.adaptive(nil) == "—", "traffic display preserves byte boundaries and missing data")
        check(DeviceFormat.capacity(1_048_576) == "1 MB", "storage unit fix does not change memory formatting")
        check(DeviceFormat.storage(1_000_000_000_000) == "1.0 TB" && DeviceFormat.storage(nil) == "—", "storage formatting uses decimal units and preserves missing readings")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deskden-device-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = DeviceStatusModel(dataDirectory: dir)
        model.changeCard(.memory) { $0.meter = .ring; $0.visible = false; $0.columns = 6; $0.rows = 5 }
        check(model.dashboardLayout.cards.first { $0.id == .memory }?.meter == .ring, "card display preference changes are stored")
        let restored = DeviceStatusModel(dataDirectory: dir)
        check(restored.dashboardLayout == model.dashboardLayout, "layout, visibility and style survive model recreation")
        model.undoLayoutChange()
        check(model.dashboardLayout == DeviceDashboardLayout(), "undo restores the complete prior layout")
        do {
            let legacyDirectory = dir.appendingPathComponent("legacy-custom")
            try FileManager.default.createDirectory(at: legacyDirectory, withIntermediateDirectories: true)
            var legacy: [DeviceCardPreference] = [.init(.profile, columns: 4, rows: 8), .init(.memory, columns: 6, rows: 5, meter: .ring), .init(.storage, columns: 4, visible: false), .init(.thermal, columns: 4), .init(.traffic, columns: 4), .init(.cpu, columns: 4), .init(.network, columns: 4), .init(.processes, columns: 4)]
            legacy.swapAt(0, 6)
            let legacyData = try JSONSerialization.data(withJSONObject: ["schemaVersion": 3, "cards": try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy))])
            let legacyURL = legacyDirectory.appendingPathComponent("dashboard-layout.json")
            try legacyData.write(to: legacyURL)
            let migrated = DeviceStatusModel(dataDirectory: legacyDirectory)
            check(migrated.dashboardLayout.schemaVersion == 5 && migrated.dashboardLayout.cards == legacy && migrated.layoutError == nil,
                  "native loading preserves every legacy custom order, network visibility, size and meter choice")
            check((try? Data(contentsOf: legacyURL)) == legacyData && !migrated.isSampling,
                  "native custom-layout migration leaves its source file untouched and never starts sampling")
        } catch { check(false, "legacy native custom-layout fixture: \(error.localizedDescription)") }
        let grid = DeviceDashboardNSView(frame: NSRect(x: 0, y: 0, width: 864, height: 620))
        var opened: DeviceCardID?
        grid.configure(model: model, editing: false, light: false, open: { opened = $0 }, heightChanged: { _ in })
        grid.layoutSubtreeIfNeeded()
        func mouse(_ point: CGPoint) -> NSEvent { Self.mouse(grid.convert(point, to: nil)) }
        check(grid.cards.count == 6, "native hardware dashboard mounts six independent default cards")
        // 现行规范 9.2: the default profile is a 100-point information strip.
        check(grid.cards[.profile]?.frame == CGRect(x: 0, y: 0, width: 864, height: 100), "normal device profile uses a full-width readable hardware strip")
        check(grid.cards[.cpu]?.frame == CGRect(x: 0, y: 324, width: 426, height: 240) && grid.cards[.processes]?.frame == CGRect(x: 438, y: 324, width: 426, height: 240), "CPU and processes share the balanced half-width bottom band")
        check([DeviceCardID.memory, .storage, .thermal].allSatisfy { grid.cards[$0]?.frame.height == 200 && grid.cards[$0]?.frame.minY == 112 }, "all three hardware summaries share the same compact 200-point band")
        check(grid.cards[.network] == nil && grid.cards[.traffic] == nil && Set(model.dashboardLayout.cards.filter { !$0.visible }.map(\.id)) == [.network, .traffic], "network detail cards remain available as hidden preferences instead of duplicating the network monitor by default")
        let original = model.dashboardLayout
        grid.begin(id: .profile, event: mouse(grid.cards[.profile]!.frame.center), edge: nil)
        grid.move(event: mouse(CGPoint(x: 30, y: 420))); grid.end(event: mouse(CGPoint(x: 30, y: 420)))
        check(!grid.isInteracting && model.dashboardLayout == original, "normal mode cannot drag or reorder cards")
        grid.keyboardMove(.profile, forward: true)
        grid.keyboardResize(.memory, horizontal: true, growing: true)
        check(model.dashboardLayout == original, "normal mode rejects keyboard layout mutations")
        let cpuTile = grid.cards[.cpu]!
        let detailButton = cpuTile.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "打开CPU 使用率" }
        let cpuFrame = cpuTile.frame
        check(detailButton == nil && cpuTile.subviews.compactMap { $0 as? NSButton }.allSatisfy(\.isHidden),
              "ordinary cards have no separate detail arrow and keep edit controls hidden")
        cpuTile.mouseEntered(with: mouse(cpuTile.frame.center))
        let formerArrowPoint = NSPoint(x: cpuFrame.maxX - 20, y: cpuFrame.minY + 24)
        check(cpuTile.subviews.compactMap { $0 as? NSButton }.allSatisfy(\.isHidden) && cpuTile.frame == cpuFrame
              && cpuTile.hitTest(formerArrowPoint) === cpuTile,
              "hover keeps the former arrow area part of the whole card without adding a control or changing layout")
        cpuTile.mouseExited(with: mouse(cpuTile.frame.center))
        check(cpuTile.hitTest(cpuFrame.center) === cpuTile && cpuTile.accessibilityPerformPress() && opened == .cpu
              && model.dashboardLayout == original,
              "leaving the card preserves its full body hit target and accessible destination without a layout change")
        model.changeCard(.network) { $0.visible = true }
        grid.configure(model: model, editing: false, light: false, open: { opened = $0 }, heightChanged: { _ in })
        check(grid.cards[.network] != nil, "an explicitly added optional network card mounts without deleting the hardware cards")
        grid.activate(.network); check(opened == .network, "the optional network card sends its identity to the shared module router")
        model.undoLayoutChange()
        grid.activate(.traffic); check(opened == .traffic, "traffic card identity remains supported by the shared module router")
        grid.configure(model: model, editing: true, light: false, open: { _ in }, heightChanged: { _ in })
        let memoryStart = grid.cards[.memory]!.frame.center
        grid.begin(id: .memory, event: mouse(memoryStart), edge: .s)
        grid.move(event: mouse(CGPoint(x: memoryStart.x, y: memoryStart.y + 5)))
        let memoryGhost = grid.subviews.compactMap { $0 as? DeviceDashboardTile }.first { $0.isGhost }
        check(memoryGhost?.frame.height == 205, "summary edge resize starts smoothly at its 200-point projected height")
        grid.cancelInteraction()
        for edge in DeviceResizeEdge.allCases {
            grid.configure(model: model, editing: true, light: false, open: { _ in }, heightChanged: { _ in })
            let frame = grid.cards[.cpu]!.frame, start = frame.center
            let delta = CGSize(width: edge.rawValue.contains("w") ? -60 : 60, height: edge.rawValue.contains("n") ? -60 : 60)
            grid.begin(id: .cpu, event: mouse(start), edge: edge)
            grid.move(event: mouse(CGPoint(x: start.x + delta.width, y: start.y + delta.height)))
            check(grid.isInteracting, "\(edge.rawValue) begins a live native resize")
            let card = grid.layoutValue.cards.first { $0.id == .cpu }!
            check(card.columns == 8 && card.rows == 5, "\(edge.rawValue) snaps to a readable content preset")
            grid.cancelInteraction()
            check(!grid.isInteracting && grid.layoutValue == model.dashboardLayout && grid.cards[.cpu]?.alphaValue == 1, "\(edge.rawValue) cancellation restores layout and removes ghost")
        }
        let start = grid.cards[.cpu]!.frame.center
        grid.begin(id: .cpu, event: mouse(start), edge: .e)
        grid.move(event: mouse(CGPoint(x: start.x + 60, y: start.y)))
        grid.end(event: mouse(CGPoint(x: start.x + 60, y: start.y)))
        check(model.dashboardLayout.cards.first { $0.id == .cpu }?.columns == 8, "completed native resize persists")
        model.undoLayoutChange()
        grid.configure(model: model, editing: true, light: false, open: { _ in }, heightChanged: { _ in })
        grid.begin(id: .cpu, event: mouse(grid.cards[.cpu]!.frame.center), edge: nil)
        grid.move(event: mouse(CGPoint(x: 20, y: 20)))
        check(grid.isInteracting && grid.layoutValue.cards.first?.id == .cpu, "edit drag inserts card while other cards make room")
        grid.cancelInteraction()
        check(model.dashboardLayout == original && grid.cards.values.allSatisfy { $0.alphaValue == 1 }, "drag cancellation restores all tiles")
        grid.keyboardResize(.memory, horizontal: true, growing: true)
        check(model.dashboardLayout.cards.first { $0.id == .memory }?.columns == 6, "keyboard resizing uses the same size presets")
        model.undoLayoutChange()
        grid.frame.size.width = 1360
        grid.configure(model: model, editing: true, light: false, minimumHeight: 740, expanded: true, open: { _ in }, heightChanged: { _ in })
        grid.layoutSubtreeIfNeeded()
        check(grid.cards[.profile]?.frame.height == 112 && [DeviceCardID.memory, .storage, .thermal].allSatisfy { grid.cards[$0]?.frame.height == 200 }, "wide view keeps profile and hardware summaries at content height")
        check(grid.cards[.cpu]?.frame.height == 272 && grid.cards[.processes]?.frame.height == 272 && grid.cards[.network] == nil && grid.cards[.traffic] == nil, "wide view grows only useful CPU and process content without reviving hidden network cards")
        let hideButton = grid.cards[.cpu]!.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "隐藏CPU 使用率" }
        check(hideButton?.frame.width == 28, "wide view preserves the shared 28-point icon target rather than scaling the entire card")
        grid.frame.size.width = 728
        grid.configure(model: model, editing: false, light: false, open: { _ in }, heightChanged: { _ in })
        grid.layoutSubtreeIfNeeded()
        check(model.dashboardLayout == original && grid.cards[.processes]?.frame.width == 728, "compact projection preserves preferences and gives processes a full-width row")
        grid.detachObservers()
        // Exercise the real read-only sampler separately from deterministic fixtures.
        // No main window or network page is visited: Mini is the only consumer.
        let miniOpenedAt = Date()
        model.setWindowVisible(false)
        model.setQuickSummaryVisible(true)
        model.start(interval: 1)
        let firstSamplesDeadline = ContinuousClock.now.advanced(by: .seconds(8))
        while (model.history.count < 2 || model.snapshot.performanceSampledAt == nil) && ContinuousClock.now < firstSamplesDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        check(!model.isWindowVisible && model.history.count >= 2, "Mini alone records real trend samples before any workbench page is opened")
        let initialSegment = model.history.last?.allNetworkSegment, initialDate = model.history.last?.date
        model.setWindowVisible(true); model.setWindowVisible(false)
        let continuedDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while model.history.last?.date == initialDate && ContinuousClock.now < continuedDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        check(initialSegment != nil && model.history.last?.allNetworkSegment == initialSegment && model.history.last?.date != initialDate,
              "closing the workbench preserves the independent Mini sampling segment")
        let filteredSegment = model.history.last?.selectedNetworkSegment, beforeSelection = model.history.last?.date
        let cpuSegment = model.history.last?.segment
        model.setSelectedInterfaces([])
        let selectedDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (model.history.last?.date == beforeSelection || model.history.last?.selectedNetworkSegment == filteredSegment
               || model.selectedInterfaceIDs != [] || model.snapshot.network.downloadBytesPerSecond != nil) && ContinuousClock.now < selectedDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        check(initialSegment != nil && model.history.last?.allNetworkSegment == initialSegment
              && model.history.last?.selectedNetworkSegment != filteredSegment && model.history.last?.date != beforeSelection
              && model.history.last?.segment == cpuSegment
              && model.selectedInterfaceIDs == [] && model.snapshot.network.downloadBytesPerSecond == nil,
              "changing the interface filter starts only its own segment and preserves CPU and all-network history")
        let beforeAutomatic = model.history.last?.date
        model.setSelectedInterfaces(nil)
        let automaticDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (model.history.last?.date == beforeAutomatic || model.selectedInterfaceIDs != nil) && ContinuousClock.now < automaticDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        check(model.selectedInterfaceIDs == nil && model.history.last?.allNetworkSegment == initialSegment && model.history.last?.date != beforeAutomatic,
              "restoring automatic interface selection also leaves the Mini network segment continuous")
        let hiddenAfter = model.history.last?.date
        model.setQuickSummaryVisible(false)
        let backgroundDeadline = ContinuousClock.now.advanced(by: .seconds(14))
        while model.history.last?.date == hiddenAfter && ContinuousClock.now < backgroundDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        check(model.history.last?.date != hiddenAfter && model.history.last?.segment == cpuSegment
              && model.history.last?.allNetworkSegment == initialSegment,
              "CPU and network history continue at background cadence without a visible consumer")
        let resumedAfter = model.history.last?.date
        model.setQuickSummaryVisible(true)
        let resumedDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while model.history.last?.date == resumedAfter && ContinuousClock.now < resumedDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        check(initialSegment != nil && model.history.last?.allNetworkSegment == initialSegment && model.history.last?.date != resumedAfter
              && model.history.last?.segment == cpuSegment,
              "restoring an active consumer changes cadence without splitting the live series")
        let mini = WorkbenchMiniDeviceData(snapshot: model.snapshot, openedAt: miniOpenedAt, history: model.history)
        check(mini.networkPoints.count >= 2 && mini.networkPoints.allSatisfy { $0.date >= Date().addingTimeInterval(-61) },
              "Mini's sixty-second projection receives independently collected real history")
        model.stop()
        let s = model.snapshot
        check(s.sampledAt != nil && s.memory != nil && s.physicalCPUCount > 0, "real CPU / memory / identity sampler returns data")
        check(!s.processes.isEmpty && s.processes.allSatisfy { $0.startedMicroseconds > 0 && $0.ownerUID != nil }, "real process sampler captures start identities and ownership")
        check(s.processes.first { $0.pid == getpid() }.map { !DeviceProcessActions.isAllowed($0, currentUID: getuid(), currentPID: getpid()) } ?? false, "real own process remains protected from termination")
        let realGroups = DeviceProcessExplorer.groups(s.processes, grouped: true, filter: .all, query: "", sort: .cpu, ascending: false)
        check(realGroups.reduce(0) { $0 + $1.processes.count } == s.processes.count, "real app grouping preserves every readable process without pagination")
        check(s.cpuTemperature.map { (0..<130).contains($0) } ?? true, "temperature is valid or explicitly unavailable")
        check(s.thermalSampledAt != nil && s.thermalPresentation().title != "读取中", "a completed real thermal read leaves initialization even when a sensor is unavailable")
        check(s.fanRPM?.allSatisfy { $0.map { (0...20000).contains($0) } ?? true } ?? true, "fan values preserve unavailable versus zero RPM")
        print("SENSOR EVIDENCE cpu=\(s.cpuTemperature.map { String(format:"%.1f",$0) } ?? "unavailable") gpu=\(s.gpuTemperature.map { String(format:"%.1f",$0) } ?? "unavailable") fans=\(s.fanRPM?.map { $0.map { String(Int($0)) } ?? "unavailable" }.joined(separator:",") ?? "unavailable") source=\(s.sensorSource)")
        print("Device module checks: \(count-failures)/\(count) passed")
        return failures
    }
    private static func mouse(_ point: CGPoint) -> NSEvent { NSEvent.mouseEvent(with:.leftMouseDragged, location:point, modifierFlags:[], timestamp:0, windowNumber:0, context:nil, eventNumber:0, clickCount:1, pressure:1)! }
}
private extension CGRect { var center: CGPoint { CGPoint(x:midX,y:midY) } }

/// Exercises the complete production AppKit card hit target, keyboard and AX
/// activation. Detail arrows are absent; edit controls remain separate.
@MainActor enum DeviceCardActionInteractionChecks {
    static func run() async -> (count: Int, failures: Int) {
        var count = 0, failures = 0
        func check(_ value: Bool, _ message: String) {
            count += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL") \(message)")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deskden-device-action-\(UUID().uuidString)")
        let model = DeviceStatusModel(dataDirectory: directory)
        let previousKey = NSApp.keyWindow, previousMain = NSApp.mainWindow
        let previousPointer = CGEvent(source: nil)?.location
        let previousCursor = ButtonCursorPolicy.shared.preference
        let window = NativeUIFixtureWindow(contentRect: NSRect(x: 100, y: 100, width: 864, height: 650), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.acceptsMouseMovedEvents = true
        let grid = DeviceDashboardNSView(frame: NSRect(x: 0, y: 0, width: 864, height: 650))
        window.contentView = grid
        var opened: [DeviceCardID] = []
        grid.configure(model: model, editing: false, light: false, theme: .qingbiMist, open: { opened.append($0) }, heightChanged: { _ in })
        defer {
            grid.detachObservers(); grid.cancelInteraction()
            window.orderOut(nil); window.contentView = nil; window.close()
            ButtonCursorPolicy.shared.apply(previousCursor)
            if let previousPointer { postPointer(previousPointer) }
            if let previousMain, previousMain.isVisible { previousMain.makeMain() }
            if let previousKey, previousKey.isVisible { previousKey.makeKey() }
            try? FileManager.default.removeItem(at: directory)
        }
        let mounted = await NativeUIFixtureWindow.prepare(window: window) { grid.cards.count == 6 }
        check(mounted, "native card-action fixture mounts the production six-card dashboard")
        guard mounted, let tile = grid.cards[.cpu],
              let hideButton = tile.subviews.compactMap({ $0 as? DeviceCardActionButton }).first(where: { $0.accessibilityIdentifier() == "fc.device.card.cpu.hide" }) else {
            check(false, "production CPU card and its separate edit-only hide control are available")
            return (count, failures)
        }
        let savedLayout = model.dashboardLayout
        ButtonCursorPolicy.shared.apply(.pointingHand)
        await movePointer(to: NSPoint(x: 4, y: 4), in: window)
        check(hideButton.isHidden, "native card has no visible detail arrow or hide control in ordinary mode")
        await movePointer(to: tile.convert(NSPoint(x: 40, y: 90), to: nil), in: window)
        window.makeFirstResponder(tile)
        check(hideButton.isHidden && tile.subviews.compactMap { $0 as? NSButton }.allSatisfy(\.isHidden),
              "hovering or keyboard-focusing a card does not restore a duplicate corner action")
        for light in [false, true] {
            grid.configure(model: model, editing: false, light: light, theme: .qingbiMist, open: { opened.append($0) }, heightChanged: { _ in })
            grid.layoutSubtreeIfNeeded()
            await movePointer(to: tile.convert(NSPoint(x: 40, y: 90), to: nil), in: window)
            let originalFrame = tile.frame
            let paddingPoint = tile.convert(NSPoint(x: tile.bounds.width - 20, y: 24), to: nil)
            await movePointer(to: paddingPoint, in: window)
            check(tile.frame == originalFrame && tile.subviews.compactMap { $0 as? NSButton }.allSatisfy(\.isHidden),
                  "native \(light ? "light" : "dark") corner hover preserves layout without showing a detail button")
            let actualCursor = NSCursor.currentSystem
            check(actualCursor?.hotSpot == NSCursor.pointingHand.hotSpot && actualCursor?.image.tiffRepresentation == NSCursor.pointingHand.image.tiffRepresentation,
                  "native \(light ? "light" : "dark") whole-card padding displays the configured pointing-hand cursor")
            capture(grid, name: light ? "light" : "dark")
            let before = opened.count
            click(at: paddingPoint, in: window)
            try? await Task.sleep(for: .milliseconds(80))
            check(opened.count == before + 1 && opened.last == .cpu, "native \(light ? "light" : "dark") former arrow area routes exactly one whole-card CPU action")
            let beforeBody = opened.count
            click(at: tile.convert(NSPoint(x: 24, y: 90), to: nil), in: window)
            try? await Task.sleep(for: .milliseconds(80))
            check(opened.count == beforeBody + 1 && opened.last == .cpu,
                  "native \(light ? "light" : "dark") card body opens its single destination without requiring the arrow")
        }
        for code: UInt16 in [36, 49] {
            window.makeFirstResponder(tile)
            let beforeKey = opened.count
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: code == 36 ? "\r" : " ", charactersIgnoringModifiers: code == 36 ? "\r" : " ", isARepeat: false, keyCode: code) {
                NSApp.sendEvent(event)
            }
            check(opened.count == beforeKey + 1 && opened.last == .cpu,
                  "the whole native card opens once with \(code == 36 ? "Return" : "Space")")
        }
        let beforeAccessiblePress = opened.count
        check(tile.accessibilityPerformPress() && opened.count == beforeAccessiblePress + 1 && opened.last == .cpu,
              "the whole native card exposes its destination as an accessibility press action")
        for card in grid.cards.values {
            let point = card.convert(NSPoint(x: 24, y: 50), to: nil)
            let before = opened.count
            mouse(.leftMouseDown, at: point, in: window)
            mouse(.leftMouseDragged, at: NSPoint(x: point.x + 1, y: point.y + 1), in: window)
            // A sample arriving between down/up must not reset the click.
            grid.configure(model: model, editing: false, light: true, theme: .qingbiMist,
                           open: { opened.append($0) }, heightChanged: { _ in })
            mouse(.leftMouseUp, at: NSPoint(x: point.x + 1, y: point.y + 1), in: window)
            check(opened.count == before + 1 && opened.last == card.id,
                  "\(card.id.rawValue) opens once despite pointer jitter and a data redraw between down/up")
            check(card.acceptsFirstMouse(for: nil) && (card.layer?.borderWidth ?? 0) == 0,
                  "\(card.id.rawValue) accepts the first click without painting a green focus border")
        }
        let point = tile.convert(NSPoint(x: 24, y: 90), to: nil)
        let beforeDrag = opened.count
        mouse(.leftMouseDown, at: point, in: window)
        mouse(.leftMouseDragged, at: NSPoint(x: point.x + 16, y: point.y), in: window)
        mouse(.leftMouseUp, at: NSPoint(x: point.x + 16, y: point.y), in: window)
        check(opened.count == beforeDrag, "a deliberate card drag is still cancelled instead of navigating")
        mouse(.leftMouseDown, at: point, in: window)
        mouse(.leftMouseUp, at: tile.convert(NSPoint(x: -2, y: -2), to: nil), in: window)
        check(opened.count == beforeDrag, "releasing outside the pressed card does not navigate")
        check(model.dashboardLayout == savedLayout && !grid.isInteracting && !model.isSampling,
              "native detail clicks preserve layout and never start a drag or sensor sampling")
        grid.configure(model: model, editing: true, light: false, theme: .qingbiMist, open: { opened.append($0) }, heightChanged: { _ in })
        grid.layoutSubtreeIfNeeded()
        check(!hideButton.isHidden && hideButton.frame.size == NSSize(width: 28, height: 28),
              "edit mode keeps the separate compact hide control")
        check(!tile.accessibilityPerformPress(), "editing a card cannot accidentally open its detail through AX")
        hideButton.isEnabled = false
        await movePointer(to: tile.convert(NSPoint(x: 40, y: 90), to: nil), in: window)
        let disabledStrip = hideButton.convert(NSRect(x: 3, y: 10, width: 3, height: 8), to: grid)
        let disabledNormal = pixels(in: disabledStrip, view: grid)
        let disabledPoint = hideButton.convert(NSPoint(x: 3, y: 14), to: nil)
        await movePointer(to: disabledPoint, in: window)
        let beforeDisabled = opened.count
        click(at: disabledPoint, in: window)
        check(!changed(disabledNormal, pixels(in: disabledStrip, view: grid)) && opened.count == beforeDisabled && model.dashboardLayout == savedLayout,
              "disabled edit hide control neither highlights, hides a card nor opens details from its padding")
        hideButton.isEnabled = true
        print("Native device card-action checks: \(count - failures)/\(count) passed")
        return (count, failures)
    }
    private static func pixels(in rect: NSRect, view: NSView) -> [UInt8]? {
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect), let bytes = bitmap.bitmapData else { return nil }
        view.cacheDisplay(in: rect, to: bitmap)
        return Array(UnsafeBufferPointer(start: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh))
    }
    private static func changed(_ before: [UInt8]?, _ after: [UInt8]?) -> Bool {
        guard let before, let after, before.count == after.count else { return false }
        return zip(before, after).filter { abs(Int($0) - Int($1)) > 2 }.count >= 8
    }
    private static func click(at point: NSPoint, in window: NSWindow) {
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: false); NSApp.sendEvent(down)
    }
    private static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
        NSApp.sendEvent(event)
    }
    private static func postPointer(_ point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    private static func movePointer(to point: NSPoint, in window: NSWindow) async {
        let screen = window.convertPoint(toScreen: point)
        postPointer(CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y))
        try? await Task.sleep(for: .milliseconds(140))
    }
    private static func capture(_ view: NSView, name: String) {
        guard let path = ProcessInfo.processInfo.environment["DESKDEN_HOVER_VISUAL_DIR"],
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try? data.write(to: output.appendingPathComponent("device-detail-hover-" + name + ".png"))
    }
}

/// Uses the existing native-workbench window whose accessibility tree is already
/// mounted. The production child's actual Binding is inspected, not mouse input.
@MainActor enum DeviceProcessDialogChecks {
    static func run(model: WorkbenchAppModel, window: NSWindow) async -> (count: Int, failures: Int) {
        #if DEBUG
        var count = 0, failures = 0
        func check(_ value: Bool, _ message: String) {
            count += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL") \(message)")
        }
        guard let root = window.contentView, !model.modals.isPresented, !model.confirmingQuit else {
            check(false, "process-state checks require the already mounted isolated workbench without another modal")
            return (count, failures)
        }
        let started = Date(timeIntervalSince1970: 1_790_000_000)
        let syntheticPath = FileManager.default.temporaryDirectory.appendingPathComponent("Synthetic-device-modal.app")
        let application = DeviceProcessApplication(bundlePath: syntheticPath.path,
            bundleIdentifier: "com.example.device-dialog.synthetic", name: "Synthetic application",
            executablePath: syntheticPath.appendingPathComponent("Contents/MacOS/Synthetic").path)
        let process = DeviceProcess(pid: 999_991, name: application.name, executablePath: application.executablePath,
            cpuPercent: 1, residentBytes: 900_000_000, threadCount: 2, sampledAt: started,
            startedMicroseconds: 123_456, parentPID: 1, ownerUID: getuid(), application: application)
        let inspection = DeviceProcessDialogInspection(), modalID = UUID()
        var activeRequestID: UUID?, executions: [DeviceProcessActionRequest] = [], forceRequests = 0
        defer { activeRequestID = nil; model.modals.remove(modalID) }
        func present(_ request: DeviceProcessActionRequest) {
            activeRequestID = request.id
            let dismiss = { activeRequestID = nil; model.modals.remove(modalID) }
            let dialog = DeviceProcessActionDialog(request: request, memoryFocused: true, dismiss: dismiss,
                force: { forceRequests += 1 }, perform: { executions.append($0) }, inspection: inspection)
            model.modals.present(id: modalID, parentID: nil, width: 470, content: AnyView(dialog.id(request.id)),
                requestDismiss: dismiss, isStillPresented: { activeRequestID == request.id }, invalidate: { activeRequestID = nil })
        }
        let request = DeviceProcessActionRequest(name: application.name, processes: [process], mode: .quit, wholeApplication: true)
        present(request)
        let mounted = await CachedDialogCheckAccessibility.pump(window) {
            inspection.consent != nil && model.modals.top != nil && CachedDialogCheckAccessibility.enabled("device-process-quit-confirm", in: root) == false
        }
        let presentationID = model.modals.top?.id
        if !mounted { print("DETAIL process-consent mounted-state " + CachedDialogCheckAccessibility.describe(window: window, coordinator: model.modals)) }
        check(mounted && inspection.requestID == request.id && model.modals.presentations.count == 1 && model.modals.top?.width == 470,
              "the mounted production process confirmation starts with its actual execute button disabled")
        inspection.consent?.wrappedValue = true
        let acknowledged = await CachedDialogCheckAccessibility.pump(window) { CachedDialogCheckAccessibility.enabled("device-process-quit-confirm", in: root) == true }
        check(acknowledged && inspection.consent?.wrappedValue == true && model.modals.top?.id == presentationID && inspection.requestID == request.id,
              "changing the mounted child's real acknowledgement Binding enables its native execute button within the same cached modal")
        inspection.consent?.wrappedValue = false
        let revoked = await CachedDialogCheckAccessibility.pump(window) { CachedDialogCheckAccessibility.enabled("device-process-quit-confirm", in: root) == false }
        check(revoked && inspection.consent?.wrappedValue == false && model.modals.top?.id == presentationID && inspection.requestID == request.id,
              "revoking the mounted child's real acknowledgement Binding disables execution without replacing the confirmation")
        check(executions.isEmpty && forceRequests == 0 && !model.device.isSampling,
              "mounted process-state checks never request a real or simulated process exit")
        model.modals.dismissTop()
        _ = await CachedDialogCheckAccessibility.pump(window) { model.modals.presentations.isEmpty && inspection.requestID == nil }
        let next = DeviceProcessActionRequest(name: application.name, processes: [process], mode: .quit, wholeApplication: true)
        present(next)
        let reopened = await CachedDialogCheckAccessibility.pump(window) {
            inspection.requestID == next.id && inspection.consent?.wrappedValue == false && CachedDialogCheckAccessibility.enabled("device-process-quit-confirm", in: root) == false
        }
        check(reopened && next.id != request.id && executions.isEmpty,
              "closing and remounting the production process confirmation requires fresh acknowledgement and preserves zero executions")
        model.modals.dismissTop()
        _ = await CachedDialogCheckAccessibility.pump(window) { model.modals.presentations.isEmpty && inspection.requestID == nil }
        return (count, failures)
        #else
        return (0, 0)
        #endif
    }
}

/// Exercise the workbench's actual network page with a disposable ledger.
@MainActor enum NetworkRecordsPageChecks {
    static func run(offscreen: Bool = false) async -> (count: Int, failures: Int) {
        #if DEBUG
        var count = 0, failures = 0
        func check(_ value: Bool, _ message: String) {
            count += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL") \(message)")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deskden-traffic-history-\(UUID().uuidString)")
        let notifications = RecordsPageCheckNotifications()
        let device = DeviceStatusModel(dataDirectory: directory, notifications: notifications)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let first = calendar.date(from: DateComponents(year: 2025, month: 12, day: 24, hour: 12))!
        var accumulator = DeviceTrafficAccumulator(ledger: .init(now: first, timeZone: calendar.timeZone))
        var received: UInt64 = 100
        for offset in 0..<10 {
            let start = calendar.date(byAdding: .day, value: offset, to: first)!
            accumulator.breakContinuity()
            accumulator.ingest(wifi: ["fixture": .init(received: received, sent: 100)], ethernet: [:], at: start, maximumGap: 6)
            received += 1_234_000
            accumulator.ingest(wifi: ["fixture": .init(received: received, sent: 100)], ethernet: [:], at: start.addingTimeInterval(2), maximumGap: 6)
        }
        let latest = calendar.date(byAdding: .day, value: 9, to: first)!
        await device.evaluateMonitoringForChecks(snapshot: DeviceSnapshot(), ledger: accumulator.ledger, at: latest.addingTimeInterval(2))
        let modals = WorkbenchModalCoordinator()
        let sizes = [CGSize(width: 1120, height: 758), CGSize(width: 960, height: 720), CGSize(width: 1728, height: 993)]
        let window = NativeUIFixtureWindow(contentRect: CGRect(origin: .zero, size: sizes[0]), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: DeviceMonitoringFormChecks.networkPage(device, size: sizes[0], light: false, modals: modals))
        let keyBefore = NSApp.keyWindow
        window.contentView = host; window.isReleasedWhenClosed = false; window.center()
        defer {
            window.orderOut(nil); window.close(); device.stop()
            if !offscreen, let keyBefore, keyBefore.isVisible { keyBefore.makeKey() }
            try? FileManager.default.removeItem(at: directory)
        }
        func press(_ id: String) -> Bool {
            guard let object = CachedDialogCheckAccessibility.element(prefix: id, role: .button, in: host) else { return false }
            let selector = NSSelectorFromString("accessibilityPerformPress")
            guard object.responds(to: selector) else { return false }
            typealias Press = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(object.method(for: selector), to: Press.self)(object, selector)
        }
        func rowID(_ date: Date) -> String {
            "network-records-received-" + DeviceNetworkLedger.dayKey(date, calendar: calendar)
        }
        func has(_ id: String) -> Bool { CachedDialogCheckAccessibility.element(prefix: id, in: host) != nil }
        func text(_ id: String) -> String { CachedDialogCheckAccessibility.text(prefix: id, in: host) }
        let action = "fc.action.network.records", back = "fc.network.history.back"
        let ready: Bool
        if offscreen {
            host.frame = CGRect(origin:.zero,size:sizes[0])
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            ready = await CachedDialogCheckAccessibility.pump(window) { has(action) }
        } else { ready = await NativeUIFixtureWindow.prepare(window:window) { has(action) } }
        let opened = ready && press(action)
        let mounted = await CachedDialogCheckAccessibility.pump(window) { has(back) && has(rowID(latest)) }
        check(opened && mounted && !modals.isPresented && text(rowID(latest)).contains(DeviceTrafficDisplay.adaptive(1_234_000)),
              "the real traffic history button opens a child page showing the newest daily reading without a modal")
        guard mounted else { return (count, failures) }

        // The second page goes beyond the current January billing period.
        let next = press("fc.network.history.next")
        let older = await CachedDialogCheckAccessibility.pump(window) { has(rowID(first)) && !has(rowID(latest)) }
        check(next && older, "paging reaches retained daily records outside the current billing cycle")
        let previous = press("fc.network.history.previous")
        let recent = await CachedDialogCheckAccessibility.pump(window) { has(rowID(latest)) }
        check(previous && recent, "returning to the first page restores the newest retained date")
        accumulator.ingest(wifi: ["fixture": .init(received: received + 5_000_000, sent: 100)], ethernet: [:], at: latest.addingTimeInterval(4), maximumGap: 6)
        await device.evaluateMonitoringForChecks(snapshot: DeviceSnapshot(), ledger: accumulator.ledger, at: latest.addingTimeInterval(4))
        let updated = DeviceTrafficDisplay.adaptive(6_234_000)
        let refreshed = await CachedDialogCheckAccessibility.pump(window) { text(rowID(latest)).contains(updated) }
        check(refreshed && !modals.isPresented, "a ledger publication updates the existing daily row without reopening traffic history")
        func select(_ title: String) -> Bool {
            var pending: [NSView] = [host]
            while let view = pending.popLast() {
                if let picker = view as? WBPopUpButton, let index = picker.itemTitles.firstIndex(of: title) {
                    picker.selectItem(at:index)
                    return picker.sendAction(picker.action, to:picker.target)
                }
                pending.append(contentsOf:view.subviews)
            }
            return false
        }
        for (grain,title) in [(NetworkTrafficGrain.month,"逐月汇总"),(.year,"逐年汇总"),(.day,"逐日记录")] {
            let changed = select(title)
            let selected = await CachedDialogCheckAccessibility.pump(window) {
                let rollupID = "network-records-received-" + (grain == .month ? "2026-01":"2026")
                return device.networkHistoryPage.grain == grain && (grain == .day ? has(rowID(latest))
                    : !has(rowID(latest)) && text(rollupID).contains(DeviceTrafficDisplay.adaptive(7_468_000)))
            }
            check(changed && selected, "traffic history selects " + title + " and displays the measured aggregate")
        }
        let cumulative = press("fc.network.history.mode.cumulative")
        let changedMode = await CachedDialogCheckAccessibility.pump(window) { device.networkHistoryPage.mode == .cumulative && has("fc.network.history.matrix") }
        check(cumulative && changedMode, "the annual activity grid switches to cumulative retained readings")
        let weekly = press("fc.network.history.mode.week")
        var isoCalendar = calendar; isoCalendar.firstWeekday = 2; isoCalendar.minimumDaysInFirstWeek = 4
        let monday = isoCalendar.dateInterval(of:.weekOfYear,for:latest)!.start
        let weekID = "fc.network.history.record." + DeviceNetworkLedger.dayKey(monday,calendar:calendar)
        let weeksDisplayed = await CachedDialogCheckAccessibility.pump(window) { device.networkHistoryPage.grain == .week && has(weekID) }
        let weekOpened = weeksDisplayed && press(weekID)
        let daysDisplayed = await CachedDialogCheckAccessibility.pump(window) { device.networkHistoryPage.detail == .week && has(rowID(latest)) }
        check(weekly && weekOpened && daysDisplayed, "a clipped weekly bucket opens the daily records for that week")
        let dayOpened = daysDisplayed && press("fc.network.history.record." + DeviceNetworkLedger.dayKey(latest,calendar:calendar))
        let dayDisplayed = await CachedDialogCheckAccessibility.pump(window) { device.networkHistoryPage.detail == .day }
        let returnedToWeek = dayDisplayed && press(back)
        let weekRestored = await CachedDialogCheckAccessibility.pump(window) { device.networkHistoryPage.detail == .week }
        let returnedToGrid = weekRestored && press(back)
        let gridRestored = await CachedDialogCheckAccessibility.pump(window) { device.networkHistoryPage.detail == nil && device.networkHistoryPage.mode == .week }
        check(dayOpened && returnedToWeek && returnedToGrid && gridRestored, "day and week back actions restore the original weekly heatmap")
        _ = press("fc.network.history.mode.day")
        for size in sizes {
            let appearances: [LauncherAppearance] = offscreen ? LauncherAppearance.allCases.filter { $0 != .system } : [.light,.dark]
            for appearance in appearances {
                let light = appearance.fixedLight ?? false
                host.rootView = DeviceMonitoringFormChecks.networkPage(device, size: size, light: light, modals: modals, appearance: appearance)
                window.setContentSize(size)
                let contained = await CachedDialogCheckAccessibility.pump(window) {
                    guard has(rowID(latest)), let button = CachedDialogCheckAccessibility.element(prefix: back, role: .button, in: host),
                          let row = CachedDialogCheckAccessibility.element(prefix: rowID(latest), in: host) else { return false }
                    let bounds = window.convertToScreen(host.convert(host.bounds, to: nil))
                    return [button, row].allSatisfy { object in
                        guard object.responds(to: NSSelectorFromString("accessibilityFrame")),
                              let frame = object.value(forKey: "accessibilityFrame") as? NSValue else { return false }
                        return frame.rectValue.width > 0 && bounds.contains(frame.rectValue)
                    }
                }
                let name = "network-history-\(Int(size.width))x\(Int(size.height))-\(appearance.rawValue)"
                check(contained, "\(name) lays out its back button and retained traffic row inside the viewport")
                if ProcessInfo.processInfo.environment["DESKDEN_HOVER_VISUAL_DIR"] != nil {
                    check(DeviceMonitoringFormChecks.captureNetworkEvidence(host, name: name), "\(name) exports its native page")
                }
            }
        }
        let returned = press(back)
        let overview = await CachedDialogCheckAccessibility.pump(window) { has(action) && !has(back) }
        check(returned && overview && !modals.isPresented, "the traffic history back action restores the network overview")
        let reopened = press(action)
        let backMounted = await CachedDialogCheckAccessibility.pump(window) { has(back) }
        if offscreen {
            device.navigateBackFromNetworkHistory()
            let left = await CachedDialogCheckAccessibility.pump(window) { has(action) && !has(back) }
            check(reopened && backMounted && left && !window.isVisible && !window.isKeyWindow,
                  "the offscreen route uses the production back handler and never presents a window")
        } else {
            if reopened, backMounted, let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                NSApp.sendEvent(escape)
            }
            let escaped = await CachedDialogCheckAccessibility.pump(window) { has(action) && !has(back) }
            check(reopened && backMounted && escaped, "Escape returns the focused history page to its network overview")
        }
        check(!device.isSampling && notifications.requests == 0 && notifications.deliveries == 0,
              "browsing traffic records uses the saved ledger without starting sensors or requesting permission")
        return (count, failures)
        #else
        return (0, 0)
        #endif
    }
}

/// Called with the already isolated native-workbench fixture and its real shell.
/// It verifies both different non-nil messages in the same retained dialog.
@MainActor enum WorkbenchMessageRefreshChecks {
    static func run(model: WorkbenchAppModel, window: NSWindow) async -> (count: Int, failures: Int) {
        var count = 0, failures = 0
        func check(_ value: Bool, _ message: String) {
            count += 1; if !value { failures += 1 }
            print("\(value ? "PASS" : "FAIL") \(message)")
        }
        guard let root = window.contentView, model.message == nil, !model.modals.isPresented else {
            check(false, "message refresh check requires the isolated shell without another active modal")
            return (count, failures)
        }
        defer { model.message = nil; model.modals.prune() }
        let first = "隔离检查：第一条错误", second = "隔离检查：稍后到达的第二条错误"
        model.message = first
        let mounted = await CachedDialogCheckAccessibility.pump(window) {
            model.modals.top != nil && CachedDialogCheckAccessibility.text(prefix: "workbench-status-message-text", in: root).contains(first)
        }
        let identity = model.modals.top?.id
        check(mounted && model.modals.presentations.count == 1,
              "the real workbench shell mounts its actual first status-message text")
        model.message = second
        let refreshed = await CachedDialogCheckAccessibility.pump(window) {
            let text = CachedDialogCheckAccessibility.text(prefix: "workbench-status-message-text", in: root)
            return text.contains(second) && !text.contains(first)
        }
        check(refreshed && model.modals.top?.id == identity && model.modals.presentations.count == 1,
              "replacing a non-nil error refreshes visible native text within the same cached message modal")
        model.modals.dismissTop()
        let dismissed = await CachedDialogCheckAccessibility.pump(window) { model.message == nil && !model.modals.isPresented }
        check(dismissed, "dismissing the refreshed status message clears the actual model message")
        return (count, failures)
    }
}

@MainActor private enum CachedDialogCheckAccessibility {
    static func element(prefix: String, role: NSAccessibility.Role? = nil, in root: NSView) -> NSObject? {
        var pending: [NSObject] = [root], visited = Set<ObjectIdentifier>()
        while let object = pending.popLast(), visited.count < 4_096 {
            guard visited.insert(ObjectIdentifier(object)).inserted else { continue }
            if object.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               let identifier = object.value(forKey: "accessibilityIdentifier") as? String, identifier.hasPrefix(prefix) {
                if role == nil { return object }
                if object.responds(to: NSSelectorFromString("accessibilityRole")), object.value(forKey: "accessibilityRole") as? String == role?.rawValue { return object }
            }
            if let view = object as? NSView { pending.append(contentsOf: view.subviews) }
            if object.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = object.value(forKey: "accessibilityChildren") as? [NSObject] { pending.append(contentsOf: children) }
        }
        return nil
    }
    static func enabled(_ identifier: String, in root: NSView) -> Bool? {
        guard let object = element(prefix: identifier, role: .button, in: root), object.responds(to: NSSelectorFromString("isAccessibilityEnabled")) else { return nil }
        return object.value(forKey: "accessibilityEnabled") as? Bool
    }
    static func describe(window: NSWindow, coordinator: WorkbenchModalCoordinator) -> String {
        guard let root = window.contentView else { return "no-content-view" }
        var pending: [NSObject] = [root], visited = Set<ObjectIdentifier>(), nodes: [String] = []
        while let object = pending.popLast(), visited.count < 4_096 {
            guard visited.insert(ObjectIdentifier(object)).inserted else { continue }
            func string(_ property: String) -> String {
                object.responds(to: NSSelectorFromString(property)) ? object.value(forKey: property) as? String ?? "" : ""
            }
            let identifier = string("accessibilityIdentifier"), role = string("accessibilityRole")
            if nodes.count < 28 && (!identifier.isEmpty || role == NSAccessibility.Role.button.rawValue || role == NSAccessibility.Role.checkBox.rawValue) {
                nodes.append("\(type(of:object)) id=\(identifier) role=\(role) label=\(string("accessibilityLabel")) value=\(string("accessibilityValue"))")
            }
            if let view = object as? NSView { pending.append(contentsOf: view.subviews) }
            if object.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = object.value(forKey: "accessibilityChildren") as? [NSObject] { pending.append(contentsOf: children) }
        }
        return "policy=\(NSApp.activationPolicy().rawValue) visible=\(window.isVisible) root=\(NSStringFromRect(root.frame)) presentations=\(coordinator.presentations.count) top=\(coordinator.top?.id.uuidString ?? "nil") visited=\(visited.count) nodes=[\(nodes.joined(separator:" | "))]"
    }
    static func text(prefix: String, in root: NSView) -> String {
        var pending: [NSObject] = [root], visited = Set<ObjectIdentifier>(), values: [String] = []
        while let object = pending.popLast(), visited.count < 4_096 {
            guard visited.insert(ObjectIdentifier(object)).inserted else { continue }
            if object.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               let identifier = object.value(forKey: "accessibilityIdentifier") as? String, identifier.hasPrefix(prefix) {
                for property in ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"] where object.responds(to: NSSelectorFromString(property)) {
                    if let value = object.value(forKey: property) as? String { values.append(value) }
                }
            }
            if let view = object as? NSView { pending.append(contentsOf: view.subviews) }
            if object.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = object.value(forKey: "accessibilityChildren") as? [NSObject] { pending.append(contentsOf: children) }
        }
        return values.joined(separator: " ")
    }
    @discardableResult static func pump(_ window: NSWindow, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        repeat {
            window.contentView?.layoutSubtreeIfNeeded()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        return condition()
    }
}
@MainActor private final class RecordsPageCheckNotifications: DeviceNotificationProviding {
    var requests = 0, deliveries = 0
    func permission() async -> DeviceNotificationPermission { .denied }
    func requestPermission() async throws -> Bool { requests += 1; return false }
    func deliver(_ event: DeviceMonitoringEvent, budget: DeviceTrafficBudget, rule: DeviceTemperatureRule) async throws { deliveries += 1 }
}
