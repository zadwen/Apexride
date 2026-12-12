import Foundation

var trial = Timing()
for index in [479,0,1,0,479,0] {
    precondition(!trial.visit(index,count: 480))
}
precondition(trial.progress == 0 && trial.splits.isEmpty)
for lap in 1...3 {
    trial.elapsed = Double(lap*60)
    for index in 1...480 {
        let finished = trial.visit(index%480,count: 480)
        precondition(finished == (lap == 3 && index == 480))
    }
}
precondition(trial.splits == [60,120,180] && trial.total == 360)
precondition(clockText(65.125) == "01:05.125")
var jump = Timing()
precondition(!jump.visit(300,count: 480) && jump.progress == 0)
print("Timing tests passed")
