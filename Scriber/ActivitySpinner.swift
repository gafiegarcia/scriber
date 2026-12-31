import SwiftUI

/// Sized by `.font`, not `.controlSize`. Avoid `ProgressView`: its
/// `NSProgressIndicator` draws dark spokes for ~70 ms when the pill panel orders in or takes a click.
struct ActivitySpinner: View {
    var body: some View {
        Image(systemName: "progress.indicator")
            .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing, options: .repeat(.continuous))
            .foregroundStyle(.secondary)
            .accessibilityLabel("In progress")
    }
}
