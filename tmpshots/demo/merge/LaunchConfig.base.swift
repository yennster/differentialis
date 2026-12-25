struct LaunchConfig {
    var countdown = 10
    var site = "LC-39A"
    var maxWind = 30
    var abortOnHold = true
    var payload = "Satellite"
}

func preflight(_ config: LaunchConfig) -> [String] {
    var checks = ["Fuel", "Weather", "Range"]
    if config.abortOnHold { checks.append("Abort armed") }
    checks.append("Telemetry")
    return checks
}

func summary(_ config: LaunchConfig) -> String {
    "\(config.payload) from \(config.site)"
}
