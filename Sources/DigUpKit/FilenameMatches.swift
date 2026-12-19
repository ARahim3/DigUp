import Foundation

/// Shared rules for the in-memory changes and Spotlight's local filename query.
public struct FilenameMatches: Sendable {
    public let variants: [String]
    public let partials: [[String]]

    public init(_ text: String) {
        variants = QuickTools.variants(text)
        // Avoid expensive substring queries on very short prefixes or wildcard-only input.
        partials = variants.compactMap { name in
            let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count <= 6, name.filter({ $0.isLetter || $0.isNumber }).count >= 3,
                !name.contains("*"), !name.contains("?") else { return nil }
            return words
        }
    }

    private func contains(_ name: String, _ text: String, anchored: Bool = false) -> Bool {
        var options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if anchored { options.insert(.anchored) }
        return name.range(of: text, options: options) != nil
    }

    /// Exact, stem, prefix, then all words anywhere. Input order breaks ties (newest first).
    private func rank(_ path: String) -> Int? {
        let name = (path as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        for variant in variants {
            if name.compare(variant, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return 0 }
        }
        if variants.contains(where: { stem.compare($0, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
            return 1
        }
        if variants.contains(where: { contains(name, $0, anchored: true) }) { return 2 }
        return partials.contains { words in words.allSatisfy { contains(name, $0) } } ? 3 : nil
    }

    public func ranked(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        var buckets = Array(repeating: [String](), count: 4)
        for path in paths where seen.insert(path).inserted {
            if let priority = rank(path) { buckets[priority].append(path) }
        }
        return buckets.flatMap { $0 }
    }
}
