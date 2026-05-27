import XCTest
@testable import OpenWisprLib

final class ConfigTests: XCTestCase {

    // MARK: - effectiveMaxRecordings

    func testEffectiveMaxRecordingsNilDefaultsToZero() {
        XCTAssertEqual(Config.effectiveMaxRecordings(nil), 0)
    }

    func testEffectiveMaxRecordingsZero() {
        XCTAssertEqual(Config.effectiveMaxRecordings(0), 0)
    }

    func testEffectiveMaxRecordingsNegativeClampsToOne() {
        XCTAssertEqual(Config.effectiveMaxRecordings(-5), 1)
    }

    func testEffectiveMaxRecordingsWithinRange() {
        XCTAssertEqual(Config.effectiveMaxRecordings(1), 1)
        XCTAssertEqual(Config.effectiveMaxRecordings(10), 10)
        XCTAssertEqual(Config.effectiveMaxRecordings(100), 100)
    }

    func testEffectiveMaxRecordingsClampsAbove100() {
        XCTAssertEqual(Config.effectiveMaxRecordings(200), 100)
        XCTAssertEqual(Config.effectiveMaxRecordings(999), 100)
    }

    // MARK: - FlexBool decoding

    func testFlexBoolDecodesBool() throws {
        let json = #"{"spokenPunctuation": true}"#.data(using: .utf8)!
        let wrapper = try JSONDecoder().decode(FlexBoolWrapper.self, from: json)
        XCTAssertTrue(wrapper.spokenPunctuation.value)
    }

    func testFlexBoolDecodesStringTrue() throws {
        let json = #"{"spokenPunctuation": "yes"}"#.data(using: .utf8)!
        let wrapper = try JSONDecoder().decode(FlexBoolWrapper.self, from: json)
        XCTAssertTrue(wrapper.spokenPunctuation.value)
    }

    func testFlexBoolDecodesStringFalse() throws {
        let json = #"{"spokenPunctuation": "no"}"#.data(using: .utf8)!
        let wrapper = try JSONDecoder().decode(FlexBoolWrapper.self, from: json)
        XCTAssertFalse(wrapper.spokenPunctuation.value)
    }

    func testFlexBoolDecodesInt() throws {
        let json1 = #"{"spokenPunctuation": 1}"#.data(using: .utf8)!
        let wrapper1 = try JSONDecoder().decode(FlexBoolWrapper.self, from: json1)
        XCTAssertTrue(wrapper1.spokenPunctuation.value)

        let json0 = #"{"spokenPunctuation": 0}"#.data(using: .utf8)!
        let wrapper0 = try JSONDecoder().decode(FlexBoolWrapper.self, from: json0)
        XCTAssertFalse(wrapper0.spokenPunctuation.value)
    }

    // MARK: - Config JSON decoding

    func testConfigDecodesWithMaxRecordings() throws {
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "base.en",
            "language": "en",
            "spokenPunctuation": false,
            "maxRecordings": 5
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertEqual(config.maxRecordings, 5)
        XCTAssertEqual(config.modelSize, "base.en")
    }

    func testConfigDecodesWithoutMaxRecordings() throws {
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "small.en",
            "language": "en"
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertNil(config.maxRecordings)
        XCTAssertEqual(Config.effectiveMaxRecordings(config.maxRecordings), 0)
    }

    // MARK: - toggleMode decoding

    func testConfigDecodesToggleModeTrue() throws {
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "base.en",
            "language": "en",
            "toggleMode": true
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertEqual(config.toggleMode?.value, true)
    }

    func testConfigDecodesToggleModeFalse() throws {
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "base.en",
            "language": "en",
            "toggleMode": false
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertEqual(config.toggleMode?.value, false)
    }

    func testConfigDecodesWithoutToggleMode() throws {
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "base.en",
            "language": "en"
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertNil(config.toggleMode)
    }

    func testConfigDefaultToggleModeIsFalse() {
        let config = Config.defaultConfig
        XCTAssertEqual(config.toggleMode?.value, false)
    }

    // MARK: - Language and model constants

    func testSupportedLanguagesContainsEnglish() {
        XCTAssertTrue(Config.supportedLanguages.contains(where: { $0.code == "en" }))
    }

    func testSupportedLanguagesContainsAuto() {
        XCTAssertTrue(Config.supportedLanguages.contains(where: { $0.code == "auto" }))
    }

    func testSupportedModelsContainsDefault() {
        XCTAssertTrue(Config.supportedModels.contains("base.en"))
    }

    func testConfigDecodesLanguageAuto() throws {
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "base.en",
            "language": "auto"
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertEqual(config.language, "auto")
    }

    // MARK: - HotkeyConfig modifier flags

    func testModifierFlagsSingle() {
        let config = HotkeyConfig(keyCode: 49, modifiers: ["cmd"])
        XCTAssertEqual(config.modifierFlags, UInt64(1 << 20))
    }

    func testModifierFlagsMultiple() {
        let config = HotkeyConfig(keyCode: 49, modifiers: ["cmd", "shift"])
        let expected = UInt64(1 << 20) | UInt64(1 << 17)
        XCTAssertEqual(config.modifierFlags, expected)
    }

