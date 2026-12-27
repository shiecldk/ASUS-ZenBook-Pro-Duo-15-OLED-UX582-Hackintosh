import Foundation

/// Keeps title bars out from under the toolbar. AppKit knows nothing of it: a zoomed window fills the whole ScreenPad,
/// and a new or a thrown one can come to rest there.
package struct TitleWatch {
    private struct Fix {
        let from, to: Rect
        let before: Rect?
        var time: UInt64
    }
    /// Where each window last had its title bar free.
    private var free: [WindowID: Rect] = [:]
    private var fixes: [WindowID: Fix] = [:]
    private var left: Set<WindowID> = []

    package init() {}

    /// The user put this window under the toolbar. It stays until it comes out again.
    package mutating func leave(_ id: WindowID) { left.insert(id) }

    /// Apps can take a second to move a window.
    package mutating func moved(_ id: WindowID, now: UInt64) { fixes[id]?.time = now }

    /// The place for a window that has come to rest, and where it was before. Nil lets it be.
    package mutating func check(
        _ id: WindowID, at frame: Rect, on pair: DisplayPair, now: UInt64
    ) -> (place: Rect, from: Rect)? {
        let place = pair.clear(frame)
        let last = free[id]
        if place == frame {
            free[id] = frame
            left.remove(id)
            if let fix = fixes[id], !frame.rounded(into: fix.to) { fixes[id] = nil }
            return nil
        }
        guard !left.contains(id) else { return nil }
        if let fix = fixes[id], fix.from.near(frame) {
            // An app that insists on this place takes it again at once.
            guard now >= fix.time + 300 else {
                leave(id)
                return nil
            }
            // Zoomed a second time, a window goes back. AppKit takes the corrected one for one that is not zoomed.
            if let before = fix.before, before.size != frame.size {
                fixes[id] = nil
                return (before, last ?? frame)
            }
        }
        fixes[id] = Fix(from: frame, to: place, before: last, time: now)
        return (place, last ?? frame)
    }
}
