struct Rocket {
    let name: String
    var fuel: Int = 120
    var stages: Int = 2

    var isMultiStage: Bool { stages > 1 }

    mutating func burn(_ amount: Int) {
        fuel = max(0, fuel - amount)
    }
}
