import CryptoKit
import Darwin
import Foundation
import LeonBookModuleKit

public struct NativeBackupPolicy: Codable, Equatable, Sendable {
    public static let standard = NativeBackupPolicy()

    public let automaticInterval: TimeInterval
    public let retentionDays: Int
    public let maximumSnapshotCount: Int
    public let minimumFreeSpaceBytes: Int64

    public init(
        automaticInterval: TimeInterval = 60 * 60,
        retentionDays: Int = 90,
        maximumSnapshotCount: Int = 60,
        minimumFreeSpaceBytes: Int64 = 10 * 1_024 * 1_024 * 1_024
    ) {
        self.automaticInterval = max(15 * 60, automaticInterval)
        self.retentionDays = min(max(retentionDays, 1), 3_650)
        self.maximumSnapshotCount = min(max(maximumSnapshotCount, 1), 1_000)
        self.minimumFreeSpaceBytes = max(0, minimumFreeSpaceBytes)
    }

    private enum CodingKeys: String, CodingKey {
        case automaticInterval
        case retentionDays
        case maximumSnapshotCount
        case minimumFreeSpaceBytes
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            automaticInterval: try values.decodeIfPresent(TimeInterval.self, forKey: .automaticInterval) ?? 60 * 60,
            retentionDays: try values.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 90,
            maximumSnapshotCount: try values.decodeIfPresent(Int.self, forKey: .maximumSnapshotCount) ?? 60,
            minimumFreeSpaceBytes: try values.decodeIfPresent(Int64.self, forKey: .minimumFreeSpaceBytes) ?? 10 * 1_024 * 1_024 * 1_024
        )
    }
}

public struct NativeBackupSnapshot: Hashable, Identifiable, Sendable {
    public let url: URL
    public let createdAt: Date
    public let logicalSizeBytes: Int64
    public let storedSizeBytes: Int64
    public let fileCount: Int
    public let formatVersion: Int
    public let reusedFileCount: Int
    public let isManifestReadable: Bool
    public let libraryID: String?

    public var id: String { url.standardizedFileURL.path }
}

public struct NativeBackupCreationResult: Sendable {
    public let snapshot: NativeBackupSnapshot
    public let reusedFileCount: Int
    public let clonedFileCount: Int
    public let copiedFileCount: Int
    public let removedSnapshotCount: Int
}

public struct NativeBackupValidationResult: Sendable {
    public let snapshot: NativeBackupSnapshot
    public let checkedFileCount: Int
    public let verifiedChecksums: Bool
}

public struct NativeBackupStorageEstimate: Sendable {
    public let sourceSizeBytes: Int64
    public let estimatedAdditionalBytes: Int64
    public let availableBytes: Int64?
    public let reusableFileCount: Int
}

/// Creates bounded, verifiable snapshots of the complete leon-book data root.
/// Unchanged files are cloned from the preceding snapshot (or hard-linked when
/// cloning is unavailable), so frequent snapshots do not duplicate media data.
public enum LocalBackupManager {
    public static func overview(
        source: URL,
        destination: URL
    ) throws -> (snapshots: [NativeBackupSnapshot], manualSnapshots: [NativeBackupSnapshot], estimate: NativeBackupStorageEstimate) {
        try validateDestination(source: source, destination: destination)
        let destinationURL = destination.standardizedFileURL
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let identity = try libraryID(at: source)
        let available = try listSnapshots(in: destinationURL)
        let snapshots = available.filter { identity != nil && $0.libraryID == identity }
        let manual = available.filter { identity == nil || $0.libraryID != identity }
        let sourceFiles = try files(
            in: source.standardizedFileURL.resolvingSymlinksInPath(),
            excludingManifest: false
        )
        let precedingSnapshot = snapshots.first
        let precedingManifest = precedingSnapshot.flatMap { try? readManifest(at: $0.url) }
        let records = Dictionary(uniqueKeysWithValues: (precedingManifest?.files ?? []).map {
            ($0.relativePath, $0)
        })
        let estimate = storageEstimate(
            sourceFiles: sourceFiles,
            precedingSnapshot: precedingSnapshot,
            precedingRecords: records,
            destination: destinationURL
        )
        return (snapshots, manual, estimate)
    }

