import Foundation

@main struct TestSwipe {
    static func main() {
        func fingers(_ xs: [Float], _ y: Float = 0.5) -> [Contact] {
            xs.enumerated().map { Contact(id: Int32($0.offset), x: $0.element, y: y) }
        }
        func stroke(_ start: [Float], _ end: [Float], y: Float = 0.5, time: Double = 0.2) -> Swipe.Action? {
            var swipe = Swipe()
            precondition(swipe.sample(fingers(start), time: 0) == nil)
            return swipe.sample(fingers(end, y), time: time)
        }
        precondition(stroke([0.02,0.13],[0.21,0.32]) == .open)
        precondition(stroke([0.13,0.02],[0.23,0.12]) == .open)
        precondition(stroke([0.08,0.16],[0.4,0.48]) == nil)
        precondition(stroke([0.4,0.5],[0.72,0.82]) == nil)
        precondition(stroke([0.01,0.35],[0.21,0.55]) == nil)
        precondition(stroke([0.01],[0.41]) == nil)
        precondition(stroke([0.01,0.1,0.2],[0.25,0.35,0.45]) == nil)
        precondition(stroke([0.01,0.12],[0.15,0.26], y: 0.83) == nil)
        precondition(stroke([0.01,0.12],[0.15,0.26], time: 0.95) == nil)
        precondition(stroke([0.01,0.12],[0.3,0.14]) == nil)
        precondition(stroke([0.6,0.7],[0.43,0.53]) == .close)
        var s = Swipe()
        _ = s.sample(fingers([0.4,0.5]),time:0)
        _ = s.sample(fingers([0.01,0.11]),time:0.1)
        precondition(s.sample(fingers([0.6,0.7]),time:0.2) == nil)
        _ = s.sample([],time:0.3)
        _ = s.sample(fingers([0.02]),time:0.4)
        _ = s.sample(fingers([0.05,0.15]),time:0.48)
        precondition(s.sample(fingers([0.2,0.3]).reversed(),time:0.6) == .open)
        precondition(s.sample(fingers([0.4,0.5]),time:0.7) == nil)
        print("Edge gesture checks passed")
    }
}
