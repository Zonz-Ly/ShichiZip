import Darwin
import Foundation

struct PrivacyExportCompletion: Sendable {
    let reportURL: URL
    let summary: String
}

struct ArchiveCreationResult: ArchiveOperationPresentationResult {
    let archiveUpdateOutcomeForPresentation: SZArchiveUpdateOutcome?
    var privacyExportCompletion: PrivacyExportCompletion?
}

/// Shared by menu, file-manager and Finder Quick Action creation. It leaves
/// ordinary compression on its existing path and isolates sharing-only changes.
enum ArchiveCreationService {
    static func validatePrivacySettings(_ settings: SZCompressionSettings) throws {
        guard settings.updateMode == .add, !settings.deleteAfterCompression,
            settings.pathMode != .absolutePaths
        else { throw PrivacyExportError("configuration") }
        guard settings.splitVolumeSize == 0, settings.splitVolumes?.isEmpty != false else {
            throw PrivacyExportError("split")
        }
        guard !settings.createSFX else { throw PrivacyExportError("sfx") }
        guard settings.parameters?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else {
            throw PrivacyExportError("parameters")
        }
        // WIM serializes image/security metadata outside the entry property
        // contract. Do not claim it is cleaned until that surface is verified.
        guard settings.format != .formatWim else { throw PrivacyExportError("format") }
    }

    static func create(
        from sourceURLs: [URL], result: CompressDialogResult,
        session: SZOperationSession,
        outerMetadataCleaner: (Int32, URL, SZOperationSession) throws -> Void = PrivacyExportMetadataAuthorization.clear
    ) throws -> ArchiveCreationResult {
        guard result.prepareForSharing else {
            return try ArchiveCreationResult(
                archiveUpdateOutcomeForPresentation:
                    SZArchive.create(
                        atPath: result.archiveURL.path, fromPaths: sourceURLs.map(\.path),
                        settings: result.settings, session: session))
        }
        try validatePrivacySettings(result.settings)
        let cancel = {
            if session.shouldCancel() {
                throw NSError(
                    domain: SZArchiveErrorDomain, code: -5,
                    userInfo: [NSLocalizedDescriptionKey: SZL10n.string("app.archive.error.cancelled")])
            }
        }
        session.reportPhase(.scanning)
        let workspace = try PrivacyExportWorkspace(
            sources: sourceURLs, destination: result.archiveURL,
            excludeOfficeFiles: result.settings.excludeOfficeLockFiles,
            checkCancellation: cancel,
            progress: { session.reportCurrentFileName($0) })
        do {
            let roots = try workspace.prepare()
            let settings = result.settings.copy() as! SZCompressionSettings
            settings.pathMode = .relativePaths
            settings.excludeMacResourceFiles = true
            settings.openSharedFiles = false
            settings.storeSymbolicLinks = .on
            settings.storeHardLinks = .off
            settings.storeAlternateDataStreams = .off
            settings.storeFileSecurity = .off
            settings.storeModificationTime = .on
            settings.storeCreationTime = .off
            settings.storeAccessTime = .off
            settings.setArchiveTimeToLatestFile = .off
            settings.preserveSourceAccessTime = .off
            if settings.format == .formatZip {
                settings.timePrecision = .DOS
                settings.parameters = "cu=on"
            } else if settings.format == .formatTar {
                settings.methodName = "GNU"
                settings.method = .copy
                settings.timePrecision = .unix
            } else {
                settings.timePrecision = .automatic
            }
            let isStream = ![SZArchiveFormat.format7z, .formatZip, .formatTar].contains(settings.format)
            if isStream {
                guard workspace.entries.count == 1, workspace.entries.values.first?.kind == .file else {
                    throw PrivacyExportError("stream")
                }
                // Stream formats do not all expose the multi-item metadata switches.
                settings.storeSymbolicLinks = .notDefined
                settings.storeHardLinks = .notDefined
                settings.storeAlternateDataStreams = .notDefined
                settings.storeFileSecurity = .notDefined
                settings.storeCreationTime = .notDefined
                settings.storeAccessTime = .notDefined
                if settings.format != .formatGZip { settings.storeModificationTime = .notDefined }
            }
            let archiveURL = workspace.directory.appendingPathComponent("Shared." + result.archiveURL.pathExtension)
            session.reportPhase(.compressing)
            let outcome = try SZArchive.create(
                atPath: archiveURL.path, fromPaths: roots.map(\.path),
                settings: settings, session: session)
            guard !outcome.hasWarnings, session.totalIssueCount == 0 else { throw PrivacyExportError("verification") }
            try cancel()
            // The writer committed a temporary file, not the final user export.
            session.beginCancellablePhase(.reading)
            try verify(archiveURL, workspace: workspace, settings: settings, isStream: isStream, session: session)
            let digest = try PrivacyExportWorkspace.digest(archiveURL, checkCancellation: cancel)
            try cancel()
            // All cancellable work is complete; publish the archive/report pair.
            session.beginFinalizing()
            let reportURL = try workspace.publish(
                archive: archiveURL, report: workspace.report(archiveDigest: digest), expectedArchiveDigest: digest
            ) { fd, url in
                try outerMetadataCleaner(fd, url, session)
            }
            let completion = PrivacyExportCompletion(reportURL: reportURL, summary: workspace.summary)
            try workspace.cleanup()
            return ArchiveCreationResult(
                archiveUpdateOutcomeForPresentation: outcome,
                privacyExportCompletion: completion)
        } catch {
            do { try workspace.cleanup() } catch let cleanupError {
                throw PrivacyExportError(
                    "cleanup",
                    workspace.directory.path + "\n" + error.localizedDescription
                        + "\n" + cleanupError.localizedDescription)
            }
            throw error
        }
    }

