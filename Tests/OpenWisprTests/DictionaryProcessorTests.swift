import XCTest
@testable import OpenWisprLib

final class DictionaryProcessorTests: XCTestCase {

    // MARK: - Helpers

    private func entry(_ from: String, _ to: String,
                       wholeWord: Bool = true, caseSensitive: Bool = false) -> DictionaryEntry {
        DictionaryEntry(
            from: from,
            to: to,
            wholeWord: FlexBool(wholeWord),
            caseSensitive: FlexBool(caseSensitive)
        )
    }

    // MARK: - apply: happy paths

    func testApplyReplacesSimpleWord() {
        let result = DictionaryProcessor.apply(
            "I use enzip daily",
            entries: [entry("enzip", "n8n")]
        )
        XCTAssertEqual(result, "I use n8n daily")
    }

    func testApplyReplacesMultiWordPhrase() {
        let result = DictionaryProcessor.apply(
            "essa evolução exponencial é boa",
            entries: [entry("evolução exponencial", "Evolução Exponencial")]
        )
        XCTAssertEqual(result, "essa Evolução Exponencial é boa")
    }

    func testApplyIsCaseInsensitiveByDefault() {
        let result = DictionaryProcessor.apply(
            "HELLO world",
            entries: [entry("hello", "Olá")]
        )
        XCTAssertEqual(result, "Olá world")
    }

    // MARK: - apply: empty/edge

    func testApplyWithEmptyDictionaryIsNoOp() {
        XCTAssertEqual(DictionaryProcessor.apply("foo bar", entries: []), "foo bar")
    }

    func testApplyOnEmptyInputReturnsEmpty() {
        XCTAssertEqual(
            DictionaryProcessor.apply("", entries: [entry("enzip", "n8n")]),
            ""
        )
    }

    func testApplySkipsEntryWithEmptyFrom() {
        // An empty `from` would produce a pattern matching everywhere — must be skipped.
        let result = DictionaryProcessor.apply(
            "hello world",
            entries: [entry("", "BAD"), entry("hello", "Olá")]
        )
        XCTAssertEqual(result, "Olá world")
    }

    func testApplySkipsEntryWithWhitespaceOnlyFrom() {
        let result = DictionaryProcessor.apply(
            "hello world",
            entries: [entry("   ", "BAD"), entry("hello", "Olá")]
        )
        XCTAssertEqual(result, "Olá world")
    }

    // MARK: - apply: Unicode word boundaries (LOAD-BEARING for Portuguese correctness)

    func testApplyMatchesAccentedWordWithBoundary() {
        // The whole point of using \p{L}\p{M}\p{N}_ lookarounds instead of \b.
        // \b is ASCII-only and would fail to match around the cedilla.
        let result = DictionaryProcessor.apply(
            "a evolução exponencial",
            entries: [entry("evolução", "X", wholeWord: true)]
        )
        XCTAssertEqual(result, "a X exponencial")
    }

    func testApplyDoesNotMatchAccentedSubstringWithWholeWord() {
        // "subevolução" must NOT match "evolução" when whole-word is on.
        // ASCII \b would WRONGLY match here because \b sees "sub" → non-word ç → boundary.
        let result = DictionaryProcessor.apply(
            "subevolução",
            entries: [entry("evolução", "X", wholeWord: true)]
        )
        XCTAssertEqual(result, "subevolução")
    }

    func testApplyMatchesAccentedSubstringWithoutWholeWord() {
        // Same input, whole-word OFF → substring match allowed.
        let result = DictionaryProcessor.apply(
            "subevolução",
            entries: [entry("evolução", "X", wholeWord: false)]
        )
        XCTAssertEqual(result, "subX")
    }

    func testApplyRespectsBoundaryAtEndOfWord() {
        // Trailing accented char + word boundary.
        let result = DictionaryProcessor.apply(
            "a evolução. fim",
            entries: [entry("evolução", "X", wholeWord: true)]
        )
        XCTAssertEqual(result, "a X. fim")
    }

