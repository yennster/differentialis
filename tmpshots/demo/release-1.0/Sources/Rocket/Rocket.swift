struct Rocket {
    let name: String
    var fuel: Int = 100

    mutating func burn(_ amount: Int) {
        fuel -= amount
    }
}