    private static func verify(
        _ url: URL, workspace: PrivacyExportWorkspace,
        settings: SZCompressionSettings, isStream: Bool,
        session: SZOperationSession
    ) throws {
        let cancel = {
            if session.shouldCancel() { throw PrivacyExportError("cancelled") }
        }
        if settings.format == .formatZip {
            try PrivacyExportContainerVerifier.verifyZIP(
                url, entries: workspace.entries,
                timestamp: workspace.timestamp, checkCancellation: cancel)
        } else if settings.format == .formatTar {
            try PrivacyExportContainerVerifier.verifyTAR(url, timestamp: workspace.timestamp, checkCancellation: cancel)
        }
        let archive = SZArchive()
        try archive.open(atPath: url.path, password: settings.password, session: session)
        defer { archive.close() }
        let entries = try archive.entries(with: session)
        var seen = Set<String>()
        let allowedPaths =
            isStream
            ? Set(workspace.entries.keys).union([url.deletingPathExtension().lastPathComponent])
            : Set(workspace.entries.keys)
        for entry in entries {
            try cancel()
            let path = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
                seen.insert(path).inserted,
                allowedPaths.contains(path),
                entry.comment?.isEmpty != false, !entry.isAnti
            else { throw PrivacyExportError("verification", path) }
            if settings.format == .format7z, let expected = workspace.entries[path] {
                let type: UInt32 =
                    expected.kind == .directory ? 0o40000 : expected.kind == .symbolicLink ? 0o120000 : 0o100000
                guard entry.attributes >> 16 == type | UInt32(expected.mode) else {
                    throw PrivacyExportError("verification", path)
                }
            }
            for key in ["user", "group", "ntSecurity", "alternateStream", "hardLink"] {
                let value = entry.propertyValues[key] ?? ""
                guard value.isEmpty || value == "-" else { throw PrivacyExportError("verification", key) }
            }
            for key in ["userID", "groupID"] {
                let value = entry.propertyValues[key] ?? ""
                guard value.isEmpty || value == "0" else { throw PrivacyExportError("verification", key) }
            }
            for time in [entry.modifiedDate, entry.createdDate, entry.accessedDate].compactMap({ $0 }) {
                guard abs(time.timeIntervalSince(workspace.timestamp)) <= 2 else {
                    throw PrivacyExportError("verification", path)
                }
            }
        }
        guard isStream ? entries.count == 1 : seen == Set(workspace.entries.keys) else {
            throw PrivacyExportError("verification")
        }
        try archive.test(with: session)
        let extracted = workspace.directory.appendingPathComponent("verify", isDirectory: true)
        try FileManager.default.createDirectory(
            at: extracted, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let extraction = SZExtractionSettings()
        extraction.pathMode = .fullPaths
        try archive.extract(toPath: extracted.path, settings: extraction, session: session)
        for expected in workspace.entries.values {
            try cancel()
            let name = isStream ? entries[0].path : expected.path
            let file = extracted.appendingPathComponent(name)
            var attributes = stat()
            guard lstat(file.path, &attributes) == 0 else { throw PrivacyExportError("verification", expected.path) }
            switch expected.kind {
            case .file:
                guard attributes.st_mode & S_IFMT == S_IFREG,
                    isStream || attributes.st_mode & 0o7777 == expected.mode,
                    try PrivacyExportWorkspace.digest(file, checkCancellation: cancel) == expected.digest
                else {
                    throw PrivacyExportError("verification", expected.path)
                }
            case .directory:
                guard attributes.st_mode & S_IFMT == S_IFDIR, attributes.st_mode & 0o7777 == expected.mode else {
                    throw PrivacyExportError("verification", expected.path)
                }
            case .symbolicLink:
                guard attributes.st_mode & S_IFMT == S_IFLNK,
                    try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == expected.target
                else {
                    throw PrivacyExportError("verification", expected.path)
                }
            }
        }
    }
}
