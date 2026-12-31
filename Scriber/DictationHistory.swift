import AppKit
import SwiftData
import SwiftUI
#if SWIFT_PACKAGE
import ScriberCore
#endif

struct DictationHistoryView: View {
    /// Pre-filtered by the window so toolbar count matches. Avoid injecting
    /// `AppRuntime` here — subscribing re-evaluates the whole list on every phase change.
    let records: [DictationRecord]
    let searchQuery: String

    // Trails searchQuery so clearing or typing rebuilds the list once, not per keystroke.
    @State private var activeQuery = ""

    // Held at list level because List discards row state when scrolled out of view.
    @State private var expandedIDs: Set<UUID> = []

    private func expansion(of id: UUID) -> Binding<Bool> {
        Binding(
            get: { expandedIDs.contains(id) },
            set: { isExpanded in
                if isExpanded { expandedIDs.insert(id) } else { expandedIDs.remove(id) }
            }
        )
    }

    private var filtered: [DictationRecord] {
        guard !activeQuery.isEmpty else { return records }
        return records.filter { ($0.text ?? "").localizedCaseInsensitiveContains(activeQuery) }
    }

    // Requires newest-first input. One pass avoids per-record startOfDay calls
    // (measured: 0.028 ms vs 1.42 ms over 1,923 records).
    private var sections: [DictationHistorySection] {
        let calendar = Calendar.autoupdatingCurrent
        let all = filtered
        var sections: [DictationHistorySection] = []
        var start = all.startIndex
        while start < all.endIndex {
            let day = calendar.startOfDay(for: all[start].createdAt)
            var end = all.index(after: start)
            while end < all.endIndex, all[end].createdAt >= day {
                end = all.index(after: end)
            }
            sections.append(DictationHistorySection(date: day, records: all[start..<end]))
            start = end
        }
        return sections
    }

    var body: some View {
        let groups = sections
        return Group {
            if records.isEmpty {
                ContentUnavailableView("No Dictations Yet", systemImage: "waveform")
            } else if groups.isEmpty {
                ContentUnavailableView.search(text: searchQuery)
            } else {
                historyList(groups)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: searchQuery) {
            try? await Task.sleep(for: DictationHistoryLayout.searchSettlingDelay)
            guard !Task.isCancelled else { return }
            activeQuery = searchQuery
        }
        .accessibilityIdentifier("dictation-history-view")
    }

    private func historyList(_ groups: [DictationHistorySection]) -> some View {
        List {
            ForEach(groups) { section in
                Section {
                    ForEach(section.records) { record in
                        DictationHistoryRow(record: record, isExpanded: expansion(of: record.id))
                            // Hidden at section edges; listSectionSeparator does not reach either boundary.
                            .listRowSeparator(
                                record.id == section.firstID ? .hidden : .visible,
                                edges: .top
                            )
                            .listRowSeparator(
                                record.id == section.lastID ? .hidden : .visible,
                                edges: .bottom
                            )
                            // Zero vertical inset so transcript padding alone sets row height.
                            .listRowInsets(
                                EdgeInsets(
                                    top: 0,
                                    leading: DictationHistoryLayout.contentInset,
                                    bottom: 0,
                                    trailing: DictationHistoryLayout.contentInset
                                )
                            )
                            // Pin separator to row edges; otherwise canceled/failed rows indent it past the badge.
                            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                            .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
                    }
                } header: {
                    Text(section.title)
                        .font(DictationHistoryLayout.dayLabelFont)
                        .foregroundStyle(.primary)
                        // Platform: stuck headers get a thicker AppKit NSBannerView rule on macOS 27.
                        // No public SwiftUI API or scrollEdgeEffectStyle(.hard) suppresses it; .sidebar drops sticky headers.
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                }
            }
        }
        // Keep .inset: .automatic ignores separator visibility, and .plain drops section
        // spacing and delays sticky-header handoff until the header clears the toolbar.
        .listStyle(.inset)
        // No width cap here; MainWindow caps width so the scrollbar stays at the window edge.
    }

}

enum DictationHistoryLayout {
    /// Stacks on `.inset`'s own 16pt inset (32pt on screen); re-measure if `listStyle` changes.
    static let contentInset: CGFloat = 16

