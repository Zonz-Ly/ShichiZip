import Darwin
import Foundation
import XCTest

#if SHICHIZIP_ZS_VARIANT
    @testable import ShichiZip_ZS
#else
    @testable import ShichiZip
#endif

final class PrivacyExportTests: XCTestCase {
    private final class CancelDuringVerificationSession: SZOperationSession, @unchecked Sendable {
        override func beginCancellablePhase(_ phase: SZOperationPhase) {
            super.beginCancellablePhase(phase)
            requestCancel()
        }
    }

    private func fixture() throws -> (root: URL, source: URL, output: URL) {
        let root = try makeTemporaryDirectory(named: "privacy-export")
        let source = root.appendingPathComponent("original-name", isDirectory: true)
        let output = root.appendingPathComponent("exports", isDirectory: true)
        for directory in [source, output] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return (root, source, output)
    }

    func testFreshCopiesKeepSourceBytesModesAndAttributes() throws {
        let fixture = try fixture()
        let file = fixture.source.appendingPathComponent("payload.txt")
        let data = Data("Email test@example.com /Users/private-account/file".utf8)
        try data.write(to: file)
        XCTAssertEqual(chmod(file.path, 0o4755), 0)
        let name = "com.shichizip.privacy-test"
        let value = Data("private metadata".utf8)
        let result = value.withUnsafeBytes { setxattr(file.path, name, $0.baseAddress, $0.count, 0, 0) }
        if result != 0, errno == ENOTSUP { throw XCTSkip("Fixture volume does not support xattrs") }
        XCTAssertEqual(result, 0)
        let workspace = try PrivacyExportWorkspace(
            sources: [fixture.source],
            destination: fixture.output.appendingPathComponent("shared.zip"),
            excludeOfficeFiles: false, checkCancellation: {})
        defer { try? workspace.cleanup() }
        _ = try workspace.prepare()
        let copied = workspace.contentDirectory.appendingPathComponent("Item-001/payload.txt")
        XCTAssertEqual(try Data(contentsOf: copied), data)
        XCTAssertEqual(try Data(contentsOf: file), data)
        var original = stat()
        var staged = stat()
        XCTAssertEqual(lstat(file.path, &original), 0)
        XCTAssertEqual(lstat(copied.path, &staged), 0)
        XCTAssertNotEqual(original.st_ino, staged.st_ino)
        XCTAssertEqual(original.st_mode & 0o7777, 0o4755)
        XCTAssertEqual(staged.st_mode & 0o7777, 0o755)
        XCTAssertEqual(getxattr(file.path, name, nil, 0, 0, 0), value.count)
        XCTAssertEqual(getxattr(copied.path, name, nil, 0, 0, 0), -1)
        let report = String(decoding: workspace.report(archiveDigest: "test-digest"), as: UTF8.self)
        XCTAssertTrue(report.contains("test@example.com"))
        XCTAssertTrue(report.contains("private-account"))
        XCTAssertTrue(report.contains("original-name"))
        XCTAssertTrue(report.contains("contents were not rewritten"))
    }

    func testFinderAliasFlagIsExcludedWithoutExcludingAnOrdinaryAliasExtension() throws {
        let fixture = try fixture()
        let alias = fixture.source.appendingPathComponent("finder-alias")
        let ordinary = fixture.source.appendingPathComponent("ordinary.alias")
        try Data("alias payload".utf8).write(to: alias)
        try Data("ordinary payload".utf8).write(to: ordinary)
        var finderInfo = [UInt8](repeating: 0, count: 32)
        finderInfo[8] = 0x80
        let result = setxattr(alias.path, "com.apple.FinderInfo", &finderInfo, finderInfo.count, 0, 0)
        if result != 0, errno == ENOTSUP { throw XCTSkip("Fixture volume does not support FinderInfo") }
        XCTAssertEqual(result, 0)
        let workspace = try PrivacyExportWorkspace(
            sources: [fixture.source],
            destination: fixture.output.appendingPathComponent("shared.zip"),
            excludeOfficeFiles: false, checkCancellation: {})
        defer { try? workspace.cleanup() }
        _ = try workspace.prepare()
        XCTAssertNil(workspace.entries["Item-001/finder-alias"])
        XCTAssertNotNil(workspace.entries["Item-001/ordinary.alias"])
        XCTAssertEqual(try Data(contentsOf: alias), Data("alias payload".utf8))
    }

