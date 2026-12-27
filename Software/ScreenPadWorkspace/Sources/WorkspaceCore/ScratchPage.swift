import Foundation

/// Canvas coordinates are independent of display scale. The page keeps its aspect ratio on resize.
package struct PageLayout {
    package static let paper = Rect(0, 0, 960, 320)
    package let frame: Rect
    package let scale: Double

    package init?(in bounds: Rect) {
        guard bounds.valid else { return nil }
        let sheet = Self.paper
        scale = min(bounds.width / sheet.width, bounds.height / sheet.height)
        let w = sheet.width * scale
        let h = sheet.height * scale
        frame = Rect(bounds.x + (bounds.width - w) / 2, bounds.y + (bounds.height - h) / 2, w, h)
    }

    package func point(at local: Point) -> Point? {
        guard frame.contains(local) else { return nil }
        let p = Point((local.x - frame.x) / scale, (local.y - frame.y) / scale)
        return Self.paper.contains(p) ? p : nil
    }

    package func local(_ p: Point) -> Point {
        Point(frame.x + scale * p.x, frame.y + scale * p.y)
    }

    /// Window frames include the title bar. Leave room around the window and above Workspace's bar.
    package static func window(in area: Rect) -> Rect? {
        guard area.valid, area.width >= 616, area.height >= 276 else { return nil }
        let width = min(1_320, area.width - 16, max(600, (area.height - 146) * 3 + 24))
        let height = min(width / 3 + 130, area.height - 16)
        return Rect(area.x + (area.width - width) / 2, area.y + (area.height - height) / 2, width, height)
    }
}

