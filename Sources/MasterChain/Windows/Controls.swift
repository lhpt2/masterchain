import AppKit
import Combine
import MasterChainCore
import MasterChainModel
import SwiftUI

/// Native vertical slider (`NSSlider` with `isVertical`). SwiftUI's `Slider` can't be
/// vertical, and a rotated one renders unreliably on macOS (e.g. without a knob).
struct VerticalSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Number of tick marks along the track (0 = none).
    var tickMarks = 0
    /// For VoiceOver: what it sets.
    var name = ""

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.isVertical = true
        slider.isContinuous = true
        slider.numberOfTickMarks = tickMarks
        slider.tickMarkPosition = .trailing
        if !name.isEmpty {
            slider.setAccessibilityLabel(name)
        }
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        if slider.doubleValue != value {
            slider.doubleValue = value
        }
    }

    final class Coordinator: NSObject {
        var parent: VerticalSlider
        init(_ parent: VerticalSlider) {
            self.parent = parent
        }

        @objc func changed(_ sender: NSSlider) {
            parent.value = sender.doubleValue
        }
    }
}

/// Small rotary knob: drag up/down to change the value, double-click to reset it.
/// With `logarithmic`, equal drag distances change the value by equal ratios (good for Q).
struct Knob: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    var logarithmic = false
    /// For VoiceOver: what it sets, and the value's unit ("dB", "%"; empty: the plain number).
    var name: Text = .init("Knob")
    var unit = ""

    @State private var dragStart: Double?

    var body: some View {
        let t = normalized(value)
        ZStack {
            Circle().fill(Color.secondary.opacity(0.15))
            Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1)
            // Value arc over 270°, starting bottom left.
            Circle()
                .trim(from: 0, to: 0.75 * t)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(135))
                .padding(1.5)
            Capsule()
                .fill(Color.primary)
                .frame(width: 2, height: 7)
                .offset(y: -6)
                .rotationEffect(.degrees(-135 + 270 * t))
        }
        .frame(width: 26, height: 26)
        .contentShape(Circle())
        .onTapGesture(count: 2) { value = defaultValue }
        // The scroll wheel (or two fingers) turns it: up = more; ⌥ for fine steps.
        .overlay(ScrollWheelCatcher { delta in
            let step = NSEvent.modifierFlags.contains(.option) ? 1500.0 : 300.0
            value = denormalized(min(max(normalized(value) + Double(delta) / step, 0), 1))
        })
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let start = dragStart ?? t
                    dragStart = start
                    // 150 points of vertical drag cover the whole range.
                    value = denormalized(min(max(start - drag.translation.height / 150, 0), 1))
                }
                .onEnded { _ in dragStart = nil },
        )
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(Text(valueText))
        .accessibilityAdjustableAction { direction in
            value = denormalized(min(max(normalized(value) + (direction == .increment ? 0.05 : -0.05), 0), 1))
        }
    }

    private var valueText: String {
        switch unit {
        case "dB": String(format: "%+.1f dB", value)
        case "%": "\(Int(value.rounded())) %"
        default: String(format: "%.2f", value)
        }
    }

    private func normalized(_ v: Double) -> Double {
        let v = min(max(v, range.lowerBound), range.upperBound)
        if logarithmic {
            return log(v / range.lowerBound) / log(range.upperBound / range.lowerBound)
        }
        return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private func denormalized(_ t: Double) -> Double {
        if logarithmic {
            return range.lowerBound * pow(range.upperBound / range.lowerBound, t)
        }
        return range.lowerBound + t * (range.upperBound - range.lowerBound)
    }
}

/// A thin grip below a view: drag up or down to change the view's height, double-click to
/// reset it.
struct HeightResizeBar: View {
    @Binding var height: Double
    let range: ClosedRange<Double>
    let defaultHeight: Double
    @State private var startHeight: Double?

    var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.35))
            .frame(width: 36, height: 4)
            .frame(maxWidth: .infinity, minHeight: 10)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { height = defaultHeight }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = startHeight ?? height
                        startHeight = start
                        height = min(max(start + drag.translation.height, range.lowerBound), range.upperBound).rounded()
                    }
                    .onEnded { _ in startHeight = nil },
            )
            .onHover { inside in
                if inside {
                    NSCursor.resizeUpDown.push()
                } else {
                    NSCursor.pop()
                }
            }
            .help(Text("Drag to change the height, double-click for the default height"))
    }
}

/// Takes scroll wheel and trackpad scrolling over a control (SwiftUI has no gesture for it): the
/// distance scrolled up (in points, positive = up, whatever the "natural scrolling" setting);
/// other events go through to the views below.
struct ScrollWheelCatcher: NSViewRepresentable {
    let action: (CGFloat) -> Void

    final class CatcherView: NSView {
        var action: (CGFloat) -> Void = { _ in }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Only take the event while it is scrolling (clicks and drags reach the control).
            guard NSApp.currentEvent?.type == .scrollWheel else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            var delta = event.scrollingDeltaY
            // A mouse wheel moves in lines: about as far as a short trackpad swipe.
            if !event.hasPreciseScrollingDeltas {
                delta *= 8
            }
            // "Natural scrolling" inverts the sign: up stays up.
            if event.isDirectionInvertedFromDevice {
                delta = -delta
            }
            if delta != 0 {
                action(delta)
            }
        }
    }

    func makeNSView(context _: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context _: Context) {
        view.action = action
    }
}
