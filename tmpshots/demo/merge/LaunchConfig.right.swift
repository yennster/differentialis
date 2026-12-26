struct LaunchConfig {
    var countdown = 10
    var site = "LC-39A"
    var maxWind = 20
    var abortOnHold = true
    var payload = "Cargo module"
}

func preflight(_ config: LaunchConfig) -> [String] {
    var checks = ["Fuel", "Weather", "Range"]
    if config.abortOnHold { checks.append("Abort armed") }
    checks.append("Telemetry link")
    return checks
}

func summary(_ config: LaunchConfig) -> String {
    "\(config.payload) from \(config.site)"
}
