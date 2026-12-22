import SwiftUI

enum DockSide: String, CaseIterable, Codable {
    case left, right, top, bottom
    var horizontal: Bool { self == .top || self == .bottom }
    var title: String {
        switch self {
        case .left: return tr("Left")
        case .right: return tr("Right")
        case .top: return tr("Top")
        case .bottom: return tr("Bottom")
        }
    }
    var direction: String {
        switch self {
        case .left: return "left"
        case .right: return "right"
        case .top: return "up"
        case .bottom: return "down"
        }
    }
    var preview: Edge {
        switch self {
        case .left: return .trailing
        case .right: return .leading
        case .top: return .bottom
        case .bottom: return .top
        }
    }
    func length(_ size: CGSize) -> CGFloat { horizontal ? size.height : size.width }
    func inward(_ p: CGPoint) -> CGFloat {
        switch self {
        case .left: return p.x
        case .right: return -p.x
        case .top: return -p.y
        case .bottom: return p.y
        }
    }
    func hidden(_ length: CGFloat) -> CGPoint {
        switch self {
        case .left: return CGPoint(x: -length, y: 0)
        case .right: return CGPoint(x: length, y: 0)
        case .top: return CGPoint(x: 0, y: length)
        case .bottom: return CGPoint(x: 0, y: -length)
        }
    }
    static func nearest(_ p: CGPoint, in frame: CGRect) -> DockSide? {
        let distances: [(DockSide, CGFloat)] = [(.left,p.x-frame.minX),(.right,frame.maxX-p.x),
                                               (.top,frame.maxY-p.y),(.bottom,p.y-frame.minY)]
        guard let pair = distances.min(by: { $0.1 < $1.1 }), pair.1 <= 84 else { return nil }
        return pair.0
    }
    func grip(in f: CGRect, center: CGFloat? = nil) -> CGRect {
        if horizontal {
            return CGRect(x: (center ?? f.midX)-32, y: self == .top ? f.maxY-12 : f.minY, width: 64, height: 12)
        }
        return CGRect(x: self == .left ? f.minX : f.maxX-12, y: f.midY-32, width: 12, height: 64)
    }
    func rail(in f: CGRect, center: CGFloat? = nil) -> CGRect {
        let s = MiniRail.size
        let gap = SidebarSpace.gap
        if horizontal {
            return CGRect(x: min(f.maxX-8-s.height, max(f.minX+8, ((center ?? f.midX)-s.height/2).rounded())), y: self == .top ? f.maxY-gap-s.width : f.minY+gap, width: s.height, height: s.width)
        }
        return CGRect(x: self == .left ? f.minX+gap : f.maxX-gap-s.width, y: f.maxY-s.height-8, width: s.width, height: s.height)
    }
    func drawer(in visible: CGRect, size: CGFloat, mini: Bool,
                width: CGFloat = ResizeHandle.defaultWidth, position: CGFloat = 0.5) -> CGRect {
        let gap = SidebarSpace.gap
        let offset = mini ? MiniRail.size.width + gap : 0
        let f = visible.insetBy(dx: horizontal ? 8 : gap, dy: horizontal ? gap : 8)
        if horizontal {
            let w = min(width, f.width)
            let x = f.minX + ((f.width-w) * min(1, max(0, position))).rounded()
            return CGRect(x: x, y: self == .top ? f.maxY-size-offset : f.minY+offset, width: w, height: size)
        }
        return CGRect(x: self == .left ? f.minX+offset : f.maxX-size-offset, y: f.minY, width: size, height: f.height)
    }
    func handle(in size: CGSize) -> CGRect {
        if horizontal {
            return CGRect(x: 16, y: self == .top ? 0 : size.height-12, width: max(0,size.width-32), height: 12)
        }
        return CGRect(x: self == .left ? size.width-12 : 0, y: 16, width: 12, height: max(0,size.height-32))
    }
}

