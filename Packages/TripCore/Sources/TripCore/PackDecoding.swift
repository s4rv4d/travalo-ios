import Foundation

/// A decoded pack plus everything that had to be left out to decode it.
public struct DecodedPack: Sendable, Hashable {
    public var pack: Pack
    /// Decoding issues only. Run `validate(_:)` on the pack for referential integrity.
    public var issues: [PackIssue]

    public init(pack: Pack, issues: [PackIssue]) {
        self.pack = pack
        self.issues = issues
    }
}

/// Decodes a pack tolerantly.
///
/// Every collection is decoded element by element: a malformed element is left out and reported
/// as a `PackIssue`, the rest of the pack survives. Unknown fields are ignored, unknown
/// `kind`/`type`/`mode` strings become `.unknown(String)`, and a missing collection is empty.
///
/// Throws only when there is no pack to return: invalid JSON, an unsupported `schema`, or a
/// missing top-level field.
public func decodePack(from data: Data) throws(PackDecodingError) -> DecodedPack {
    let collector = IssueCollector()
    let decoder = JSONDecoder()
    decoder.userInfo[.packIssueCollector] = collector
    do {
        let pack = try decoder.decode(Pack.self, from: data)
        return DecodedPack(pack: pack, issues: collector.issues)
    } catch let error as PackDecodingError {
        throw error
    } catch let error as DecodingError {
        if case .dataCorrupted(let context) = error, context.codingPath.isEmpty {
            throw .malformedJSON(context.debugDescription)
        }
        throw .invalidEnvelope(describe(error))
    } catch {
        throw .malformedJSON(String(describing: error))
    }
}

// MARK: - Issue collection

/// Gathers issues while a `JSONDecoder` runs. Passed through `userInfo`; decoding without one
/// (for example a plain `JSONDecoder().decode(Pack.self, ...)`) is equally tolerant but silent.
final class IssueCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [PackIssue] = []

    func add(_ issue: PackIssue) {
        lock.lock()
        storage.append(issue)
        lock.unlock()
    }

    var issues: [PackIssue] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

extension CodingUserInfoKey {
    static let packIssueCollector = CodingUserInfoKey(rawValue: "TripCore.packIssueCollector")!
}

// MARK: - Element-by-element arrays

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
    init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
}

extension KeyedDecodingContainer {
    /// Decodes an array one element at a time. A missing or null key gives an empty array; an
    /// element that fails to decode is skipped and reported to the decoder's issue collector.
    func decodeLossyArray<T: Decodable>(_ type: T.Type, forKey key: Key, decoder: Decoder) -> [T] {
        guard contains(key), (try? decodeNil(forKey: key)) != true else { return [] }
        let collector = decoder.userInfo[.packIssueCollector] as? IssueCollector
        let arrayPath = pathText(codingPath) + (codingPath.isEmpty ? "" : ".") + key.stringValue

        var elements: UnkeyedDecodingContainer
        do {
            elements = try nestedUnkeyedContainer(forKey: key)
        } catch {
            collector?.add(PackIssue(
                severity: .error, code: .malformedCollection, path: arrayPath,
                message: "expected an array; decoded as empty"))
            return []
        }

        var result: [T] = []
        var index = 0
        while !elements.isAtEnd {
            // superDecoder() always consumes one element, so a bad element cannot stall the loop.
            guard let elementDecoder = try? elements.superDecoder() else { break }
            do {
                result.append(try T(from: elementDecoder))
            } catch {
                let id = (try? elementDecoder.container(keyedBy: AnyKey.self))
                    .flatMap { try? $0.decode(String.self, forKey: AnyKey(stringValue: "id")!) }
                collector?.add(PackIssue(
                    severity: .error, code: .malformedElement, path: "\(arrayPath)[\(index)]",
                    entityId: id, message: describe(error)))
            }
            index += 1
        }
        return result
    }
}

// MARK: - Error text

func pathText(_ path: [CodingKey]) -> String {
    var text = ""
    for key in path {
        if let index = key.intValue {
            text += "[\(index)]"
        } else {
            text += (text.isEmpty ? "" : ".") + key.stringValue
        }
    }
    return text
}

func describe(_ error: Error) -> String {
    guard let error = error as? DecodingError else { return String(describing: error) }
    switch error {
    case .keyNotFound(let key, let context):
        let parent = pathText(context.codingPath)
        return "missing required field '\(parent.isEmpty ? "" : parent + ".")\(key.stringValue)'"
    case .typeMismatch(_, let context):
        return "wrong type at '\(pathText(context.codingPath))': \(context.debugDescription)"
    case .valueNotFound(_, let context):
        return "null where a value is required at '\(pathText(context.codingPath))'"
    case .dataCorrupted(let context):
        let path = pathText(context.codingPath)
        return path.isEmpty ? context.debugDescription : "invalid value at '\(path)': \(context.debugDescription)"
    @unknown default:
        return String(describing: error)
    }
}
