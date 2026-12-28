import SwiftUI
import Combine
import RelayiumShareKit

/// A rolling window of confirmed progress. Starting partway through an
/// operation must not count existing bytes as instantaneous throughput.
struct RateWindow {
    let started: TimeInterval
    let initial: Int
    var last: TimeInterval
    var high: Int
    var samples: [Double] = []
    var peak = 0.0

    init(now: TimeInterval, bytes: Int) {
        started = now
        last = now
        initial = bytes
        high = bytes
    }

    mutating func tick(now: TimeInterval, bytes: Int) {
        guard now > last else { return }
        let rate = Double(max(0, bytes - high)) / (now - last)
        samples.append(rate)
        if samples.count > 60 { samples.removeFirst() }
        peak = max(peak, rate)
        last = now
        high = max(bytes, high)
    }

    var average: Double { Double(high - initial) / max(0.001, last - started) }
}

public struct TransferRateView: View {
    private let bytes: Int
    private let total: Int
    @State private var window: RateWindow
    @State private var expanded = false
    @State private var clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    public init(bytes: Int, total: Int) {
        self.bytes = bytes
        self.total = total
        _window = State(initialValue: RateWindow(now: ProcessInfo.processInfo.systemUptime, bytes: bytes))
    }

    private func size(_ value: Double) -> String {
        L10n.bytes(Int64(min(Double(Int64.max / 2), max(0, value))))
    }

    private var summary: String {
        let rate = window.samples.last ?? 0
        var title = L10n.t(.rateDetails)
        guard rate > 0 else { return title }
        title += " · " + size(rate) + "/s"
        let eta = Double(max(0, total - bytes)) / max(1, rate)
        if eta > 0 && eta < 86400 {
            title += " · ~" + String(Int(ceil(eta))) + "s"
        }
        return title
    }

    private var statistics: String {
        let average = L10n.t(.rateAverage) + " " + size(window.average) + "/s"
        let peak = L10n.t(.ratePeak) + " " + size(window.peak) + "/s"
        return average + " · " + peak
    }

    private var chart: some View {
        Canvas { context, area in
            var path = Path()
            let scale = max(1.0, window.peak)
            for (i, value) in window.samples.enumerated() {
                let x = area.width * CGFloat(i) / 59
                let y = area.height * CGFloat(1.0 - value / scale)
                let point = CGPoint(x: x, y: y)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(Color.accentColor), lineWidth: 2)
        }
        .frame(height: 44)
        .accessibilityHidden(true)
    }

    public var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.bytes(Int64(bytes)) + " / " + L10n.bytes(Int64(total)))
                Text(statistics)
                chart
            }
        } label: {
            Text(summary)
        }
        .font(.caption).monospacedDigit()
        .onReceive(clock) { _ in
            window.tick(now: ProcessInfo.processInfo.systemUptime, bytes: bytes)
        }
    }
}
