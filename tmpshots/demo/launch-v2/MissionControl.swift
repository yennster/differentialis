import Foundation

/// Coordinates a launch, from countdown to orbit, with holds.
final class MissionControl {
    private(set) var log: [String] = []
    private(set) var holds = 0

    let rocket: Rocket

    init(rocket: Rocket) {
        self.rocket = rocket
    }

    func countdown(from seconds: Int, holdAt hold: Int? = nil) {
        for tick in stride(from: seconds, to: 0, by: -1) {
            if tick == hold { holds += 1 }
            log.append("T-\(tick)")
        }
        log.append("Liftoff!")
    }

    func checklist() -> [String] {
        ["Fuel loaded", "Weather clear", "Range safe", "Crew strapped in"]
    }

    func isGo() -> Bool {
        rocket.fuel >= 100 && checklist().count == 4 && holds < 3
    }

    func abort(reason: String) {
        log.append("Abort: \(reason)")
        rocket.safeEngines()
    }
}

extension MissionControl {
    /// A one-line summary for the flight director.
    var summary: String {
        "\(rocket.name): \(log.count) events, \(holds) holds"
    }
}
