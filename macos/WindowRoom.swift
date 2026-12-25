import AppKit
import ApplicationServices

// Accessibility and the window server use a top-left origin on the primary display.
struct SidebarSpace: Equatable {
    static let gap: CGFloat = 4
    let display: CGRect
    let work: CGRect
    let side: DockSide
    let boundary: CGFloat
    let occupied: CGRect

    init(screen: CGRect, visible: CGRect, sidebar: CGRect, primaryTop: CGFloat, side: DockSide = .left) {
        display = CGRect(x: screen.minX, y: primaryTop - screen.maxY, width: screen.width, height: screen.height)
        work = CGRect(x: visible.minX, y: primaryTop - visible.maxY, width: visible.width, height: visible.height)
        self.side = side
        occupied = CGRect(x: sidebar.minX, y: primaryTop-sidebar.maxY, width: sidebar.width, height: sidebar.height)
        switch side {
        case .left: boundary = sidebar.maxX + Self.gap
        case .right: boundary = sidebar.minX - Self.gap
        case .top: boundary = primaryTop - sidebar.minY + Self.gap
        case .bottom: boundary = primaryTop - sidebar.maxY - Self.gap
        }
    }

    func adjusted(_ frame: CGRect) -> CGRect? {
        let intersection = display.intersection(frame)
        guard !intersection.isNull, frame.intersects(work),
              intersection.width * intersection.height > frame.width * frame.height / 2 else { return nil }
        if side.horizontal && !occupied.insetBy(dx: -Self.gap, dy: -Self.gap).intersects(frame) { return nil }
        var result = frame
        switch side {
        case .left:
            guard frame.minX < boundary, work.maxX - boundary >= 220 else { return nil }
            result.origin.x = boundary
            result.size.width = min(frame.width, work.maxX - boundary)
        case .right:
            guard frame.maxX > boundary, boundary - work.minX >= 220 else { return nil }
            result.size.width = min(frame.width, boundary - work.minX)
            result.origin.x = boundary - result.width
        case .top:
            guard frame.minY < boundary, work.maxY - boundary >= 220 else { return nil }
            result.origin.y = boundary
            result.size.height = min(frame.height, work.maxY - boundary)
        case .bottom:
            guard frame.maxY > boundary, boundary - work.minY >= 220 else { return nil }
            result.size.height = min(frame.height, boundary - work.minY)
            result.origin.y = boundary - result.height
        }
        return result
    }
}

// All AX calls run on a serial queue so unresponsive apps cannot block the drawer.
final class WindowRoom {
    private struct Key: Hashable {
        let pid: pid_t
        let number: CGWindowID
    }
    struct Placement {
        let original: CGRect
        let applied: CGRect

        func restore(ifUnchanged current: CGRect) -> CGRect? {
            WindowRoom.near(current, applied) ? original : nil
        }

        static func manuallyMoved(before: CGRect, after: CGRect, dragged: Bool) -> Bool {
            dragged && !WindowRoom.near(before, after)
        }
    }
    private struct Change {
        let window: AXUIElement
        let placement: Placement
    }
    private let queue = DispatchQueue(label: "PRadar.windowLayout", qos: .userInitiated)
    private var previous = [Key: CGRect]()
    private var changes = [Key: Change]()
    private var manual = Set<Key>()
    private var layout: SidebarSpace?
    private var drag: (Key, CGRect)?
    private var scanning = false
    private var retry = Set<Key>()

    static func openAccessibilitySettings() {
        guard !AXIsProcessTrusted() else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
           NSWorkspace.shared.open(url) { return }
        // Fall back to the system permission prompt if Settings cannot open the pane.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    func beginDrag(at point: CGPoint) {
        queue.async {
            self.drag = Self.windows().first { $0.1.contains(point) }
        }
    }

    func endDrag(moved: Bool) {
        queue.async {
            defer { self.drag = nil }
            guard moved, let (key, before) = self.drag,
                  let after = Self.windows().first(where: { $0.0 == key })?.1,
                  Placement.manuallyMoved(before: before, after: after, dragged: moved) else { return }
            self.manual.insert(key)
            self.changes[key] = nil
        }
    }

