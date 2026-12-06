import Foundation

nonisolated struct SeekChain {
    private var last: TimeInterval = -.infinity
    private(set) var amount = 0
    mutating func tap(forward: Bool, time: TimeInterval) -> Int {
        let step = forward ? 15 : -15
        amount = time - last <= 0.6 && (amount > 0) == forward ? amount + step : step
        last = time
        return step
    }
    func label(at time: TimeInterval) -> Int { time - last <= 0.6 ? amount : 0 }
    static func level(start: CGFloat, dy: CGFloat, height: CGFloat) -> CGFloat {
        min(1, max(0, start - dy / max(1, height * 0.6)))
    }
}
