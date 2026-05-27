import Foundation

/// Custom autocorrect dictionary processor.
///
/// Two pure-function entry points, both side-effect-free and safe to call off-main:
/// - `apply(_:entries:)` runs the post-Whisper find/replace pass (R1 reactive layer).
/// - `buildPrompt(from:budget:)` builds the `--prompt` string for whisper-cpp (R1 preventive).
///
/// **Unicode correctness (R8/R9):** NSRegularExpression's `\b` boundary is ASCII-only by
/// default — `\bevolução\b` would fail because `ç` is not an ASCII word character. This
/// processor uses Unicode-property lookarounds `(?<![\p{L}\p{M}\p{N}_])` instead, which
/// correctly anchor on letters (including accented), combining marks, digits, and `_`.
/// Combined with NFC normalization at both input-side and entry-side, Portuguese
/// accents match regardless of the user's keyboard input method.
public struct DictionaryProcessor {

    /// Apply find/replace over `text` using the active dictionary entries.
    ///
    /// Behavior:
    /// - Empty `entries` → returns `text` unchanged (R6 no-op guard).
    /// - Entries are sorted by `from.count` descending so longer matches win first (R9).
    ///   Ties keep their relative insertion order via Swift's stable sort.
    /// - Each entry's `from` is regex-escaped (`escapedPattern`) and `to` is template-escaped
    ///   (`escapedTemplate`), so user-supplied special chars cannot break the matcher or
    ///   leak capture-group semantics.
    /// - Per-entry `wholeWord` defaults to true, `caseSensitive` defaults to false.
    /// - Replacement is sequential per entry over the running text — entry B can match the
    ///   output of entry A. This is intentional (composition) and load-bearing for cases
    ///   like `enzip → n8n` followed by `n8n → N8N`. Self-referential cycles are impossible
    ///   because each pass runs to completion before the next entry starts.
    public static func apply(_ text: String, entries: [DictionaryEntry]) -> String {
        guard !entries.isEmpty else { return text }

        // Input-side NFC defence: Whisper-cpp's UTF-8 output normalization is undefined,
        // and the editor save path also NFC-normalizes entry strings, so this guarantees
        // both sides match regardless of decomposition form.
        var result = text.precomposedStringWithCanonicalMapping

        // Stable longest-first sort: "evolução exponencial" matches before "evolução" alone.
        let sorted = entries.sorted { $0.from.count > $1.from.count }

        for entry in sorted {
            let from = entry.from.precomposedStringWithCanonicalMapping
            // Defensive skip — empty/whitespace-only `from` would produce a pattern that
            // matches everywhere. Editor should reject these at validation time, but the
            // matcher must not crash on hand-edited config.json.
            guard !from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let to = entry.to.precomposedStringWithCanonicalMapping
            let wholeWord = entry.wholeWord?.value ?? DictionaryEntry.defaultWholeWord
            let caseSensitive = entry.caseSensitive?.value ?? DictionaryEntry.defaultCaseSensitive

            let escapedFrom = NSRegularExpression.escapedPattern(for: from)
            // Unicode word-boundary lookarounds. \p{L} = letters, \p{M} = combining marks
            // (covers cedilla, tilde, acute when input is NFD-decomposed), \p{N} = numbers.
            let pattern = wholeWord
                ? "(?<![\\p{L}\\p{M}\\p{N}_])\(escapedFrom)(?![\\p{L}\\p{M}\\p{N}_])"
                : escapedFrom
            let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]

            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                // escapedPattern guarantees a valid regex literal; this path is defensive
                // only. If somehow reached, skip this entry rather than abort the whole pass.
                continue
            }

            let template = NSRegularExpression.escapedTemplate(for: to)
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: template
            )
        }

        return result
    }

    /// Build the Whisper `--prompt` string from the dictionary's corrected forms.
    ///
    /// Returns nil when no usable entries exist (empty dictionary, or all `to` values
    /// are empty/whitespace). Whisper-cpp accepts ~224 tokens of prompt; this guard uses
    /// a 1000-char proxy (conservative — Portuguese is denser per char than English).
    /// When the prompt would exceed `budget`, trailing entries are dropped one at a time
    /// in insertion order until it fits (R7 — first-inserted entries win).
    ///
    /// Format follows whisper.cpp + OpenAI guidance: `"Common terms: <a>, <b>, <c>"`.
    /// Only the `to` (corrected) values are included — the `from` (mis-heard) values
    /// would bias Whisper toward the wrong word.
    public static func buildPrompt(from entries: [DictionaryEntry], budget: Int = 1000) -> String? {
        var seen = Set<String>()
        var tos: [String] = []
        for entry in entries {
            let to = entry.to
                .precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !to.isEmpty else { continue }
            // Dedupe by NFC-normalized value, preserving first-occurrence position.
            // Two entries sharing the same `to` (e.g., enzip→n8n and enzippy→n8n)
            // would otherwise repeat "n8n" in the prompt — harmless to Whisper, just noise.
            guard seen.insert(to).inserted else { continue }
            tos.append(to)
        }
        guard !tos.isEmpty else { return nil }

        var prompt = "Common terms: " + tos.joined(separator: ", ")
        // Drop trailing entries until under budget. If even a single entry exceeds
        // the budget, return that entry's prompt anyway — better partial biasing than nothing.
        while prompt.count > budget && tos.count > 1 {
            tos.removeLast()
            prompt = "Common terms: " + tos.joined(separator: ", ")
        }
        return prompt
    }
}
