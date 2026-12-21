import Foundation
import Testing
@testable import TripCore

@Suite struct CurrencyConversionTests {
    let plain = CurrencyConversion(rate: 0.5868)

    @Test func yenToRupee() {
        #expect(CurrencyConversion.wholeRupees(plain.rupees(forYen: 1280)) == 751)
        #expect(CurrencyConversion.wholeRupees(plain.rupees(forYen: 10_000)) == 5868)
        #expect(plain.rupees(forYen: 0) == 0)
    }

    @Test func rupeeToYen() {
        #expect(plain.yen(forRupees: 5868) == 10_000)
        #expect(plain.yen(forRupees: 1000) == 1704)   // 1704.19, a fraction of a yen dropped
        #expect(CurrencyConversion(rate: 0).yen(forRupees: 100) == 0)
    }

    @Test func taxAddsTenPercent() {
        let taxed = CurrencyConversion(rate: 0.5868, addsTax: true)
        #expect(taxed.yenWithTax(1280) == 1408)
        #expect(taxed.yenWithTax(999) == 1098)        // 1098.9, dropped
        #expect(CurrencyConversion.wholeRupees(taxed.rupees(forYen: 1280)) == 826)
        #expect(plain.yenWithTax(1280) == 1280)
    }

    @Test func feeRaisesTheRupeeCost() {
        let card = CurrencyConversion(rate: 0.5, feePercent: 3.5)
        #expect(abs(card.rupees(forYen: 1000) - 517.5) < 1e-9)
        #expect(abs(card.rupeesAtRate(forYen: 1000) - 500) < 1e-9)
        #expect(card.yen(forRupees: 517) == 999)
        #expect(CurrencyConversion(rate: 0.5, feePercent: -4).feePercent == 0)
    }

    @Test func taxAndFeeTogether() {
        let both = CurrencyConversion(rate: 0.5, addsTax: true, feePercent: 2)
        #expect(abs(both.rupees(forYen: 1000) - 561) < 1e-9)   // 1100 * 0.5 * 1.02
    }

    @Test func rounding() {
        #expect(CurrencyConversion.wholeRupees(752.5) == 753)
        #expect(CurrencyConversion.wholeRupees(752.49) == 752)
        #expect(CurrencyConversion.rupeePaiseText(751.104) == "₹751.10")
    }

    @Test func groupingYenAndRupees() {
        #expect(CurrencyConversion.yenText(1280) == "¥1,280")
        #expect(CurrencyConversion.yenText(1_234_567) == "¥1,234,567")
        #expect(CurrencyConversion.yenText(50) == "¥50")
        #expect(CurrencyConversion.rupeeText(123_456) == "₹1,23,456")
        #expect(CurrencyConversion.rupeeText(1_234_567) == "₹12,34,567")
        #expect(CurrencyConversion.rupeeText(999) == "₹999")
        #expect(CurrencyConversion.rupeeText(1000) == "₹1,000")
        #expect(CurrencyConversion.rupeePaiseText(123_456.5) == "₹1,23,456.50")
    }

    @Test func textForRateAndPercent() {
        #expect(CurrencyConversion.rateText(0.5868) == "0.5868")
        #expect(CurrencyConversion.percentText(0) == "0%")
        #expect(CurrencyConversion.percentText(3.5) == "3.5%")
        #expect(CurrencyConversion.percentText(2) == "2%")
    }

    @Test func keypad() {
        var amount = 0
        amount = CurrencyConversion.apply(.digit(0), to: amount)
        #expect(amount == 0)
        amount = CurrencyConversion.apply(.doubleZero, to: amount)
        #expect(amount == 0)
        amount = CurrencyConversion.apply(.digit(1), to: amount)
        amount = CurrencyConversion.apply(.digit(2), to: amount)
        #expect(amount == 12)
        amount = CurrencyConversion.apply(.tripleZero, to: amount)
        #expect(amount == 12_000)
        amount = CurrencyConversion.apply(.backspace, to: amount)
        #expect(amount == 1200)
        #expect(CurrencyConversion.apply(.clear, to: amount) == 0)
        #expect(CurrencyConversion.apply(.backspace, to: 0) == 0)
        #expect(CurrencyConversion.apply(.digit(5), to: 123_456_789) == 123_456_789)
        #expect(CurrencyConversion.apply(.tripleZero, to: 1_000_000) == 1_000_000)
    }

    @Test func parsesTheFrankfurterAnswer() throws {
        let json = #"{"amount":1.0,"base":"JPY","date":"2026-11-17","rates":{"INR":0.5868}}"#
        let now = Date(timeIntervalSince1970: 1_000_000)
        let rate = try #require(CurrencyRate.parse(Data(json.utf8), now: now))
        #expect(rate.rate == 0.5868)
        #expect(rate.date == "2026-11-17")
        #expect(rate.dateText == "17 Nov")
        #expect(CurrencyRate.parse(Data(#"{"rates":{}}"#.utf8), now: now) == nil)
        #expect(CurrencyRate.parse(Data(#"{"date":"2026-11-17","rates":{"INR":0}}"#.utf8), now: now) == nil)
        #expect(CurrencyRate.parse(Data("nope".utf8), now: now) == nil)
    }

    @Test func staleness() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(CurrencyRate(rate: 1, date: "2026-11-17", fetchedAt: now.addingTimeInterval(-3600)).isStale(now: now) == false)
        #expect(CurrencyRate(rate: 1, date: "2026-11-17", fetchedAt: now.addingTimeInterval(-13 * 3600)).isStale(now: now))
        #expect(CurrencyRate.fallback.isStale(now: now))
    }
}
