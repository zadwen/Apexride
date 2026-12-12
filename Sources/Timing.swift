import Foundation

struct Timing {
    var lap = 1
    var elapsed = 0.0
    var splits = [Double]()
    var progress = 0
    var previous = 0
    var total: Double { splits.reduce(0,+) }
    // Unwrap the closed centreline. Reverse driving subtracts distance.
    mutating func visit(_ index: Int, count: Int) -> Bool {
        var delta = index-previous
        if delta < -count/2 { delta += count }
        if delta > count/2 { delta -= count }
        previous = index
        if abs(delta) <= 12 { progress += delta }
        guard progress >= count else { return false }
        progress -= count
        splits.append(elapsed)
        elapsed = 0
        if lap == 3 { return true }
        lap += 1
        return false
    }
}
func clockText(_ time: Double) -> String {
    let ms = Int(time*1000)
    return String(format: "%02d:%02d.%03d",ms/60000,ms/1000%60,ms%1000)
}

