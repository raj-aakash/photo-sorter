import Darwin
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
func url(_ i: Int) -> URL { URL(fileURLWithPath: args[i]) }
let other = args.count > 2 && !args[2].isEmpty ? url(2) : nil
do {
    switch args.first {
    case "files": try FileTests.run(Array(args.dropFirst()))
    case "random": let n = UInt64(args.count > 3 ? args[3] : "60")!; try SafetyTests.random(url(1), other, seeds: 1..<(n + 1))
    case "kill": try SafetyTests.kills(url(1), other, rounds: Int(args.count > 3 ? args[3] : "150")!)
    case "hostile": try SafetyTests.hostile(url(1))
    case "review": try ReviewTests.run(url(1))
    case "drives": try ReviewTests.drives(url(1))
    case "speed": try SafetyTests.speed(url(1))
    case "worker": try SafetyTests.worker(url(1), url(2), url(3), UInt64(args[4])!)
    default: print("usage: tests files|random|kill|hostile|speed <folder> [other folder]"); exit(2)
    }
} catch { print("FAIL  stopped by error: \(error.localizedDescription)"); exit(1) }
exit(SafetyTests.bad == 0 ? 0 : 1)