    func testModifierFlagsEmpty() {
        let config = HotkeyConfig(keyCode: 63, modifiers: [])
        XCTAssertEqual(config.modifierFlags, 0)
    }

    func testModifierFlagsIgnoresUnknown() {
        let config = HotkeyConfig(keyCode: 49, modifiers: ["cmd", "bogus"])
        XCTAssertEqual(config.modifierFlags, UInt64(1 << 20))
    }

    // MARK: - Dictionary fields (Phase 2.5)

    func testConfigDecodesWithDictionary() throws {
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "base.en",
            "language": "en",
            "dictionary": [
                {"from": "enzip", "to": "n8n", "wholeWord": true, "caseSensitive": false},
                {"from": "evolução", "to": "Evolução", "wholeWord": true, "caseSensitive": true}
            ],
            "dictionaryEnabled": true
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertEqual(config.dictionary?.count, 2)
        XCTAssertEqual(config.dictionary?[0].from, "enzip")
        XCTAssertEqual(config.dictionary?[0].to, "n8n")
        XCTAssertEqual(config.dictionary?[0].wholeWord?.value, true)
        XCTAssertEqual(config.dictionary?[0].caseSensitive?.value, false)
        XCTAssertEqual(config.dictionary?[1].from, "evolução")
        XCTAssertEqual(config.dictionary?[1].caseSensitive?.value, true)
        XCTAssertEqual(config.dictionaryEnabled?.value, true)
    }

    func testConfigDecodesWithoutDictionary() throws {
        // Existing user configs (Phase 1+2 era) lack these fields entirely.
        // They must continue to decode and both fields default to nil.
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "small.en",
            "language": "en"
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertNil(config.dictionary)
        XCTAssertNil(config.dictionaryEnabled)
    }

    func testDictionaryEntryDecodesWithoutToggles() throws {
        // wholeWord/caseSensitive are optional per-entry — missing keys mean
        // the consumer applies the static defaults.
        let json = """
        [{"from": "a", "to": "b"}]
        """.data(using: .utf8)!
        let entries = try JSONDecoder().decode([DictionaryEntry].self, from: json)
        XCTAssertEqual(entries.count, 1)
        XCTAssertNil(entries[0].wholeWord)
        XCTAssertNil(entries[0].caseSensitive)
        // Consumer-site defaults
        XCTAssertEqual(entries[0].wholeWord?.value ?? DictionaryEntry.defaultWholeWord, true)
        XCTAssertEqual(entries[0].caseSensitive?.value ?? DictionaryEntry.defaultCaseSensitive, false)
    }

    func testConfigDictionaryRoundTrip() throws {
        var config = Config.defaultConfig
        config.dictionary = [
            DictionaryEntry(from: "enzip", to: "n8n", wholeWord: FlexBool(true), caseSensitive: FlexBool(false)),
            DictionaryEntry(from: "evolução exponencial", to: "Evolução Exponencial",
                            wholeWord: FlexBool(true), caseSensitive: FlexBool(true))
        ]
        config.dictionaryEnabled = FlexBool(true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let data = try encoder.encode(config)
        let decoded = try Config.decode(from: data)

        XCTAssertEqual(decoded.dictionary?.count, 2)
        XCTAssertEqual(decoded.dictionary?[0], config.dictionary?[0])
        XCTAssertEqual(decoded.dictionary?[1], config.dictionary?[1])
        XCTAssertEqual(decoded.dictionaryEnabled?.value, true)
    }

    func testConfigDecodesEmptyDictionary() throws {
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "base.en",
            "language": "en",
            "dictionary": []
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertEqual(config.dictionary?.count, 0)
        XCTAssertEqual(config.dictionary, [])
    }

    func testDictionaryEntryAccentedRoundTrip() throws {
        // Portuguese chars must survive encode→decode unchanged.
        // This guards the load-bearing R8/R9 correctness path.
        let entry = DictionaryEntry(from: "evolução", to: "Evolução",
                                    wholeWord: FlexBool(true), caseSensitive: FlexBool(false))
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(DictionaryEntry.self, from: data)
        XCTAssertEqual(decoded.from, "evolução")
        XCTAssertEqual(decoded.to, "Evolução")
        XCTAssertEqual(decoded, entry)
    }

    func testConfigDecodesDictionaryEnabledFlexBool() throws {
        // FlexBool accepts bool/string/int per Phase 1+2 convention.
        let json = """
        {
            "hotkey": {"keyCode": 63, "modifiers": []},
            "modelSize": "base.en",
            "language": "en",
            "dictionaryEnabled": "no"
        }
        """.data(using: .utf8)!
        let config = try Config.decode(from: json)
        XCTAssertEqual(config.dictionaryEnabled?.value, false)
    }

    func testConfigDefaultDictionaryEnabledIsTrue() {
        XCTAssertEqual(Config.defaultConfig.dictionaryEnabled?.value, true)
    }

    func testConfigDefaultDictionaryIsNil() {
        // Default = nil (no entries). Empty array vs nil are both no-ops at the consumer.
        XCTAssertNil(Config.defaultConfig.dictionary)
    }
}

private struct FlexBoolWrapper: Codable {
    let spokenPunctuation: FlexBool
}
