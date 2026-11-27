import SwiftUI
import LauncherCore

enum NetworkTrafficActivityMode: String, Hashable, CaseIterable {
    case day = "每天", week = "每周", cumulative = "累计总量"
}

struct NetworkTrafficActivityGrid: View {
    let history: NetworkTrafficHistoryWindow
    let mode: NetworkTrafficActivityMode
    let open: (NetworkTrafficGrain, DateInterval) -> Void
    @Environment(\.workbenchPalette) private var palette
    @State private var hovered: Int?
    @State private var keyboard: Int?
    @FocusState private var focused: Bool
    @State private var width: CGFloat = 520
    private let cells: [Cell]
    private let maximum: UInt64

    init(history: NetworkTrafficHistoryWindow, mode: NetworkTrafficActivityMode,
         open: @escaping (NetworkTrafficGrain, DateInterval) -> Void) {
        self.history = history; self.mode = mode; self.open = open
        let cells = Self.makeCells(history: history, mode: mode)
        self.cells = cells
        maximum = max(1, cells.compactMap { $0.value?.totalBytes }.max() ?? 0)
    }

    private struct Cell {
        let date: Date
        let range: DateInterval
        let value: DeviceNetworkDay?
        let archive: Bool
        let column: Int
        let row: Int
    }
    private struct Layout {
        let side: CGFloat
        let gap: CGFloat
        let weekly: Bool
        var stride: CGFloat { side + gap }
        var height: CGFloat { stride * 7 - gap }
        func rect(_ cell: Cell) -> CGRect {
            CGRect(x: CGFloat(cell.column) * stride, y: CGFloat(cell.row) * stride,
                   width: side, height: weekly ? height : side)
        }
        func hit(_ point: CGPoint, cells: [Cell]) -> Int? {
            guard stride > 0, point.x >= 0, point.y >= 0 else { return nil }
            let column = Int(point.x / stride), row = weekly ? 0 : Int(point.y / stride)
            return cells.firstIndex { $0.column == column && $0.row == row && rect($0).contains(point) }
        }
    }
    private static func makeCells(history: NetworkTrafficHistoryWindow, mode: NetworkTrafficActivityMode) -> [Cell] {
        let calendar = history.calendar
        guard let first = history.days.first else { return [] }
        let start = calendar.dateInterval(of: .weekOfYear, for: first.id)!.start
        let offset = calendar.dateComponents([.day], from: start, to: first.id).day ?? 0
        if mode == .week {
            let records = Dictionary(uniqueKeysWithValues: (history.rows[.week] ?? []).map { ($0.id, $0.value) })
            return stride(from: 0, to: history.days.count + offset, by: 7).map { pos in
                let key = calendar.date(byAdding: .day, value: pos, to: start)!
                let span = history.clippedRange(.week, at: key)
                let slice = history.days[max(0,pos - offset)..<min(history.days.count,pos + 7 - offset)]
                return Cell(date: key, range: span, value: records[key], archive: slice.contains(where: \.isArchived), column: pos / 7, row: 0)
            }
        }
        return history.days.enumerated().map { index, day in
            let pos = index + offset
            return Cell(date: day.id, range: history.clippedRange(.day, at: day.id),
                        value: mode == .cumulative ? day.cumulative : day.value, archive: day.isArchived,
                        column: pos / 7, row: pos % 7)
        }
    }

