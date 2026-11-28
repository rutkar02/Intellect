import Foundation
import Observation

struct ReadingCheckpoint {
    let id: UUID
    let interval: ReadingInterval
}

struct ReadingClock {
    let articleID: String
    var sessionID = UUID()
    var anchor: Date?
    var recorded = 0.0
    var engagedAt = 0.0

    mutating func resume(at date: Date) {
        sessionID = UUID()
        anchor = date
        recorded = 0
        engagedAt = 0
    }

    mutating func interact(elapsed: Double) { engagedAt = elapsed }

    func checkpoint(elapsed: Double, idleSeconds: Double) -> ReadingCheckpoint? {
        guard let anchor else { return nil }
        let end = min(elapsed, engagedAt + idleSeconds)
        guard end - recorded >= 0.001 else { return nil }
        return ReadingCheckpoint(id: sessionID, interval: ReadingInterval(
            articleID: articleID, sessionID: sessionID,
            start: anchor, end: anchor.addingTimeInterval(end)
        ))
    }

    mutating func commit(_ checkpoint: ReadingCheckpoint) {
        if let anchor { recorded = checkpoint.interval.end.timeIntervalSince(anchor) }
    }
}

@MainActor @Observable
final class ReadingTracker {
    private(set) var idle = false
    private var ready = false
    private var visible = false
    private var clock: ReadingClock
    private var monotonicStart: ContinuousClock.Instant?
    private var awakeStart: SuspendingClock.Instant?
    private var saveError: UUID?
    private let library: Library

    init(articleID: String, library: Library) {
        self.library = library
        clock = ReadingClock(articleID: articleID)
    }

    func setVisible(_ value: Bool) {
        guard visible != value else { return }
        visible = value
        if value { startIfPossible() } else { stop() }
    }

    func setReady(_ value: Bool) {
        guard ready != value else { return }
        ready = value
        if value { startIfPossible() } else { stop() }
    }

    private func startIfPossible() {
        guard ready, visible, !idle, monotonicStart == nil else { return }
        clock.resume(at: .now)
        monotonicStart = .now
        awakeStart = .now
    }

    func interact() {
        guard ready, visible else { return }
        if idle {
            idle = false
            startIfPossible()
        } else {
            tick()
            if idle {
                idle = false
                startIfPossible()
            }
        }
        if let monotonicStart { clock.interact(elapsed: monotonicStart.duration(to: .now).seconds) }
    }

    func tick() { flush(force: false) }

    private func flush(force: Bool) {
        guard let monotonicStart, let awakeStart else { return }
        let elapsed = monotonicStart.duration(to: .now).seconds
        let awake = awakeStart.duration(to: .now).seconds
        let limit = Double(library.preferences.idleMinutes) * 60
        let expired = elapsed >= clock.engagedAt + limit
        let slept = elapsed - awake > 0.75
        let end = slept ? min(elapsed, max(clock.recorded, awake)) : elapsed
        if force || expired || slept || end - clock.recorded >= 10 {
            if let checkpoint = clock.checkpoint(elapsed: end, idleSeconds: limit) {
                do {
                    try library.recordInterval(checkpoint.interval, id: checkpoint.id)
                    clock.commit(checkpoint)
                    saveError = nil
                } catch {
                    if saveError == nil {
                        library.failure = error.localizedDescription
                        saveError = checkpoint.id
                    }
                }
            }
        }
        if expired || slept {
            idle = true
            self.monotonicStart = nil
            self.awakeStart = nil
        }
    }

    func stop() {
        flush(force: true)
        monotonicStart = nil
        awakeStart = nil
        idle = false
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