    func testTextScanBoundsCandidateSizeAndHandlesLongNonEmailRuns() throws {
        let fixture = try fixture()
        var text = Data(repeating: 97, count: 8 * 1024 * 1024 - 3)
        text.append(contentsOf: [64, 120, 10])
        try text.write(to: fixture.source.appendingPathComponent("long-run.txt"))
        let pathText = "/Users/" + String(repeating: "a", count: 4096)
        try Data(pathText.utf8).write(to: fixture.source.appendingPathComponent("path.txt"))
        let workspace = try PrivacyExportWorkspace(
            sources: [fixture.source],
            destination: fixture.output.appendingPathComponent("shared.zip"),
            excludeOfficeFiles: false, checkCancellation: {})
        defer { try? workspace.cleanup() }
        _ = try workspace.prepare()
        let report = workspace.report(archiveDigest: "test")
        XCTAssertLessThan(report.count, 20_000, "Large candidate values must not become unbounded report entries")
        XCTAssertTrue(String(decoding: report, as: UTF8.self).contains("truncated to 256"))
        XCTAssertEqual(
            try Data(contentsOf: workspace.contentDirectory.appendingPathComponent("Item-001/long-run.txt")), text)
    }

    func testNeutralNamesResolveDuplicateRootsAndKeepInternalLinks() throws {
        let fixture = try fixture()
        let other = fixture.root.appendingPathComponent("other/original-name")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("first".utf8).write(to: fixture.source.appendingPathComponent("file.txt"))
        try Data("second".utf8).write(to: other.appendingPathComponent("file.txt"))
        for (name, target) in [
            "safe": "file.txt", "chain": "safe", "external": "/etc/passwd",
            "loop": "loop", "missing": "absent", "directory-loop": ".", "not-a-directory": "file.txt/../file.txt",
        ] {
            try FileManager.default.createSymbolicLink(
                atPath: fixture.source.appendingPathComponent(name).path,
                withDestinationPath: target)
        }
        let workspace = try PrivacyExportWorkspace(
            sources: [fixture.source, other],
            destination: fixture.output.appendingPathComponent("shared.7z"),
            excludeOfficeFiles: false, checkCancellation: {})
        defer { try? workspace.cleanup() }
        XCTAssertEqual(try workspace.prepare().map(\.lastPathComponent), ["Item-001", "Item-002"])
        XCTAssertEqual(workspace.entries["Item-001/chain"]?.target, "file.txt")
        for name in ["external", "loop", "missing", "directory-loop", "not-a-directory"] {
            XCTAssertNil(workspace.entries["Item-001/" + name])
        }
        XCTAssertEqual(
            try String(
                contentsOf: workspace.contentDirectory.appendingPathComponent("Item-001/chain"),
                encoding: .utf8), "first")
    }

    func testExclusionsDoNotDropOrdinaryHiddenFilesOrOfficeNearMatches() throws {
        let fixture = try fixture()
        for name in [".DS_Store", "._data", ".keep", "~$open.docx", "notes~$draft.txt"] {
            try Data(name.utf8).write(to: fixture.source.appendingPathComponent(name))
        }
        for excludeOffice in [false, true] {
            let workspace = try PrivacyExportWorkspace(
                sources: [fixture.source],
                destination: fixture.output.appendingPathComponent("shared.zip"),
                excludeOfficeFiles: excludeOffice, checkCancellation: {})
            defer { try? workspace.cleanup() }
            _ = try workspace.prepare()
            XCTAssertNil(workspace.entries["Item-001/.DS_Store"])
            XCTAssertNil(workspace.entries["Item-001/._data"])
            XCTAssertNotNil(workspace.entries["Item-001/.keep"])
            XCTAssertNotNil(workspace.entries["Item-001/notes~$draft.txt"])
            XCTAssertEqual(workspace.entries["Item-001/~$open.docx"] == nil, excludeOffice)
        }
    }

