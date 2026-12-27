/// Recognizes the shortcuts the keyboard firmware types for Fn+F8, F9 and F11: Win+P, Win+L and Win+Shift+S.
/// They arrive as ordinary keys, but faster than a hand can type: the letter follows its modifier
/// within 3 to 8 ms and is released 5 to 10 ms later.
public struct FnBurst {
    public enum Action: Sendable { case displays, lock, capture }
    public enum Verdict: Equatable { case pass, hold, drop, run(Action), replay }

    public static let release = 0.025
    private static let follow = 0.015
    private var modifierAt = -1.0
    private var held: (code: Int, at: Double, action: Action)?

    public init() {}

    public mutating func modifierPressed(at time: Double) { modifierAt = time }

    /// `win` is Command or Option, whichever the keyboard driver assigns to the Windows key.
    public mutating func keyDown(_ code: Int, win: Bool, shift: Bool, other: Bool, at time: Double) -> Verdict {
        if held != nil { return held?.code == code ? .drop : .pass }
        guard win, !other, time - modifierAt < Self.follow else { return .pass }
        switch (code, shift) {
        case (35, false): held = (code, time, .displays)
        case (37, false): held = (code, time, .lock)
        case (1, true): held = (code, time, .capture)
        default: return .pass
        }
        return .hold
    }

    /// `replay` means a person typed it: send the held key down again before this release.
    public mutating func keyUp(_ code: Int, at time: Double) -> Verdict {
        guard let key = held, key.code == code else { return .pass }
        held = nil
        return time - key.at < Self.release ? .run(key.action) : .replay
    }

    /// Returns true once when the key has been down too long to be the firmware's.
    public mutating func expire() -> Bool {
        defer { held = nil }
        return held != nil
    }
}
