import AppKit
import MasterChainModel
import Observation
import SwiftUI

/// One clock for all meters and live values (mixer, effects window, gain staging): one timer
/// for all of them instead of a TimelineView per meter – each with its own timer and its own
/// frames. Runs only while something shown uses it (`Ticking`). Each rate is a property of its
/// own: a view redraws only on the ticks of the rate it reads.
@MainActor
@Observable
final class MeterClock {
    static let shared = MeterClock()

    enum Rate {
        /// The meters' rate (Settings → Windows; reduced: at most 10 a second).
        case meter
        /// Ten times a second (levels as text).
        case tenth
        /// Four times a second (loudness as text).
        case quarter
        /// Twice a second.
        case half
    }

    private(set) var meter = 0
    private(set) var tenth = 0
    private(set) var quarter = 0
    private(set) var half = 0

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var interval: Double = 0
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var last: [Rate: TimeInterval] = [:]

    func value(_ rate: Rate) -> Int {
        switch rate {
        case .meter: meter
        case .tenth: tenth
        case .quarter: quarter
        case .half: half
        }
    }

    func attach() {
        users += 1
        if timer == nil {
            start()
        }
    }

    func detach() {
        users = max(0, users - 1)
        if users == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    private func start() {
        // The meters' rate, but at least ten a second for the texts.
        interval = min(GraphicsLoad.meterInterval, 0.1)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        // Also while a menu is open or a slider is dragged.
        RunLoop.main.add(timer, forMode: .common)
        timer.tolerance = interval * 0.1
        self.timer = timer
    }

    private func fire() {
        // Nothing to draw while no window is seen (minimized, hidden, covered, another Space):
        // a TimelineView paused itself then, this clock does it here.
        guard NSApp.windows.contains(where: { $0.isVisible && $0.occlusionState.contains(.visible) }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        func due(_ rate: Rate, _ seconds: Double) -> Bool {
            // A little early counts (the timer isn't exact).
            guard now - (last[rate] ?? 0) >= seconds * 0.9 else { return false }
            last[rate] = now
            return true
        }
        if due(.meter, GraphicsLoad.meterInterval) { meter &+= 1 }
        if due(.tenth, 0.1) { tenth &+= 1 }
        if due(.quarter, 0.25) { quarter &+= 1 }
        if due(.half, 0.5) { half &+= 1 }
        // The meters' rate changed (Settings, reduce graphics load): the timer anew.
        if min(GraphicsLoad.meterInterval, 0.1) != interval {
            timer?.invalidate()
            start()
        }
    }
}

/// Its content drawn anew on each tick of the shared clock (in place of a TimelineView).
struct Ticking<Content: View>: View {
    let rate: MeterClock.Rate
    @ViewBuilder let content: () -> Content

    init(_ rate: MeterClock.Rate, @ViewBuilder content: @escaping () -> Content) {
        self.rate = rate
        self.content = content
    }

    var body: some View {
        // Read: this view follows this rate's ticks (and only those).
        let _ = MeterClock.shared.value(rate)
        content()
            .onAppear { MeterClock.shared.attach() }
            .onDisappear { MeterClock.shared.detach() }
    }
}