    func update(_ space: SidebarSpace) {
        guard !scanning, NSEvent.pressedMouseButtons == 0 else { return }
        scanning = true
        queue.async {
            self.arrange(space)
            DispatchQueue.main.async { self.scanning = false }
        }
    }

    func stop(wait: Bool = false) {
        let restore = {
            for change in self.changes.values {
                guard let actual = Self.frame(change.window),
                      let original = change.placement.restore(ifUnchanged: actual),
                      Self.value(change.window, "AXFullScreen") as? Bool != true else { continue }
                Self.setFrame(change.window, from: actual, to: original)
            }
            self.changes.removeAll()
            self.manual.removeAll()
            self.previous.removeAll()
            self.retry.removeAll()
            self.drag = nil
            self.layout = nil
        }
        if wait { queue.sync(execute: restore) } else { queue.async { restore() } }
    }

    private static func windows() -> [(Key, CGRect)] {
        // Use only on-screen window IDs and geometry. No screenshots or titles.
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String:Any]] else { return [] }
        return rows.compactMap { row in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let number = row[kCGWindowNumber as String] as? CGWindowID,
                  let rect = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: rect), frame.width > 0, frame.height > 0
            else { return nil }
            return (Key(pid: pid, number: number), frame)
        }
    }

    private func arrange(_ space: SidebarSpace) {
        let updated = layout != space
        layout = space
        let visible = Self.windows()
        let old = previous
        previous = Dictionary(visible, uniquingKeysWith: { _, last in last })
        let pending = retry
        retry.removeAll()
        var apps = [pid_t: [AXUIElement]]()
        for (key, bounds) in visible {
            guard !manual.contains(key), drag?.0 != key, updated || pending.contains(key) || old[key] != bounds else { continue }
            let restored = changes[key]?.placement.restore(ifUnchanged: bounds)
            let original = restored ?? bounds
            if restored == nil { changes[key] = nil }
            let target = space.adjusted(original) ?? original
            guard !Self.near(target, bounds) else { continue }
            if CGEventSource.buttonState(.combinedSessionState, button: .left) {
                retry.insert(key)
                continue
            }
            if apps[key.pid] == nil {
                let app = AXUIElementCreateApplication(key.pid)
                AXUIElementSetMessagingTimeout(app, 0.2)
                apps[key.pid] = Self.value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
            }
            guard let window = apps[key.pid]?.first(where: {
                guard let frame = Self.frame($0) else { return false }
                return Self.near(frame, bounds)
            }) else {
                if !pending.contains(key) { retry.insert(key) }
                continue
            }
            guard Self.value(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                Self.value(window, "AXFullScreen") as? Bool != true,
                Self.value(window, kAXMinimizedAttribute) as? Bool != true,
                Self.writable(window, kAXPositionAttribute),
                !CGEventSource.buttonState(.combinedSessionState, button: .left) else { continue }
            Self.setFrame(window, from: bounds, to: target, workArea: space.work)
            if let applied = Self.frame(window), !Self.near(original, applied) {
                changes[key] = Change(window: window, placement: Placement(original: original, applied: applied))
                previous[key] = applied
            } else {
                changes[key] = nil
            }
        }
    }

    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 &&
        abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    private static func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }

    private static func writable(_ element: AXUIElement, _ key: String) -> Bool {
        var allowed = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, key as CFString, &allowed) == .success && allowed.boolValue
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let pos = value(element, kAXPositionAttribute), let dimensions = value(element, kAXSizeAttribute),
              CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &point),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func setFrame(_ window: AXUIElement, from current: CGRect, to target: CGRect, workArea: CGRect? = nil) {
        func resize() {
            var size = target.size
            if writable(window, kAXSizeAttribute), let v = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, v)
            }
        }
        if current.width > target.width || current.height > target.height { resize() }
        var origin = target.origin
        if let workArea, current.width > target.width {
            // Some apps enforce a minimum width. Keep their right edge reachable.
            let actualWidth = frame(window)?.width ?? current.width
            origin.x = max(workArea.minX, min(target.minX, workArea.maxX - actualWidth))
        }
        if let workArea, current.height > target.height {
            let height = frame(window)?.height ?? current.height
            origin.y = max(workArea.minY, min(target.minY, workArea.maxY - height))
        }
        if let v = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, v)
        }
        if current.width < target.width || current.height < target.height { resize() }
    }
}
