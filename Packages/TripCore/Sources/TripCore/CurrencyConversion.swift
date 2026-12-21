import Foundation

/// Yen and rupee conversion for the Currency tab: the rate, the 10% consumption tax and a card's
/// forex markup, plus the grouping of the numbers (¥1,280 and ₹1,23,456). Pure, so it is tested.
public struct CurrencyConversion: Sendable, Equatable {
    public enum Direction: Sendable, Equatable {
        case yenToRupee, rupeeToYen

        public var flipped: Direction { self == .yenToRupee ? .rupeeToYen : .yenToRupee }
    }

    /// Rupees for one yen (0.5868 means ¥1 = ₹0.5868).
    public var rate: Double
    /// Adds the consumption tax to a yen price (a price shown 税抜, before tax).
    public var addsTax: Bool
    /// The tax in percent.
    public var taxPercent: Int
    /// A card's or forex markup in percent, on top of the rate.
    public var feePercent: Double

    public static let japanTaxPercent = 10

    public init(rate: Double, addsTax: Bool = false, taxPercent: Int = CurrencyConversion.japanTaxPercent, feePercent: Double = 0) {
        self.rate = rate
        self.addsTax = addsTax
        self.taxPercent = taxPercent
        self.feePercent = max(0, feePercent)
    }

    /// Rupees per yen once the markup is in.
    public var effectiveRate: Double { rate * (1 + feePercent / 100) }

    /// The yen to pay: the price, plus tax when on (a fraction of a yen is dropped, as shops do).
    public func yenWithTax(_ yen: Int) -> Int {
        guard addsTax else { return yen }
        return yen * (100 + taxPercent) / 100
    }

    /// Rupees for a yen price: tax and markup included when on, not rounded.
    public func rupees(forYen yen: Int) -> Double { Double(yenWithTax(yen)) * effectiveRate }

    /// The same without the markup (what the rate alone says).
    public func rupeesAtRate(forYen yen: Int) -> Double { Double(yenWithTax(yen)) * rate }

    /// The yen that a rupee amount buys, markup included (a fraction of a yen is dropped).
    public func yen(forRupees rupees: Int) -> Int {
        guard effectiveRate > 0 else { return 0 }
        return Int((Double(rupees) / effectiveRate).rounded(.down))
    }

    /// Whole rupees, rounded to the nearest.
    public static func wholeRupees(_ value: Double) -> Int { Int(value.rounded()) }

    // MARK: Formatting

    private static func grouped(_ value: Int, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// 1280 becomes "1,280".
    public static func groupedYen(_ yen: Int) -> String { grouped(yen, locale: Locale(identifier: "ja_JP")) }

    /// 123456 becomes "1,23,456".
    public static func groupedRupees(_ rupees: Int) -> String { grouped(rupees, locale: Locale(identifier: "en_IN")) }

    public static func yenText(_ yen: Int) -> String { "¥" + groupedYen(yen) }

    public static func rupeeText(_ rupees: Int) -> String { "₹" + groupedRupees(rupees) }

    /// Whole rupees from a fractional amount: "₹753".
    public static func rupeeText(_ value: Double) -> String { rupeeText(wholeRupees(value)) }

    /// Rupees with paise, for the small line: "₹752.70" ("₹1,23,456.00").
    public static func rupeePaiseText(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_IN")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return "₹" + (formatter.string(from: NSNumber(value: value)) ?? String(value))
    }

    /// The rate for a line of text: "0.5868".
    public static func rateText(_ rate: Double) -> String { String(format: "%.4f", locale: Locale(identifier: "en_US"), rate) }

    /// A markup for a chip: "0%", "2%", "3.5%".
    public static func percentText(_ percent: Double) -> String {
        let whole = percent == percent.rounded()
        return (whole ? String(Int(percent)) : String(format: "%.1f", locale: Locale(identifier: "en_US"), percent)) + "%"
    }

    // MARK: Typing

    /// The most digits a keypad amount holds, so it never overflows.
    public static let maxDigits = 9

    /// What the keypad does to an amount.
    public enum Key: Sendable, Equatable {
        case digit(Int), doubleZero, tripleZero, backspace, clear
    }

    public static func apply(_ key: Key, to amount: Int) -> Int {
        func append(_ text: String) -> Int {
            let next = String(amount) + text
            guard amount != 0 || text.contains(where: { $0 != "0" }) else { return 0 }
            let digits = amount == 0 ? text : next
            guard digits.count <= maxDigits else { return amount }
            return Int(digits) ?? amount
        }
        switch key {
        case .digit(let d): return append(String(d))
        case .doubleZero: return append("00")
        case .tripleZero: return append("000")
        case .backspace: return amount / 10
        case .clear: return 0
        }
    }
}

/// A rate and where it is from.
public struct CurrencyRate: Sendable, Equatable, Codable {
    /// Rupees for one yen.
    public var rate: Double
    /// The reference date the rate is for, "2026-11-17".
    public var date: String
    /// When the app read it.
    public var fetchedAt: Date

    public init(rate: Double, date: String, fetchedAt: Date) {
        self.rate = rate
        self.date = date
        self.fetchedAt = fetchedAt
    }

    /// Built in, for the first launch without a connection.
    public static let fallback = CurrencyRate(rate: 0.5868, date: "2026-11-17", fetchedAt: .distantPast)

    /// A rate older than this is read again when the tab opens.
    public static let staleAfter: TimeInterval = 12 * 3600

    public func isStale(now: Date) -> Bool { now.timeIntervalSince(fetchedAt) > Self.staleAfter }

    /// "17 Nov" for the date of the rate.
    public var dateText: String {
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return date }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(parts[2]) \(months[parts[1] - 1])"
    }

    /// The Frankfurter answer for `latest?base=JPY&symbols=INR`.
    public static func parse(_ data: Data, now: Date) -> CurrencyRate? {
        struct Answer: Decodable { var date: String; var rates: [String: Double] }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data),
              let rate = answer.rates["INR"], rate > 0, rate.isFinite else { return nil }
        return CurrencyRate(rate: rate, date: answer.date, fetchedAt: now)
    }
}