    // MARK: - apply: case sensitivity

    func testApplyCaseSensitiveOnlyMatchesExactCase() {
        let result = DictionaryProcessor.apply(
            "tcc paper and TCC paper",
            entries: [entry("TCC", "Thesis", caseSensitive: true)]
        )
        XCTAssertEqual(result, "tcc paper and Thesis paper")
    }

    func testApplyCaseInsensitiveMatchesAnyCase() {
        let result = DictionaryProcessor.apply(
            "tcc paper and TCC paper",
            entries: [entry("tcc", "X", caseSensitive: false)]
        )
        XCTAssertEqual(result, "X paper and X paper")
    }

    // MARK: - apply: longest-match-first ordering (R9)

    func testApplyMatchesLongestEntryFirst() {
        let result = DictionaryProcessor.apply(
            "essa evolução exponencial é boa",
            entries: [
                entry("evolução exponencial", "A"),
                entry("evolução", "B"),
            ]
        )
        // "evolução exponencial" (20 chars) sorts before "evolução" (8 chars).
        // Without longest-first sort, the result would be "essa B exponencial".
        XCTAssertEqual(result, "essa A é boa")
    }

    func testApplyMatchesLongestEntryFirstWhenDeclaredInReverseOrder() {
        // Declaration order should NOT matter — sort by length is what matters.
        let result = DictionaryProcessor.apply(
            "essa evolução exponencial é boa",
            entries: [
                entry("evolução", "B"),
                entry("evolução exponencial", "A"),
            ]
        )
        XCTAssertEqual(result, "essa A é boa")
    }

    // MARK: - apply: chained replacements (intentional cascading per design)

    func testApplyChainsReplacementsAcrossEntries() {
        // enzip (5 chars) sorts before n8n (3 chars). After enzip→n8n, the running
        // text contains "n8n", which the next entry n8n→N8N then matches.
        // This is the intended composition behavior, not a bug.
        let result = DictionaryProcessor.apply(
            "I use enzip daily",
            entries: [
                entry("enzip", "n8n"),
                entry("n8n", "N8N"),
            ]
        )
        XCTAssertEqual(result, "I use N8N daily")
    }

    // MARK: - apply: NFC normalization

    func testApplyMatchesNFDInputAgainstNFCEntry() {
        // User's macOS keyboard input may produce NFD (decomposed) chars where the
        // entry is stored NFC (composed). NFC normalization at apply-time bridges that.
        let nfdInput = "a evolução exponencial".decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(nfdInput, "a evolução exponencial")  // sanity: actually NFD

        let result = DictionaryProcessor.apply(
            nfdInput,
            entries: [entry("evolução", "X", wholeWord: true)]
        )
        XCTAssertEqual(result, "a X exponencial")
    }

    // MARK: - apply: regex safety (escapedPattern on `from`)

    func testApplyEscapesRegexMetacharsInFrom() {
        // "1.0" with `.` as regex literal "any char" would WRONGLY match "100".
        // escapedPattern must turn "1.0" into a literal-string pattern.
        let result = DictionaryProcessor.apply(
            "version 100 of foo",
            entries: [entry("1.0", "VERSION", wholeWord: false)]
        )
        XCTAssertEqual(result, "version 100 of foo")  // no match — `.` was escaped
    }

    func testApplyMatchesLiteralDotInFrom() {
        // Same `from` should match the literal "1.0" exactly.
        let result = DictionaryProcessor.apply(
            "version 1.0 of foo",
            entries: [entry("1.0", "VERSION", wholeWord: false)]
        )
        XCTAssertEqual(result, "version VERSION of foo")
    }

    // MARK: - apply: template safety (escapedTemplate on `to`)

