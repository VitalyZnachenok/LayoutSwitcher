//
//  WordTracker.swift
//  LayoutSwitcher
//
//  Чистый автомат отслеживания набираемого слова по нажатиям клавиш. Не зависит
//  от CGEvent, поэтому тестируется напрямую. Используется для конвертации
//  последнего слова без выделения и для передачи завершённых слов детектору
//  неправильной раскладки.
//
//  Что считать символом слова, решает вызывающий: клавиша входит в слово, если
//  даёт букву хотя бы в одной раскладке пары. Иначе «хорошо», набранное в
//  английской раскладке («[jhjij»), рвалось бы на «[» и «jhjij».
//

import Foundation

struct WordTracker: Equatable {
    /// Событие ввода, уже очищенное от деталей CGEvent.
    enum Event: Equatable {
        case character(Character)   // символ слова (в текущей раскладке)
        case space
        case newline                // Enter / Tab
        case backspace
        case cursorMove             // стрелки, Home/End, Escape, Forward Delete, клик мышью
        case command                // комбинация с ⌘/⌃/⌥ — не набор текста
        case punctuation            // прочий печатный символ (граница слова)
    }

    /// Снимок состояния для конвертации последнего слова.
    struct Snapshot: Equatable {
        /// Длина слова прямо перед курсором (0, если курсор после границы).
        var wordLength = 0
        /// Длина слова перед границей (пробелами), если курсор стоит после них.
        var wordBeforeBoundaryLength = 0
        /// Сколько пробелов между этим словом и курсором.
        var boundaryCount = 0
        /// Набранные символы этого слова (перед курсором либо перед границей).
        /// Пусто, если текст неизвестен или не поместился в буфер — тогда
        /// доступны только счётчики.
        var text = ""

        /// Длина отслеживаемого слова независимо от того, где стоит курсор.
        var trackedLength: Int { wordLength > 0 ? wordLength : wordBeforeBoundaryLength }
        /// Сколько символов между концом слова и курсором.
        var gap: Int { wordLength > 0 ? 0 : boundaryCount }
        /// Текст слова, если он известен целиком.
        var trackedText: String? {
            let length = trackedLength
            return length > 0 && text.count == length ? text : nil
        }
    }

    private(set) var snapshot = Snapshot()
    /// Символы текущего слова для детектора (ограничены `maxBufferLength`).
    private(set) var typingBuffer: String = ""

    let maxBufferLength: Int

    init(maxBufferLength: Int = 64) {
        self.maxBufferLength = maxBufferLength
    }

    /// Полный сброс (курсор переместился, слово неизвестно).
    mutating func reset() {
        snapshot = Snapshot()
        typingBuffer = ""
    }

    /// Восстанавливает состояние после конвертации последнего слова: курсор стоит
    /// там же, а слово лишь сменило раскладку, поэтому повторное нажатие горячей
    /// клавиши должно уметь вернуть его обратно. Буфер детектора очищается, чтобы
    /// уже исправленное слово не анализировалось повторно.
    mutating func restore(_ snapshot: Snapshot) {
        self.snapshot = snapshot
        typingBuffer = ""
    }

    /// Обрабатывает событие. Возвращает завершённое слово, если событие закрыло его
    /// границей в один символ (пробел, пунктуация), иначе nil. Enter и Tab слово
    /// НЕ отдают: после них текст уже отправлен или фокус в другом поле, и
    /// исправлять там нечего.
    @discardableResult
    mutating func feed(_ event: Event) -> String? {
        switch event {
        case .character(let ch):
            if snapshot.wordLength == 0 { snapshot.text = "" }
            snapshot.wordLength += 1
            snapshot.wordBeforeBoundaryLength = 0
            snapshot.boundaryCount = 0
            // Текст слова храним, пока он помещается целиком; дальше — только счётчик.
            if snapshot.wordLength <= maxBufferLength {
                snapshot.text.append(ch)
            } else {
                snapshot.text = ""
            }
            typingBuffer.append(ch)
            if typingBuffer.count > maxBufferLength {
                typingBuffer.removeFirst(typingBuffer.count - maxBufferLength)
            }
            return nil

        case .space:
            // Пробел — мягкая граница: запоминаем слово перед ним.
            if snapshot.wordLength > 0 {
                snapshot.wordBeforeBoundaryLength = snapshot.wordLength
                snapshot.boundaryCount = 1
            } else if snapshot.wordBeforeBoundaryLength > 0 {
                snapshot.boundaryCount += 1
            }
            snapshot.wordLength = 0
            return finishWord()

        case .punctuation:
            snapshot = Snapshot()
            return finishWord()

        case .newline:
            reset()
            return nil

        case .backspace:
            if snapshot.wordLength > 0 {
                snapshot.wordLength -= 1
                if !snapshot.text.isEmpty { snapshot.text.removeLast() }
                if !typingBuffer.isEmpty { typingBuffer.removeLast() }
            } else {
                reset()
            }
            return nil

        case .cursorMove, .command:
            reset()
            return nil
        }
    }

    private mutating func finishWord() -> String? {
        let word = typingBuffer
        typingBuffer = ""
        return word.isEmpty ? nil : word
    }

    /// Символ слова сам по себе, без учёта пары раскладок: буква, дефис или
    /// апостроф (прямой либо «умный», которым система заменяет прямой при наборе).
    static func isWordCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch == "'" || ch == "-" || ch == "\u{2019}" || ch == "\u{2018}"
    }
}