    static let timeColumnGap: CGFloat = 20

    /// 250ms felt sluggish; 100ms still coalesces typing within a word.
    static let searchSettlingDelay: Duration = .milliseconds(100)

    static let dayLabelFont: Font = .title2.weight(.bold)

    /// Base values wrapped in `@ScaledMetric` in the row. Padding goes on the transcript
    /// so text dominates row height; the floor holds one-line rows below two-line rows.
    enum Transcript {
        static let verticalPadding: CGFloat = 14
        static let minimumBlockHeight: CGFloat = 54
    }
}

private struct DictationHistorySection: Identifiable {
    let date: Date
    let records: ArraySlice<DictationRecord>
    let title: String
    let firstID: UUID?
    let lastID: UUID?

    var id: Date { date }

    init(date: Date, records: ArraySlice<DictationRecord>) {
        self.date = date
        self.records = records
        self.firstID = records.first?.id
        self.lastID = records.last?.id
        let calendar = Calendar.autoupdatingCurrent
        if calendar.isDateInToday(date) {
            self.title = "Today"
        } else if calendar.isDateInYesterday(date) {
            self.title = "Yesterday"
        } else {
            self.title = date.formatted(.dateTime.day().month(.abbreviated).year())
        }
    }
}

private struct DictationHistoryRow: View {
    @EnvironmentObject private var runtime: AppRuntime
    @Bindable var record: DictationRecord
    @Binding var isExpanded: Bool
    @EnvironmentObject private var toasts: ToastPresenter

    private static let collapsedLineLimit = 4

    @State private var collapsedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var exceedsCollapsedLimit: Bool {
        fullHeight > collapsedHeight + 0.5
    }

    @Environment(\.undoManager) private var undoManager

    fileprivate static let timePointSize: CGFloat = 13

    // Two-digit hour aligns columns while letting the locale choose 12/24h and separator.
    fileprivate static let timeFormat = Date.FormatStyle()
        .hour(.twoDigits(amPM: .abbreviated))
        .minute(.twoDigits)

    // Measured with timeFormat across 23:59 and 11:59 to cover both 24h and 12h locales.
    fileprivate static let timeColumnWidth: CGFloat = {
        let font = NSFont.monospacedDigitSystemFont(ofSize: timePointSize, weight: .regular)
        let calendar = Calendar.autoupdatingCurrent
        let candidates = [DateComponents(hour: 23, minute: 59), DateComponents(hour: 11, minute: 59)]
        let widest = candidates
            .compactMap { calendar.date(from: $0) }
            .map { $0.formatted(timeFormat) }
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 44
        return ceil(widest)
    }()

    private var timeColumnWidth: CGFloat { Self.timeColumnWidth }

    @ScaledMetric(relativeTo: .body) private var minimumTranscriptBlockHeight =
        DictationHistoryLayout.Transcript.minimumBlockHeight

    @ScaledMetric(relativeTo: .body) private var transcriptVerticalPadding =
        DictationHistoryLayout.Transcript.verticalPadding

    private var isRetrying: Bool {
        runtime.coordinator.retryingRecordID == record.id
    }

