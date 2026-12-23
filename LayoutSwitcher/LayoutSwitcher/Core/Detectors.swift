//
//  Detectors.swift
//  LayoutSwitcher
//
//  Детекция ввода в неправильной раскладке: словарный движок (NSSpellChecker),
//  статистический движок (триграммные модели из Resources/ngram-<lang>.bin) и
//  сервис, который выбирает движок, строит конверсию по реальной паре раскладок
//  и работает для любых языков, а не только для русского и английского.
//

import AppKit
import os.log

// MARK: - N-gram language model

/// Символьная триграммная модель: оценивает «правдоподобие» слова как текста на
/// данном языке. Таблица квантованных −log₂ p(c | a b) собрана скриптом
/// scripts/ngram/build_ngram.py из частотных словарей (см. scripts/ngram/README.md).
final class NGramLanguageModel {
    /// Оценка для слова с символом вне алфавита модели: это точно не слово данного языка.
    static let unknownScore: Double = -16.0
    private static let quant: Double = 8.0
    
    let language: String
    private let index: [Character: Int]   // символ → индекс 1…N (0 — граница слова)
    private let n: Int                     // размер алфавита + 1
    private let table: [UInt8]
    
    private static var cache: [String: NGramLanguageModel] = [:]
    private static let cacheLock = NSLock()
    
    /// Модель языка из ресурсов приложения (с кэшем) или nil, если файла нет.
    static func load(language: String, bundle: Bundle = .main) -> NGramLanguageModel? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let cached = cache[language] { return cached }
        guard let url = bundle.url(forResource: "ngram-\(language)", withExtension: "bin"),
              let data = try? Data(contentsOf: url),
              let model = NGramLanguageModel(language: language, data: data) else {
            return nil
        }
        cache[language] = model
        return model
    }
    
    static func isAvailable(language: String, bundle: Bundle = .main) -> Bool {
        load(language: language, bundle: bundle) != nil
    }
    
    /// Формат: "NGM1", uint16 N, N × uint32 code point, (N+1)^3 байт таблицы.
    init?(language: String, data: Data) {
        guard data.count > 6, data[0] == 0x4E, data[1] == 0x47, data[2] == 0x4D, data[3] == 0x31 else { return nil }
        let count = Int(data[4]) | (Int(data[5]) << 8)
        var index: [Character: Int] = [:]
        var offset = 6
        guard data.count >= offset + count * 4 else { return nil }
        for i in 0..<count {
            let cp = UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
                   | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
            offset += 4
            guard let scalar = Unicode.Scalar(cp) else { return nil }
            index[Character(scalar)] = i + 1
        }
        let n = count + 1
        guard data.count == offset + n * n * n else { return nil }
        self.language = language
        self.index = index
        self.n = n
        self.table = [UInt8](data[offset...])
    }
    
    /// Средний log₂-вероятности перехода на символ (чем выше — тем «нормальнее»
    /// слово для этого языка). Символ вне алфавита даёт `unknownScore`.
    func score(_ word: String) -> Double {
        var seq: [Int] = [0, 0]
        seq.reserveCapacity(word.count + 3)
        for ch in word.lowercased() {
            guard let i = index[ch] else { return Self.unknownScore }
            seq.append(i)
        }
        seq.append(0)
        guard seq.count > 2 else { return Self.unknownScore }
        var total = 0.0
        for i in 2..<seq.count {
            let q = table[(seq[i - 2] * n + seq[i - 1]) * n + seq[i]]
            total -= Double(q) / Self.quant
        }
        return total / Double(seq.count - 2)
    }
    
    /// Оценка слова по фрагментам: символы вне алфавита модели (апостроф, дефис,
    /// знаки препинания) не обнуляют оценку, а делят слово на части, каждая из
    /// которых оценивается как отдельное слово.
    struct FragmentScore {
        /// Средний log₂ на переход по всем фрагментам (`unknownScore`, если букв нет).
        let score: Double
        /// Длина самого длинного фрагмента (0 — в слове нет букв этого алфавита).
        let longestFragment: Int
        /// Всё слово состоит из символов алфавита модели.
        let isWhole: Bool
    }
    
    func fragmentScore(_ word: String) -> FragmentScore {
        var total = 0.0
        var transitions = 0
        var longest = 0
        var isWhole = true
        var current: [Int] = []
        
        func flush() {
            guard !current.isEmpty else { return }
            longest = max(longest, current.count)
            let seq = [0, 0] + current + [0]
            for i in 2..<seq.count {
                total -= Double(table[(seq[i - 2] * n + seq[i - 1]) * n + seq[i]]) / Self.quant
            }
            transitions += seq.count - 2
            current.removeAll(keepingCapacity: true)
        }
        
        for ch in word.lowercased() {
            if let i = index[ch] {
                current.append(i)
            } else {
                isWhole = false
                flush()
            }
        }
        flush()
        let score = transitions > 0 ? total / Double(transitions) : Self.unknownScore
        return FragmentScore(score: score, longestFragment: longest, isWhole: isWhole)
    }
}

