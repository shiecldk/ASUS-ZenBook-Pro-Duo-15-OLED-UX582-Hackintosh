import AppKit
import WorkspaceCore

/// The font belongs to the open Reader session. Both panes use the same size in logical points.
enum ReaderSize: Int, CaseIterable {
    case standard = 17
    case large = 21
    case largest = 26
}

/// One rectangular, fully laid-out TextKit column. Keep the layout manager, not a second index of
/// every line in a potentially long document. Character ranges here are UTF-16 ranges in text storage.
@MainActor
struct ReaderLayout {
    private let manager: NSLayoutManager
    private let container: NSTextContainer
    private let glyphs: Int
    private let units: Int
    private let extra: NSRect
    private let padding: CGFloat
    let width: CGFloat
    let size: ReaderSize
    let height: CGFloat

    private struct Line: Equatable {
        let glyphs: NSRange
        let units: NSRange
        let frame: NSRect
        let baseline: CGFloat
    }

    init(_ view: ReaderText, width: CGFloat, size: ReaderSize, units: Int) throws {
        // Ask for TextKit 1 before retaining its container, including on macOS 13.
        guard let manager = view.layoutManager, let container = view.textContainer else {
            throw WorkspaceFailure.unsupported
        }
        manager.allowsNonContiguousLayout = false
        manager.backgroundLayoutEnabled = false
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        view.font = .systemFont(ofSize: CGFloat(size.rawValue))
        container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        // Layout is synchronous but may cause a window to close and erase its storage.
        guard manager.textStorage?.length == units else { throw WorkspaceFailure.stale }
        let glyphs = manager.numberOfGlyphs
        let range = manager.glyphRange(for: container)
        guard glyphs > 0, range == NSRange(location: 0, length: glyphs),
            manager.characterRange(forGlyphRange: range, actualGlyphRange: nil) == NSRange(location: 0, length: units),
            container.size.width == width
        else { throw WorkspaceFailure.readback }

        self.manager = manager
        self.container = container
        self.glyphs = glyphs
        self.units = units
        self.extra = manager.extraLineFragmentRect
        self.padding = container.lineFragmentPadding
        self.width = width
        self.size = size
        self.height = try Self.extent(manager, container, glyphs)
    }

    private static func extent(_ manager: NSLayoutManager, _ container: NSTextContainer, _ glyphs: Int) throws
        -> CGFloat
    {
        let used = manager.usedRect(for: container)
        let last = manager.lineFragmentRect(forGlyphAt: glyphs - 1, effectiveRange: nil)
        // A trailing paragraph break can add an empty line with no glyph of its own.
        let extra = manager.extraLineFragmentRect
        guard used.maxY.isFinite, extra.maxY.isFinite, last.maxY.isFinite, last.height > 0 else {
            throw WorkspaceFailure.invalidGeometry
        }
        return max(used.maxY, extra.maxY, last.maxY)
    }

    private func checkStorage() throws {
        guard manager.textStorage?.length == units, manager.numberOfGlyphs == glyphs else {
            throw WorkspaceFailure.readback
        }
    }

    func check(_ view: ReaderText) throws {
        try checkStorage()
        let origin = view.textContainerOrigin
        guard view.layoutManager === manager, view.textContainer === container, view.isFlipped,
            view.font?.pointSize == CGFloat(size.rawValue), container.size.width == width,
            container.lineFragmentPadding == padding, manager.extraLineFragmentRect == extra,
            try Self.extent(manager, container, glyphs) == height,
            origin.y == 0, origin.x >= 0, origin.x + width <= view.bounds.width + 0.5
        else { throw WorkspaceFailure.readback }
    }

    private func valid(_ range: NSRange, limit: Int) -> Bool {
        range.location >= 0 && range.location < limit && range.length > 0 && range.length <= limit - range.location
    }

    private func fragment(_ glyph: Int) throws -> (NSRange, NSRect) {
        guard glyph >= 0, glyph < glyphs else { throw WorkspaceFailure.readback }
        var span = NSRange()
        let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &span)
        guard valid(span, limit: glyphs), NSLocationInRange(glyph, span),
            rect.minY >= 0, rect.maxY.isFinite, rect.size.height > 0
        else { throw WorkspaceFailure.readback }
        return (span, rect)
    }

    private func line(_ glyph: Int) throws -> Line {
        let (range, rect) = try fragment(glyph)
        let characters = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
        let baseline = manager.location(forGlyphAt: range.location).y
        guard valid(characters, limit: units), baseline.isFinite else { throw WorkspaceFailure.readback }
        return Line(glyphs: range, units: characters, frame: rect, baseline: baseline)
    }

    // Rows in a single rectangular column follow vertical order. Looking at x = 0 can hit padding
    // or the visual end of a right-to-left line. Find the whole first row intersecting this height.
    private func firstGlyph(at y: CGFloat) throws -> Int {
        var low = 0
        var high = glyphs
        while low < high {
            let (range, rect) = try fragment(low + (high - low) / 2)
            guard range.location >= low, NSMaxRange(range) <= high else { throw WorkspaceFailure.readback }
            if rect.maxY <= y { low = NSMaxRange(range) } else { high = range.location }
        }
        return low
    }

    func leadingUnit(at y: CGFloat) throws -> Int {
        try checkStorage()
        return try line(firstGlyph(at: y)).units.location
    }

    func top(containing unit: Int) throws -> CGFloat {
        try checkStorage()
        guard unit >= 0, unit < units else { throw WorkspaceFailure.readback }
        let row = try line(manager.glyphIndexForCharacter(at: unit))
        guard NSLocationInRange(unit, row.units) else { throw WorkspaceFailure.readback }
        return row.frame.minY
    }

    /// Matching total heights can conceal a different line break at the seam. Compare the two
    /// layouts across the visible page, including rows split by a clip edge. Work per scroll is
    /// proportional to visible lines plus a binary search, even near the end of the file.
    func compare(_ other: ReaderLayout, from start: CGFloat, to end: CGFloat) throws {
        guard width == other.width, size == other.size, height == other.height, extra == other.extra,
            glyphs == other.glyphs, padding == other.padding
        else { throw WorkspaceFailure.readback }
        var cursor = try firstGlyph(at: start)
        guard try other.firstGlyph(at: start) == cursor else { throw WorkspaceFailure.readback }
        while cursor < glyphs {
            let row = try line(cursor)
            guard row.glyphs.location == cursor, try other.line(cursor) == row else { throw WorkspaceFailure.readback }
            if row.frame.maxY >= end { break }
            cursor = NSMaxRange(row.glyphs)
        }
    }
}
