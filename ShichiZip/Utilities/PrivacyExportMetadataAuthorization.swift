import AppKit
import CryptoKit
import Darwin
import Foundation

enum PrivacyExportMetadataAuthorization {
    /// First try ordinary permissions. The small bundled helper is authorized
    /// only if the OS retains protected attributes on these new working files.
    static func clear(_ fd: Int32, at url: URL, session: SZOperationSession) throws {
        do {
            try PrivacyExportWorkspace.clearAttributes(fd)
            return
        } catch {
            var identity = stat()
            guard fstat(fd, &identity) == 0, identity.st_mode & S_IFMT == S_IFREG,
                identity.st_uid == getuid(), identity.st_nlink == 1,
                let executable = Bundle.main.executableURL
            else { throw error }
            let helper = executable.deletingLastPathComponent().appendingPathComponent("ShichiZipMetadataHelper")
            guard FileManager.default.isExecutableFile(atPath: helper.path) else {
                throw PrivacyExportError("helperMissing")
            }
            let expectedDigest = SZPrivacyExportExpectedHelperSHA256()
            let helperFD = open(helper.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard helperFD >= 0 else { throw PrivacyExportError("helperMissing") }
            defer { close(helperFD) }
            var helperInfo = stat()
            let helperLimit = 16 * 1024 * 1024
            guard fstat(helperFD, &helperInfo) == 0, helperInfo.st_mode & S_IFMT == S_IFREG,
                helperInfo.st_size > 0, helperInfo.st_size <= helperLimit
            else {
                throw PrivacyExportError("helperMissing")
            }
            let handle = FileHandle(fileDescriptor: helperFD, closeOnDealloc: false)
            let helperData = try handle.read(upToCount: helperLimit + 1) ?? Data()
            let actualDigest = SHA256.hash(data: helperData).map { String(format: "%02x", $0) }.joined()
            guard expectedDigest.count == 64,
                expectedDigest.unicodeScalars.allSatisfy({
                    (48...57).contains($0.value) || (97...102).contains($0.value)
                }),
                helperData.count == helperInfo.st_size, actualDigest == expectedDigest
            else {
                throw PrivacyExportError("helperMissing")
            }
            let parent = url.deletingLastPathComponent()
            var directory = stat()
            let isPrivateJob =
                parent.lastPathComponent.hasPrefix(".ShichiZip-privacy-")
                && lstat(parent.path, &directory) == 0 && directory.st_uid == identity.st_uid
                && directory.st_mode & 0o777 == 0o700
                && (url.lastPathComponent == "report.txt" || url.lastPathComponent.hasPrefix("Shared."))
            let arguments = [
                isPrivateJob ? "--clear" : "--clear-published", String(identity.st_uid),
                String(UInt64(UInt32(bitPattern: identity.st_dev))),
                String(identity.st_ino), String(identity.st_size), url.path,
            ]
            .map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
            let source = "'" + helper.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            // Root copies and rechecks the exact expected bytes before execution.
            // Its private directory closes the validation-to-execution race.
            let body = """
                set -eu
                ulimit -f 32768
                privacy_runtime=$(/usr/bin/mktemp -d /private/tmp/ShichiZip.metadata.XXXXXXXX)
                trap '/bin/rm -rf -- "$privacy_runtime"' EXIT
                /usr/bin/install -m 0700 \(source) "$privacy_runtime/helper"
                /usr/bin/xattr -c "$privacy_runtime/helper"
                actual=$(/usr/bin/openssl dgst -sha256 -r "$privacy_runtime/helper")
                [ "${actual%% *}" = '\(expectedDigest)' ] || exit 65
                "$privacy_runtime/helper" \(arguments)
                """
            let command =
                "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin OPENSSL_CONF=/dev/null /bin/sh -c '"
                + body.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")
            let prompt = SZL10n.string("app.privacy.authorizationPrompt")
                .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            session.prepareForUserInteraction()
            defer { session.finishUserInteraction() }
            let authorize: () -> String? = {
                var problem: NSDictionary?
                guard
                    let script = NSAppleScript(
                        source: "do shell script \"" + escaped + "\" with prompt \""
                            + prompt + "\" with administrator privileges")
                else {
                    return SZL10n.string("app.privacy.metadata")
                }
                script.executeAndReturnError(&problem)
                return problem?[NSAppleScript.errorMessage] as? String
            }
            let failure = Thread.isMainThread ? authorize() : DispatchQueue.main.sync(execute: authorize)
            if let failure { throw PrivacyExportError("authorization", failure) }
            try PrivacyExportWorkspace.clearAttributes(fd)
        }
    }
}