struct DockPreferences: Codable {
    var draggable = true
    var perDisplay = true
    var fallback = DockSide.left
    var sides: [String:DockSide] = [:]
    // Store a fraction of the available travel so changing display scale keeps the panel on screen.
    var offsets: [String:CGFloat]?
    private func key(_ side: DockSide, _ id: String) -> String {
        side.rawValue + "." + (perDisplay ? id : "shared")
    }
    func position(_ side: DockSide, _ id: String) -> CGFloat { offsets?[key(side,id)] ?? 0.5 }
    mutating func place(_ side: DockSide, _ id: String, at position: CGFloat) {
        if offsets == nil { offsets = [:] }
        let index = key(side,id)
        offsets?[index] = min(1, max(0, position))
    }
    func side(_ id: String) -> DockSide { perDisplay ? sides[id] ?? fallback : fallback }
    mutating func set(_ side: DockSide, for id: String) {
        if perDisplay { sides[id] = side } else { fallback = side }
    }
    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "docking"),
              let prefs = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return prefs
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "docking") }
}

struct DockControls: View {
    @ObservedObject var inbox: Inbox
    func button(_ side: DockSide) -> some View {
        Button { inbox.chooseSide(side) } label: {
            Image(systemName: "arrow." + side.direction)
                .frame(width: 34, height: 24).contentShape(Rectangle())
                .background(inbox.side == side ? Color.accentColor : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(inbox.side == side ? Color.white : Color.primary)
        }.buttonStyle(.plain).help(side.title).accessibilityLabel(side.title)
            .accessibilityAddTraits(inbox.side == side ? .isSelected : [])
    }
    var body: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("Dock position") + " · " + inbox.side.title).bold()
                    Text(tr("Drag the header to a screen edge.")).foregroundStyle(.secondary).font(.callout)
                    Button(tr("Reset position")) { inbox.chooseSide(nil) }
                }
                Spacer()
                VStack(spacing: 4) {
                    button(.top)
                    HStack(spacing: 4) { button(.left); BrandIcon.logo.frame(width: 34); button(.right) }
                    button(.bottom)
                }
            }
            Toggle(tr("Allow dragging"), isOn: $inbox.docking.draggable)
            Toggle(tr("Remember position per display"), isOn: Binding(get: { inbox.docking.perDisplay }, set: { value in
                inbox.docking.perDisplay = value
                inbox.chooseSide(inbox.side)
            }))
        }
    }
}

struct DragHeader: NSViewRepresentable {
    let inbox: Inbox
    func makeNSView(context: Context) -> HeaderView { HeaderView() }
    func updateNSView(_ view: HeaderView, context: Context) {
        view.inbox = inbox
        view.toolTip = inbox.docking.draggable ? tr("Drag the header to a screen edge.") : nil
        view.window?.invalidateCursorRects(for: view)
    }
    final class HeaderView: NSView {
        weak var inbox: Inbox?
        private var start: CGPoint?
        private var dragging = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() {
            if inbox?.docking.draggable == true { addCursorRect(bounds, cursor: .openHand) }
        }
        override func mouseDown(with event: NSEvent) {
            start = inbox?.docking.draggable == true ? window?.convertPoint(toScreen: event.locationInWindow) : nil
            inbox?.grabPoint = event.locationInWindow
            dragging = false
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            guard let point = window?.convertPoint(toScreen: event.locationInWindow) else { return }
            guard dragging || hypot(point.x-start.x, point.y-start.y) > 5 else { return }
            dragging = true
            NSCursor.closedHand.set()
            inbox?.dockDrag(point, false)
        }
        override func mouseUp(with event: NSEvent) {
            if dragging, let window {
                inbox?.dockDrag(window.convertPoint(toScreen: event.locationInWindow), true)
                NSCursor.openHand.set()
            }
            dragging = false
            start = nil
            inbox?.grabPoint = nil
        }
    }
}
