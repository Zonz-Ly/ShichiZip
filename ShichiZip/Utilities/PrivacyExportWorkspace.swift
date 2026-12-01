import CryptoKit
import Darwin
import Foundation

struct PrivacyExportError: LocalizedError {
    let key: String
    let detail: String

    init(_ key: String, _ detail: String = "") {
        self.key = "app.privacy." + key
        self.detail = detail
    }

    var errorDescription: String? {
        let message = SZL10n.string(key)
        return detail.isEmpty ? message : message + "\n" + detail
    }
}

/// Owns fresh working files only. Original paths are read through no-follow
/// descriptors; no cleanup operation is performed on an original inode.
final class PrivacyExportWorkspace {
    enum Kind: Equatable {
        case file
        case directory
        case symbolicLink
    }

    struct Entry {
        let path: String
        let kind: Kind
        let mode: mode_t
        let digest: String?
        let size: Int64
        let source: String
        var target: String?
    }

    private struct PendingLink {
        let source: String
        let path: String
        let target: String
    }

    let destination: URL
    let timestamp: Date
    let directory: URL
    let contentDirectory: URL
    private(set) var parentDescriptor: Int32
    private let parentIdentity: stat
    private var jobIdentity: (device: dev_t, inode: ino_t)?
    private let jobName: String
    private let checkCancellation: () throws -> Void
    private let progress: (String) -> Void
    private let excludeOfficeFiles: Bool
    private var links: [String: PendingLink] = [:]
    private var rootMappings: [(source: String, name: String)] = []
    private var findings: [String] = []
    private var findingCount = 0
    private var scannedFiles = 0
    private var skippedFiles = 0
    private var exclusions: [String] = []
    private var exclusionCount = 0
    private(set) var entries: [String: Entry] = [:]
    private(set) var sourceURLs: [URL] = []
    private let accountPattern: NSRegularExpression?
    private static let scanLimit = 8 * 1024 * 1024
    private static let reportLimit = 10_000
    private static let textExtensions: Set<String> = [
        "txt", "md", "json", "xml", "plist", "yaml", "yml", "csv", "tsv", "log",
        "html", "css", "js", "ts", "py", "sh", "command", "c", "h", "cpp", "m",
        "mm", "swift", "s", "asm", "sb", "ini", "cfg",
    ]
    private static let cluePatterns: [(String, NSRegularExpression)] = [
        ("user path", try! NSRegularExpression(pattern: #"/Users/[^/\s\"']+|[A-Za-z]:\\Users\\[^\\\s\"']+"#)),
        (
            "email candidate",
            try! NSRegularExpression(
                pattern:
                    #"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]{1,256}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63}(?![A-Za-z0-9.-])"#
            )
        ),
    ]

    init(
        sources: [URL], destination: URL, excludeOfficeFiles: Bool,
        timestamp: Date = Date(), checkCancellation: @escaping () throws -> Void,
        progress: @escaping (String) -> Void = { _ in }
    ) throws {
        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        self.destination = parent.appendingPathComponent(destination.lastPathComponent)
        self.timestamp = Date(timeIntervalSince1970: floor(timestamp.timeIntervalSince1970 / 2) * 2)
        self.excludeOfficeFiles = excludeOfficeFiles
        self.checkCancellation = checkCancellation
        self.progress = progress
        let account = NSUserName()
        accountPattern =
            account.isEmpty
            ? nil
            : try NSRegularExpression(
                pattern: "(?i)(?<![\\p{L}\\p{N}_])" + NSRegularExpression.escapedPattern(for: account)
                    + "(?![\\p{L}\\p{N}_])"
            )
        parentDescriptor = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentDescriptor >= 0 else { throw PrivacyExportError("destination", parent.path) }
        var identity = stat()
        guard fstat(parentDescriptor, &identity) == 0 else {
            close(parentDescriptor)
            parentDescriptor = -1
            throw PrivacyExportError("destination", parent.path)
        }
        parentIdentity = identity
        jobName = ".ShichiZip-privacy-" + UUID().uuidString
        directory = parent.appendingPathComponent(jobName, isDirectory: true)
        contentDirectory = directory.appendingPathComponent("content", isDirectory: true)
        var created = false
        do {
            guard !sources.isEmpty, !destination.lastPathComponent.isEmpty else {
                throw PrivacyExportError("input")
            }
            for source in sources {
                let url = source.deletingLastPathComponent().resolvingSymlinksInPath()
                    .appendingPathComponent(source.lastPathComponent).standardizedFileURL
                guard url.path != "/", !Self.isWithin(parent.path, root: url.path),
                    !sourceURLs.contains(where: {
                        Self.isWithin(url.path, root: $0.path) || Self.isWithin($0.path, root: url.path)
                    })
                else { throw PrivacyExportError("input", url.path) }
                sourceURLs.append(url)
            }
            var existing = stat()
            guard fstatat(parentDescriptor, destination.lastPathComponent, &existing, AT_SYMLINK_NOFOLLOW) != 0,
                errno == ENOENT
            else { throw PrivacyExportError("exists", self.destination.path) }
            guard mkdirat(parentDescriptor, jobName, 0o700) == 0 else {
                throw PrivacyExportError("destination", directory.path)
            }
            created = true
            let jobFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard jobFD >= 0 else { throw PrivacyExportError("destination") }
            defer { close(jobFD) }
            var jobStat = stat()
            guard fstat(jobFD, &jobStat) == 0 else { throw PrivacyExportError("destination") }
            jobIdentity = (jobStat.st_dev, jobStat.st_ino)
            try normalize(jobFD, mode: 0o700)
            try FileManager.default.createDirectory(
                at: contentDirectory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            try verifyDestination()
        } catch {
            var current = stat()
            if created, let jobIdentity, lstat(directory.path, &current) == 0,
                current.st_dev == jobIdentity.device, current.st_ino == jobIdentity.inode
            {
                try? FileManager.default.removeItem(at: directory)
            }
            close(parentDescriptor)
            parentDescriptor = -1
            throw error
        }
    }

    deinit { if parentDescriptor >= 0 { close(parentDescriptor) } }

    static func isWithin(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }

    func prepare() throws -> [URL] {
        var roots: [URL] = []
        for (index, source) in sourceURLs.enumerated() {
            try checkCancellation()
            let suffix = source.pathExtension.isEmpty ? "" : "." + source.pathExtension
            let name = String(format: "Item-%03d", index + 1) + suffix
            rootMappings.append((source.path, name))
            let parent = open(source.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard parent >= 0 else { throw PrivacyExportError("input", source.path) }
            defer { close(parent) }
            try copy(parent: parent, name: source.lastPathComponent, source: source.path, relative: name)
            roots.append(contentDirectory.appendingPathComponent(name))
        }
        try finalizeLinks()
        // Descendant creation changes directory times, so normalize directories last.
        for entry in entries.values.sorted(by: { $0.path.count > $1.path.count }) where entry.kind == .directory {
            let fd = open(
                contentDirectory.appendingPathComponent(entry.path).path,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw PrivacyExportError("copy", entry.path) }
            defer { close(fd) }
            try normalize(fd, mode: entry.mode)
        }
        roots = roots.filter { entries[$0.lastPathComponent] != nil }
        guard !roots.isEmpty else { throw PrivacyExportError("empty") }
        return roots
    }

    private func copy(parent: Int32, name: String, source: String, relative: String) throws {
        try checkCancellation()
        var original = stat()
        guard fstatat(parent, name, &original, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw PrivacyExportError("input", source)
        }
        let type = original.st_mode & S_IFMT
        if excluded(name, directory: type == S_IFDIR) {
            exclude(source, reason: "auxiliary file")
            return
        }
        scan(source, location: source, kind: "path")
        if type == S_IFLNK {
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let length = readlinkat(parent, name, &buffer, Int(PATH_MAX))
            guard length >= 0, length < PATH_MAX,
                let target = String(bytes: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, encoding: .utf8)
            else { throw PrivacyExportError("changed", source) }
            try unchanged(parent: parent, name: name, before: original, fd: nil)
            links[source] = PendingLink(source: source, path: relative, target: target)
            return
        }
        guard type == S_IFREG || type == S_IFDIR else { throw PrivacyExportError("special", source) }
        let fd = openat(
            parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (type == S_IFDIR ? O_DIRECTORY : 0))
        guard fd >= 0 else { throw PrivacyExportError("input", source) }
        defer { close(fd) }
        try unchanged(parent: parent, name: name, before: original, fd: fd)
        if type == S_IFREG, try isFinderAlias(fd) {
            exclude(source, reason: "Finder alias")
            return
        }
        progress(relative)
        let target = contentDirectory.appendingPathComponent(relative)
        let mode: mode_t = type == S_IFDIR || original.st_mode & 0o111 != 0 ? 0o755 : 0o644
        if type == S_IFDIR {
            try FileManager.default.createDirectory(
                at: target, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            entries[relative] = Entry(
                path: relative, kind: .directory, mode: mode, digest: nil,
                size: 0, source: source)
            let names = try directoryNames(fd)
            for child in names {
                try copy(parent: fd, name: child, source: source + "/" + child, relative: relative + "/" + child)
            }
            guard try directoryNames(fd) == names else { throw PrivacyExportError("changed", source) }
        } else {
            let out = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard out >= 0 else { throw PrivacyExportError("copy", relative) }
            defer { close(out) }
            var hash = SHA256()
            var bytes: Int64 = 0
            var text = Data()
            let shouldScan =
                Self.textExtensions.contains((name as NSString).pathExtension.lowercased())
                && original.st_size <= Self.scanLimit
            var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
            while true {
                try checkCancellation()
                let count = read(fd, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { throw PrivacyExportError("copy", source) }
                if count == 0 { break }
                let data = Data(buffer.prefix(count))
                hash.update(data: data)
                if shouldScan, text.count <= Self.scanLimit { text.append(data) }
                try Self.write(data, to: out)
                bytes += Int64(count)
            }
            guard bytes == original.st_size else { throw PrivacyExportError("changed", source) }
            try normalize(out, mode: mode)
            entries[relative] = Entry(
                path: relative, kind: .file, mode: mode,
                digest: hash.finalize().map { String(format: "%02x", $0) }.joined(),
                size: bytes, source: source)
            if shouldScan, text.count <= Self.scanLimit, let value = String(data: text, encoding: .utf8) {
                scannedFiles += 1
                scan(value, location: source, kind: "text")
            } else {
                skippedFiles += 1
            }
        }
        try unchanged(parent: parent, name: name, before: original, fd: fd)
    }

    private func unchanged(parent: Int32, name: String, before: stat, fd: Int32?) throws {
        var now = stat()
        guard fstatat(parent, name, &now, AT_SYMLINK_NOFOLLOW) == 0, Self.same(before, now) else {
            throw PrivacyExportError("changed", name)
        }
        if let fd {
            guard fstat(fd, &now) == 0, Self.same(before, now) else { throw PrivacyExportError("changed", name) }
        }
    }

    private static func same(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode && a.st_size == b.st_size
            && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
            && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }

    private func directoryNames(_ fd: Int32) throws -> [String] {
        let independent = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard independent >= 0 else { throw PrivacyExportError("input") }
        guard let stream = fdopendir(independent) else {
            close(independent)
            throw PrivacyExportError("input")
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let item = readdir(stream) else {
                guard errno == 0 else { throw PrivacyExportError("input") }
                break
            }
            let name = withUnsafePointer(to: &item.pointee.d_name) {
                String(validatingCString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            guard let name else { throw PrivacyExportError("input") }
            if name != ".", name != ".." { names.append(name) }
        }
        return names.sorted()
    }

    private func excluded(_ name: String, directory: Bool) -> Bool {
        if [".DS_Store", "Icon\r", ".VolumeIcon.icns", ".apdisk"].contains(name) { return !directory }
        if name.hasPrefix("._"), !directory { return true }
        if [
            "__MACOSX", ".AppleDouble", ".Spotlight-V100", ".Trashes", ".Trash", ".fseventsd",
            ".TemporaryItems", ".DocumentRevisions-V100",
        ].contains(name) {
            return true
        }
        return excludeOfficeFiles && !directory && (name.hasPrefix("~$") || name.hasPrefix(".~"))
    }

    private func isFinderAlias(_ fd: Int32) throws -> Bool {
        var info = [UInt8](repeating: 0, count: 32)
        let count = fgetxattr(fd, "com.apple.FinderInfo", &info, info.count, 0, 0)
        if count < 0, errno == ENOATTR || errno == ENOTSUP { return false }
        guard count == 32 else { throw PrivacyExportError("input") }
        return info[8] & 0x80 != 0
    }

    private func normalize(_ fd: Int32, mode: mode_t) throws {
        guard let acl = acl_init(0) else { throw PrivacyExportError("metadata") }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_set_fd(fd, acl) == 0, fchmod(fd, mode) == 0 else { throw PrivacyExportError("metadata") }
        var time = timespec(tv_sec: Int(timestamp.timeIntervalSince1970), tv_nsec: 0)
        var times = [time, time]
        guard futimens(fd, &times) == 0 else { throw PrivacyExportError("metadata") }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        guard fsetattrlist(fd, &attributes, &time, MemoryLayout<timespec>.size, 0) == 0 else {
            throw PrivacyExportError("metadata")
        }
    }

    private func finalizeLinks() throws {
        let bySource = Dictionary(uniqueKeysWithValues: entries.values.map { ($0.source, $0.path) })
        func resolve(_ source: String, visited: Set<String>) -> String? {
            guard visited.count < 64, !visited.contains(source), let link = links[source], !link.target.hasPrefix("/")
            else { return nil }
            var parts = (source as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)
            let components = link.target.split(separator: "/").map(String.init)
            for (index, part) in components.enumerated() {
                if part == "." { continue }
                if part == ".." {
                    guard !parts.isEmpty else { return nil }
                    parts.removeLast()
                    continue
                }
                parts.append(part)
                let path = "/" + parts.joined(separator: "/")
                if links[path] != nil {
                    guard let resolved = resolve(path, visited: visited.union([source])) else { return nil }
                    parts = resolved.split(separator: "/").map(String.init)
                } else if bySource[path] == nil,
                    !rootMappings.contains(where: { Self.isWithin($0.source, root: path) })
                {
                    return nil
                }
                if index + 1 < components.count,
                    let mapped = bySource["/" + parts.joined(separator: "/")], entries[mapped]?.kind != .directory
                {
                    return nil
                }
            }
            let result = "/" + parts.joined(separator: "/")
            return bySource[result] == nil ? nil : result
        }
        for link in links.values.sorted(by: { $0.path < $1.path }) {
            try checkCancellation()
            guard let targetSource = resolve(link.source, visited: []), let targetPath = bySource[targetSource],
                !(entries[targetPath]?.kind == .directory && Self.isWithin(link.source, root: targetSource))
            else {
                exclude(link.source, reason: "external, omitted or invalid link")
                continue
            }
            var from = link.path.split(separator: "/").dropLast().map(String.init)
            var to = targetPath.split(separator: "/").map(String.init)
            while let first = from.first, first == to.first {
                from.removeFirst()
                to.removeFirst()
            }
            let target = (Array(repeating: "..", count: from.count) + to).joined(separator: "/")
            let relativeTarget = target.isEmpty ? "." : target
            guard symlink(relativeTarget, contentDirectory.appendingPathComponent(link.path).path) == 0 else {
                throw PrivacyExportError("copy", link.path)
            }
            guard
                fchmodat(AT_FDCWD, contentDirectory.appendingPathComponent(link.path).path, 0o755, AT_SYMLINK_NOFOLLOW)
                    == 0
            else {
                throw PrivacyExportError("metadata", link.path)
            }
            var times = [timespec(tv_sec: Int(timestamp.timeIntervalSince1970), tv_nsec: 0)]
            times.append(times[0])
            guard
                utimensat(
                    AT_FDCWD, contentDirectory.appendingPathComponent(link.path).path, &times, AT_SYMLINK_NOFOLLOW) == 0
            else {
                throw PrivacyExportError("metadata", link.path)
            }
            entries[link.path] = Entry(
                path: link.path, kind: .symbolicLink, mode: 0o755, digest: nil,
                size: Int64(relativeTarget.utf8.count), source: link.source, target: relativeTarget)
        }
    }

    private func scan(_ text: String, location: String, kind: String) {
        var patterns = Self.cluePatterns
        if let accountPattern { patterns.append(("account candidate", accountPattern)) }
        let range = NSRange(text.startIndex..., in: text)
        for (label, expression) in patterns {
            expression.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match else { return }
                findingCount += 1
                guard findings.count < Self.reportLimit, let range = Range(match.range, in: text) else { return }
                let value = text[range]
                let snippet = String(String.UnicodeScalarView(value.unicodeScalars.prefix(256)))
                let displayed = snippet + (value.unicodeScalars.count > 256 ? "…" : "")
                findings.append(
                    "\(label) (\(kind))\t\(String(reflecting: location))\t\(String(reflecting: displayed))")
            }
        }
    }

    private func exclude(_ source: String, reason: String) {
        exclusionCount += 1
        if exclusions.count < Self.reportLimit { exclusions.append(reason + "\t" + String(reflecting: source)) }
    }

    var summary: String {
        SZL10n.string("app.privacy.summary", entries.count, exclusionCount, findingCount)
    }

    func report(archiveDigest: String) -> Data {
        var lines: [String] = [
            "ShichiZip — Privacy export local review report", "",
            "Archive: \(String(reflecting: destination.lastPathComponent))",
            "SHA-256: \(archiveDigest)", "Export time: \(ISO8601DateFormatter().string(from: timestamp))",
            "Included: \(entries.count); excluded: \(exclusionCount); candidate clues: \(findingCount)",
            "Scanned UTF-8 files: \(scannedFiles); unscanned files: \(skippedFiles)", "",
            "LOCAL ONLY. Do not share this report without reviewing its paths and matches.",
            "File contents were not rewritten. Candidates can be false positives.",
            "Only common UTF-8 text files up to 8 MiB and original paths were scanned.",
            "Existing archives, EXIF, PDF/Office authors and other embedded metadata were not inspected.",
            "Nested names and document contents may still identify a person.",
            "At most \(Self.reportLimit) findings and exclusions are displayed; counts include additional matches.", "",
            "Candidate values are truncated to 256 Unicode scalars.", "",
            "Top-level name mapping:",
        ]
        lines += rootMappings.map { String(reflecting: $0.source) + " -> " + $0.name }
        lines += ["", "Candidate clues:"]
        lines += findings
        lines += ["", "Excluded items:"]
        lines += exclusions
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    func verifyDestination() throws {
        var current = stat()
        let parent = destination.deletingLastPathComponent()
        guard lstat(parent.path, &current) == 0, current.st_dev == parentIdentity.st_dev,
            current.st_ino == parentIdentity.st_ino, current.st_mode & S_IFMT == S_IFDIR
        else {
            throw PrivacyExportError("destination", parent.path)
        }
        if let jobIdentity {
            guard lstat(directory.path, &current) == 0, current.st_dev == jobIdentity.device,
                current.st_ino == jobIdentity.inode, current.st_mode & S_IFMT == S_IFDIR
            else {
                throw PrivacyExportError("destination", directory.path)
            }
        }
    }

    /// Publishes two complete files without replacing any existing path. Both
    /// exclusive renames use the pinned destination directory descriptor.
    func publish(
        archive: URL, report: Data,
        expectedArchiveDigest: String? = nil,
        clearAttributes: (Int32, URL) throws -> Void = { fd, _ in try PrivacyExportWorkspace.clearAttributes(fd) }
    ) throws -> URL {
        try checkCancellation()
        try verifyDestination()
        let reportFile = directory.appendingPathComponent("report.txt")
        let fd = open(reportFile.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PrivacyExportError("report") }
        defer { close(fd) }
        try Self.write(report, to: fd)
        try normalize(fd, mode: 0o600)
        guard fsync(fd) == 0 else { throw PrivacyExportError("report") }
        try clearAttributes(fd, reportFile)
        let archiveFD = open(archive.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard archiveFD >= 0 else { throw PrivacyExportError("verification") }
        defer { close(archiveFD) }
        try normalize(archiveFD, mode: 0o644)
        try clearAttributes(archiveFD, archive)
        if let expectedArchiveDigest {
            let handle = FileHandle(fileDescriptor: archiveFD, closeOnDealloc: false)
            guard try Self.digest(handle, checkCancellation: checkCancellation) == expectedArchiveDigest else {
                throw PrivacyExportError("verification")
            }
        }
        guard fsync(archiveFD) == 0 else { throw PrivacyExportError("destination") }
        try verifyDestination()
        guard Self.pathMatches(fd, reportFile), Self.pathMatches(archiveFD, archive) else {
            throw PrivacyExportError("verification")
        }
        var reportName = destination.lastPathComponent + ".local-report.txt"
        var counter = 1
        while renameatx_np(AT_FDCWD, reportFile.path, parentDescriptor, reportName, UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST else { throw PrivacyExportError("report") }
            reportName = destination.lastPathComponent + ".local-report-\(counter).txt"
            counter += 1
            try checkCancellation()
        }
        // Roll back only the inode that we just published if archive publication fails.
        let sourceMatches = Self.pathMatches(archiveFD, archive)
        if !sourceMatches
            || renameatx_np(
                AT_FDCWD, archive.path, parentDescriptor, destination.lastPathComponent, UInt32(RENAME_EXCL))
                != 0
        {
            let publicationError = errno
            var published = stat()
            var owned = stat()
            if fstat(fd, &owned) == 0,
                fstatat(parentDescriptor, reportName, &published, AT_SYMLINK_NOFOLLOW) == 0,
                owned.st_dev == published.st_dev, owned.st_ino == published.st_ino
            {
                unlinkat(parentDescriptor, reportName, 0)
            }
            throw PrivacyExportError(
                sourceMatches ? (publicationError == EEXIST ? "exists" : "destination") : "verification",
                destination.path)
        }
        let reportURL = destination.deletingLastPathComponent().appendingPathComponent(reportName)
        do {
            try verifyDestination()
            // A destination filesystem can attach attributes during publication.
            // Verify the final inodes as well as the private temporary files.
            try clearAttributes(archiveFD, destination)
            try clearAttributes(fd, reportURL)
            guard Self.pathMatches(archiveFD, destination), Self.pathMatches(fd, reportURL) else {
                throw PrivacyExportError("verification")
            }
            try verifyDestination()
        } catch {
            let archiveRemoved = removePublishedFile(destination.lastPathComponent, descriptor: archiveFD)
            let reportRemoved = removePublishedFile(reportName, descriptor: fd)
            guard archiveRemoved && reportRemoved else {
                throw PrivacyExportError(
                    "cleanup", destination.path + "\n" + reportURL.path + "\n" + error.localizedDescription)
            }
            throw error
        }
        return reportURL
    }

    func cleanup() throws {
        try verifyDestination()
        try FileManager.default.removeItem(at: directory)
    }

    private static func pathMatches(_ fd: Int32, _ url: URL) -> Bool {
        var opened = stat()
        var named = stat()
        return fstat(fd, &opened) == 0 && lstat(url.path, &named) == 0
            && opened.st_mode & S_IFMT == S_IFREG && same(opened, named)
    }

    private func removePublishedFile(_ name: String, descriptor: Int32) -> Bool {
        var owned = stat()
        var named = stat()
        guard fstat(descriptor, &owned) == 0 else { return false }
        if fstatat(parentDescriptor, name, &named, AT_SYMLINK_NOFOLLOW) != 0 { return errno == ENOENT }
        guard owned.st_dev == named.st_dev, owned.st_ino == named.st_ino else { return false }
        return unlinkat(parentDescriptor, name, 0) == 0
    }

    static func clearAttributes(_ fd: Int32) throws {
        let count = flistxattr(fd, nil, 0, 0)
        guard count >= 0 else {
            if errno == ENOTSUP { return }
            throw PrivacyExportError("metadata")
        }
        if count == 0 { return }
        var names = [CChar](repeating: 0, count: count)
        let read = flistxattr(fd, &names, names.count, 0)
        guard read == count else { throw PrivacyExportError("metadata") }
        let attributes = names.split(separator: 0).map {
            String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        for name in attributes {
            guard fremovexattr(fd, name, 0) == 0 else { throw PrivacyExportError("metadata", name) }
        }
        guard flistxattr(fd, nil, 0, 0) == 0 else {
            throw PrivacyExportError("metadata", attributes.joined(separator: ", "))
        }
    }

    static func digest(_ url: URL, checkCancellation: () throws -> Void = {}) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try digest(handle, checkCancellation: checkCancellation)
    }

    private static func digest(_ handle: FileHandle, checkCancellation: () throws -> Void) throws -> String {
        var hash = SHA256()
        while true {
            try checkCancellation()
            guard let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func write(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw PrivacyExportError("copy") }
                offset += count
            }
        }
    }
}