// MARK: - N-gram detector

/// Сравнивает правдоподобие слова «как набрано» (в модели языка текущей раскладки)
/// с правдоподобием его конверсии (в модели языка другой раскладки).
final class NGramLayoutDetector {
    /// Минимальный перевес (log₂ на переход). Подобран на отложенной выборке
    /// частотных словарей: ~0.1 % ложных срабатываний при ~97 % распознавания.
    static let threshold: Double = 2.0
    
    private let bundle: Bundle
    
    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }
    
    func hasModels(_ typedLanguage: String, _ otherLanguage: String) -> Bool {
        NGramLanguageModel.isAvailable(language: typedLanguage, bundle: bundle)
            && NGramLanguageModel.isAvailable(language: otherLanguage, bundle: bundle)
    }
    
    /// nil — нет модели для одного из языков; иначе true, если конверсия
    /// существенно правдоподобнее набранного варианта.
    func isWrongLayout(word: String, converted: String, typedLanguage: String, otherLanguage: String) -> Bool? {
        guard let typedModel = NGramLanguageModel.load(language: typedLanguage, bundle: bundle),
              let otherModel = NGramLanguageModel.load(language: otherLanguage, bundle: bundle) else {
            return nil
        }
        let typed = typedModel.fragmentScore(word)
        let other = otherModel.fragmentScore(converted)
        // Без букв сравнивать нечего: «...» — это не «ююю».
        guard typed.longestFragment > 0, other.longestFragment > 0 else { return false }
        // Одиночные буквы между знаками («I'm», «u.s.», «a.b.c», «i...») ничего не
        // говорят о языке: однобуквенное «слово» модель всегда оценивает низко.
        if !typed.isWhole && typed.longestFragment <= 1 { return false }
        return other.score - typed.score > Self.threshold
    }
    
    func warmUp(languages: [String]) {
        for language in languages {
            _ = NGramLanguageModel.load(language: language, bundle: bundle)?.score("warmup")
        }
    }
}

// MARK: - Spell-checker detector

/// Словарный детектор: слово некорректно в языке текущей раскладки, а его
/// конверсия — корректное слово в языке другой раскладки.
@MainActor
final class WrongLayoutDetector {
    private let checker = NSSpellChecker.shared
    private var resolved: [String: String?] = [:]
    
    /// nil — для одного из языков нет словаря; иначе результат проверки.
    func isWrongLayout(word: String, converted: String, typedLanguage: String, otherLanguage: String) -> Bool? {
        guard let typedLang = resolve(typedLanguage), let otherLang = resolve(otherLanguage) else { return nil }
        // Знаки внутри слова (апостроф, «;» на месте «ж» и т.п.) делят его на
        // части; каждая проверяется словарём отдельно.
        let typedParts = Self.letterFragments(word)
        let convertedParts = Self.letterFragments(converted)
        guard !typedParts.isEmpty, !convertedParts.isEmpty else { return false }
        let typedIsWhole = typedParts.count == 1 && typedParts[0].count == word.count
        if !typedIsWhole && typedParts.allSatisfy({ $0.count <= 1 }) { return false }
        guard typedParts.contains(where: { isMisspelled($0, language: typedLang) }) else { return false }
        return convertedParts.allSatisfy { !isMisspelled($0, language: otherLang) }
    }
    
    nonisolated static func letterFragments(_ word: String) -> [String] {
        word.split(whereSeparator: { !$0.isLetter }).map(String.init)
    }
    
    func warmUp(languages: [String]) {
        for language in languages {
            if let lang = resolve(language) { _ = isMisspelled("warmup", language: lang) }
        }
    }
    
    private func isMisspelled(_ word: String, language: String) -> Bool {
        let range = checker.checkSpelling(
            of: word,
            startingAt: 0,
            language: language,
            wrap: false,
            inSpellDocumentWithTag: 0,
            wordCount: nil
        )
        return range.location != NSNotFound
    }
    