    private static let lockFileName = ".leon-book.lock"
    private static let manifestFileName = "backup-manifest.json"
    private static let currentFormatVersion = 2
    private static let applicationID = "LeonBook"
    private static let temporaryPrefix = ".leonbook-in-progress-"
    private static let restorePrefix = ".leon-book-restore-"
    private static let previousPrefix = ".leon-book-before-restore-"
    private static let restoreGenerationFile = ".leonbook-restore-generation"
    private static let checksumChunkSize = 4 * 1_024 * 1_024

    private static let libraryIdentityFile = ".leonbook-backup-id"

    // The marker distinguishes a replacement library at the same path. Include
    // the canonical path so a copied workspace cannot prune its original.
    private static func libraryID(at root: URL, create: Bool = false) throws -> String? {
        let canonical = root.standardizedFileURL.resolvingSymlinksInPath()
        let marker = canonical.appendingPathComponent(libraryIdentityFile)
        if create, !FileManager.default.fileExists(atPath: marker.path) {
            do {
                try Data(UUID().uuidString.utf8).write(to: marker, options: .withoutOverwriting)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {}
        }
        guard FileManager.default.fileExists(atPath: marker.path) else { return nil }
        let info = try marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw NativeBackupError.fileSystem(ModuleLocalization.text("备份资料库标识损坏"))
        }
        let uuid: UUID
        if info.fileSize == 36, let value = String(data: try Data(contentsOf: marker), encoding: .utf8),
           let valid = UUID(uuidString: value) {
            uuid = valid
        } else {
            // Browsing is read-only. A damaged identity cannot authorize pruning.
            guard create else { return nil }
            uuid = UUID()
            try Data(uuid.uuidString.utf8).write(to: marker, options: .atomic)
        }
        return Data(SHA256.hash(data: Data((uuid.uuidString + canonical.path).utf8))).base64EncodedString()
    }

    public static func restoreGeneration(at root: URL) throws -> String {
        do {
            let value = try String(contentsOf: root.appendingPathComponent(restoreGenerationFile), encoding: .utf8)
            guard UUID(uuidString: value) != nil else {
                throw NativeBackupError.fileSystem("Invalid restore generation.")
            }
            return value
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return "initial"
        }
    }
    public static func validateDestination(source: URL, destination: URL) throws {
        do {
            try FirstPartyBackupLocationPolicy.validate(source: source, destination: destination)
        } catch {
            throw NativeBackupError.fileSystem(error.localizedDescription)
        }
    }

    /// Compatibility entry point used by store checks and older callers.
    /// Managed app backups use `createManagedSnapshot` with the saved policy.
    public static func createSnapshot(source: URL, destination: URL) throws -> URL {
        try createManagedSnapshot(
            source: source,
            destination: destination,
            policy: NativeBackupPolicy(minimumFreeSpaceBytes: 0)
        ).snapshot.url
    }

