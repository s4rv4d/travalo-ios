import Foundation
import Observation
import TripCore

/// State of the Currency tab: the amount being typed, the direction, the tax and card-fee
/// settings, and the rate (live from the ECB through Frankfurter, cached, or the user's own).
@MainActor
@Observable
final class CurrencyModel {
    enum Status: Equatable {
        case idle
        case loading
        /// The last try failed; the cached or built-in rate is showing.
        case offline
    }

    private enum Key {
        static let rate = "currency.rate"
        static let fee = "currency.feePercent"
        static let custom = "currency.customRate"
        static let tax = "currency.addsTax"
    }

    static let endpoint = URL(string: "https://api.frankfurter.dev/v1/latest?base=JPY&symbols=INR")!

    /// The whole yen or rupees typed, in the input currency.
    var amount = 0
    var direction: CurrencyConversion.Direction = .yenToRupee
    var addsTax: Bool { didSet { defaults.set(addsTax, forKey: Key.tax) } }
    var feePercent: Double { didSet { defaults.set(feePercent, forKey: Key.fee) } }
    /// The user's own rate (from their forex card); replaces the live one while set.
    var customRate: Double? { didSet { defaults.set(customRate ?? 0, forKey: Key.custom) } }
    private(set) var stored: CurrencyRate
    private(set) var status: Status = .idle

    private let defaults: UserDefaults
    private let session: URLSession

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let config = URLSessionConfiguration.ephemeral   // no cookies, no cache on disk
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 10
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
        if let data = defaults.data(forKey: Key.rate), let saved = try? JSONDecoder().decode(CurrencyRate.self, from: data) {
            stored = saved
        } else {
            stored = .fallback
        }
        addsTax = defaults.bool(forKey: Key.tax)
        feePercent = defaults.double(forKey: Key.fee)
        let custom = defaults.double(forKey: Key.custom)
        customRate = custom > 0 ? custom : nil
    }

    // MARK: Derived

    var usesCustomRate: Bool { customRate != nil }
    var rate: Double { customRate ?? stored.rate }
    /// Only a rate that came from the network has a real fetch time; the built-in one does not.
    var isBuiltIn: Bool { stored.fetchedAt == .distantPast }

    var conversion: CurrencyConversion {
        CurrencyConversion(rate: rate, addsTax: addsTax && direction == .yenToRupee, feePercent: feePercent)
    }

    var inputText: String {
        direction == .yenToRupee ? CurrencyConversion.yenText(amount) : CurrencyConversion.rupeeText(amount)
    }

    /// The result in the other currency: whole rupees, or whole yen.
    var resultText: String {
        switch direction {
        case .yenToRupee: CurrencyConversion.rupeeText(conversion.rupees(forYen: amount))
        case .rupeeToYen: CurrencyConversion.yenText(conversion.yen(forRupees: amount))
        }
    }

    /// The yen price once tax is added, for the "¥1,280 + tax = ¥1,408" line.
    var taxLine: String? {
        guard direction == .yenToRupee, addsTax else { return nil }
        return "\(CurrencyConversion.yenText(amount)) + tax = \(CurrencyConversion.yenText(conversion.yenWithTax(amount)))"
    }

    /// Paise and what the fee added, in the small line under the result.
    var detailLine: String {
        switch direction {
        case .yenToRupee:
            let exact = CurrencyConversion.rupeePaiseText(conversion.rupees(forYen: amount))
            guard feePercent > 0 else { return exact }
            return "\(exact) with \(CurrencyConversion.percentText(feePercent)) card fee"
        case .rupeeToYen:
            return feePercent > 0 ? "after a \(CurrencyConversion.percentText(feePercent)) card fee" : "at the rate above"
        }
    }

    /// Without the fee, when a fee is set (yen to rupees).
    var withoutFeeLine: String? {
        guard direction == .yenToRupee, feePercent > 0 else { return nil }
        return "\(CurrencyConversion.rupeePaiseText(conversion.rupeesAtRate(forYen: amount))) without it"
    }

    var chipAmounts: [Int] { [100, 500, 1000, 5000, 10_000] }

    func referenceRow(_ value: Int) -> (from: String, to: String) {
        switch direction {
        case .yenToRupee: (CurrencyConversion.yenText(value), CurrencyConversion.rupeeText(conversion.rupees(forYen: value)))
        case .rupeeToYen: (CurrencyConversion.rupeeText(value), CurrencyConversion.yenText(conversion.yen(forRupees: value)))
        }
    }

    /// "¥1 = ₹0.5868 · ECB rate, 17 Nov", or the offline and own-rate versions.
    var rateLine: String {
        let base = "¥1 = ₹\(CurrencyConversion.rateText(rate))"
        if usesCustomRate { return base + " · your rate" }
        if status == .offline || isBuiltIn {
            return base + (status == .offline ? " · offline, last rate from \(stored.dateText)" : " · built-in rate, \(stored.dateText)")
        }
        return base + " · ECB rate, \(stored.dateText)"
    }

    // MARK: Actions

    func press(_ key: CurrencyConversion.Key) { amount = CurrencyConversion.apply(key, to: amount) }

    func set(_ value: Int) { amount = value }

    func swap() {
        // The result becomes the new input, rounded to whole units, so the swap round-trips sensibly.
        let converted: Int
        switch direction {
        case .yenToRupee: converted = CurrencyConversion.wholeRupees(conversion.rupees(forYen: amount))
        case .rupeeToYen: converted = conversion.yen(forRupees: amount)
        }
        direction = direction.flipped
        amount = min(converted, 999_999_999)
    }

    /// Reads the live rate when the cached one is old (or `force`), keeping the cached one on failure.
    func refresh(force: Bool = false, now: Date = .now) async {
        guard force || stored.isStale(now: now) else { return }
        guard status != .loading else { return }
        status = .loading
        do {
            var request = URLRequest(url: Self.endpoint)
            request.httpShouldHandleCookies = false
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let fresh = CurrencyRate.parse(data, now: now) else { throw URLError(.badServerResponse) }
            stored = fresh
            if let encoded = try? JSONEncoder().encode(fresh) { defaults.set(encoded, forKey: Key.rate) }
            status = .idle
        } catch {
            status = .offline
        }
    }

    func useLiveRate() { customRate = nil }
}
