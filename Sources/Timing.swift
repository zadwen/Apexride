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


// Count completed SceneKit updates over real time. Only step down after two
// slow seconds and step back up after five healthy seconds to avoid flicker.
struct RenderBudget {
    private(set) var fps = 0
    private(set) var tier = 0
    private var slow = 0, fast = 0, count = 0
    private var duration = 0.0

    mutating func observe(_ elapsed: Double) {
        guard elapsed > 0,elapsed.isFinite else { return }
        if elapsed > 0.5 {
            count = 0
            duration = 0
            slow = 0
            fast = 0
            return
        }
        duration += elapsed
        count += 1
        guard duration >= 0.999 else { return }
        fps = Int((Double(count)/duration).rounded())
        slow = fps < 51 ? slow+1 : 0
        fast = fps >= 59 ? fast+1 : 0
        if slow >= 2 { tier = min(tier+1,2); slow = 0 }
        if fast >= 5 { tier = max(tier-1,0); fast = 0 }
        count = 0
        duration = 0
    }
}