    public static func createManagedSnapshot(
        source: URL,
        destination: URL,
        policy: NativeBackupPolicy = .standard,
        enforceRetention shouldEnforceRetention: Bool = true
    ) throws -> NativeBackupCreationResult {
        try validateDestination(source: source, destination: destination)

        let fileManager = FileManager.default
        let sourceURL = source.standardizedFileURL.resolvingSymlinksInPath()
        let destinationURL = destination.standardizedFileURL
        try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        removeAbandonedTemporaryDirectories(in: destinationURL, using: fileManager)
        guard let identity = try libraryID(at: sourceURL, create: true) else {
            throw NativeBackupError.fileSystem(ModuleLocalization.text("无法识别备份资料库"))
        }
        var snapshots = try listSnapshots(in: destinationURL).filter { $0.libraryID == identity }

        let sourceFiles = try files(in: sourceURL, excludingManifest: false)
        let precedingSnapshot = snapshots.first
        let precedingManifest = precedingSnapshot.flatMap { try? readManifest(at: $0.url) }
        let precedingRecords = Dictionary(
            uniqueKeysWithValues: (precedingManifest?.files ?? []).map { ($0.relativePath, $0) }
        )
        let estimate = storageEstimate(
            sourceFiles: sourceFiles,
            precedingSnapshot: precedingSnapshot,
            precedingRecords: precedingRecords,
            destination: destinationURL
        )
        if let availableBytes = estimate.availableBytes {
            try ensureSufficientCapacity(
                availableBytes: availableBytes,
                estimatedAdditionalBytes: estimate.estimatedAdditionalBytes,
                minimumFreeSpaceBytes: policy.minimumFreeSpaceBytes
            )
        }

        let finalURL = nextSnapshotURL(in: destinationURL)
        let temporaryURL = destinationURL.appendingPathComponent(
            "\(temporaryPrefix)\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        try fileManager.createDirectory(at: temporaryURL, withIntermediateDirectories: true)

        var records: [NativeBackupFileRecord] = []
        var reusedFileCount = 0
        var clonedFileCount = 0
        var copiedFileCount = 0

        do {
            for sourceFile in sourceFiles {
                let targetURL = temporaryURL.appendingPathComponent(sourceFile.relativePath)
                try fileManager.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )

                let precedingRecord = precedingRecords[sourceFile.relativePath]
                let precedingFileURL = precedingSnapshot?.url.appendingPathComponent(sourceFile.relativePath)
                // Metadata is only a fast rejection. Synchronizers and external
                // editors can preserve both size and mtime while changing bytes.
                let sourceChecksum = try sha256(of: sourceFile.url)
                let canReuse = precedingRecord.map {
                    recordMatchesSource($0, source: sourceFile) && $0.sha256 == sourceChecksum
                } == true
                    && precedingFileURL.map { fileManager.fileExists(atPath: $0.path) } == true
                let checksum: String

                var reused = false
                if canReuse, let precedingFileURL,
                   (try? precedingFileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    let cloned = cloneFile(at: precedingFileURL, to: targetURL)
                    if cloned || (try? fileManager.linkItem(at: precedingFileURL, to: targetURL)) != nil {
                        if (try? sha256(of: targetURL)) == sourceChecksum {
                            reused = true
                            reusedFileCount += 1
                            if cloned { clonedFileCount += 1 }
                        } else {
                            // A damaged previous snapshot must not prevent a fresh backup.
                            try fileManager.removeItem(at: targetURL)
                        }
                    }
                }
                if reused {
                    checksum = sourceChecksum
                } else {
                    if cloneFile(at: sourceFile.url, to: targetURL) {
                        clonedFileCount += 1
                    } else {
                        try fileManager.copyItem(at: sourceFile.url, to: targetURL)
                        copiedFileCount += 1
                    }
                    checksum = try sha256(of: targetURL)
                }

                guard checksum == sourceChecksum,
                      Int64(try targetURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1) == sourceFile.sizeBytes else {
                    throw NativeBackupError.fileSystem(ModuleLocalization.text("备份期间源文件发生变化，请重试：\(sourceFile.relativePath)"))
                }
                records.append(NativeBackupFileRecord(
                    relativePath: sourceFile.relativePath,
                    sizeBytes: sourceFile.sizeBytes,
                    allocatedSizeBytes: sourceFile.allocatedSizeBytes,
                    modificationTime: sourceFile.modificationTime,
                    sha256: checksum
                ))
            }

            let createdAt = Date()
            let manifest = NativeBackupManifest(
                libraryID: identity,
                formatVersion: currentFormatVersion,
                createdAt: NativeBackupTimestamp.string(from: createdAt),
                logicalSizeBytes: records.reduce(0) { $0 + $1.sizeBytes },
                storedSizeBytes: records.reduce(0) { $0 + $1.allocatedSizeBytes },
                reusedFileCount: reusedFileCount,
                clonedFileCount: clonedFileCount,
                copiedFileCount: copiedFileCount,
                files: records.sorted { $0.relativePath < $1.relativePath }
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(manifest).write(
                to: temporaryURL.appendingPathComponent(manifestFileName),
                options: .atomic
            )
            // All copied bytes have already been checked against the source above.
            guard try readManifest(at: temporaryURL).files == manifest.files else {
                throw NativeBackupError.fileSystem(ModuleLocalization.text("备份完成，但无法重新读取快照清单"))
            }
            try fileManager.moveItem(at: temporaryURL, to: finalURL)

            let createdSnapshot = snapshot(from: manifest, at: finalURL, manifestReadable: true)
            snapshots.insert(createdSnapshot, at: 0)
            snapshots.sort {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.url.lastPathComponent > $1.url.lastPathComponent
            }
            let removedSnapshots = shouldEnforceRetention
                ? try enforceRetention(snapshots: snapshots, policy: policy, createdURL: finalURL)
                : []
            return NativeBackupCreationResult(
                snapshot: createdSnapshot,
                reusedFileCount: reusedFileCount,
                clonedFileCount: clonedFileCount,
                copiedFileCount: copiedFileCount,
                removedSnapshotCount: removedSnapshots.count
            )
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            if let error = error as? NativeBackupError { throw error }
            throw NativeBackupError.fileSystem(ModuleLocalization.text("备份失败：\(error.localizedDescription)"))
        }
    }

    public static func listSnapshots(in destination: URL) throws -> [NativeBackupSnapshot] {
        let fileManager = FileManager.default
        let destinationURL = destination.standardizedFileURL
        guard fileManager.fileExists(atPath: destinationURL.path) else { return [] }
        let children = try fileManager.contentsOfDirectory(
            at: destinationURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsSubdirectoryDescendants]
        )

        return children.compactMap { url -> NativeBackupSnapshot? in
            guard isSnapshotDirectory(url),
                  let manifest = try? readManifest(at: url),
                  NativeBackupTimestamp.date(from: manifest.createdAt) != nil else { return nil }
            // Legacy snapshots remain available for manual validation and restore.
            guard manifest.applicationID == applicationID ||
                    (manifest.applicationID == nil && fileManager.fileExists(atPath: url.appendingPathComponent("leon-book.sqlite").path))
            else { return nil }
            return snapshot(from: manifest, at: url, manifestReadable: true)
        }
        .sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.url.lastPathComponent > $1.url.lastPathComponent
        }
    }

    @discardableResult
    public static func enforceRetention(
        in destination: URL,
        policy: NativeBackupPolicy,
        now: Date = Date(),
        source: URL? = nil
    ) throws -> [URL] {
        let snapshots = try listSnapshots(in: destination).filter { $0.libraryID != nil }
        if let source {
            guard let identity = try libraryID(at: source) else { return [] }
            return try enforceRetention(snapshots: snapshots.filter { $0.libraryID == identity }, policy: policy, now: now)
        }
        return try Dictionary(grouping: snapshots, by: \.libraryID).values.flatMap {
            try enforceRetention(snapshots: $0, policy: policy, now: now)
        }
    }

    private static func enforceRetention(
        snapshots: [NativeBackupSnapshot],
        policy: NativeBackupPolicy,
        now: Date = Date(),
        createdURL: URL? = nil
    ) throws -> [URL] {
        guard snapshots.count > 1 else { return [] }
        let cutoff = Calendar(identifier: .gregorian).date(
            byAdding: .day,
            value: -policy.retentionDays,
            to: now
        ) ?? .distantPast
        let expired = snapshots.enumerated().compactMap { index, snapshot in
            index >= policy.maximumSnapshotCount || snapshot.createdAt < cutoff ? snapshot : nil
        }
        guard !expired.isEmpty else { return [] }

        // A policy edit can run without a new backup. Never prune unless there
        // is a verified recovery point, even when the latest manifest is readable.
        let protectedURL: URL
        if let createdURL {
            _ = try validateSnapshot(at: createdURL)
            protectedURL = createdURL
        } else if let verified = snapshots.first(where: {
            (try? validateSnapshot(at: $0.url).verifiedChecksums) == true
        }) {
            protectedURL = verified.url
        } else {
            return []
        }

        var removed: [URL] = []
        for snapshot in expired where snapshot.url != protectedURL {
            // Recheck ownership and contents immediately before recursive removal.
            guard snapshot.libraryID != nil, isSnapshotDirectory(snapshot.url),
                  let manifest = try? readManifest(at: snapshot.url),
                  manifest.libraryID == snapshot.libraryID,
                  manifest.applicationID == applicationID, manifest.formatVersion == currentFormatVersion,
                  NativeBackupTimestamp.date(from: manifest.createdAt) == snapshot.createdAt,
                  (try? validateSnapshot(at: snapshot.url).verifiedChecksums) == true else { continue }
            try FileManager.default.removeItem(at: snapshot.url)
            removed.append(snapshot.url)
        }
        return removed
    }

    public static func estimateStorage(
        source: URL,
        destination: URL
    ) throws -> NativeBackupStorageEstimate {
        try validateDestination(source: source, destination: destination)
        let destinationURL = destination.standardizedFileURL
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let sourceFiles = try files(in: source.standardizedFileURL.resolvingSymlinksInPath(), excludingManifest: false)
        let identity = try libraryID(at: source)
        let precedingSnapshot = try listSnapshots(in: destinationURL).first { identity != nil && $0.libraryID == identity }
        let precedingManifest = precedingSnapshot.flatMap { try? readManifest(at: $0.url) }
        let records = Dictionary(uniqueKeysWithValues: (precedingManifest?.files ?? []).map { ($0.relativePath, $0) })
        return storageEstimate(
            sourceFiles: sourceFiles,
            precedingSnapshot: precedingSnapshot,
            precedingRecords: records,
            destination: destinationURL
        )
    }

    public static func ensureSufficientCapacity(
        availableBytes: Int64,
        estimatedAdditionalBytes: Int64,
        minimumFreeSpaceBytes: Int64
    ) throws {
        let remaining = availableBytes - max(0, estimatedAdditionalBytes)
        guard remaining >= max(0, minimumFreeSpaceBytes) else {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            let available = formatter.string(fromByteCount: availableBytes)
            let estimated = formatter.string(fromByteCount: estimatedAdditionalBytes)
            let minimum = formatter.string(fromByteCount: minimumFreeSpaceBytes)
            throw NativeBackupError.fileSystem(
                ModuleLocalization.text("备份会使目标磁盘剩余空间低于 \(minimum)（当前可用 \(available)，预计新增 \(estimated)）")
            )
        }
    }

    public static func validateSnapshot(at snapshot: URL) throws -> NativeBackupValidationResult {
        let snapshotURL = snapshot.standardizedFileURL.resolvingSymlinksInPath()
        let manifest: NativeBackupManifest
        do {
            manifest = try readManifest(at: snapshotURL)
        } catch {
            throw NativeBackupError.fileSystem(ModuleLocalization.text("快照校验失败：无法读取备份清单"))
        }
        let info = self.snapshot(from: manifest, at: snapshotURL, manifestReadable: true)
        let actualFiles = try files(in: snapshotURL, excludingManifest: true)

        if manifest.formatVersion < currentFormatVersion {
            guard actualFiles.contains(where: { $0.relativePath == "leon-book.sqlite" }) else {
                throw NativeBackupError.fileSystem(ModuleLocalization.text("快照校验失败：旧格式快照缺少 leon-book.sqlite"))
            }
            return NativeBackupValidationResult(
                snapshot: info,
                checkedFileCount: actualFiles.count,
                verifiedChecksums: false
            )
        }

        var actualByPath: [String: SourceFile] = [:]
        for file in actualFiles {
            guard actualByPath.updateValue(file, forKey: file.relativePath) == nil else {
                throw NativeBackupError.fileSystem(ModuleLocalization.text("快照校验失败：文件列表与备份清单不一致"))
            }
        }
        let expectedPaths = Set(manifest.files.map(\.relativePath))
        guard expectedPaths.count == manifest.files.count,
              Set(actualByPath.keys) == expectedPaths else {
            throw NativeBackupError.fileSystem(ModuleLocalization.text("快照校验失败：文件列表与备份清单不一致"))
        }

        for record in manifest.files {
            guard isSafeRelativePath(record.relativePath),
                  let file = actualByPath[record.relativePath],
                  file.sizeBytes == record.sizeBytes,
                  try sha256(of: file.url) == record.sha256 else {
                throw NativeBackupError.fileSystem(ModuleLocalization.text("快照校验失败：\(record.relativePath) 已损坏或被修改"))
            }
        }
        return NativeBackupValidationResult(
            snapshot: info,
            checkedFileCount: manifest.files.count,
            verifiedChecksums: true
        )
    }

    /// Restores a validated snapshot through a sibling staging directory. The
    /// caller must close SQLite connections and directory locks before invoking
    /// this operation. Backup metadata and lock files are never restored.
    public static func restoreSnapshot(
        at snapshot: URL,
        to destination: URL,
        minimumFreeSpaceBytes: Int64
    ) throws {
        _ = try validateSnapshot(at: snapshot)
        let fileManager = FileManager.default
        let snapshotURL = snapshot.standardizedFileURL.resolvingSymlinksInPath()
        let destinationURL = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard !isSameOrDescendant(snapshotURL, of: destinationURL),
              !isSameOrDescendant(destinationURL, of: snapshotURL) else {
            throw NativeBackupError.fileSystem(ModuleLocalization.text("恢复来源与数据目录不能相互包含"))
        }

        let parentURL = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
        let incomingFiles = try files(in: snapshotURL, excludingManifest: true)
        let requiredBytes = incomingFiles.reduce(0) { $0 + $1.allocatedSizeBytes }
        if let availableBytes = availableCapacity(at: parentURL) {
            try ensureSufficientCapacity(
                availableBytes: availableBytes,
                estimatedAdditionalBytes: requiredBytes,
                minimumFreeSpaceBytes: minimumFreeSpaceBytes
            )
        }

        let identifier = UUID().uuidString.lowercased()
        let stagingURL = parentURL.appendingPathComponent("\(restorePrefix)\(identifier)", isDirectory: true)
        let previousURL = parentURL.appendingPathComponent("\(previousPrefix)\(identifier)", isDirectory: true)
        try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
        var movedLiveData = false

        do {
            for sourceFile in incomingFiles {
                let targetURL = stagingURL.appendingPathComponent(sourceFile.relativePath)
                try fileManager.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if !cloneFile(at: sourceFile.url, to: targetURL) {
                    try fileManager.copyItem(at: sourceFile.url, to: targetURL)
                }
            }

            // Restore content without transferring backup ownership between roots.
            if try libraryID(at: destinationURL) != nil {
                try fileManager.copyItem(at: destinationURL.appendingPathComponent(libraryIdentityFile),
                                         to: stagingURL.appendingPathComponent(libraryIdentityFile))
            }
            // The generation must travel with the new library at the swap.
            try identifier.write(
                to: stagingURL.appendingPathComponent(restoreGenerationFile), atomically: true, encoding: .utf8
            )
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.moveItem(at: destinationURL, to: previousURL)
                movedLiveData = true
            }
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
            if movedLiveData { try? fileManager.removeItem(at: previousURL) }
        } catch {
            try? fileManager.removeItem(at: stagingURL)
            if movedLiveData, fileManager.fileExists(atPath: previousURL.path) {
                if fileManager.fileExists(atPath: destinationURL.path) {
                    try? fileManager.removeItem(at: destinationURL)
                }
                try? fileManager.moveItem(at: previousURL, to: destinationURL)
            }
            if let error = error as? NativeBackupError { throw error }
            throw NativeBackupError.fileSystem(ModuleLocalization.text("恢复失败，原数据已保留：\(error.localizedDescription)"))
        }
    }
}

