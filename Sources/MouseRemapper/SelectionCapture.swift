import AppKit
import ApplicationServices

enum AccessibilitySelection {
    private static let messagingTimeout: Float = 0.2

    static func focusedSelectedText() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, messagingTimeout)

        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return nil
        }

        var selected: CFTypeRef?
        let element = focused as! AXUIElement
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String,
              !text.isEmpty else {
            return nil
        }
        return text
    }
}

struct PasteboardSnapshot {
    let items: [[NSPasteboard.PasteboardType: Data]]

    init(of pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            var data: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let value = item.data(forType: type) {
                    data[type] = value
                }
            }
            return data
        }
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { data -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, value) in data {
                item.setData(value, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}

final class SelectionCapture {
    private let pasteboard: NSPasteboard
    private let timeout: TimeInterval
    private let sendCopy: () -> Void
    private let readSelection: () -> String?
    private let pollInterval: useconds_t = 10_000

    init(
        pasteboard: NSPasteboard = .general,
        timeout: TimeInterval = 0.3,
        readSelection: @escaping () -> String? = AccessibilitySelection.focusedSelectedText,
        sendCopy: @escaping () -> Void
    ) {
        self.pasteboard = pasteboard
        self.timeout = timeout
        self.readSelection = readSelection
        self.sendCopy = sendCopy
    }

    /// Reads the focused app's selection through Accessibility; where the app does not expose it,
    /// copies it via the clipboard and puts the previous clipboard back.
    /// Returns nil when no text is found.
    func capture() -> String? {
        if let text = readSelection() {
            return text
        }
        return captureViaClipboard()
    }

    private func captureViaClipboard() -> String? {
        let changeCountBefore = pasteboard.changeCount
        let snapshot = PasteboardSnapshot(of: pasteboard)
        let deadline = Date().addingTimeInterval(timeout)

        sendCopy()

        while true {
            let changed = pasteboard.changeCount != changeCountBefore
            if changed, let text = pasteboard.string(forType: .string) {
                snapshot.restore(to: pasteboard)
                return text
            }
            if Date() >= deadline {
                if changed {
                    snapshot.restore(to: pasteboard)
                }
                return nil
            }
            usleep(pollInterval)
        }
    }
}
