import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os.log

/// System operations the listening marker needs. Abstracted so the verify logic is unit-testable.
protocol ListeningMarkerSystem {
    /// Returns the focused accessibility element, or nil when there is none or AX is unavailable.
    func focusedElement() -> AnyObject?

    /// Returns the `utf16Count` UTF-16 units just before the caret in `element`, or nil if unreadable.
    func textBeforeCaret(utf16Count: Int, in element: AnyObject) -> String?

    /// Inserts text into the focused element without using the clipboard.
    func type(_ text: String, in element: AnyObject) -> Bool

    /// Presses Backspace once in the app that owns the focused element.
    func pressBackspace(in element: AnyObject) -> Bool
}

/// Shows 👂 at the cursor while dictation listens, so the user sees that recording is on
/// and where the text will land.
///
/// `insert()` types the marker when recording starts. `remove()` deletes it before the text
/// is pasted, or when the session ends without text. Removal only presses Backspace after
/// Accessibility confirms the marker is still just before the caret in the same element.
/// If that check fails (cursor moved, focus changed, app without AX text support), the
/// marker is left in place rather than risking deleting the user's text.
@MainActor
final class ListeningMarkerService {

    static let marker = "👂"

    /// UserDefaults key for the Settings toggle (shared with SettingsView via @AppStorage).
    static let enabledDefaultsKey = "showListeningMarker"

    private let system: ListeningMarkerSystem
    private let logger = Logger.app(category: "ListeningMarkerService")

    /// The element the marker was typed into. Non-nil while a marker may be on screen.
    private var markedElement: AnyObject?

    init(system: ListeningMarkerSystem = AXListeningMarkerSystem()) {
        self.system = system
    }

    /// Whether the user has the marker enabled. Defaults to on.
    static var isEnabled: Bool {
        let stored = UserDefaults.standard.object(forKey: enabledDefaultsKey) as? Bool
        return stored ?? true
    }

    /// Types the marker at the cursor of the focused element.
    func insert() {
        guard markedElement == nil else {
            logger.warning("Marker already inserted, skipping.")
            return
        }
        guard let element = system.focusedElement() else {
            logger.debug("No focused element, skipping marker.")
            return
        }
        guard system.type(Self.marker, in: element) else {
            logger.error("Failed to type marker.")
            return
        }
        markedElement = element
    }

    /// Deletes the marker if it is verifiably just before the caret. Safe to call when no marker exists.
    ///
    /// - Returns: true when the marker was deleted.
    @discardableResult
    func remove() -> Bool {
        guard let marked = markedElement else {
            return false
        }
        markedElement = nil

        guard let current = system.focusedElement(),
              CFEqual(current as CFTypeRef, marked as CFTypeRef) else {
            logger.info("Focus changed since marker was inserted, leaving marker.")
            return false
        }

        let markerLength = Self.marker.utf16.count
        let before = system.textBeforeCaret(utf16Count: markerLength, in: current)
        guard before == Self.marker else {
            logger.info("Marker not found before caret, leaving it.")
            return false
        }

        return system.pressBackspace(in: current)
    }
}

/// Real implementation using the Accessibility API and CGEvents.
struct AXListeningMarkerSystem: ListeningMarkerSystem {

    func focusedElement() -> AnyObject? {
        guard AXIsProcessTrusted() else {
            return nil
        }
        let systemWide = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &value)
        guard error == .success, let value else {
            return nil
        }
        return value
    }

    func textBeforeCaret(utf16Count: Int, in element: AnyObject) -> String? {
        guard CFGetTypeID(element as CFTypeRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let axElement = element as! AXUIElement

        var rangeValue: CFTypeRef?
        let rangeError = AXUIElementCopyAttributeValue(axElement, kAXSelectedTextRangeAttribute as CFString, &rangeValue)
        guard rangeError == .success, let rangeValue,
              CFGetTypeID(rangeValue) == AXValueGetTypeID() else {
            return nil
        }
        var selection = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &selection) else {
            return nil
        }
        // A non-empty selection means the caret is not where the marker left it.
        guard selection.length == 0, selection.location >= utf16Count else {
            return nil
        }

        var queryRange = CFRange(location: selection.location - utf16Count, length: utf16Count)
        guard let queryValue = AXValueCreate(.cfRange, &queryRange) else {
            return nil
        }
        var textValue: CFTypeRef?
        let textError = AXUIElementCopyParameterizedAttributeValue(
            axElement,
            kAXStringForRangeParameterizedAttribute as CFString,
            queryValue,
            &textValue
        )
        if textError == .success, let text = textValue as? String {
            return text
        }

        // Fallback for elements without the parameterized attribute: slice the full value.
        var fullValue: CFTypeRef?
        let valueError = AXUIElementCopyAttributeValue(axElement, kAXValueAttribute as CFString, &fullValue)
        guard valueError == .success, let fullText = fullValue as? NSString,
              queryRange.location + queryRange.length <= fullText.length else {
            return nil
        }
        let slice = fullText.substring(with: NSRange(location: queryRange.location, length: queryRange.length))
        return slice
    }

    func type(_ text: String, in element: AnyObject) -> Bool {
        guard CFGetTypeID(element as CFTypeRef) == AXUIElementGetTypeID() else { return false }
        let target = element as! AXUIElement

        // Prefer editing through Accessibility so a held Fn key cannot affect insertion.
        if AXUIElementSetAttributeValue(target, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
            return true
        }

        // Some editors expose a caret but don't support setting AXSelectedText.
        var selection: CFTypeRef?
        var pid: pid_t = 0
        guard AXUIElementCopyAttributeValue(target, kAXSelectedTextRangeAttribute as CFString, &selection) == .success,
              AXUIElementGetPid(target, &pid) == .success,
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
            return false
        }
        let utf16 = Array(text.utf16)
        down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        down.flags = []
        up.flags = []
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    func pressBackspace(in element: AnyObject) -> Bool {
        guard CFGetTypeID(element as CFTypeRef) == AXUIElementGetTypeID() else { return false }
        let target = element as! AXUIElement
        let keyCode = CGKeyCode(kVK_Delete)
        var pid: pid_t = 0
        guard AXUIElementGetPid(target, &pid) == .success,
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        // Clear flags: Fn+Backspace would be a forward delete.
        down.flags = []
        up.flags = []
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
