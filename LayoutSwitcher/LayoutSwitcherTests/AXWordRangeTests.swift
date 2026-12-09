import XCTest
@testable import LayoutSwitcher

final class AXWordRangeTests: XCTestCase {
    private func range(_ text: String, caret: Int) -> String? {
        let ns = text as NSString
        guard let r = AXTextAccess.lastWordRange(in: ns, before: caret) else { return nil }
        return ns.substring(with: r)
    }
    
    func testWordDirectlyBeforeCaret() {
        XCTAssertEqual(range("hello ghbdtn", caret: 12), "ghbdtn")
        XCTAssertEqual(range("ghbdtn", caret: 6), "ghbdtn")
    }
    
    func testWordBeforeSpacesAndPunctuation() {
        XCTAssertEqual(range("hello ghbdtn  ", caret: 14), "ghbdtn")
        XCTAssertEqual(range("hello ghbdtn, ", caret: 14), "ghbdtn")
        XCTAssertNil(range("word      ", caret: 10))  // слишком далеко от курсора
    }
    
    func testCaretInsideTextUsesPrefixOnly() {
        XCTAssertEqual(range("hello world", caret: 5), "hello")
        XCTAssertEqual(range("hello world", caret: 3), "hel")
    }
    
    func testNewlineStopsSearch() {
        XCTAssertNil(range("word\n", caret: 5))
        XCTAssertNil(range("", caret: 0))
        XCTAssertNil(range("   ", caret: 3))
    }
    
    func testCyrillicAndUTF16Offsets() {
        let text = "😀 привет"
        let ns = text as NSString
        let r = AXTextAccess.lastWordRange(in: ns, before: ns.length)
        XCTAssertEqual(r.map { ns.substring(with: $0) }, "привет")
        XCTAssertEqual(r?.location, 3)  // эмодзи занимает две UTF-16 единицы + пробел
    }
    
    func testPairAwareWordCharacters() {
        // В английской раскладке «. , [» — это «ю б х» русской: часть слова.
        let aliases: Set<Character> = ["[", "]", ";", ",", ".", "`"]
        let isWord: (Character) -> Bool = { WordTracker.isWordCharacter($0) || aliases.contains($0) }
        func word(_ text: String) -> String? {
            let ns = text as NSString
            return AXTextAccess.lastWordRange(in: ns, before: ns.length, isWordCharacter: isWord).map { ns.substring(with: $0) }
        }
        XCTAssertEqual(word("ntrcn k.,jdm"), "k.,jdm")
        XCTAssertEqual(word("[jhjij "), "[jhjij")
        XCTAssertEqual(word("xnj ,eltn"), ",eltn")
    }
    
    func testSmartApostropheDoesNotSplitWord() {
        XCTAssertEqual(range("L\u{2019}dbl", caret: 5), "L\u{2019}dbl")
    }
    
    func testTrackedWordRange() {
        let ns = "ntrcn k.,jdm " as NSString
        XCTAssertEqual(AXTextAccess.trackedWordRange("k.,jdm", in: ns, before: ns.length, gap: 1),
                       NSRange(location: 6, length: 6))
        // В поле на этом месте другой текст (сработала автозамена, сдвинулся курсор).
        XCTAssertNil(AXTextAccess.trackedWordRange("k.,jdm", in: ns, before: ns.length, gap: 0))
        XCTAssertNil(AXTextAccess.trackedWordRange("ghbdtn", in: ns, before: ns.length, gap: 1))
        XCTAssertNil(AXTextAccess.trackedWordRange("k.,jdm", in: "jdm " as NSString, before: 4, gap: 1))
        XCTAssertNil(AXTextAccess.trackedWordRange("", in: ns, before: ns.length, gap: 1))
    }
    
    func testTrackedWordRangeIgnoresSmartQuotes() {
        // Набрано «L'dbl», система подставила «умный» апостроф.
        let ns = "L\u{2019}dbl " as NSString
        XCTAssertEqual(AXTextAccess.trackedWordRange("L'dbl", in: ns, before: ns.length, gap: 1),
                       NSRange(location: 0, length: 5))
    }
    
    func testOutOfRangeCaret() {
        XCTAssertNil(range("abc", caret: 10))
        XCTAssertNil(range("abc", caret: -1))
    }
}
