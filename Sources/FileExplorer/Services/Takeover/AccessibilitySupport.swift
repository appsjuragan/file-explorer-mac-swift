import AppKit
import ApplicationServices

/// The macOS permission that lets this app see where other apps' windows are and press keys
/// in them. System Settings lists it under Privacy & Security as "Accessibility" ("Device
/// Control and Data Access" on macOS 27). Per user, granted by the user, revocable there.
enum AccessibilityPermission {
    static var isGranted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that leads to the right pane of System Settings.
    static func request() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
    }
}

/// Accessibility names used by this app, spelled as the stable strings macOS documents.
enum AXName {
    static let focusedWindow = "AXFocusedWindow"
    static let focusedElement = "AXFocusedUIElement"
    static let parent = "AXParent"
    static let children = "AXChildren"
    static let role = "AXRole"
    static let identifier = "AXIdentifier"
    static let position = "AXPosition"
    static let size = "AXSize"
    static let value = "AXValue"
    static let sheetRole = "AXSheet"

    static let focusedWindowChanged = "AXFocusedWindowChanged"
    static let windowCreated = "AXWindowCreated"
    static let sheetCreated = "AXSheetCreated"
    static let windowMoved = "AXWindowMoved"
    static let windowResized = "AXWindowResized"
    static let elementDestroyed = "AXUIElementDestroyed"
}

/// A window or control of another app, as the Accessibility API exposes it.
///
/// Privacy: only layout facts are read (role, identifier, frame, parent/child links). Text
/// that another app holds is never read; the one value this app writes is the path field of
/// the system's own "Go to Folder" sheet.
struct AXElement {
    /// A stopped or busy app must not stall this one. The limit has to be set on every
    /// element that is queried; it is not inherited from the app element.
    private static let messagingTimeout: Float = 0.25

    let raw: AXUIElement

    init(_ raw: AXUIElement) {
        self.raw = raw
        _ = AXUIElementSetMessagingTimeout(raw, Self.messagingTimeout)
    }

    static func application(_ processIdentifier: pid_t) -> AXElement {
        AXElement(AXUIElementCreateApplication(processIdentifier))
    }

    var identifier: String? { string(AXName.identifier) }
    var role: String? { string(AXName.role) }
    var children: [AXElement] { elements(AXName.children) }

    /// Frame in Accessibility coordinates: origin at the top-left of the main display.
    var frame: CGRect? {
        guard let position = geometryValue(AXName.position), let size = geometryValue(AXName.size) else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    func string(_ attribute: String) -> String? {
        copyValue(attribute) as? String
    }

    func element(_ attribute: String) -> AXElement? {
        guard let value = copyValue(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        // The type was checked on the line above; Core Foundation types have no conditional cast.
        return AXElement(value as! AXUIElement)
    }

    func elements(_ attribute: String) -> [AXElement] {
        guard let values = copyValue(attribute) as? [AXUIElement] else { return [] }
        return values.map { AXElement($0) }
    }

    /// Returns true when the other app accepted the new text.
    func setValue(_ text: String) -> Bool {
        AXUIElementSetAttributeValue(raw, AXName.value as CFString, text as CFString) == .success
    }

    private func copyValue(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(raw, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private func geometryValue(_ attribute: String) -> AXValue? {
        guard let value = copyValue(attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }
}

/// Delivers one app's Accessibility notifications to a handler on the main actor.
/// Event driven: nothing is polled, and the observer goes away with this object.
final class AXNotificationObserver {
    typealias Handler = @MainActor @Sendable () -> Void

    private let observer: AXObserver
    private let handler: Handler

    init?(processIdentifier: pid_t, handler: @escaping Handler) {
        let callback: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            let owner = Unmanaged<AXNotificationObserver>.fromOpaque(context).takeUnretainedValue()
            let handler = owner.handler
            Task { @MainActor in handler() }
        }
        var createdObserver: AXObserver?
        guard AXObserverCreate(processIdentifier, callback, &createdObserver) == .success,
              let newObserver = createdObserver else { return nil }
        self.observer = newObserver
        self.handler = handler
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
    }

    deinit {
        // The callback holds an unretained pointer to this object; detach before it goes away.
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// Registering the same notification twice is reported by macOS and harmless.
    func observe(_ notification: String, on element: AXElement) {
        _ = AXObserverAddNotification(observer, element.raw, notification as CFString,
                                      Unmanaged.passUnretained(self).toOpaque())
    }
}

/// Conversions between the two screen coordinate systems involved.
enum ScreenGeometry {
    /// Accessibility puts the origin at the top-left of the main display with y growing
    /// downwards; AppKit windows use the bottom-left with y growing upwards.
    static func appKitFrame(fromAccessibility frame: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: mainDisplayHeight - frame.maxY, width: frame.width, height: frame.height)
    }
}
