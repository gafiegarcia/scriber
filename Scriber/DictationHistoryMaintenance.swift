import Foundation
import SwiftData

@MainActor
final class DictationHistoryMaintenance {
    private let modelContext: ModelContext
    private let servicesAllowed: Bool

    init(modelContext: ModelContext, servicesAllowed: Bool) {
        self.modelContext = modelContext
        self.servicesAllowed = servicesAllowed
    }

    // Excludes succeeded rows without pending audio so launch doesn't load the whole history.
    private static var maintainable: FetchDescriptor<DictationRecord> {
        let succeeded = TranscriptionState.succeeded.rawValue
        return FetchDescriptor(predicate: #Predicate {
            $0.transcriptionStateRaw != succeeded || $0.pendingAudioRelativePath != nil
        })
    }

    func recoverPersistedAndOrphanedRecords() {
        guard let records = try? modelContext.fetch(Self.maintainable) else { return }
        // Legacy: migrate pre-rename "cancelled" rows before the getter maps them to .failed.
        for record in records where record.transcriptionStateRaw == "cancelled" {
            record.transcriptionState = .canceled
        }

        // Non-empty text with no pending audio means transcription finished even if state disagrees.
        for record in records
        where record.transcriptionState != .succeeded
            && record.pendingAudioRelativePath == nil
            && !(record.text ?? "").isEmpty {
            record.transcriptionState = .succeeded
            record.errorMessage = nil
        }

        for record in records where record.transcriptionState == .transcribing {
            record.transcriptionState = .failed
            record.errorMessage = record.pendingAudioRelativePath == nil
                ? "The app stopped before this dictation completed, and no retryable audio remains."
                : "The app stopped before this dictation completed. Retry when ready."
        }

        // Avoid reimporting leftovers of succeeded dictations, which would overwrite saved transcripts.
        let referencedAudio = Set(records.compactMap(\.pendingAudioRelativePath))
        if let files = try? AudioRecorder.recoverableAudioFiles(),
           let knownRecordIDs = knownRecordIDs(namedBy: files) {
            for file in files {
                let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) ?? UUID()
                guard OrphanedAudioImportPolicy.shouldImport(
                    recordingID: id,
                    relativePath: file.lastPathComponent,
                    knownRecordIDs: knownRecordIDs,
                    referencedAudioPaths: referencedAudio
                ) else { continue }
                modelContext.insert(DictationRecord(
                    id: id,
                    createdAt: values?.creationDate ?? values?.contentModificationDate ?? .now,
                    durationSeconds: AudioRecorder.duration(of: file),
                    transcriptionState: .failed,
                    errorMessage: "Recovered after Scriber could not save this recording. Retry when ready.",
                    pendingAudioRelativePath: file.lastPathComponent
                ))
            }
        }
        try? modelContext.save()
    }

    // Queries the whole store, not maintainable, so succeeded rows with leftover audio stay protected.
    // Returns nil on fetch failure so callers skip import instead of assuming no record exists.
    private func knownRecordIDs(namedBy files: [URL]) -> Set<UUID>? {
        let fileIDs = files.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
        let named = FetchDescriptor<DictationRecord>(predicate: #Predicate { fileIDs.contains($0.id) })
        return (try? modelContext.fetch(named)).map { Set($0.map(\.id)) }
    }

    /// Returns discarded record IDs so callers holding references can drop them.
    @discardableResult
    func discardExpiredDictations(keptFor retention: RetainedAudioRetention) -> [UUID] {
        // Never sweep under --ui-testing: PendingAudio is shared with the real directory while
        // the store is in-memory, so real retained recordings look unreferenced and get deleted.
        guard servicesAllowed, retention != .never,
              let records = try? modelContext.fetch(Self.maintainable) else { return [] }

        // Nil (unreadable) is distinct from empty for RetainedAudioRetentionPolicy.
        let audioFiles = try? AudioRecorder.recoverableAudioFiles()
        let audioOnDisk = audioFiles.map { Set($0.map(\.lastPathComponent)) }

        var survivors: [DictationRecord] = []
        var discarded: [UUID] = []
        for record in records {
            // Require empty text and terminal state so in-flight retries and succeeded rows survive.
            guard record.text?.isEmpty ?? true,
                  record.transcriptionState == .failed || record.transcriptionState == .canceled
            else {
                survivors.append(record)
                continue
            }
            let disposition = RetainedAudioRetentionPolicy.disposition(
                createdAt: record.createdAt,
                retention: retention,
                retainedAudioPath: record.pendingAudioRelativePath,
                retainedAudioExistsOnDisk: record.pendingAudioRelativePath.flatMap { path in
                    audioOnDisk.map { $0.contains(path) }
                }
            )
            switch disposition {
            case .keep:
                survivors.append(record)
                continue
            case .deleteAudioAndDiscardEntry:
                if let path = record.pendingAudioRelativePath { AudioRecorder.delete(relativePath: path) }
            case .discardEntry:
                break
            }
            discarded.append(record.id)
            modelContext.delete(record)
        }
        if !discarded.isEmpty { try? modelContext.save() }

        // Any remaining unreferenced file is stale, including ones orphan recovery skipped.
        let referencedAudio = Set(survivors.compactMap(\.pendingAudioRelativePath))
        guard let files = audioFiles else { return discarded }
        for file in files where !referencedAudio.contains(file.lastPathComponent) {
            let createdAt = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            guard RetainedAudioRetentionPolicy.hasExpired(
                createdAt: createdAt ?? .distantPast,
                retention: retention
            ) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
        return discarded
    }
}
