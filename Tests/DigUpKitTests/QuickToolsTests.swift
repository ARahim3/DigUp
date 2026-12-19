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
