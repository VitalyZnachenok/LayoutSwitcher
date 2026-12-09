//
//  InputHold.swift
//  LayoutSwitcher
//
//  Удержание пользовательского ввода на время замены слова. Замена — это серия
//  синтетических нажатий (←, Shift+←, ⌘C, ⌘V) с паузами; всё, что человек
//  успевает напечатать в это время, перемешивалось с ними и попадало не туда.
//  Пока удержание активно, блокирующий event tap проглатывает нажатия клавиш и
//  складывает их сюда, а по окончании они воспроизводятся в исходном порядке —
//  уже после замены и в новой раскладке.
//
//  Удержание всегда ограничено сроком: если главный поток завис и не снял его,
//  первое же нажатие после срока само выпускает очередь. Клавиатура не может
//  «замёрзнуть» дольше, чем на заданный таймаут.
//

import CoreGraphics
import Foundation

final class InputHold: @unchecked Sendable {
    private let lock = NSLock()
    /// Момент, до которого ввод удерживается (0 — удержания нет).
    private var deadline: TimeInterval = 0
    private var queue: [CGEvent] = []

    /// Начинает или продлевает удержание на `timeout` секунд от текущего момента.
    func begin(timeout: TimeInterval) {
        lock.lock()
        deadline = Date.timeIntervalSinceReferenceDate + timeout
        lock.unlock()
    }

    /// Вызывается с потока event tap для нажатия клавиши. true — событие забрано
    /// в очередь (или воспроизведено вместе с ней), его нужно проглотить.
    func intercept(_ event: CGEvent) -> Bool {
        lock.lock()
        guard deadline > 0 else {
            lock.unlock()
            return false
        }
        if let copy = event.copy() {
            queue.append(copy)
        }
        guard Date.timeIntervalSinceReferenceDate > deadline else {
            lock.unlock()
            return true
        }
        // Срок вышел, а удержание никто не снял: выпускаем всё накопленное вместе
        // с текущим событием, чтобы порядок нажатий сохранился.
        let pending = takeQueueLocked()
        lock.unlock()
        post(pending)
        return true
    }

    /// Снимает удержание и воспроизводит накопленные нажатия.
    func end() {
        lock.lock()
        let pending = takeQueueLocked()
        lock.unlock()
        post(pending)
    }

    private func takeQueueLocked() -> [CGEvent] {
        let pending = queue
        queue = []
        deadline = 0
        return pending
    }

    /// События не помечаются как «свои»: после воспроизведения они проходят через
    /// tap как обычный набор и учитываются трекером слова.
    private func post(_ events: [CGEvent]) {
        for event in events {
            event.post(tap: .cghidEventTap)
        }
    }
}
