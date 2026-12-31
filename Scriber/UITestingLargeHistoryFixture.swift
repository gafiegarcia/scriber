#if DEBUG
import Foundation
import SwiftData

/// Scroll-perf fixture for `--ui-testing-seed-history-large` (1,918 records across 45 days; heaviest day 290).
/// Leaves `pendingAudioRelativePath` nil (real `PendingAudio` is not isolated) and marks every record
/// `.succeeded` so `discardExpiredDictations` skips rows older than 30 days.
@MainActor
enum UITestingLargeHistoryFixture {
    // Keep the heavy day: longest contiguous run stresses grouping and section layout.
    private static let dayCount = 45
    private static let heaviestDayRecords = 290
    private static let ordinaryDayRecords = 37

    static func seed(into context: ModelContext) {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: .now)
        var index = 0

        for dayOffset in 0..<dayCount {
            guard let day = calendar.date(byAdding: .day, value: -dayOffset, to: today) else { continue }
            let recordsPerDay = dayOffset == 0 ? heaviestDayRecords : ordinaryDayRecords
            for slot in 0..<recordsPerDay {
                index += 1
                let hour = 23 - (slot * 24 / recordsPerDay)
                let minute = (index * 7) % 60
                let createdAt = calendar.date(
                    bySettingHour: max(hour, 0),
                    minute: minute,
                    second: 0,
                    of: day
                ) ?? day
                context.insert(record(index: index, createdAt: createdAt))
            }
        }

        try? context.save()
    }

    private static func record(index: Int, createdAt: Date) -> DictationRecord {
        DictationRecord(
            id: id(index),
            createdAt: createdAt,
            durationSeconds: Double(3 + (index % 40)),
            text: text(index: index),
            detectedLanguageCode: "en",
            transcriptionState: .succeeded,
            deliveryState: .pasted
        )
    }

    // Varied lengths mirror real dictation distribution (~1/4 one line, 1/3 two, rest longer).
    private static func text(index: Int) -> String {
        let sentence = "Synthetic scroll-performance entry number \(index), long enough to occupy "
            + "a line or two the way a real dictation would. "
        return switch index % 12 {
        case 0, 1, 2: "Short entry number \(index)."
        case 3, 4, 5, 6: sentence
        case 7, 8, 9, 10: String(repeating: sentence, count: 2)
        default: String(repeating: sentence, count: 4)
        }
    }

    // Namespaced away from UITestingHistoryFixture's D1C7A7E0 prefix.
    private nonisolated static func id(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "5CA1AB1E-0000-4000-8000-%012X", index))!
    }
}
#endif
