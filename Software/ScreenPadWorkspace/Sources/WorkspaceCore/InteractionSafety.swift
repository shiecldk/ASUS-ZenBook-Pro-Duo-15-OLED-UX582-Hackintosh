import CoreFoundation
import Foundation

package enum ConsoleAccess {
    package static func permits(uid: UInt32, session: Any?, onConsole: Any?, loggedIn: Any?) -> Bool {
        guard uid > 0, uid != .max, let user = session as? NSNumber,
            CFGetTypeID(user) == CFNumberGetTypeID(), user == NSNumber(value: uid)
        else { return false }
        func enabled(_ value: Any?) -> Bool {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                return false
            }
            return number.boolValue
        }
        return enabled(onConsole) && enabled(loggedIn)
    }
}

package struct SessionGate {
    package enum Blocker { case system, screens, user }
    private var launched = false
    private var inactive = Set<Blocker>()

    package init() {}
    package var active: Bool { launched && inactive.isEmpty }

    package mutating func launch() { launched = true }
    package mutating func suspend(_ reason: Blocker) { inactive.insert(reason) }
    package mutating func resume(_ reason: Blocker) { inactive.remove(reason) }
}

/// One monotonic budget shared by nested AX calls. A zero timeout restores
/// the system default on macOS, so expiration must stop the call altogether.
package struct InteractionBudget {
    package let end: UInt64

    package init(now: UInt64, milliseconds: UInt64, deadline: UInt64 = .max) {
        end = min(deadline, now.addingClamped(milliseconds))
    }

    /// An app that hangs may not use up the whole budget with one call. `patience` is the most it gets.
    package func timeout(at time: UInt64, patience: UInt64 = 250) throws -> Float {
        guard time < end else { throw WorkspaceFailure.timeout }
        return Float(min(end - time, patience)) / 1_000
    }
}

/// Keep the resolution, fresh focus/field check, and single press synchronous.
/// The press closure cannot be replayed by a retry after an ambiguous response.
package func invokeCommand<Field, Item>(
    budget: InteractionBudget, now: () -> UInt64, field: () throws -> Field,
    resolve: () throws -> Item, confirm: (Item) throws -> Bool, same: (Field, Field) -> Bool,
    press: (Item) throws -> Void
) throws {
    _ = try budget.timeout(at: now())
    let original = try field()
    let item = try resolve()
    guard try confirm(item) else { throw WorkspaceFailure.commandUnavailable }
    guard try same(original, field()) else { throw WorkspaceFailure.focusChanged }
    _ = try budget.timeout(at: now())
    try press(item)
}

/// Both values are seconds since startup. A mouse-up that waited in the queue must not move a window much later.
package func gestureTime(event: Double, uptime: Double) -> UInt64? {
    guard event.isFinite, event >= 0, event < 1e12, (0...1).contains(uptime - event) else { return nil }
    return UInt64(event * 1_000)
}