/// A single ephemeral page. Only a draft knows the event source. Completed marks keep geometry and width.
package struct ScratchPage {
    package static let strokeLimit = 256
    package static let pointLimit = 16_384
    package static let draftLimit = 2_048

    package enum Tool: String, CaseIterable {
        case fine = "Fine"
        case bold = "Bold"
        case accent = "Accent"

        var width: Double {
            switch self {
            case .fine: return 2.5
            case .bold: return 5
            case .accent: return 4
            }
        }
    }

    package struct Mark: Equatable {
        package let point: Point
        package let width: Double
    }

    package struct Stroke: Equatable {
        package let tool: Tool
        package fileprivate(set) var marks: [Mark]
    }

    package enum Source: Equatable {
        case pointer
        case tablet(Int)
        case keyboard
    }
    package enum Action {
        case down(Source, Point, Double?)
        case drag(Source, Point, Double?)
        case up(Source, Point, Double?)
        case pressure(Int, Double)
        case step(Direction)
        case toggle
    }
    package enum Direction { case left, right, up, down }
    package enum Edit {
        case select(Tool)
        case undo, redo, clear
    }
    package enum Result: Equatable {
        case unchanged, drawing, finished, moved, cancelled, unavailable, full, edited
    }

    package private(set) var strokes: [Stroke] = []
    package private(set) var draft: Stroke?
    package private(set) var pointCount = 0
    package private(set) var tool = Tool.fine
    package private(set) var cursor = Point(480, 160)
    package private(set) var showsCursor = false
    private var source: Source?
    private var lastTime: Double?
    private var future: [Stroke] = []
    package var canRedo: Bool { !future.isEmpty }
    package var canUndo: Bool { draft != nil || !strokes.isEmpty }
    package var keyboardDrawing: Bool { source == .keyboard }

    package init() {}

    /// Losing the key window, crossing the page boundary, or changing input mid-stroke drops the draft.
    @discardableResult
    package mutating func cancel() -> Result {
        let changed = draft != nil || showsCursor
        source = nil
        draft = nil
        showsCursor = false
        lastTime = nil
        return changed ? .cancelled : .unchanged
    }

    @discardableResult
    package mutating func edit(_ action: Edit) -> Result {
        let unfinished = draft != nil
        let cancelled = cancel()
        switch action {
        case .clear:
            self = ScratchPage()
        case .undo:
            if unfinished { return cancelled }
            guard let stroke = strokes.popLast() else { return cancelled }
            pointCount -= stroke.marks.count
            future.append(stroke)
        case .redo:
            if unfinished { return cancelled }
            guard let stroke = future.popLast() else { return cancelled }
            pointCount += stroke.marks.count
            strokes.append(stroke)
        case .select(let tool):
            self.tool = tool
        }
        return .edited
    }

    /// Record only fresh view-local actions. No sampled input leaves this object for dispatch or storage.
    @discardableResult
    package mutating func accept(_ action: Action, at time: Double, now: Double, permitted: Bool) -> Result {
        guard permitted, time >= 0, now.isFinite, (0...0.25).contains(now - time),
            lastTime.map({ time >= $0 && time - $0 <= 15 }) ?? true
        else {
            cancel()
            return .unavailable
        }
        switch action {
        case .down(let from, let point, let pressure):
            return begin(from, point, pressure, time)
        case .drag(let from, let point, let pressure):
            return append(from, point, pressure, time)
        case .up(let from, let point, let pressure):
            let result = append(from, point, pressure, time)
            guard result == .drawing || result == .unchanged, let stroke = draft else { return result }
            return finish(stroke, keyboard: from == .keyboard)
        case .pressure(let device, let pressure):
            // AppKit supplies no defined window location for a stand-alone tablet event.
            guard case .tablet(let current) = source, let last = draft?.marks.last else { return .unchanged }
            guard current == device else { return cancel() }
            return append(.tablet(device), last.point, pressure, time)
        case .toggle:
            if source == .keyboard, let stroke = draft { return finish(stroke, keyboard: true) }
            return begin(.keyboard, cursor, nil, time)
        case .step(let direction):
            guard source == nil || source == .keyboard else { return cancel() }
            let sheet = PageLayout.paper
            switch direction {
            case .left: cursor.x = max(8, cursor.x - 8)
            case .right: cursor.x = min(sheet.width - 8, cursor.x + 8)
            case .up: cursor.y = max(8, cursor.y - 8)
            case .down: cursor.y = min(sheet.height - 8, cursor.y + 8)
            }
            showsCursor = true
            guard source != nil else { return .moved }
            return append(.keyboard, cursor, nil, time)
        }
    }

    private mutating func finish(_ stroke: Stroke, keyboard: Bool) -> Result {
        strokes.append(stroke)
        pointCount += stroke.marks.count
        future.removeAll()
        cancel()
        showsCursor = keyboard
        return .finished
    }

    private mutating func begin(_ from: Source, _ point: Point, _ pressure: Double?, _ time: Double) -> Result {
        guard source == nil else { return cancel() }
        guard strokes.count < Self.strokeLimit, pointCount < Self.pointLimit else { return .full }
        source = from
        showsCursor = from == .keyboard
        draft = Stroke(tool: tool, marks: [])
        return append(from, point, pressure, time)
    }

    private mutating func append(_ from: Source, _ point: Point, _ pressure: Double?, _ time: Double) -> Result {
        guard source == from, PageLayout.paper.contains(point) else { return cancel() }
        var width = tool.width
        switch from {
        case .tablet:
            guard let pressure, (0...1).contains(pressure) else { return cancel() }
            // A release can carry zero pressure. Keep the preceding width instead of adding a blob.
            width = pressure == 0 ? draft?.marks.last?.width ?? width : width * (0.5 + pressure)
        case .pointer, .keyboard:
            guard pressure == nil else { return cancel() }
        }
        lastTime = time
        let mark = Mark(point: point, width: width)
        if let previous = draft?.marks.last, previous.point == point {
            guard previous != mark, let index = draft?.marks.indices.last else { return .unchanged }
            draft?.marks[index] = mark
            return .drawing
        }
        guard let count = draft?.marks.count, count < Self.draftLimit, pointCount + count < Self.pointLimit else {
            cancel()
            return .full
        }
        draft?.marks.append(mark)
        return .drawing
    }
}
