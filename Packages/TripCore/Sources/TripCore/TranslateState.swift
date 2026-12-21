import Foundation

// The Translate tab's pure state: which request is current, when a result is accepted, what swap
// does, what is saved across launches and what lands in Recent. The app's model drives the
// Translation framework and keeps this logic here so it can be tested.

/// English to Japanese or back.
public enum TranslateDirection: String, Codable, Sendable, CaseIterable {
    case enToJa, jaToEn

    public var source: Locale.Language { self == .enToJa ? Self.english : Self.japanese }
    public var target: Locale.Language { self == .enToJa ? Self.japanese : Self.english }
    public var sourceName: String { self == .enToJa ? "English" : "日本語 Japanese" }
    public var targetName: String { self == .enToJa ? "日本語 Japanese" : "English" }
    public var flipped: TranslateDirection { self == .enToJa ? .jaToEn : .enToJa }
    public var sourceOverline: String { self == .enToJa ? "English" : "Japanese" }
    public var targetOverline: String { self == .enToJa ? "Japanese" : "English" }

    static let english = Locale.Language(identifier: "en")
    static let japanese = Locale.Language(identifier: "ja")
}

/// A translation the person made (kept on this phone only).
public struct TranslationEntry: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var direction: TranslateDirection
    public var source: String
    public var target: String
    public var date: Date

    public init(id: UUID = UUID(), direction: TranslateDirection, source: String, target: String, date: Date = Date()) {
        self.id = id
        self.direction = direction
        self.source = source
        self.target = target
        self.date = date
    }

    public var english: String { direction == .enToJa ? source : target }
    public var japanese: String { direction == .enToJa ? target : source }
}

public enum TranslationHistory {
    public static let limit = 50

    /// `history` with `entry` first, replacing an older entry for the same text and direction.
    public static func recording(_ entry: TranslationEntry, in history: [TranslationEntry]) -> [TranslationEntry] {
        var list = history.filter { !($0.source == entry.source && $0.direction == entry.direction) }
        list.insert(entry, at: 0)
        if list.count > limit { list.removeLast(list.count - limit) }
        return list
    }
}

/// One translation asked for: the trimmed text, the direction it was asked in, and an id that says
/// whether its result is still wanted.
public struct TranslationRequest: Equatable, Hashable, Sendable {
    public let id: Int
    public let text: String
    public let direction: TranslateDirection

    public init(id: Int, text: String, direction: TranslateDirection) {
        self.id = id
        self.text = text
        self.direction = direction
    }
}

/// A text box and its translation (the Type tab has one, the Camera another).
///
/// The output always remembers the text and direction it translates (`outputSource`,
/// `outputDirection`), so it is never paired with newer input. A result is accepted only when its
/// request is still the pending one: clearing, a newer request or a swap all make older results stale.
public struct TranslationSlot: Equatable, Sendable {
    /// What the person typed (or the camera text they tapped), as typed.
    public var input: String
    public private(set) var direction: TranslateDirection
    public private(set) var output = ""
    /// The trimmed text `output` translates.
    public private(set) var outputSource = ""
    public private(set) var outputDirection: TranslateDirection
    /// The request whose result is wanted, if any.
    public private(set) var pending: TranslationRequest?
    /// False when `pending` still has to be sent (it was never sent, or it was cancelled).
    public private(set) var pendingSent = false
    /// Why the last request failed.
    public private(set) var failure: String?
    private var lastId = 0

    public init(input: String = "", direction: TranslateDirection = .enToJa) {
        self.input = input
        self.direction = direction
        self.outputDirection = direction
    }

    public static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var trimmedInput: String { Self.trim(input) }

    /// The output translates exactly what is typed now, in the current direction.
    public var outputMatchesInput: Bool {
        !output.isEmpty && outputSource == trimmedInput && outputDirection == direction
    }

    public var isWorking: Bool { pending != nil }

    /// The result on screen is not (yet) the translation of the input: dim it and show progress.
    public var isStale: Bool { isWorking || (!trimmedInput.isEmpty && !outputMatchesInput) }

    /// The translation on screen as an entry (for Save and Show to staff), only when it belongs to the input.
    public var currentEntry: TranslationEntry? {
        guard outputMatchesInput else { return nil }
        return TranslationEntry(direction: outputDirection, source: outputSource, target: output)
    }

    // MARK: Requests

