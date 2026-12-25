import Foundation

// MultitouchSupport is a private macOS framework. Prefer no gesture over
// treating arbitrary horizontal scroll events as edge gestures.
final class Trackpad {
    typealias Device = UnsafeRawPointer
    typealias Callback = @convention(c) (Device?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32
    typealias Registration = @convention(c) (Device, Callback) -> Void
    typealias Start = @convention(c) (Device, Int32) -> Int32
    typealias Stop = @convention(c) (Device) -> Void
    static let shared = Trackpad()
    private let library = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    private var device: Device?
    private var swipe = Swipe()
    private let lock = NSLock()
    var onGesture: ((Swipe.Action) -> Void)?
    private static let callback: Callback = { _, bytes, count, time, _ in
        Trackpad.shared.receive(bytes, count: Int(count), time: time)
        return 0
    }
    private func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let library, let p = dlsym(library, name) else { return nil }
        return unsafeBitCast(p, to: type)
    }
    func start() -> Bool {
        if device != nil { return true }
        guard let create = symbol("MTDeviceCreateDefault", (@convention(c) () -> Device?).self),
              let register = symbol("MTRegisterContactFrameCallback", Registration.self),
              let run = symbol("MTDeviceStart", Start.self),
              symbol("MTDeviceStop", Stop.self) != nil,
              symbol("MTUnregisterContactFrameCallback", Registration.self) != nil,
              let d = create() else { return false }
        device = d
        register(d, Self.callback)
        guard run(d, 0) == 0 else { stop(); return false }
        return true
    }
    func stop() {
        guard let d = device else { return }
        symbol("MTUnregisterContactFrameCallback", Registration.self)?(d, Self.callback)
        symbol("MTDeviceStop", Stop.self)?(d)
        device = nil
        lock.lock()
        swipe = Swipe()
        lock.unlock()
        symbol("MTDeviceRelease", Stop.self)?(d)
    }
    private func receive(_ bytes: UnsafeRawPointer?, count: Int, time: Double) {
        guard count >= 0, count <= 32, count == 0 || bytes != nil else { return }
        var contacts: [Contact] = []
        // arm64 MTContact layout: id/state at 16/20, normalized position at 32/36.
        for i in 0..<count {
            let p = bytes!.advanced(by: 96 * i)
            let state = p.loadUnaligned(fromByteOffset: 20, as: Int32.self)
            guard state == 3 || state == 4 else { continue }
            let x = p.loadUnaligned(fromByteOffset: 32, as: Float.self)
            let y = p.loadUnaligned(fromByteOffset: 36, as: Float.self)
            guard (-0.05...1.05).contains(x), (-0.05...1.05).contains(y) else { return }
            contacts.append(Contact(id: p.loadUnaligned(fromByteOffset: 16, as: Int32.self), x: x, y: y))
            if contacts.count > 2 { break }
        }
        lock.lock()
        let result = swipe.sample(contacts, time: time)
        lock.unlock()
        if let result { DispatchQueue.main.async { self.onGesture?(result) } }
    }
}