    var body: some View {
        HStack(alignment: .center, spacing: DictationHistoryLayout.timeColumnGap) {
            Text(record.createdAt.formatted(Self.timeFormat))
                .font(.system(size: Self.timePointSize))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: timeColumnWidth, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                Text(rowText)
                    .lineLimit(isExpanded ? nil : Self.collapsedLineLimit)
                    .textSelection(.enabled)
                    .background(alignment: .topLeading) { transcriptMeasurements }
                if exceedsCollapsedLimit {
                    Button(isExpanded ? "See less" : "See more") { isExpanded.toggle() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .accessibilityIdentifier("history-row-expand")
                }
                Group {
                    if isRetrying {
                        Label("Retrying", systemImage: "arrow.clockwise")
                            .foregroundStyle(.secondary)
                    } else if record.transcriptionState == .canceled {
                        Label("Canceled", systemImage: "xmark.circle.fill")
                            .foregroundStyle(.orange)
                    } else if record.transcriptionState == .failed {
                        Label("Failed", systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
            }
            .padding(.vertical, transcriptVerticalPadding)
            // Applied after padding so the floor isn't padded on top.
            .frame(minHeight: minimumTranscriptBlockHeight, alignment: .leading)

            Spacer(minLength: 12)

            // Retry leads so copy and delete stay at fixed x positions across rows.
            HStack(spacing: 8) {
                if isRetrying {
                    ActivitySpinner()
                        .frame(minWidth: 48)
                } else if record.isRetryable, record.pendingAudioRelativePath != nil {
                    Button("Retry") { runtime.coordinator.retry(record) }
                        .buttonStyle(.bordered)
                        .disabled(runtime.coordinator.phase.isBusy)
                }

                // Kept visible when disabled so delete doesn't stand alone under a two-control column.
                RowIconButton(
                    systemImage: "doc.on.doc",
                    activeTint: .accentColor,
                    isEnabled: canCopy,
                    action: copy
                )
                .help(canCopy ? "Copy transcription" : "Nothing to copy")
                .accessibilityLabel("Copy transcription")

                // Disabled while retrying: deleting moves the audio out from under the in-flight run,
                // and abandoned runs finish to avoid double-billing (up to the 90s timeout).
                RowIconButton(
                    systemImage: "trash",
                    activeTint: .red,
                    isEnabled: !isRetrying,
                    action: delete
                )
                .help(isRetrying ? "Retrying — cannot delete yet" : "Delete dictation")
                .accessibilityLabel("Delete dictation")
            }
        }
        // No row click-to-copy: textSelection hit-tests first, splitting clicks on text vs empty space.
        .contextMenu {
            if canCopy {
                Button("Copy", action: copy)
            }
            if record.isRetryable, record.pendingAudioRelativePath != nil {
                Button("Retry") { runtime.coordinator.retry(record) }
            }
            Divider()
            Button("Delete", role: .destructive, action: delete)
                .disabled(isRetrying)
        }
    }

    private var canCopy: Bool {
        guard let text = record.text else { return false }
        return !text.isEmpty
    }

    private func copy() {
        guard canCopy else { return }
        runtime.coordinator.copyToClipboard(record)
        toasts.post(.transcriptCopied())
    }

    private func delete() {
        // Platform: button clicks don't defocus the search field, so ⌘Z would undo search text instead.
        // Measured: with a query typed, deleting a row then pressing ⌘Z cleared the field rather than restoring the row.
        NSApp.keyWindow?.makeFirstResponder(nil)
        let deleted = runtime.coordinator.delete(record, undoManager: undoManager)
        guard deleted, undoManager != nil else { return }
        toasts.post(.dictationDeleted())
    }

    private var rowText: String {
        if let text = record.text, !text.isEmpty { return text }
        return record.errorMessage ?? "Transcription failed."
    }

    private var transcriptMeasurements: some View {
        ZStack(alignment: .topLeading) {
            Text(rowText)
                .lineLimit(Self.collapsedLineLimit)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { collapsedHeight = $0 }
            Text(rowText)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
        }
        .hidden()
        .accessibilityHidden(true)
    }
}

// Padding lives inside the label so the hover square and click target match.
private struct RowIconButton: View {
    private static let fill: Double = 0.055

    let systemImage: String
    let activeTint: Color
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                // Explicit disabled shade because foregroundStyle overrides .disabled dimming.
                .foregroundStyle(tint)
                .frame(width: 16, height: 16)
                .padding(5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(showsHover ? Self.fill : 0))
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.borderless)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: showsHover)
    }

    private var showsHover: Bool { isHovered && isEnabled }

    private var tint: Color {
        isEnabled ? activeTint : Color.secondary.opacity(0.4)
    }
}

private extension DictationRecord {
    var isRetryable: Bool {
        transcriptionState == .failed || transcriptionState == .canceled
    }
}
