import Foundation

public enum QuickTools {
    private static let layout = Array(zip("qwertyuiopasdfghjkl;'zxcvbnm,./", "/'קראטוןםפשדגכעיחלךף,זסבהנמצתץ."))
    private static let toHebrew = Dictionary(uniqueKeysWithValues: layout)
    private static let toLatin = Dictionary(uniqueKeysWithValues: layout.map { ($1, $0) })

    /// Keep the original spelling first. Only translate physical keys on a single layout.
    public static func variants(_ input: String) -> [String] {
        let text = input.lowercased()
        let hasHebrew = text.contains { ("א"..."ת").contains($0) }
        let hasLatin = text.contains { ("a"..."z").contains($0) }
        guard hasHebrew != hasLatin else { return [input] }
        let keys = hasHebrew ? toLatin : toHebrew
        return [input, String(text.map { keys[$0] ?? $0 })]
    }

    public static func number(_ value: Double) -> String {
        String(format: "%.12g", value == 0 ? 0 : value)
    }

    public static func calculate(_ input: String) -> Double? {
        let text = input.lowercased().replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-")
        guard text.count <= 160, text.contains(where: { "+-*/^%(".contains($0) }) else { return nil }
        var parser = MathParser(chars: Array(text))
        guard let value = parser.expression(), parser.finished, value.isFinite else { return nil }
        return value
    }

    private struct Unit: Sendable {
        let dimension: String
        let scale: Double
        let offset: Double
    }

    private static let units: [String: Unit] = {
        var map = [String: Unit]()
        func add(_ type: String, _ names: String, _ scale: Double, _ offset: Double = 0) {
            for name in names.split(separator: " ") {
                map[String(name)] = Unit(dimension: type, scale: scale, offset: offset)
            }
        }
        add("length", "m meter meters metre metres", 1)
        add("length", "km kilometer kilometers", 1000)
        add("length", "cm", 0.01)
        add("length", "mm", 0.001)
        add("length", "in inch inches", 0.0254)
        add("length", "ft foot feet", 0.3048)
        add("length", "yd yards", 0.9144)
        add("length", "mi mile miles", 1609.344)
        add("mass", "kg kilogram kilograms", 1)
        add("mass", "g gram grams", 0.001)
        add("mass", "lb lbs pound pounds", 0.45359237)
        add("mass", "oz ounces", 0.028349523125)
        add("temp", "c °c celsius", 1)
        add("temp", "f °f fahrenheit", 5 / 9, -160 / 9)
        add("temp", "k kelvin", 1, -273.15)
        add("volume", "l liter liters", 1)
        add("volume", "ml", 0.001)
        add("volume", "gal gallon gallons", 3.785411784)
        add("time", "s sec seconds", 1)
        add("time", "min minutes", 60)
        add("time", "h hr hours", 3600)
        add("time", "d days", 86400)
        add("speed", "km/h kph kmh", 1)
        add("speed", "mph mi/h", 1.609344)
        add("speed", "m/s", 3.6)
        add("area", "m2 m²", 1)
        add("area", "ft2 ft²", 0.09290304)
        add("area", "km2 km²", 1e6)
        add("area", "ha", 1e4)
        add("energy", "j", 1)
        add("energy", "kj", 1000)
        add("energy", "kcal", 4184)
        add("energy", "kwh", 3_600_000)
        add("data", "bytes", 1)
        for (i, p) in ["k", "m", "g", "t"].enumerated() {
            add("data", p + "b", pow(1000.0, Double(i + 1)))
            add("data", p + "ib", pow(1024.0, Double(i + 1)))
        }
        return map
    }()

    public enum Conversion: Equatable, Sendable {
        case result(String)
        case currency(Double, String, String)
    }

