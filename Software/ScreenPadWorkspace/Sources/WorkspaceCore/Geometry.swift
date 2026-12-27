import Foundation

public enum WorkspaceFailure: String, Error, Equatable {
    case invalidGeometry, minimumSize, unpaired, ambiguous, externalDisplay, mirrored
    case denied, secureInput, stale, unknown, absent, unsupported
    case noWindows, missingFocus, focusChanged, resistant, readback, incompleteRollback
    case unsafeInventory, unverified, timeout, capacity, busy
    case invalidGroup, launchFailed, commandUnavailable
}

public struct Point: Equatable {
    public var x, y: Double
    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
}

public struct Size: Equatable {
    public var width, height: Double
    public init(_ width: Double, _ height: Double) {
        self.width = width
        self.height = height
    }
    public var valid: Bool { (1...100_000).contains(width) && (1...100_000).contains(height) }
}

/// Global coordinates in logical points. AX rectangles have their origin at the top left.
public struct Rect: Equatable {
    public var x, y, width, height: Double
    public init(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var size: Size { Size(width, height) }
    public var valid: Bool { abs(x) <= 1_000_000 && abs(y) <= 1_000_000 && size.valid }

    /// The same transformation converts in either direction. Never use the key window's screen.
    public func flipped(primaryTop: Double) -> Rect {
        Rect(x, primaryTop - maxY, width, height)
    }

    public func contains(_ point: Point) -> Bool {
        point.x >= x && point.x < maxX && point.y >= y && point.y < maxY
    }

    public func contains(_ other: Rect, tolerance: Double = 0) -> Bool {
        valid && other.valid && other.x >= x - tolerance && other.y >= y - tolerance
            && other.maxX <= maxX + tolerance && other.maxY <= maxY + tolerance
    }

    public func near(_ other: Rect, tolerance: Double = 1) -> Bool {
        valid && other.valid && abs(x - other.x) <= tolerance && abs(y - other.y) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }

    /// Terminals and similar apps round a requested size to whole character cells.
    /// The origin must still match. Callers check separately that the result fits the work area.
    package func rounded(into target: Rect) -> Bool {
        guard valid, target.valid, abs(x - target.x) <= 1, abs(y - target.y) <= 1 else { return false }
        return [target.width - width, target.height - height].allSatisfy { $0 > -24 && $0 < 48 }
    }

    public func overlap(_ other: Rect) -> Double {
        guard valid, other.valid else { return 0 }
        return max(0, min(maxX, other.maxX) - max(x, other.x))
            * max(0, min(maxY, other.maxY) - max(y, other.y))
    }

    public func fitting(minimum: Size, in bounds: Rect) throws -> Rect {
        guard valid, minimum.valid, bounds.valid else { throw WorkspaceFailure.invalidGeometry }
        guard minimum.width <= bounds.width, minimum.height <= bounds.height else {
            throw WorkspaceFailure.minimumSize
        }
        let w = min(bounds.width, max(minimum.width, width.rounded()))
        let h = min(bounds.height, max(minimum.height, height.rounded()))
        return Rect(
            min(max(x.rounded(), bounds.x), bounds.maxX - w),
            min(max(y.rounded(), bounds.y), bounds.maxY - h), w, h)
    }
}

public enum Panel: String, CaseIterable, Codable {
    case upper, lower
    public var opposite: Self { self == .upper ? .lower : .upper }
}

public enum Zone: String, CaseIterable, Codable {
    case full, leftHalf, rightHalf, leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds

    public func frame(in bounds: Rect) -> Rect {
        let parts: (Int, Int)
        var span = 1
        switch self {
        case .full: return bounds
        case .leftHalf: parts = (0, 2)
        case .rightHalf: parts = (1, 2)
        case .leftThird: parts = (0, 3)
        case .centerThird: parts = (1, 3)
        case .rightThird: parts = (2, 3)
        case .leftTwoThirds: (parts, span) = ((0, 3), 2)
        case .rightTwoThirds: (parts, span) = ((1, 3), 2)
        }
        func edge(_ n: Int) -> Double {
            n == parts.1 ? bounds.width : (bounds.width * Double(n) / Double(parts.1)).rounded()
        }
        let start = edge(parts.0)
        return Rect(bounds.x + start, bounds.y, edge(parts.0 + span) - start, bounds.height)
    }
}

public struct RelativeFrame: Equatable, Codable {
    public let x, y, width, height: Double

    public init(_ frame: Rect, in bounds: Rect) throws {
        let f = try frame.fitting(minimum: Size(1, 1), in: bounds)
        x = (f.x - bounds.x) / bounds.width
        y = (f.y - bounds.y) / bounds.height
        width = f.width / bounds.width
        height = f.height / bounds.height
    }

    public var valid: Bool {
        x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1.000001 && y + height <= 1.000001
    }

    public func resolved(in bounds: Rect, minimum: Size) throws -> Rect {
        guard valid, bounds.valid else { throw WorkspaceFailure.invalidGeometry }
        return try Rect(
            bounds.x + x * bounds.width, bounds.y + y * bounds.height,
            max(1, width * bounds.width), max(1, height * bounds.height)
        )
        .fitting(minimum: minimum, in: bounds)
    }
}