    func testApplyEscapesTemplateMetacharsInTo() {
        // "$1" without escapedTemplate would be interpreted as capture group 1.
        // With escapedTemplate, it becomes a literal "$1" in the output.
        let result = DictionaryProcessor.apply(
            "placeholder here",
            entries: [entry("placeholder", "$1")]
        )
        XCTAssertEqual(result, "$1 here")
    }

    func testApplyEscapesBackslashInTo() {
        let result = DictionaryProcessor.apply(
            "foo",
            entries: [entry("foo", "a\\b")]
        )
        XCTAssertEqual(result, "a\\b")
    }

    // MARK: - buildPrompt

    func testBuildPromptWithSingleEntry() {
        let prompt = DictionaryProcessor.buildPrompt(
            from: [entry("enzip", "n8n")]
        )
        XCTAssertEqual(prompt, "Common terms: n8n")
    }

    func testBuildPromptWithMultipleEntriesPreservesOrder() {
        let prompt = DictionaryProcessor.buildPrompt(
            from: [
                entry("a", "alpha"),
                entry("b", "beta"),
                entry("c", "gamma"),
            ]
        )
        XCTAssertEqual(prompt, "Common terms: alpha, beta, gamma")
    }

    func testBuildPromptReturnsNilForEmptyDictionary() {
        XCTAssertNil(DictionaryProcessor.buildPrompt(from: []))
    }

    func testBuildPromptReturnsNilWhenAllToValuesAreEmpty() {
        let prompt = DictionaryProcessor.buildPrompt(
            from: [entry("a", ""), entry("b", "   ")]
        )
        XCTAssertNil(prompt)
    }

    func testBuildPromptFiltersEmptyToValues() {
        let prompt = DictionaryProcessor.buildPrompt(
            from: [
                entry("a", "alpha"),
                entry("b", ""),       // dropped
                entry("c", "gamma"),
                entry("d", "   "),    // dropped
            ]
        )
        XCTAssertEqual(prompt, "Common terms: alpha, gamma")
    }

    func testBuildPromptDedupesIdenticalToValues() {
        // Two `from` values mapping to the same `to` — prompt should list it once.
        let prompt = DictionaryProcessor.buildPrompt(
            from: [
                entry("enzip", "n8n"),
                entry("enzippy", "n8n"),
                entry("bar", "baz"),
            ]
        )
        XCTAssertEqual(prompt, "Common terms: n8n, baz")
    }

    func testBuildPromptTruncatesByInsertionOrderWhenOverBudget() {
        // Build entries with predictable `to` values to compute expected truncation.
        let tos = (1...50).map { "term\($0)" }  // each ~6 chars + ", " = ~8 chars per
        let entries = tos.map { entry("k_\($0)", $0) }
        let budget = 100
        let prompt = DictionaryProcessor.buildPrompt(from: entries, budget: budget)
        XCTAssertNotNil(prompt)
        XCTAssertLessThanOrEqual(prompt!.count, budget)
        // First few entries must survive (insertion order; leading wins).
        XCTAssertTrue(prompt!.contains("term1"))
        XCTAssertTrue(prompt!.contains("term2"))
        // Last entry must be dropped.
        XCTAssertFalse(prompt!.contains("term50"))
    }

    func testBuildPromptReturnsSingleOversizedEntryAnyway() {
        // Even if a single entry exceeds budget, return it rather than nil.
        let big = String(repeating: "x", count: 2000)
        let prompt = DictionaryProcessor.buildPrompt(
            from: [entry("k", big)],
            budget: 100
        )
        XCTAssertNotNil(prompt)
        XCTAssertTrue(prompt!.contains(big))
    }

    func testBuildPromptNFCNormalizesOutput() {
        let nfd = "evolução".decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(nfd, "evolução")  // sanity
        let prompt = DictionaryProcessor.buildPrompt(from: [entry("k", nfd)])
        XCTAssertEqual(prompt, "Common terms: evolução")  // NFC composed in output
    }
}
