struct LaunchConfig {
    var countdown = 15
    var site = "LC-39A"
    var maxWind = 30
    var abortOnHold = true
    var payload = "Crew capsule"
}

func preflight(_ config: LaunchConfig) -> [String] {
    var checks = ["Fuel", "Weather", "Range", "Crew"]
    if config.abortOnHold { checks.append("Abort armed") }
    checks.append("Telemetry")
    return checks
}

func summary(_ config: LaunchConfig) -> String {
    "\(config.payload) from \(config.site)"
}
