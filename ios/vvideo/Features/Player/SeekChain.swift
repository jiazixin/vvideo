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

nonisolated enum HoldSpeed {
    private static let initialIndex = 5
    private static let rates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3]
    static func rate(displacement: CGFloat) -> Double {
        // Clamp before converting to Int, including for translations far outside the view.
        let index = CGFloat(initialIndex) + (displacement / 40).rounded(.towardZero)
        return rates[Int(min(CGFloat(rates.count - 1), max(0, index)))]
    }
}