    /// The request to send for the current input, or nil when nothing needs sending: the input is
    /// empty (the result is cleared), its translation is already showing, or the same text and
    /// direction is already on its way (so "Done" plus the typing pause send it once).
    public mutating func requestTranslation() -> TranslationRequest? {
        let text = trimmedInput
        guard !text.isEmpty else {
            clearResult()
            return nil
        }
        if let pending, pending.text == text, pending.direction == direction {
            if pendingSent { return nil }
            pendingSent = true
            return pending
        }
        if outputMatchesInput {
            // Back to text whose translation is showing: whatever was in flight is no longer wanted.
            pending = nil
            pendingSent = false
            failure = nil
            return nil
        }
        lastId += 1
        let request = TranslationRequest(id: lastId, text: text, direction: direction)
        pending = request
        pendingSent = true
        failure = nil
        return request
    }

    /// Whether a result for `id` would still be accepted.
    public func wants(_ id: Int) -> Bool { pending?.id == id }

    /// A result arrived. Returns the request it answers when it is still wanted (to record it with
    /// that request's text and direction), else nil and nothing changes.
    @discardableResult
    public mutating func accept(id: Int, result: String) -> TranslationRequest? {
        guard let request = pending, request.id == id else { return nil }
        pending = nil
        pendingSent = false
        output = result
        outputSource = request.text
        outputDirection = request.direction
        failure = nil
        return request
    }

    /// The request failed. Returns false when it was no longer wanted.
    @discardableResult
    public mutating func fail(id: Int, message: String) -> Bool {
        guard pending?.id == id else { return false }
        pending = nil
        pendingSent = false
        failure = message
        return true
    }

    /// The request was cancelled before it finished: it stays pending and is sent again by the
    /// next `requestTranslation()`.
    public mutating func interrupted(id: Int) {
        guard pending?.id == id else { return }
        pendingSent = false
    }

    // MARK: Editing

    /// The person cleared the text: drop the result and anything in flight.
    public mutating func clear() {
        input = ""
        clearResult()
    }

    private mutating func clearResult() {
        pending = nil
        pendingSent = false
        output = ""
        outputSource = ""
        failure = nil
    }

    /// Flip the direction. A translation of the input becomes the new input; with no (or an
    /// out-of-date) translation the typed text stays, to be translated the other way.
    public mutating func swap() {
        if outputMatchesInput { input = output }
        direction = direction.flipped
        clearResult()
    }

    /// New text in a given direction (a camera tap). The old output stays, tied to its own source.
    public mutating func set(input newInput: String, direction newDirection: TranslateDirection) {
        input = newInput
        direction = newDirection
        if let pending, pending.text != trimmedInput || pending.direction != direction {
            self.pending = nil
            pendingSent = false
        }
        failure = nil
    }

    /// Show a stored translation (a Recent tap) at once, with no request.
    public mutating func show(_ entry: TranslationEntry) {
        direction = entry.direction
        input = entry.source
        output = entry.target
        outputSource = Self.trim(entry.source)
        outputDirection = entry.direction
        pending = nil
        pendingSent = false
        failure = nil
    }

    // MARK: Saving

    public init(restoring saved: TranslateSavedState) {
        self.init(input: saved.input, direction: saved.direction)
        // An output is only kept with the text it translates.
        if !saved.output.isEmpty, !Self.trim(saved.outputSource).isEmpty {
            output = saved.output
            outputSource = Self.trim(saved.outputSource)
            outputDirection = saved.outputDirection
        }
    }

    public func saving(mode: String) -> TranslateSavedState {
        TranslateSavedState(mode: mode, direction: direction, input: input, output: output,
                            outputSource: outputSource, outputDirection: outputDirection)
    }
}

/// What the Translate tab keeps across launches (UserDefaults): the segment, the direction, the
/// typed text and its translation. Missing fields decode to their defaults.
public struct TranslateSavedState: Codable, Equatable, Sendable {
    public static let key = "translate.state.v1"

    public var mode: String
    public var direction: TranslateDirection
    public var input: String
    public var output: String
    public var outputSource: String
    public var outputDirection: TranslateDirection

    public init(mode: String = "", direction: TranslateDirection = .enToJa, input: String = "", output: String = "",
                outputSource: String = "", outputDirection: TranslateDirection = .enToJa) {
        self.mode = mode
        self.direction = direction
        self.input = input
        self.output = output
        self.outputSource = outputSource
        self.outputDirection = outputDirection
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decodeIfPresent(String.self, forKey: .mode)) ?? ""
        direction = (try? c.decodeIfPresent(TranslateDirection.self, forKey: .direction)) ?? .enToJa
        input = (try? c.decodeIfPresent(String.self, forKey: .input)) ?? ""
        output = (try? c.decodeIfPresent(String.self, forKey: .output)) ?? ""
        outputSource = (try? c.decodeIfPresent(String.self, forKey: .outputSource)) ?? ""
        outputDirection = (try? c.decodeIfPresent(TranslateDirection.self, forKey: .outputDirection)) ?? direction
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }

    public static func decode(_ data: Data?) -> TranslateSavedState? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(TranslateSavedState.self, from: data)
    }
}