private extension LocalBackupManager {
    struct SourceFile {
        let url: URL
        let relativePath: String
        let sizeBytes: Int64
        let allocatedSizeBytes: Int64
        let modificationTime: TimeInterval
    }

    struct NativeBackupFileRecord: Codable, Equatable {
        let relativePath: String
        let sizeBytes: Int64
        let allocatedSizeBytes: Int64
        let modificationTime: TimeInterval
        let sha256: String
    }

    struct NativeBackupManifest: Codable {
        let applicationID: String?
        let libraryID: String?
        let formatVersion: Int
        let createdAt: String
        let logicalSizeBytes: Int64
        let storedSizeBytes: Int64
        let reusedFileCount: Int
        let clonedFileCount: Int
        let copiedFileCount: Int
        let files: [NativeBackupFileRecord]

        init(
            libraryID: String,
            formatVersion: Int,
            createdAt: String,
            logicalSizeBytes: Int64,
            storedSizeBytes: Int64,
            reusedFileCount: Int,
            clonedFileCount: Int,
            copiedFileCount: Int,
            files: [NativeBackupFileRecord]
        ) {
            self.applicationID = LocalBackupManager.applicationID
            self.libraryID = libraryID
            self.formatVersion = formatVersion
            self.createdAt = createdAt
            self.logicalSizeBytes = logicalSizeBytes
            self.storedSizeBytes = storedSizeBytes
            self.reusedFileCount = reusedFileCount
            self.clonedFileCount = clonedFileCount
            self.copiedFileCount = copiedFileCount
            self.files = files
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            libraryID = try container.decodeIfPresent(String.self, forKey: .libraryID)
            applicationID = try container.decodeIfPresent(String.self, forKey: .applicationID)
            formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1
            createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
            logicalSizeBytes = try container.decodeIfPresent(Int64.self, forKey: .logicalSizeBytes) ?? 0
            storedSizeBytes = try container.decodeIfPresent(Int64.self, forKey: .storedSizeBytes) ?? 0
            reusedFileCount = try container.decodeIfPresent(Int.self, forKey: .reusedFileCount) ?? 0
            clonedFileCount = try container.decodeIfPresent(Int.self, forKey: .clonedFileCount) ?? 0
            copiedFileCount = try container.decodeIfPresent(Int.self, forKey: .copiedFileCount) ?? 0
            files = try container.decodeIfPresent([NativeBackupFileRecord].self, forKey: .files) ?? []
        }
    }

