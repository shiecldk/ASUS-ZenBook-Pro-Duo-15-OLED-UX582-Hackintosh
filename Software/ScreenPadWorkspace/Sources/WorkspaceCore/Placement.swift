import Foundation

/// The windows on screen from front to back, as WindowServer lists them. Accessibility knows them by the same numbers.
package struct VisibleOrder {
    private let rows: [(id: WindowID, frame: Rect)]

    package init(_ rows: [(id: WindowID, frame: Rect)]) { self.rows = rows }

    package func contains(_ pid: Int32) -> Bool { rows.contains { $0.id.pid == pid } }
    package func frame(of id: WindowID) -> Rect? { rows.first { $0.id == id }?.frame }
    package func front(at point: Point) -> (id: WindowID, frame: Rect)? { rows.first { $0.frame.contains(point) } }
    package func reaches(_ frame: Rect) -> Bool { rows.contains { $0.frame.overlap(frame) > 0 } }

    /// An app that is dragged or still drawing lags behind WindowServer. Both have to agree on the frame.
    package func rank(_ window: Window) -> Int? {
        rows.firstIndex { $0.id == window.id && $0.frame.near(window.frame) }
    }

    package func sorted(_ windows: [Window], focus: WindowID?) -> [Window] {
        let ranked = windows.enumerated().map { index, w in
            (w.id == focus ? -1 : rank(w) ?? Int.max, index, w)
        }
        return ranked.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }
}

/// AX and WindowServer can observe the same mutation on different refreshes.
/// Retry reads only. A caller's deadline and permission checks still take precedence.
/// Accept a size rounded by the app only after it stops changing.
package func settledPlacement(
    target: Rect, or other: Rect? = nil, sample: () throws -> (Rect?, Bool), wait: () throws -> Void
) throws -> Rect {
    var last: Rect?
    var stable = 0
    for attempt in 0...6 {
        if attempt > 0 { try wait() }
        let (frame, visible) = try sample()
        if let frame, visible, frame.near(target) || frame.near(other ?? target) { return frame }
        stable = visible && frame == last ? stable + 1 : 0
        last = frame
    }
    if let last, stable >= 3, last.rounded(into: target) { return last }
    throw WorkspaceFailure.readback
}

/// Each step changes just one AX attribute. Shrink before crossing a seam.
///
/// AppKit ignores a new height while the bottom edge stays under the Dock, so with a `pair` such a window is lifted
/// first, and one that goes back there grows at the top of the free area. AppKit cuts a window that is taller than the
/// free area in the same move.
package func placementSteps(from source: Rect, to destination: Rect, on pair: DisplayPair? = nil) -> [Rect] {
    var last = source
    var steps: [Rect] = []
    func append(_ frame: Rect) {
        if frame != last {
            steps.append(frame)
            last = frame
        }
    }
    let small = Rect(source.x, source.y, min(source.width, destination.width), min(source.height, destination.height))
    if let pair, small != source, pair.owner(of: source) == .lower {
        let area = pair.lower.visible
        if source.maxY > area.maxY, small.maxY > area.maxY - 1 {
            let height = min(source.height, area.height)
            append(Rect(source.x, area.maxY - height, source.width, height))
        }
    }
    append(Rect(last.x, last.y, small.width, min(last.height, small.height)))
    var place = destination
    if let pair, destination.size != last.size, pair.owner(of: destination) == .lower,
        destination.maxY > pair.lower.visible.maxY
    {
        place.y = pair.lower.visible.y
    }
    append(Rect(place.x, place.y, last.width, last.height))
    append(place)
    append(destination)
    return steps
}

/// Ask for less when an app rounded up past the work area. 8 points covers common
/// terminal cells and 24 covers cells up to 48 points. A rollback can lead outside that area on purpose.
package func trimmedPlacement(_ target: Rect, observed: Rect, in work: Rect, attempt: Int) -> Rect? {
    guard attempt < 2, work.contains(target, tolerance: 0.5), !work.contains(observed, tolerance: 0.5),
        observed.rounded(into: target)
    else { return nil }
    let trim = attempt == 0 ? 8.0 : 24.0
    return Rect(
        target.x, target.y, target.width - (observed.maxX > work.maxX ? trim : 0),
        target.height - (observed.maxY > work.maxY ? trim : 0))
}