    var body: some View {
        let all = cells
        let columns = max(1,(all.last?.column ?? 0) + 1)
        let gap: CGFloat = width < 500 ? 1.5 : 3
        let side = min(20, max(1, (width - CGFloat(columns - 1) * gap) / CGFloat(columns)))
        let layout = Layout(side: side, gap: gap, weekly: mode == .week)
        let active = hovered ?? (focused ? keyboard ?? lastMeasured(all) : nil)
        let activeCell = active.flatMap { all.indices.contains($0) ? all[$0] : nil }
        VStack(alignment: .leading, spacing: 6) {
            plot(all: all, layout: layout, maximum: maximum, activeCell: activeCell)
            monthLabels(layout: layout)
            ViewThatFits(in: .horizontal) {
                HStack { legendCaption; Spacer(minLength: 6); legend }
                VStack(alignment: .leading, spacing: 4) { legendCaption; legend }
            }.font(.system(size: 10)).foregroundStyle(palette.muted)
        }
        .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } })
        .onChange(of: mode) { _,_ in hovered = nil; keyboard = nil }
        .onChange(of: history.range) { _,_ in hovered = nil; keyboard = nil }
    }
    private func positionedCallout(_ cell: Cell, anchor: CGRect, available: CGFloat) -> some View {
        let center = anchor.midX
        let top = anchor.minY
        return callout(cell)
            .alignmentGuide(HorizontalAlignment.leading) { (dimensions: ViewDimensions) -> CGFloat in
                let maximum = max(CGFloat.zero, available - dimensions.width)
                let requested = max(CGFloat.zero, center - dimensions.width * 0.5)
                return -min(maximum, requested)
            }
            .alignmentGuide(VerticalAlignment.top) { (dimensions: ViewDimensions) -> CGFloat in
                dimensions.height + 5 - top
            }
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func plot(all: [Cell], layout: Layout, maximum: UInt64, activeCell: Cell?) -> some View {
        let side = layout.side
        return Canvas { context, _ in
                for cell in all {
                    let rect = layout.rect(cell)
                    let tiles = mode == .week ? 7 : 1
                    let count = cell.value.map { Int(ceil(Double($0.totalBytes) / Double(maximum) * Double(tiles))) } ?? 0
                    let level = cell.value.map { min(4, max(0, Int(ceil(Double($0.totalBytes) / Double(maximum) * 4)))) }
                    for row in 0..<tiles {
                        let box = CGRect(x: rect.minX, y: rect.minY + CGFloat(row) * layout.stride, width: side, height: side)
                        let path = Path(roundedRect: box, cornerRadius: min(3,side/4))
                        if let level, row >= tiles - count {
                            context.fill(path, with: .color(palette.activityFill(level: level)))
                        } else if level == 0 && row == tiles - 1 {
                            context.fill(path, with: .color(palette.activityFill(level: 0)))
                            context.stroke(path, with: .color(palette.secondary), lineWidth: 1)
                        } else {
                            context.fill(path, with: .color(palette.muted.opacity(0.13)))
                        }
                    }
                }
                if let activeCell {
                    let rect = layout.rect(activeCell).insetBy(dx: 0.5, dy: 0.5)
                    context.stroke(Path(roundedRect: rect, cornerRadius: min(3,side/4)), with: .color(palette.text), lineWidth: 1.5)
                }
            }
            .frame(height: layout.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hovered = layout.hit(point, cells: all)
                case .ended: hovered = nil
                }
            }
            .gesture(SpatialTapGesture().onEnded { event in
                guard let index = layout.hit(event.location, cells: all) else { return }
                keyboard = index
                activate(all[index])
            })
            .focusable().focused($focused)
            .onMoveCommand { direction in
                let start = keyboard.flatMap { all.indices.contains($0) ? $0 : nil } ?? lastMeasured(all) ?? 0
                let step: Int
                switch direction {
                case .left: step = mode == .week ? -1 : -7
                case .right: step = mode == .week ? 1 : 7
                case .up: step = -1
                case .down: step = 1
                default: return
                }
                if !all.isEmpty { hovered = nil; keyboard = max(0,min(all.count - 1,start + step)) }
            }
            .onKeyPress(keys: [.return, .space]) { _ in
                guard let index = keyboard ?? lastMeasured(all), all.indices.contains(index) else { return .ignored }
                activate(all[index]); return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("流量活动，" + mode.rawValue)
            .accessibilityValue(activeCell.map(description) ?? (lastMeasured(all).map { description(all[$0]) } ?? "未采集"))
            .accessibilityHint("使用方向键浏览，回车打开记录。")
            .accessibilityAdjustableAction { direction in
                guard !all.isEmpty else { return }
                let index = keyboard ?? lastMeasured(all) ?? 0
                keyboard = max(0,min(all.count - 1,index + (direction == .increment ? 1 : -1)))
                focused = true
            }
            .accessibilityAction {
                if let index = keyboard ?? lastMeasured(all), all.indices.contains(index) { activate(all[index]) }
            }
            .accessibilityIdentifier("fc.network.history.matrix")
            .overlay(alignment: .topLeading) {
                if let cell = activeCell {
                    positionedCallout(cell, anchor: layout.rect(cell), available: width)
                }
            }
    }

    private func activate(_ cell: Cell) {
        if cell.value != nil { hovered = nil; open(mode == .week ? .week : .day,cell.range) }
    }
    private func lastMeasured(_ all: [Cell]) -> Int? { all.lastIndex { $0.value != nil } }
    private func label(_ cell: Cell) -> String {
        if mode == .week {
            return WorkbenchDateText.range(cell.range.start, cell.range.end.addingTimeInterval(-1), calendar: history.calendar)
        }
        return (mode == .cumulative ? "累计至 " : "") + WorkbenchDateText.full(cell.date, calendar: history.calendar)
    }
    private func description(_ cell: Cell) -> String {
        guard let v = cell.value else { return label(cell) + (cell.archive ? "，仅有月度归档" : "，未采集") }
        return "\(label(cell))，下载 \(DeviceTrafficDisplay.adaptive(v.received))，上传 \(DeviceTrafficDisplay.adaptive(v.sent))，合计 \(DeviceTrafficDisplay.adaptive(v.totalBytes))，有效采集 \(DeviceFormat.duration(v.coveredSeconds))"
    }
    private func callout(_ cell: Cell) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label(cell)).fontWeight(.medium)
            if let v = cell.value {
                Grid(alignment:.leading,horizontalSpacing:10,verticalSpacing:2) {
                    ForEach([("下载", DeviceTrafficDisplay.adaptive(v.received)), ("上传", DeviceTrafficDisplay.adaptive(v.sent)),
                             ("合计", DeviceTrafficDisplay.adaptive(v.totalBytes)), ("有效采集", DeviceFormat.duration(v.coveredSeconds))], id: \.0) { item in
                        GridRow { Text(item.0).foregroundStyle(palette.secondary); Text(item.1).gridColumnAlignment(.trailing) }
                    }
                }
            } else { Text(cell.archive ? "仅有月度归档" : "未采集") }
        }.font(.system(size:11)).monospacedDigit().padding(7).fixedSize()
            .background(WorkbenchMaterialSurface(kind:.panel,radius:8))
    }
    private func monthLabels(layout: Layout) -> some View {
        let calendar = history.calendar
        let first = history.range.start
        let monthDays = history.days.filter { $0.id == first || calendar.component(.day,from:$0.id) == 1 }
        let gridStart = calendar.dateInterval(of:.weekOfYear,for:first)!.start
        return ZStack(alignment:.topLeading) {
            ForEach(monthDays) { item in
                let days = calendar.dateComponents([.day],from:gridStart,to:item.id).day ?? 0
                Text("\(calendar.component(.month,from:item.id))月").fixedSize()
                    .offset(x:min(CGFloat(days / 7)*layout.stride,max(0,width-25)))
            }
        }.font(.system(size:10)).foregroundStyle(palette.muted).frame(maxWidth:.infinity,alignment:.leading).frame(height:14)
    }
    private var legendCaption: some View {
        Text(mode == .day ? "每格一天 · 周一至周日" : mode == .week ? "每列一周 · 方格高度表示周合计" : "从本期首日起累计至各记录日")
    }
    private var legend: some View {
        HStack(spacing:3) {
            RoundedRectangle(cornerRadius:2).fill(palette.muted.opacity(0.13)).frame(width:7,height:7); Text("未采集")
            RoundedRectangle(cornerRadius:2).strokeBorder(palette.secondary).frame(width:7,height:7).padding(.leading,4); Text("0 B")
            Text("少").padding(.leading,6)
            ForEach(1...4,id:\.self) { level in RoundedRectangle(cornerRadius:2).fill(palette.activityFill(level:level)).frame(width:7,height:7) }
            Text("多")
        }
    }
}