    public static func convert(_ input: String) -> Conversion? {
        guard input.count <= 128 else { return nil }
        let parts = input.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard (3...4).contains(parts.count), ["in", "to", "→"].contains(parts[parts.count - 2]),
            let target = parts.last
        else { return nil }
        let raw = parts[0].prefix { "0123456789.+-:".contains($0) }
        let source = parts.count == 4 ? parts[1] : String(parts[0].dropFirst(raw.count))
        guard !raw.isEmpty, parts.count == 3 || raw.count == parts[0].count else { return nil }
        if source == "min/km", let unit = units[target], unit.dimension == "speed" {
            let time = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard time.count == 2, let m = Int(time[0]), m >= 0, m < 10000,
                let s = Int(time[1]), (0..<60).contains(s), m + s > 0
            else { return nil }
            return .result(number(3600 / Double(m * 60 + s) / unit.scale) + " " + target)
        }
        guard let n = Double(raw), n.isFinite else { return nil }
        if let from = units[source], let to = units[target], from.dimension == to.dimension {
            let value = (n * from.scale + from.offset - to.offset) / to.scale
            guard value.isFinite else { return nil }
            return .result(number(value) + " " + target)
        }
        let aliases = ["₪": "ILS", "nis": "ILS", "שח": "ILS", "$": "USD", "€": "EUR", "£": "GBP"]
        let a = aliases[source] ?? source.uppercased()
        let b = aliases[target] ?? target.uppercased()
        let codes =
            "AUD BRL CAD CHF CNY CZK DKK EUR GBP HKD HUF IDR ILS INR ISK JPY KRW MXN MYR NOK NZD PHP PLN RON SEK SGD THB TRY USD ZAR"
            .split(separator: " ").map(String.init)
        guard codes.contains(a), codes.contains(b) else { return nil }
        return .currency(n, a, b)
    }
}

/// Bounded recursive descent. Never evaluate the user's query as a script.
private struct MathParser {
    let chars: [Character]
    var i = 0
    mutating func skip() { while i < chars.count && chars[i].isWhitespace { i += 1 } }
    var finished: Bool {
        mutating get {
            skip()
            return i == chars.count
        }
    }
    mutating func take(_ c: Character) -> Bool {
        skip()
        guard i < chars.count, chars[i] == c else { return false }
        i += 1
        return true
    }
    mutating func expression() -> Double? {
        guard var x = product() else { return nil }
        while true {
            if take("+") {
                guard let y = product() else { return nil }
                x += y
            } else if take("-") {
                guard let y = product() else { return nil }
                x -= y
            } else {
                return x
            }
        }
    }
    mutating func product() -> Double? {
        guard var x = power() else { return nil }
        while true {
            if take("*") {
                guard let y = power() else { return nil }
                x *= y
            } else if take("/") {
                guard let y = power(), y != 0 else { return nil }
                x /= y
            } else {
                return x
            }
        }
    }
    mutating func power() -> Double? {
        if take("-") { return power().map { -$0 } }
        if take("+") { return power() }
        guard var x = atom(), x.isFinite else { return nil }
        if take("%") { x /= 100 }
        if take("^") {
            guard let y = power() else { return nil }
            x = pow(x, y)
        }
        return x.isFinite ? x : nil
    }
    mutating func atom() -> Double? {
        skip()
        let start = i
        while i < chars.count, chars[i].isLetter { i += 1 }
        let fn = String(chars[start..<i])
        if fn == "pi" || fn == "π" { return .pi }
        if fn == "e" { return exp(1) }
        if take("(") {
            guard let x = expression(), take(")") else { return nil }
            switch fn {
            case "": return x
            case "sqrt": return sqrt(x)
            case "sin": return sin(x)
            case "cos": return cos(x)
            case "tan": return tan(x)
            case "log": return log10(x)
            case "ln": return log(x)
            case "abs": return abs(x)
            case "exp": return exp(x)
            default: return nil
            }
        }
        guard fn.isEmpty else { return nil }
        while i < chars.count, "0123456789.".contains(chars[i]) { i += 1 }
        return Double(String(chars[start..<i]))
    }
}

public struct RateTable: Codable, Sendable {
    public let date: String
    public let base: String
    public let rates: [String: Double]

    public func exchange(_ amount: Double, from: String, to: String) -> Double? {
        guard base == "EUR", let a = from == base ? 1 : rates[from],
            let b = to == base ? 1 : rates[to], a > 0, b > 0
        else { return nil }
        let result = amount * b / a
        return result.isFinite ? result : nil
    }
}
