import Foundation
import Testing
@testable import TripCore

@Suite("Translate state")
struct TranslateStateTests {
    private func typed(_ text: String, _ direction: TranslateDirection = .enToJa) -> TranslationSlot {
        TranslationSlot(input: text, direction: direction)
    }

    // MARK: Accepting results

    @Test func resultForTheCurrentRequestIsShown() throws {
        var slot = typed("Where is the station? ")
        let r1 = slot.requestTranslation()
        let request = try #require(r1)
        #expect(request.text == "Where is the station?")
        #expect(slot.isWorking && slot.isStale)
        let r2 = slot.accept(id: request.id, result: "駅はどこですか")
        #expect(r2 == request)
        #expect(slot.output == "駅はどこですか")
        #expect(slot.outputSource == "Where is the station?")
        #expect(slot.outputMatchesInput && !slot.isStale && !slot.isWorking)
    }

    @Test func staleResultIsIgnoredAfterClear() throws {
        var slot = typed("Hello")
        let r3 = slot.requestTranslation()
        let request = try #require(r3)
        slot.clear()
        #expect(!slot.isWorking)
        let r4 = slot.accept(id: request.id, result: "こんにちは")
        #expect(r4 == nil)
        #expect(slot.output.isEmpty)
        #expect(slot.input.isEmpty)
    }

    @Test func clearingByEmptyInputAlsoDropsTheRequest() throws {
        var slot = typed("Hello")
        let r5 = slot.requestTranslation()
        let request = try #require(r5)
        slot.input = "   "
        let r6 = slot.requestTranslation()
        #expect(r6 == nil)
        #expect(!slot.isWorking)
        let r7 = slot.accept(id: request.id, result: "こんにちは")
        #expect(r7 == nil)
        #expect(slot.output.isEmpty)
    }

    @Test func olderRequestLosesToNewer() throws {
        var slot = typed("Hel")
        let r8 = slot.requestTranslation()
        let first = try #require(r8)
        slot.input = "Hello"
        let r9 = slot.requestTranslation()
        let second = try #require(r9)
        #expect(second.id > first.id)
        let r10 = slot.accept(id: first.id, result: "ヘル")
        #expect(r10 == nil)
        #expect(slot.output.isEmpty)
        let r11 = slot.accept(id: second.id, result: "こんにちは")
        #expect(r11 != nil)
        #expect(slot.output == "こんにちは")
    }

    @Test func backToShownTextDropsTheRequestInFlight() throws {
        var slot = typed("Hello")
        let r12 = slot.requestTranslation()
        let first = try #require(r12)
        slot.accept(id: first.id, result: "こんにちは")
        slot.input = "Hello there"
        let r13 = slot.requestTranslation()
        let second = try #require(r13)
        slot.input = "Hello"
        let r14 = slot.requestTranslation()
        #expect(r14 == nil)
        #expect(!slot.isWorking)
        let r15 = slot.accept(id: second.id, result: "やあ")
        #expect(r15 == nil)
        #expect(slot.output == "こんにちは")
    }

    @Test func sameTextTwiceIsSentOnce() throws {
        var slot = typed("Thank you")
        let r16 = slot.requestTranslation()
        #expect(r16 != nil)
        // "Done" and the typing pause both ask.
        let r17 = slot.requestTranslation()
        #expect(r17 == nil)
        #expect(slot.isWorking)
    }

    @Test func cancelledRequestIsSentAgain() throws {
        var slot = typed("Thank you")
        let r18 = slot.requestTranslation()
        let request = try #require(r18)
        slot.interrupted(id: request.id)
        #expect(slot.isWorking)
        let r19 = slot.requestTranslation()
        let again = try #require(r19)
        #expect(again == request)
        let r20 = slot.accept(id: request.id, result: "ありがとう")
        #expect(r20 != nil)
    }

    @Test func failureOnlyCountsForTheCurrentRequest() throws {
        var slot = typed("A")
        let r21 = slot.requestTranslation()
        let old = try #require(r21)
        slot.input = "B"
        let r22 = slot.requestTranslation()
        let current = try #require(r22)
        let r23 = slot.fail(id: old.id, message: "x")
        #expect(!r23)
        #expect(slot.failure == nil)
        let r24 = slot.fail(id: current.id, message: "Could not translate")
        #expect(r24)
        #expect(slot.failure == "Could not translate")
        #expect(!slot.isWorking)
    }

    // MARK: Swap

    @Test func swapWithNoOutputKeepsTheInput() throws {
        var slot = typed("Good morning")
        let r25 = slot.requestTranslation()
        let request = try #require(r25)
        slot.swap()
        #expect(slot.input == "Good morning")
        #expect(slot.direction == .jaToEn)
        // The late enToJa result is not taken for the flipped direction.
        let r26 = slot.accept(id: request.id, result: "おはよう")
        #expect(r26 == nil)
        #expect(slot.output.isEmpty)
        let r27 = slot.requestTranslation()
        let again = try #require(r27)
        #expect(again.direction == .jaToEn)
        #expect(again.text == "Good morning")
    }

    @Test func swapWithOutputMovesItToTheInput() throws {
        var slot = typed("Good morning")
        let r28 = slot.requestTranslation()
        let request = try #require(r28)
        slot.accept(id: request.id, result: "おはようございます")
        slot.swap()
        #expect(slot.input == "おはようございます")
        #expect(slot.direction == .jaToEn)
        #expect(slot.output.isEmpty)
        let r29 = slot.requestTranslation()
        let next = try #require(r29)
        #expect(next.text == "おはようございます" && next.direction == .jaToEn)
    }

