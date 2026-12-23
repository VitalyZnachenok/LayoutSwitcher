import XCTest
@testable import LayoutSwitcher

final class ConfigurationTests: XCTestCase {
    func testDecodingOldConfigurationFillsDefaults() throws {
        let json = """
        {"keyCode":37,"modifierFlags":1179648,"keyCharacter":"L","hotKeyMode":"doubleShift"}
        """.data(using: .utf8)!
        let cfg = try JSONDecoder().decode(HotKeyConfiguration.self, from: json)
        XCTAssertEqual(cfg.hotKeyMode, .doubleShift)
        XCTAssertEqual(cfg.detectionEngine, .ngram)
        XCTAssertTrue(cfg.useAccessibilityReplacement)
        XCTAssertEqual(cfg.minWordLength, 3)
        XCTAssertEqual(cfg.excludedWords, [])
    }
    
    func testExcludedWords() {
        var cfg = HotKeyConfiguration()
        XCTAssertFalse(cfg.isExcludedWord("DRF"))
        cfg.excludedWords = ["DRF", "kubectl"]
        XCTAssertTrue(cfg.isExcludedWord("DRF"))
        XCTAssertTrue(cfg.isExcludedWord("drf"))
        XCTAssertTrue(cfg.isExcludedWord("Drf,"))
        XCTAssertTrue(cfg.isExcludedWord("KUBECTL"))
        XCTAssertFalse(cfg.isExcludedWord("DRFS"))
        XCTAssertFalse(cfg.isExcludedWord("ВКА"))
        XCTAssertFalse(cfg.isExcludedWord(","))
    }
    
    @MainActor
    func testExclusionMatchesTypedOrConvertedForm() {
        let service = LayoutDetectionService()
        let toRussian: (String) -> String? = { LayoutConverter.convert($0, currentLayoutIsRussian: false) }
        func excluded(_ word: String, _ list: [String]) -> Bool {
            var cfg = HotKeyConfiguration()
            cfg.excludedWords = list
            return service.isExcluded(word: word, converted: toRussian(word) ?? "", convert: toRussian, configuration: cfg)
        }
        XCTAssertTrue(excluded("DRF", ["drf"]))
        XCTAssertTrue(excluded("DRF", ["ВКА"]))
        // «,» на русской раскладке — «б»: слово приходит как «drf,» → «вкаб».
        XCTAssertTrue(excluded("drf,", ["DRF"]))
        XCTAssertTrue(excluded("drf,", ["вка"]))
        XCTAssertFalse(excluded("ghbdtn", ["DRF"]))
        XCTAssertFalse(excluded("DRF", []))
    }
    
    func testRoundTrip() throws {
        var cfg = HotKeyConfiguration()
        cfg.useAccessibilityReplacement = false
        cfg.layout1ID = "com.apple.keylayout.US"
        cfg.excludedWords = ["DRF"]
        let data = try JSONEncoder().encode(cfg)
        XCTAssertEqual(try JSONDecoder().decode(HotKeyConfiguration.self, from: data), cfg)
    }
    
    func testDisplayString() {
        var cfg = HotKeyConfiguration()
        XCTAssertEqual(cfg.displayString, "⇧⌘L")
        cfg.hotKeyMode = .doubleAlt
        XCTAssertEqual(cfg.displayString, "⌥⌥")
    }
    
    @MainActor
    func testMetricsPersist() {
        let suite = "LayoutSwitcherTests.metrics"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        
        let m = ConversionMetrics(defaults: defaults)
        m.recordSuccess(duration: 0.1, viaAccessibility: true)
        m.recordFailure()
        
        let reloaded = ConversionMetrics(defaults: defaults)
        XCTAssertEqual(reloaded.totalConversions, 2)
        XCTAssertEqual(reloaded.successfulConversions, 1)
        XCTAssertEqual(reloaded.accessibilityConversions, 1)
        XCTAssertEqual(reloaded.averageConversionTime, 0.1, accuracy: 0.0001)
        defaults.removePersistentDomain(forName: suite)
    }
}