    static func files(in root: URL, excludingManifest: Bool) throws -> [SourceFile] {
        let fileManager = FileManager.default
        var results: [SourceFile] = []

        func visit(_ directory: URL, relativeDirectory: String) throws {
            let children = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                    .fileSizeKey,
                    .totalFileAllocatedSizeKey,
                    .contentModificationDateKey,
                ],
                options: []
            ).sorted { $0.lastPathComponent < $1.lastPathComponent }

            for child in children {
                guard child.lastPathComponent != lockFileName else { continue }
                if !excludingManifest, relativeDirectory.isEmpty, child.lastPathComponent == libraryIdentityFile { continue }
                if excludingManifest, relativeDirectory.isEmpty, child.lastPathComponent == manifestFileName {
                    continue
                }
                let values = try child.resourceValues(forKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                    .fileSizeKey,
                    .totalFileAllocatedSizeKey,
                    .contentModificationDateKey,
                ])
                guard values.isSymbolicLink != true else {
                    throw NativeBackupError.fileSystem(ModuleLocalization.text("备份不跟随符号链接：\(child.lastPathComponent)"))
                }
                let relativePath = relativeDirectory.isEmpty
                    ? child.lastPathComponent
                    : "\(relativeDirectory)/\(child.lastPathComponent)"
                guard isSafeRelativePath(relativePath) else {
                    throw NativeBackupError.fileSystem(ModuleLocalization.text("备份中发现不安全路径：\(relativePath)"))
                }
                if values.isDirectory == true {
                    try visit(child, relativeDirectory: relativePath)
                } else if values.isRegularFile == true {
                    let size = Int64(values.fileSize ?? 0)
                    results.append(SourceFile(
                        url: child,
                        relativePath: relativePath,
                        sizeBytes: size,
                        allocatedSizeBytes: Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0),
                        modificationTime: values.contentModificationDate?.timeIntervalSince1970 ?? 0
                    ))
                }
            }
        }

        try visit(root, relativeDirectory: "")
        return results
    }

    static func storageEstimate(
        sourceFiles: [SourceFile],
        precedingSnapshot: NativeBackupSnapshot?,
        precedingRecords: [String: NativeBackupFileRecord],
        destination: URL
    ) -> NativeBackupStorageEstimate {
        var additional: Int64 = 1 * 1_024 * 1_024 // directory entries and manifest reserve
        var reusable = 0
        for file in sourceFiles {
            if let record = precedingRecords[file.relativePath],
               recordMatchesSource(record, source: file),
               precedingSnapshot.map({ FileManager.default.fileExists(atPath: $0.url.appendingPathComponent(file.relativePath).path) }) == true {
                reusable += 1
            } else {
                additional += file.allocatedSizeBytes
            }
        }
        return NativeBackupStorageEstimate(
            sourceSizeBytes: sourceFiles.reduce(0) { $0 + $1.sizeBytes },
            estimatedAdditionalBytes: additional,
            availableBytes: availableCapacity(at: destination),
            reusableFileCount: reusable
        )
    }

    static func recordMatchesSource(_ record: NativeBackupFileRecord, source: SourceFile) -> Bool {
        record.sizeBytes == source.sizeBytes
            && abs(record.modificationTime - source.modificationTime) < 0.001
            && !record.sha256.isEmpty
    }

    static func isSnapshotDirectory(_ url: URL) -> Bool {
        guard url.lastPathComponent.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}(-[0-9]+)?$"#, options: .regularExpression) != nil,
              let directory = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              directory.isDirectory == true, directory.isSymbolicLink != true,
              let file = try? url.appendingPathComponent(manifestFileName).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        else { return false }
        return file.isRegularFile == true && file.isSymbolicLink != true
    }

    static func readManifest(at snapshot: URL) throws -> NativeBackupManifest {
        let manifest = try JSONDecoder().decode(
            NativeBackupManifest.self,
            from: Data(contentsOf: snapshot.appendingPathComponent(manifestFileName))
        )
        var paths = Set<String>()
        guard (1...currentFormatVersion).contains(manifest.formatVersion),
              manifest.applicationID == nil || manifest.applicationID == applicationID,
              manifest.formatVersion < currentFormatVersion || !manifest.files.isEmpty,
              manifest.files.allSatisfy({ isSafeRelativePath($0.relativePath) && paths.insert($0.relativePath).inserted })
        else {
            throw NativeBackupError.fileSystem(ModuleLocalization.text("快照校验失败：文件列表与备份清单不一致"))
        }
        return manifest
    }

    static func snapshot(
        from manifest: NativeBackupManifest,
        at url: URL,
        manifestReadable: Bool
    ) -> NativeBackupSnapshot {
        NativeBackupSnapshot(
            url: url.standardizedFileURL,
            createdAt: NativeBackupTimestamp.date(from: manifest.createdAt) ?? .distantPast,
            logicalSizeBytes: manifest.logicalSizeBytes,
            storedSizeBytes: manifest.storedSizeBytes,
            fileCount: manifest.files.count,
            formatVersion: manifest.formatVersion,
            reusedFileCount: manifest.reusedFileCount,
            isManifestReadable: manifestReadable,
            libraryID: manifest.libraryID
        )
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: checksumChunkSize), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func cloneFile(at source: URL, to destination: URL) -> Bool {
        source.path.withCString { sourcePath in
            destination.path.withCString { destinationPath in
                clonefile(sourcePath, destinationPath, 0) == 0
            }
        }
    }

    static func availableCapacity(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values?.volumeAvailableCapacityForImportantUsage,
              capacity > 0 else { return nil }
        return capacity
    }

    static func nextSnapshotURL(in destination: URL) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let baseName = formatter.string(from: Date())
        let fileManager = FileManager.default
        var candidate = destination.appendingPathComponent(baseName, isDirectory: true)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = destination.appendingPathComponent("\(baseName)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    static func removeAbandonedTemporaryDirectories(in destination: URL, using fileManager: FileManager) {
        guard let children = try? fileManager.contentsOfDirectory(
            at: destination,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsSubdirectoryDescendants]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for child in children where child.lastPathComponent.hasPrefix(temporaryPrefix) {
            guard UUID(uuidString: String(child.lastPathComponent.dropFirst(temporaryPrefix.count))) != nil,
                  let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate, modified < cutoff else { continue }
            try? fileManager.removeItem(at: child)
        }
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    static func isSameOrDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.path
        let ancestorPath = ancestor.standardizedFileURL.path
        let prefix = ancestorPath.hasSuffix("/") ? ancestorPath : ancestorPath + "/"
        return candidatePath == ancestorPath || candidatePath.hasPrefix(prefix)
    }
}
