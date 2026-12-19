import Foundation
import Testing

@testable import DigUpKit

@Suite struct QuickToolsTests {
    @Test func calculations() {
        #expect(QuickTools.calculate("175*72/100") == 126)
        #expect(QuickTools.calculate("sqrt(81) + 2^3^2") == 521)
        #expect(QuickTools.calculate("-2^2") == -4)
        #expect(QuickTools.calculate("200 × 15%") == 30)
        #expect(QuickTools.calculate("sin(pi/2)") == 1)
        #expect(QuickTools.calculate(" ( 2 + 4 ) ÷ 2 ") == 3)
        for bad in [
            "1/0", "2+3 notes", "(2+3", "sqrt(-1)", "run(1)", "12 34+1", "2^99999", "invoice-42.pdf",
            String(repeating: "-", count: 200) + "1",
        ] {
            #expect(QuickTools.calculate(bad) == nil)
        }
    }

    @Test func measurements() {
        #expect(QuickTools.convert("5:20 min/km to km/h") == .result("11.25 km/h"))
        #expect(QuickTools.convert("32°F in °C") == .result("0 °c"))
        #expect(QuickTools.convert("2 mi to km") == .result("3.218688 km"))
        #expect(QuickTools.convert("1 lb to kg") == .result("0.45359237 kg"))
        #expect(QuickTools.convert("2 GiB to MB") == .result("2147.483648 mb"))
        for bad in [
            "5:60 min/km to mph", "2kg to km", "5 to m", "1.5.1 ft in m", "3USD kg to g", "10 kt to unknown",
        ] {
            #expect(QuickTools.convert(bad) == nil)
        }
    }

    @Test func automaticMetricConversions() {
        for input in ["12 inch", "12 INCHES", "12in", "12 in", "12\"", "12″", "12”"] {
            #expect(QuickTools.convert(input) == .result("30.48 cm"))
        }
        for (input, result) in [
            ("3 feet", "0.9144 m"), ("1 yard", "0.9144 m"), ("1.5mi", "2.414016 km"),
            ("2 lbs", "0.90718474 kg"), ("1 ounce", "28.349523125 g"), ("-40°F", "-40 °C"),
            ("1 gallon", "3.785411784 L"), ("60 mph", "96.56064 km/h"), ("1ft²", "0.09290304 m²"),
            ("12 inch to mm", "304.8 mm"), ("12in in ft", "1 ft"),
        ] {
            #expect(QuickTools.convert(input) == .result(result))
        }
        for input in ["12", "12 inch screen", "12 cm notes", "12 USD notes", "inch", "12inch notes", "1.2.3in", "12 in to"] {
            #expect(QuickTools.convert(input) == nil)
        }
    }

    @Test func automaticDollarConversions() {
        let israel = Locale(identifier: "en_IL")
        for input in ["12 dollar", "12 dollars", "12 USD", "12$", "$12", "$ 12", "USD 12"] {
            #expect(QuickTools.convert(input, locale: israel) == .currency(12, "USD", "ILS"))
        }
        #expect(QuickTools.convert("$12.50", locale: Locale(identifier: "en_GB")) == .currency(12.5, "USD", "GBP"))
        #expect(QuickTools.convert("$12 to EUR", locale: israel) == .currency(12, "USD", "EUR"))
        #expect(QuickTools.convert("12 dollars in ₪", locale: israel) == .currency(12, "USD", "ILS"))
        #expect(QuickTools.convert("$12", locale: Locale(identifier: "en_US")) == .result("12 USD"))
        for input in ["$", "$12 notes", "usd", "USD 12 expenses", "12 dollar bill", "12 USD to", "$12kg"] {
            #expect(QuickTools.convert(input, locale: israel) == nil)
        }
    }

    @Test func implicitTargetsAcrossDimensions() {
        for (input, result) in [
            ("2.54 cm", "1 in"), ("0 °C", "32 °F"), ("1.5 hours", "90 min"), ("1 day", "24 h"),
            ("100 square feet", "9.290304 m²"), ("1 fl oz", "29.5735295625 mL"), ("1 kcal", "4.184 kJ"),
            ("1 MiB", "1.048576 MB"), ("5:20 min/km", "11.25 km/h"),
        ] {
            #expect(QuickTools.convert(input) == .result(result))
        }
    }

    @Test func regionalCurrencyTargets() {
        let israel = Locale(identifier: "en_IL")
        for (input, code) in [
            ("€12", "EUR"), ("12 euros", "EUR"), ("12 יורו", "EUR"), ("GBP 12", "GBP"),
            ("12 British pounds", "GBP"), ("12 yen", "JPY"), ("₹12", "INR"), ("12 CAD", "CAD"),
            ("12 NZD", "NZD"), ("CHF12", "CHF"), ("12 דולר", "USD"), ("12₩", "KRW"),
        ] {
            #expect(QuickTools.convert(input, locale: israel) == .currency(12, code, "ILS"))
        }
        #expect(QuickTools.convert("₪12", locale: Locale(identifier: "fr_FR")) == .currency(12, "ILS", "EUR"))
        #expect(QuickTools.convert("€12 to Japanese yen", locale: israel) == .currency(12, "EUR", "JPY"))
        #expect(QuickTools.convert("12 pounds", locale: israel) == .result("5.44310844 kg"))
        #expect(QuickTools.convert("12 shekels", locale: israel) == .result("12 ILS"))
        for query in ["12 invoices", "12 unknown", "€12 USD", "notes 12", "12 euros receipt"] {
            #expect(QuickTools.convert(query, locale: israel) == nil)
        }
    }

    @Test func exchange() throws {
        #expect(QuickTools.convert("100 usd to ₪") == .currency(100, "USD", "ILS"))
        let data = Data(#"{"date":"2026-01-02","base":"EUR","rates":{"USD":1.25,"ILS":4,"BAD":0}}"#.utf8)
        let rates = try JSONDecoder().decode(RateTable.self, from: data)
        #expect(rates.exchange(100, from: "USD", to: "ILS") == 320)
        #expect(rates.exchange(4, from: "ILS", to: "EUR") == 1)
        #expect(rates.exchange(1, from: "BAD", to: "EUR") == nil)
        #expect(rates.exchange(1, from: "USD", to: "XYZ") == nil)
    }

    @Test func layouts() {
        #expect(QuickTools.variants("chrome").last == "בירםצק")
        #expect(QuickTools.variants("chrome").last.flatMap { QuickTools.variants($0).last } == "chrome")
        #expect(QuickTools.variants("vsc").last == "הדב")
        #expect(QuickTools.variants("שלום").last == "akuo")
        #expect(QuickTools.variants("שלום Mac") == ["שלום Mac"])
    }
}