    func testCancellationAndChangingInputDoNotPublishAnArchive() throws {
        let fixture = try fixture()
        let file = fixture.source.appendingPathComponent("data.txt")
        try Data("original".utf8).write(to: file)
        let destination = fixture.output.appendingPathComponent("shared.zip")
        let workspace = try PrivacyExportWorkspace(
            sources: [file], destination: destination,
            excludeOfficeFiles: false, checkCancellation: {},
            progress: { _ in try? Data("changed".utf8).write(to: file) })
        defer { try? workspace.cleanup() }
        XCTAssertThrowsError(try workspace.prepare())
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let cancelled = try PrivacyExportWorkspace(
            sources: [file], destination: destination,
            excludeOfficeFiles: false,
            checkCancellation: { throw PrivacyExportError("cancelled") })
        defer { try? cancelled.cleanup() }
        XCTAssertThrowsError(try cancelled.prepare())
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testDestinationRaceDoesNotReplaceConcurrentFileOrLeaveReport() throws {
        let fixture = try fixture()
        let file = fixture.source.appendingPathComponent("data.txt")
        try Data("source".utf8).write(to: file)
        let destination = fixture.output.appendingPathComponent("shared.zip")
        let workspace = try PrivacyExportWorkspace(
            sources: [file], destination: destination,
            excludeOfficeFiles: false, checkCancellation: {})
        defer { try? workspace.cleanup() }
        _ = try workspace.prepare()
        let temporary = workspace.directory.appendingPathComponent("Shared.zip")
        try Data("temporary archive".utf8).write(to: temporary)
        try Data("concurrent data".utf8).write(to: destination)
        XCTAssertThrowsError(
            try workspace.publish(
                archive: temporary, report: Data("private".utf8),
                clearAttributes: { _, _ in }))
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "concurrent data")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + ".local-report.txt"))
    }

    func testFailedFinalAttributeVerificationRollsBackOnlyTheNewOutputs() throws {
        let fixture = try fixture()
        let file = fixture.source.appendingPathComponent("payload.txt")
        try Data("source payload".utf8).write(to: file)
        let destination = fixture.output.appendingPathComponent("shared.zip")
        let workspace = try PrivacyExportWorkspace(
            sources: [file], destination: destination,
            excludeOfficeFiles: false, checkCancellation: {})
        defer { try? workspace.cleanup() }
        _ = try workspace.prepare()
        let temporary = workspace.directory.appendingPathComponent("Shared.zip")
        try Data("archive payload".utf8).write(to: temporary)
        XCTAssertThrowsError(
            try workspace.publish(
                archive: temporary, report: Data("private report".utf8),
                clearAttributes: { _, url in
                    if url == workspace.destination { throw PrivacyExportError("metadata") }
                }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + ".local-report.txt"))
        XCTAssertEqual(try Data(contentsOf: file), Data("source payload".utf8))
    }

    func testOverlappingInputsAndDestinationInsideInputAreRejected() throws {
        let fixture = try fixture()
        let file = fixture.source.appendingPathComponent("data.txt")
        try Data().write(to: file)
        XCTAssertThrowsError(
            try PrivacyExportWorkspace(
                sources: [fixture.source, file],
                destination: fixture.output.appendingPathComponent("shared.zip"),
                excludeOfficeFiles: false, checkCancellation: {}))
        XCTAssertThrowsError(
            try PrivacyExportWorkspace(
                sources: [fixture.source],
                destination: fixture.source.appendingPathComponent("shared.zip"),
                excludeOfficeFiles: false, checkCancellation: {}))
    }

    func testCompleteSharingExportThroughAllMultiFileWritersAndEncryption() throws {
        let fixture = try fixture()
        try Data("Email test@example.com".utf8).write(to: fixture.source.appendingPathComponent("測試.txt"))
        try Data("Finder metadata".utf8).write(to: fixture.source.appendingPathComponent(".DS_Store"))
        for (index, formatID) in [0, 1, 2, 0, 1].enumerated() {
            let settings = SZCompressionSettings()
            settings.format = SZArchiveFormat(rawValue: formatID)!
            settings.methodName = formatID == 1 ? "Deflate" : formatID == 2 ? "GNU" : "LZMA2"
            if formatID == 1 { settings.method = .deflate }
            if index >= 3 {
                settings.password = "privacy-test-password"
                settings.encryption = .AES256
                settings.encryptFileNames = formatID == 0
            }
            let destination = fixture.output.appendingPathComponent(
                "shared-\(index)." + ["7z", "zip", "tar"][formatID])
            let result = try ArchiveCreationService.create(
                from: [fixture.source],
                result: CompressDialogResult(
                    settings: settings, archiveURL: destination,
                    prepareForSharing: true),
                session: SZOperationSession(),
                // OS authorization is a separate signed/manual check;
                // this test verifies container and publication behavior.
                outerMetadataCleaner: { _, _, _ in })
            let completion = try XCTUnwrap(result.privacyExportCompletion)
            XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
            XCTAssertEqual(
                (try FileManager.default.attributesOfItem(atPath: completion.reportURL.path)[.posixPermissions]
                    as? NSNumber)?.intValue, 0o600)
            let report = try String(contentsOf: completion.reportURL, encoding: .utf8)
            XCTAssertTrue(report.contains("test@example.com"))
            let archive = SZArchive()
            try archive.open(atPath: destination.path, password: settings.password, session: nil)
            defer { archive.close() }
            XCTAssertEqual(Set(archive.entries().map(\.path)), ["Item-001", "Item-001/測試.txt"])
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: fixture.source.appendingPathComponent(".DS_Store").path))
            XCTAssertEqual(settings.storeModificationTime, .notDefined, "The caller's settings must not be overwritten")
        }
    }

    func testOrdinaryCompressionKeepsOriginalNamesAndDoesNotCreateReport() throws {
        let fixture = try fixture()
        let file = fixture.source.appendingPathComponent("original.txt")
        try Data("payload".utf8).write(to: file)
        let destination = fixture.output.appendingPathComponent("ordinary.7z")
        let result = try ArchiveCreationService.create(
            from: [file],
            result: CompressDialogResult(settings: SZCompressionSettings(), archiveURL: destination),
            session: SZOperationSession())
        XCTAssertNil(result.privacyExportCompletion)
        let archive = SZArchive()
        try archive.open(atPath: destination.path, session: nil)
        defer { archive.close() }
        XCTAssertEqual(archive.entries().map(\.path), ["original.txt"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + ".local-report.txt"))
    }

    func testCancellationAfterTemporaryArchiveCommitDoesNotPublishFinalArchive() throws {
        let fixture = try fixture()
        let file = fixture.source.appendingPathComponent("payload.txt")
        try Data("payload".utf8).write(to: file)
        let destination = fixture.output.appendingPathComponent("cancelled.7z")
        XCTAssertThrowsError(
            try ArchiveCreationService.create(
                from: [file],
                result: CompressDialogResult(
                    settings: SZCompressionSettings(),
                    archiveURL: destination,
                    prepareForSharing: true),
                session: CancelDuringVerificationSession(),
                outerMetadataCleaner: { _, _, _ in }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + ".local-report.txt"))
        XCTAssertEqual(try Data(contentsOf: file), Data("payload".utf8))
    }
}
