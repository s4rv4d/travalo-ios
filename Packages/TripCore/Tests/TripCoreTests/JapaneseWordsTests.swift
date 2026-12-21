import Foundation
import Testing
@testable import TripCore

@Suite("Japanese words")
struct JapaneseWordsTests {
    @Test func listIsTheRightSize() {
        #expect(JapaneseWords.all.count >= 80)
        #expect(JapaneseWords.all.count <= 120)
    }

    @Test func noEmptyFields() {
        for word in JapaneseWords.all {
            #expect(!word.id.isEmpty)
            #expect(!word.japanese.isEmpty, "\(word.id)")
            #expect(!word.romaji.isEmpty, "\(word.id)")
            #expect(!word.english.isEmpty, "\(word.id)")
            if let reading = word.reading { #expect(!reading.isEmpty, "\(word.id)") }
            if let note = word.note { #expect(!note.isEmpty, "\(word.id)") }
        }
    }

    @Test func idsAreUnique() {
        let ids = JapaneseWords.all.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func everyCategoryHasWords() {
        for category in WordCategory.allCases {
            #expect(!JapaneseWords.words(in: category).isEmpty, "\(category)")
        }
    }

    @Test func readingIsKanaAndOnlyGivenWhenDifferent() {
        for word in JapaneseWords.all {
            guard let reading = word.reading else { continue }
            #expect(reading != word.japanese, "\(word.id)")
        }
    }

    @Test func romajiHasNoStrayCharacters() {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZāīūēō '-?~")
        for word in JapaneseWords.all {
            #expect(word.romaji.unicodeScalars.allSatisfy { allowed.contains($0) }, "\(word.id)")
        }
    }

    // MARK: Search

    @Test func romajiMatchesWithAndWithoutMacrons() {
        #expect(JapaneseWords.search("arigato").map(\.id).contains("thanks"))
        #expect(JapaneseWords.search("arigatō").map(\.id).contains("thanks"))
        #expect(JapaneseWords.search("ARIGATOU").map(\.id).contains("thanks"))
        #expect(JapaneseWords.search("kyukyusha").map(\.id).contains("call-ambulance"))
        #expect(JapaneseWords.search("daijobu").map(\.id).contains("im-ok"))
        #expect(JapaneseWords.search("kinen").map(\.id).contains("no-smoking"))
    }

    @Test func englishMatches() {
        #expect(JapaneseWords.search("exit").map(\.id).contains("exit"))
        #expect(JapaneseWords.search("Toilet").map(\.id).contains("toilet"))
        #expect(JapaneseWords.search("check please").map(\.id).contains("check"))
    }

    @Test func japaneseAndKanaMatch() {
        #expect(JapaneseWords.search("出口").map(\.id).contains("exit"))
        #expect(JapaneseWords.search("でぐち").map(\.id).contains("exit"))
        #expect(JapaneseWords.search("デグチ").map(\.id).contains("exit"))
        // A katakana word found by hiragana.
        #expect(JapaneseWords.search("といれ").map(\.id).contains("toilet"))
    }

    @Test func precomputedKeysMatchFreshFolding() {
        // The search used to fold every word on every keystroke; the stored keys must say the same.
        func naive(_ query: String) -> [String] {
            let tokens = JapaneseWords.fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard !tokens.isEmpty else { return JapaneseWords.all.map(\.id) }
            return JapaneseWords.all.filter { word in
                let general = JapaneseWords.fold(
                    [word.japanese, word.reading ?? "", word.english, word.note ?? ""].joined(separator: " "))
                let romaji = JapaneseWords.fold(word.romaji)
                return tokens.allSatisfy {
                    general.contains($0) || romaji.contains($0)
                        || JapaneseWords.squash(romaji).contains(JapaneseWords.squash($0))
                }
            }.map(\.id)
        }
        let queries = ["", "a", "arigatou", "ARIGATŌ", "toukyou", "check please", "でぐち", "デグチ", "出口",
                       "110", "yen", "o", "kyu", "Sumimasen", "wi-fi", "zzz", "station exit", "ｴｷ"]
        for query in queries {
            #expect(JapaneseWords.search(query).map(\.id) == naive(query), "\(query)")
        }
        for word in JapaneseWords.all {
            #expect(word.searchKey.romaji == JapaneseWords.fold(word.romaji), "\(word.id)")
        }
    }

    @Test func emptyQueryReturnsEverythingAndNonsenseNothing() {
        #expect(JapaneseWords.search("  ").count == JapaneseWords.all.count)
        #expect(JapaneseWords.search("zzzqqq").isEmpty)
    }

    // MARK: Links

    @Test func sourcesAreHttpsAndDistinct() {
        #expect(!JapaneseWords.sources.isEmpty)
        for source in JapaneseWords.sources { #expect(source.url.scheme == "https") }
        #expect(Set(JapaneseWords.sources.map(\.id)).count == JapaneseWords.sources.count)
    }

    @Test func jishoLinkIsPercentEncoded() {
        #expect(JapaneseWords.jishoURL(for: "出口")?.absoluteString == "https://jisho.org/search/%E5%87%BA%E5%8F%A3")
        #expect(JapaneseWords.jishoURL(for: "〜はどこですか？")?.absoluteString
            == "https://jisho.org/search/%E3%81%AF%E3%81%A9%E3%81%93%E3%81%A7%E3%81%99%E3%81%8B")
        #expect(JapaneseWords.jishoURL(for: "110")?.absoluteString == "https://jisho.org/search/110")
        #expect(JapaneseWords.jishoURL(for: "〜？") == nil)
    }

    @Test func everyWordHasAJishoLink() {
        for word in JapaneseWords.all { #expect(word.jishoURL != nil, "\(word.id)") }
    }
}
