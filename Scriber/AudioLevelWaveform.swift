import SwiftUI

/// Published separately so 10 Hz level updates only re-render the meter, not wider observers.
@MainActor
final class AudioLevelSource: ObservableObject {
    @Published private(set) var level: Float = -160
    /// Increments on every reading so repeated identical levels still trigger a redraw.
    @Published private(set) var tick: Double = 0

    func update(_ level: Float) {
        self.level = level
        tick += 1
    }

    func reset() {
        level = -160
        tick += 1
    }
}

/// Leaf view that isolates `AudioLevelSource` observation from enclosing panes.
struct AudioLevelMeter: View {
    @ObservedObject var source: AudioLevelSource
    let presentation: AudioLevelWaveform.Presentation

    var body: some View {
        AudioLevelWaveform(level: source.level, tick: source.tick, presentation: presentation)
    }
}

struct AudioLevelWaveform: View {
    enum Presentation {
        case pill
        case inputTest
        case onboarding

        /// Width is exact except for `.pill`, where it caps `sampleCount`; height is always exact.
        var size: CGSize {
            switch self {
            case .pill: CGSize(width: 136, height: 24)
            case .inputTest: CGSize(width: 116, height: 24)
            case .onboarding: CGSize(width: 400, height: 72)
            }
        }

        var fillsAvailableWidth: Bool {
            switch self {
            case .pill: true
            case .inputTest, .onboarding: false
            }
        }

        var plate: (insets: EdgeInsets, cornerRadius: CGFloat)? {
            switch self {
            case .pill: nil
            case .inputTest: (EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10), 8)
            case .onboarding: (EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14), 10)
            }
        }

        /// Uses the 18:1 bar proportion so bars stay slim at every width.
        var sampleCount: Int {
            let size = size
            let spacing = AudioLevelWaveform.spacing
            let targetBarWidth = size.height / 18
            return max(8, Int(((size.width + spacing) / (targetBarWidth + spacing)).rounded()))
        }
    }

    private static let barColor = Color.red

    let level: Float
    let tick: Double
    let presentation: Presentation
    @State private var samples: [Double]

    private static let spacing: CGFloat = 2

    private static func barCount(fitting size: CGSize, within available: Int) -> Int {
        let targetBarWidth = size.height / 18
        let fitting = Int(((size.width + spacing) / (targetBarWidth + spacing)).rounded())
        return max(8, min(available, fitting))
    }

    init(level: Float, tick: Double, presentation: Presentation) {
        self.level = level
        self.tick = tick
        self.presentation = presentation
        _samples = State(initialValue: Array(repeating: 0, count: presentation.sampleCount))
    }

    var body: some View {
        GeometryReader { proxy in
            let spacing = Self.spacing
            // Keep the buffer fixed-length; narrower widths show fewer recent bars instead of resizing.
            let visible = samples.suffix(Self.barCount(fitting: proxy.size, within: samples.count))
            let count = CGFloat(visible.count)
            let barWidth = max(1, (proxy.size.width - spacing * (count - 1)) / count)
            // Proportional floor keeps resting bars as dots instead of dashes mimicking quiet signal.
            let floor = max(1, min(barWidth, proxy.size.height * 0.05))
            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(visible.enumerated()), id: \.offset) { _, sample in
                    Capsule()
                        .fill(Self.barColor.opacity(sample == 0 ? 0.35 : 0.95))
                        .frame(width: barWidth, height: max(floor, proxy.size.height * sample))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(
            // Measured: `PillFitAudit` leaves 54pt (204 `oneLinerWidth` - 150 locked-row chrome).
            // Keep equal so a squeezed row overflows `smoke.sh` instead of drawing a stub meter (bars need ~25pt).
            minWidth: presentation.fillsAvailableWidth ? 54 : presentation.size.width,
            maxWidth: presentation.fillsAvailableWidth ? .infinity : presentation.size.width,
            minHeight: presentation.size.height,
            maxHeight: presentation.size.height
        )
        .modifier(PlateBackground(plate: presentation.plate))
        .onAppear { append(level) }
        // Keyed on `tick`, not `level`, so a steady level (e.g. muted input) keeps scrolling.
        .onChange(of: tick) { _, _ in append(level) }
        // Avoid animating `samples`: interpolating bars at 10 Hz costs ~12% CPU on an M4.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone level")
        .accessibilityValue(AudioSignal.isDetected(decibels: level) ? "Signal detected" : "No signal")
    }

    private func append(_ decibels: Float) {
        samples.removeFirst()
        samples.append(AudioSignal.normalized(decibels: decibels))
    }
}

private struct PlateBackground: ViewModifier {
    let plate: (insets: EdgeInsets, cornerRadius: CGFloat)?

    func body(content: Content) -> some View {
        if let plate {
            content
                .padding(plate.insets)
                .background(
                    .quaternary,
                    in: RoundedRectangle(cornerRadius: plate.cornerRadius, style: .continuous)
                )
        } else {
            content
        }
    }
}