    /// "ru" → "ru_RU" и т.п. по списку доступных словарей (с кэшем).
    private func resolve(_ code: String) -> String? {
        if let cached = resolved[code] { return cached }
        let available = checker.availableLanguages
        let lower = code.lowercased()
        let result = available.first { $0.lowercased() == lower }
            ?? available.first { $0.lowercased().hasPrefix(lower) }
        resolved[code] = result
        return result
    }
}

// MARK: - Detection service

/// Собирает всё вместе: текущая сторона пары раскладок, конверсия слова по
/// реальным раскладкам (с запасной таблицей ru/en), выбор движка.
@MainActor
final class LayoutDetectionService {
    struct Detection {
        let converted: String
        /// Раскладка, в которой слово должно было быть набрано.
        let targetLayoutID: String
    }
    
    private let spell = WrongLayoutDetector()
    private let ngram: NGramLayoutDetector
    
    init(bundle: Bundle = .main) {
        ngram = NGramLayoutDetector(bundle: bundle)
    }
    
    func warmUp(configuration cfg: HotKeyConfiguration) {
        let (id1, id2) = LayoutManager.resolvePair(layout1ID: cfg.layout1ID, layout2ID: cfg.layout2ID)
        let languages = [id1, id2].compactMap { LayoutManager.primaryLanguage(ofLayoutID: $0) }
        ngram.warmUp(languages: languages)
        spell.warmUp(languages: languages)
    }
    
    /// Возвращает конверсию, если слово похоже на набранное в неправильной раскладке.
    func detect(word: String, configuration cfg: HotKeyConfiguration) -> Detection? {
        guard word.count >= cfg.minWordLength else { return nil }
        guard let side = LayoutManager.currentSide(layout1ID: cfg.layout1ID, layout2ID: cfg.layout2ID) else {
            Logger.conversion.debug("Detection skipped: current layout is not in the pair")
            return nil
        }
        
        let typedLanguage = LayoutManager.primaryLanguage(ofLayoutID: side.current)
        let otherLanguage = LayoutManager.primaryLanguage(ofLayoutID: side.other)
        
        func convert(_ text: String) -> String? {
            if let result = DynamicKeyMapping.convert(text, from: side.current, to: side.other) { return result }
            guard let typedLanguage, ["ru", "en"].contains(typedLanguage) else { return nil }
            return LayoutConverter.convert(text, currentLayoutIsRussian: typedLanguage == "ru")
        }
        
        guard let converted = convert(word), converted != word else { return nil }
        guard let typedLanguage, let otherLanguage, typedLanguage != otherLanguage else { return nil }
        
        if isExcluded(word: word, converted: converted, convert: convert, configuration: cfg) {
            Logger.conversion.debug("Detection skipped: word is in the exclusion list")
            return nil
        }
        
        let hit: Bool
        switch cfg.detectionEngine {
        case .ngram:
            if let result = ngram.isWrongLayout(word: word, converted: converted,
                                                typedLanguage: typedLanguage, otherLanguage: otherLanguage) {
                hit = result
            } else {
                // Нет модели для языка — словарь как запасной вариант.
                hit = spell.isWrongLayout(word: word, converted: converted,
                                          typedLanguage: typedLanguage, otherLanguage: otherLanguage) ?? false
            }
        case .spellChecker:
            hit = spell.isWrongLayout(word: word, converted: converted,
                                      typedLanguage: typedLanguage, otherLanguage: otherLanguage) ?? false
        }
        return hit ? Detection(converted: converted, targetLayoutID: side.other) : nil
    }
    
    /// Исключение можно записать в любом из двух видов: как слово набрано («DRF»)
    /// или во что оно превращается («ВКА»). Знак после слова может оказаться
    /// клавишей-буквой другой раскладки («drf,» → «вкаб»), поэтому отдельно
    /// сверяется конверсия слова без знаков по краям.
    func isExcluded(word: String, converted: String, convert: (String) -> String?,
                    configuration cfg: HotKeyConfiguration) -> Bool {
        guard !cfg.excludedWords.isEmpty else { return false }
        if cfg.isExcludedWord(word) || cfg.isExcludedWord(converted) { return true }
        let core = word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard core != word, !core.isEmpty, let coreConverted = convert(core) else { return false }
        return cfg.isExcludedWord(coreConverted)
    }
}