    @Test func swapWithOutOfDateOutputKeepsTheTypedText() throws {
        var slot = typed("Good")
        let r30 = slot.requestTranslation()
        let request = try #require(r30)
        slot.accept(id: request.id, result: "良い")
        slot.input = "Good night"
        slot.swap()
        #expect(slot.input == "Good night")
    }

    @Test func acceptedRequestCarriesItsOwnDirection() throws {
        var slot = typed("Hello")
        let r31 = slot.requestTranslation()
        let request = try #require(r31)
        let r32 = slot.accept(id: request.id, result: "こんにちは")
        let answered = try #require(r32)
        #expect(answered.direction == .enToJa)
        #expect(slot.currentEntry?.direction == .enToJa)
        #expect(slot.currentEntry?.source == "Hello")
    }

    // MARK: Output belongs to its source

    @Test func entryOnlyWhileOutputMatchesInput() throws {
        var slot = typed("Water")
        let r33 = slot.requestTranslation()
        let request = try #require(r33)
        slot.accept(id: request.id, result: "水")
        #expect(slot.currentEntry?.target == "水")
        slot.input = "Water please"
        #expect(slot.currentEntry == nil)
        #expect(slot.isStale)
        #expect(slot.output == "水")
        #expect(slot.outputSource == "Water")
    }

    @Test func recentTapNeedsNoRequest() {
        var slot = typed("something else")
        let entry = TranslationEntry(direction: .jaToEn, source: "出口", target: "Exit")
        slot.show(entry)
        #expect(slot.input == "出口")
        #expect(slot.direction == .jaToEn)
        #expect(slot.output == "Exit")
        #expect(slot.outputMatchesInput)
        #expect(!slot.isStale)
        let r34 = slot.requestTranslation()
        #expect(r34 == nil)
    }

    @Test func cameraTextKeepsOutputTiedToItsSource() throws {
        var slot = TranslationSlot()
        slot.set(input: "出口", direction: .jaToEn)
        let r35 = slot.requestTranslation()
        let request = try #require(r35)
        slot.set(input: "入口", direction: .jaToEn)
        #expect(!slot.isWorking)
        let r36 = slot.accept(id: request.id, result: "Exit")
        #expect(r36 == nil)
        let r37 = slot.requestTranslation()
        let next = try #require(r37)
        slot.accept(id: next.id, result: "Entrance")
        slot.set(input: "出口", direction: .jaToEn)
        #expect(!slot.outputMatchesInput)
    }

    // MARK: History

    @Test func historyReplacesSameTextAndCaps() {
        var history: [TranslationEntry] = []
        for i in 0..<60 {
            history = TranslationHistory.recording(.init(direction: .enToJa, source: "t\(i)", target: "x"), in: history)
        }
        #expect(history.count == TranslationHistory.limit)
        history = TranslationHistory.recording(.init(direction: .enToJa, source: "t55", target: "y"), in: history)
        #expect(history.count == TranslationHistory.limit)
        #expect(history.first?.target == "y")
        #expect(history.filter { $0.source == "t55" }.count == 1)
        // The other direction is a separate entry.
        history = TranslationHistory.recording(.init(direction: .jaToEn, source: "t55", target: "z"), in: history)
        #expect(history.filter { $0.source == "t55" }.count == 2)
    }

    // MARK: Saved state

    @Test func savedStateRoundTrips() throws {
        var slot = typed("Where is the toilet?")
        let r38 = slot.requestTranslation()
        let request = try #require(r38)
        slot.accept(id: request.id, result: "トイレはどこですか")
        let saved = slot.saving(mode: "Camera")
        let data = try #require(saved.encoded())
        let decoded = try #require(TranslateSavedState.decode(data))
        #expect(decoded == saved)
        #expect(decoded.mode == "Camera")
        let restored = TranslationSlot(restoring: decoded)
        #expect(restored.input == slot.input)
        #expect(restored.direction == slot.direction)
        #expect(restored.output == "トイレはどこですか")
        #expect(restored.outputMatchesInput)
        #expect(!restored.isWorking)
    }

    @Test func restoredUnfinishedInputAsksAgain() throws {
        var slot = typed("Hello", .jaToEn)
        _ = slot.requestTranslation()
        var restored = TranslationSlot(restoring: slot.saving(mode: "Type"))
        #expect(restored.direction == .jaToEn)
        #expect(restored.output.isEmpty)
        let request = restored.requestTranslation()
        #expect(request?.text == "Hello")
    }

    @Test func savedStateToleratesMissingAndBadData() throws {
        #expect(TranslateSavedState.decode(nil) == nil)
        #expect(TranslateSavedState.decode(Data("nope".utf8)) == nil)
        let partial = try #require(TranslateSavedState.decode(Data(#"{"input":"Hi","direction":"jaToEn"}"#.utf8)))
        #expect(partial.input == "Hi")
        #expect(partial.direction == .jaToEn)
        #expect(partial.outputDirection == .jaToEn)
        #expect(partial.mode == "")
        // An output without the text it translates is dropped.
        let orphan = TranslationSlot(restoring: TranslateSavedState(input: "Hi", output: "やあ"))
        #expect(orphan.output.isEmpty)
    }

    @Test func entryCodingStaysCompatible() throws {
        // History saved by earlier versions (the app's own type) still decodes.
        let json = #"[{"id":"5E7C1B7A-3D0E-4B8A-9C61-2A1F0E6B9D11","direction":"enToJa","source":"Hi","target":"やあ","date":700000000}]"#
        let entries = try JSONDecoder().decode([TranslationEntry].self, from: Data(json.utf8))
        #expect(entries.first?.japanese == "やあ")
        #expect(entries.first?.english == "Hi")
    }
}
