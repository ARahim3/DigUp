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
        let preferred: String
    }

    private static let units: [String: Unit] = {
        var map = [String: Unit]()
        func add(_ type: String, _ names: String, _ scale: Double, _ offset: Double = 0, preferred: String) {
            for name in names.split(separator: " ") {
                map[String(name)] = Unit(dimension: type, scale: scale, offset: offset, preferred: preferred)
            }
        }
        add("length", "m meter meters metre metres", 1, preferred: "ft")
        add("length", "km kilometer kilometers kilometre kilometres", 1000, preferred: "mi")
        add("length", "cm centimeter centimeters centimetre centimetres", 0.01, preferred: "in")
        add("length", "mm millimeter millimeters millimetre millimetres", 0.001, preferred: "in")
        add("length", "in inch inches \" ” ″", 0.0254, preferred: "cm")
        add("length", "ft foot feet ' ’ ′", 0.3048, preferred: "m")
        add("length", "yd yard yards", 0.9144, preferred: "m")
        add("length", "mi mile miles", 1609.344, preferred: "km")
        add("mass", "kg kilogram kilograms", 1, preferred: "lb")
        add("mass", "g gram grams", 0.001, preferred: "oz")
        add("mass", "lb lbs pound pounds", 0.45359237, preferred: "kg")
        add("mass", "oz ounce ounces", 0.028349523125, preferred: "g")
        add("temp", "c °c celsius", 1, preferred: "°F")
        add("temp", "f °f fahrenheit", 5 / 9, -160 / 9, preferred: "°C")
        add("temp", "k kelvin", 1, -273.15, preferred: "°C")
        add("volume", "l liter liters litre litres", 1, preferred: "gal")
        add("volume", "ml milliliter milliliters millilitre millilitres", 0.001, preferred: "fl oz")
        add("volume", "floz", 0.0295735295625, preferred: "mL")
        add("volume", "pt pint pints", 0.473176473, preferred: "mL")
        add("volume", "qt quart quarts", 0.946352946, preferred: "L")
        add("volume", "gal gallon gallons", 3.785411784, preferred: "L")
        add("time", "s sec secs second seconds", 1, preferred: "min")
        add("time", "min mins minute minutes", 60, preferred: "h")
        add("time", "h hr hrs hour hours", 3600, preferred: "min")
        add("time", "d day days", 86400, preferred: "h")
        add("speed", "km/h kph kmh", 1, preferred: "mph")
        add("speed", "mph mi/h", 1.609344, preferred: "km/h")
        add("speed", "m/s", 3.6, preferred: "km/h")
        add("area", "m2 m²", 1, preferred: "ft²")
        add("area", "ft2 ft²", 0.09290304, preferred: "m²")
        add("area", "km2 km²", 1e6, preferred: "ha")
        add("area", "ha hectare hectares", 1e4, preferred: "km²")
        add("energy", "j joule joules", 1, preferred: "kJ")
        add("energy", "kj kilojoule kilojoules", 1000, preferred: "kcal")
        add("energy", "kcal", 4184, preferred: "kJ")
        add("energy", "kwh", 3_600_000, preferred: "kJ")
        add("data", "byte bytes", 1, preferred: "KB")
        for (i, p) in ["k", "m", "g", "t"].enumerated() {
            add("data", p + "b", pow(1000.0, Double(i + 1)), preferred: p.uppercased() + "iB")
            add("data", p + "ib", pow(1024.0, Double(i + 1)), preferred: p.uppercased() + "B")
        }
        for (name, key) in [
            ("fl oz", "floz"), ("fluid ounce", "floz"), ("fluid ounces", "floz"),
            ("square feet", "ft²"), ("square foot", "ft²"), ("sq ft", "ft²"),
            ("square meters", "m²"), ("square metres", "m²"), ("sq m", "m²"),
        ] { map[name] = map[key] }
        return map
    }()

    public enum Conversion: Equatable, Sendable {
        case result(String)
        case currency(Double, String, String)
    }

    // ISO codes and common names share one allowlist. Ambiguous "pounds" stays a weight.
    private static let currencies: [String: String] = {
        let groups = [
            "AUD|a$|australian dollar|australian dollars", "BRL|r$|real|reais",
            "CAD|c$|canadian dollar|canadian dollars", "CHF|franc|francs|swiss franc|swiss francs",
            "CNY|yuan|rmb|renminbi", "CZK|kč|koruna", "DKK|danish krone",
            "EUR|€|euro|euros|אירו|יורו", "GBP|£|sterling|pound sterling|british pound|british pounds",
            "HKD|hk$", "HUF|forint", "IDR|rupiah", "ILS|₪|nis|shekel|shekels|שח|שקל|שקלים",
            "INR|₹|rupee|rupees", "ISK|krona", "JPY|¥|￥|yen|japanese yen", "KRW|₩|won", "MXN|mexican peso|mexican pesos",
            "MYR|ringgit", "NOK|norwegian krone", "NZD|nz$", "PHP|₱", "PLN|zł|zloty", "RON|leu|lei",
            "SEK|swedish krona", "SGD|s$", "THB|฿|baht", "TRY|₺|lira", "USD|$|us$|dollar|dollars|us dollar|us dollars|דולר|דולרים",
            "ZAR|rand",
        ]
        var map = [String: String]()
        for group in groups {
            let names = group.lowercased().split(separator: "|")
            for name in names { map[String(name)] = names[0].uppercased() }
        }
        return map
    }()

    public static func convert(_ input: String, locale: Locale = .autoupdatingCurrent) -> Conversion? {
        guard input.count <= 128 else { return nil }
        let parts = input.lowercased().split(whereSeparator: \.isWhitespace)
        guard !parts.isEmpty else { return nil }
        // A trailing "in" means inches. Only treat it as a separator when a target follows.
        let split = parts.dropLast().lastIndex { ["to", "in", "→"].contains($0) }
        let quantity = parts.prefix(upTo: split ?? parts.endIndex).joined(separator: " ")
        guard let start = quantity.firstIndex(where: { $0.isNumber || ".+-".contains($0) }) else { return nil }
        let prefix = quantity[..<start].trimmingCharacters(in: .whitespaces)
        let raw = quantity[start...].prefix { "0123456789.+-:".contains($0) }
        let suffix = quantity[start...].dropFirst(raw.count).trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty, prefix.isEmpty || (suffix.isEmpty && currencies[prefix] != nil) else { return nil }
        let source = prefix.isEmpty ? suffix : prefix
        let explicit = split.map { parts[($0 + 1)...].joined(separator: " ") }
        if let from = currencies[source] {
            guard let amount = Double(raw), amount.isFinite else { return nil }
            let target = explicit ?? locale.currency?.identifier.lowercased()
            guard let target, let to = currencies[target] else { return nil }
            if from == to { return .result(number(amount) + " " + to) }
            return .currency(amount, from, to)
        }
        guard let label = explicit ?? (source == "min/km" ? "km/h" : units[source]?.preferred) else { return nil }
        let target = label.lowercased()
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
            return .result(number(value) + " " + label)
        }
        return nil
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
