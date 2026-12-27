import Foundation
import WorkspaceCore

enum WorkspaceShortcut: UInt32, CaseIterable {
    case up, down, left, center, right, swap, find, recall, undo, bar, swapKey

    var action: WorkspaceItem {
        switch self {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .center: return .center
        case .right: return .right
        case .swap, .swapKey: return .swap
        case .find: return .find
        case .recall: return .recall
        case .undo: return .undo
        case .bar: return .bar
        }
    }
    var key: String { ["↑", "↓", "1", "2", "3", "S", "F", "R", "Z", "B", "Task Swap key"][Int(rawValue)] }
    /// The dedicated key works without the optional chords.
    var chord: Bool { self != .swapKey }
}

/// When a dragged window offers zones to drop it on.
enum DragZones: String, CaseIterable {
    case off, option, always

    var label: String {
        switch self {
        case .off: return "Off"
        case .option: return "While holding Option"
        case .always: return "With every window"
        }
    }
}

enum WorkspaceItem: String, CaseIterable, Identifiable {
    case up, down, left, center, right, leftHalf, rightHalf, full, leftTwoThirds, rightTwoThirds
    case swap, find, groups, quick, reader, save, recall, undo
    case bar, compact, rescue, settings, keys, scratchpad, quit

    var id: String { rawValue }
    var label: String {
        switch self {
        case .up: return "Send up"
        case .down: return "Send down"
        case .left: return "Left third"
        case .center: return "Middle"
        case .right: return "Right third"
        case .leftHalf: return "Left half"
        case .rightHalf: return "Right half"
        case .leftTwoThirds: return "Left two thirds"
        case .rightTwoThirds: return "Right two thirds"
        case .full: return "Fill lower"
        case .swap: return "Task Swap"
        case .find: return "Navigator"
        case .groups: return "Groups"
        case .quick: return "Quick Keys"
        case .reader: return "Reader"
        case .save: return "Save"
        case .recall: return "Recall"
        case .undo: return "Undo"
        case .bar: return "Hide bar"
        case .compact: return "Collapse"
        case .rescue: return "Bring windows to main screen"
        case .settings: return "Recovery and pairing"
        case .keys: return "Customize Quick Keys"
        case .scratchpad: return "Scratchpad"
        case .quit: return "Quit ScreenPadWorkspace"
        }
    }

    var icon: String {
        switch self {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .left, .center, .right: return "rectangle.split.3x1"
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .leftTwoThirds: return "rectangle.leadingthird.inset.filled"
        case .rightTwoThirds: return "rectangle.trailingthird.inset.filled"
        case .full: return "rectangle"
        case .swap: return "arrow.up.arrow.down"
        case .find: return "magnifyingglass"
        case .groups: return "square.grid.2x2"
        case .quick, .keys: return "dial.min"
        case .reader: return "book"
        case .save: return "bookmark"
        case .recall: return "bookmark.fill"
        case .undo: return "arrow.uturn.backward"
        case .bar: return "eye.slash"
        case .compact: return "arrow.down.right.and.arrow.up.left"
        case .rescue: return "arrow.up.to.line"
        case .settings: return "gearshape"
        case .scratchpad: return "pencil.tip"
        case .quit: return "power"
        }
    }

    var local: LocalAction? {
        switch self {
        case .up: return .send(.upper)
        case .down: return .send(.lower)
        case .left: return .tile(.leftThird)
        case .center: return .tile(.centerThird)
        case .right: return .tile(.rightThird)
        case .leftHalf: return .tile(.leftHalf)
        case .rightHalf: return .tile(.rightHalf)
        case .leftTwoThirds: return .tile(.leftTwoThirds)
        case .rightTwoThirds: return .tile(.rightTwoThirds)
        case .full: return .tile(.full)
        case .save: return .save
        case .recall: return .recall
        case .swap: return .swap
        case .undo: return .undo
        case .rescue: return .rescue
        default: return nil
        }
    }
}

enum SectionName: String, CaseIterable, Identifiable {
    case recovery = "Recovery"
    case navigator = "Navigator"
    case groups = "Task Groups"
    case keys = "Quick Keys"
    case reader = "Reader"
    case touch = "Touch tools"
    case fans = "Fans"
    case input = "Input"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .recovery: return "display.2"
        case .navigator: return "magnifyingglass"
        case .groups: return "square.grid.2x2"
        case .keys: return "keyboard"
        case .reader: return "book"
        case .touch: return "pencil.and.outline"
        case .fans: return "fanblades"
        case .input: return "hand.raised"
        }
    }
}

extension WorkspaceFailure {
    var guidance: String {
        switch self {
        case .invalidGeometry, .unpaired:
            return "Use two extended internal displays with the main screen as primary and the ScreenPad below."
        case .externalDisplay: return "Could not verify both internal panels. Check the display connections before pairing."
        case .ambiguous:
            return "A display or window has more than one match. Disconnect lookalike displays and check the layout."
        case .mirrored: return "Turn off mirroring before pairing."
        case .absent, .unknown: return "A saved display is missing or has no reliable identity. Check the connection."
        case .secureInput: return "Leave secure input or the protected field before using this action."
        case .denied: return "Check the active session and Accessibility permission in Recovery."
        case .stale: return "The desktop changed. Check the displays and try again."
        case .noWindows: return "No saved or eligible windows are available."
        case .missingFocus, .focusChanged: return "Return to the intended window and try again."
        case .minimumSize: return "This window does not fit there. Hide the Dock for more room, or use the main screen."
        case .resistant, .readback:
            return "The app rejected the move or reported different bounds. Check its minimum size."
        case .incompleteRollback: return "Some windows could not be restored. Check both screens, then bring the windows to the main screen."
        case .unsafeInventory: return "A window could not be verified."
        case .timeout: return "The operation timed out. Check for an unresponsive app."
        case .busy: return "Another window operation is still in progress."
        case .invalidGroup: return "Use a unique name up to 60 bytes and one to eight apps."
        case .launchFailed: return "Check whether the app is installed and the document is still available."
        case .commandUnavailable: return "This app has no enabled menu item matching that command."
        case .unsupported: return "This configuration is unsupported."
        default: return "The operation could not be verified. Open Recovery."
        }
    }
}
