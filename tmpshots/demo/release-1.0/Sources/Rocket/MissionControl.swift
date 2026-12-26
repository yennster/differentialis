import Foundation

/// Coordinates a launch, from countdown to orbit.
final class MissionControl {
    private(set) var log: [String] = []

    let rocket: Rocket

    init(rocket: Rocket) {
        self.rocket = rocket
    }

    func countdown(from seconds: Int) {
        for tick in stride(from: seconds, to: 0, by: -1) {
            log.append("T-\(tick)")
        }
        log.append("Liftoff!")
    }

    func checklist() -> [String] {
        ["Fuel loaded", "Weather clear", "Range safe"]
    }

    func isGo() -> Bool {
        rocket.fuel > 90 && checklist().count == 3
    }

    func abort(reason: String) {
        log.append("Abort: \(reason)")
        rocket.safeEngines()
    }
}

extension MissionControl {
    /// A one-line summary for the flight director.
    var summary: String {
        "\(rocket.name): \(log.count) events"
    }
}
