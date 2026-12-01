# Privacy export for sharing

Status: implemented locally for review; full Xcode, signed authorization and GUI
acceptance remain pending. See [validation](privacy-export-validation.md) for the
exact local evidence and unverified areas.
Prepared on 2026-12-01 against upstream commit
[`125cbbf2f8254d1870e20a416052cbcfe5e99aba`](https://github.com/idawnlight/ShichiZip/commit/125cbbf2f8254d1870e20a416052cbcfe5e99aba).

## Problem and intended behavior

A user sharing a folder may want to omit Finder metadata, account identifiers,
original timestamps, and permissions while preserving the selected file contents.
ShichiZip already excludes common macOS resource files and exposes archive time
options, but those controls do not establish a verified privacy export contract.

The requested user experience is one opt-in **Prepare for sharing** switch in the
existing compression dialog. Once enabled, the app automatically applies the
complete policy below, including the personal-clue scan, a separate local report
and neutral top-level names. The user still chooses the destination and archive
format in the existing dialog and presses its normal compression button.

There is one complete feature proposal and intended implementation PR, not three
feature releases. Internal planning, copying, scanning, writing and verification
are automatic implementation steps, not additional user actions. The earlier
ZIP-first rollout and deferred scanning/naming are superseded by this scope.

Reuse the existing filters and 7-Zip writers, perform cleanup on fresh working
copies, and validate the selected format before publishing the result. Ordinary
compression retains its existing behavior and preferences.

This feature reduces archive metadata exposure. It does not promise anonymous
file contents or a completely anonymous export.

## Reference utility and evidence limits

The reference is `PrivacyArchive_20261111_16_40.command`, a shell launcher with an
embedded universal Mach-O helper. The launcher decodes and decompresses the
helper, verifies its SHA-256, runs it, and removes its temporary runtime directory.

- Script SHA-256: `892ee8a9f12ec4540ddb75c88ea90601fcc2871cb36b098c743c3fc260e94d02`.
- Helper SHA-256: `ab8fb2bc4b828274772a4d6580767dd404285106b48ab859d3e92615d87d2870`;
  matches the value declared by the launcher.
- Inspection performed: shell text and embedded string sections, without executing
  the script or helper. Strings describe intended behavior; they do not prove it.
- No maintainable helper source or separate source license was identified in the
  supplied file. Before reusing its implementation, obtain its source and confirm
  authorship and licensing. A fresh implementation can instead follow the agreed
  behavior below, under the repository's existing contribution and license rules.

Do not add the base64 payload or an opaque privileged helper to the app. The eight
options below are a requirements reference, rather than code ready to import.

| Reference option | Existing ShichiZip support at the baseline | Proposed treatment |
| --- | --- | --- |
| 1. Remove auxiliary files and resource forks | `excludeMacResourceFiles` applies recursive name filters. This alone does not prove every metadata representation is absent. | Reuse the filter; review `.AppleDouble` and `.Trash` differences; omit resource forks from fresh copies and verify output. |
| 2. Clear xattrs and Finder metadata | No equivalent privacy-export contract found in the reviewed creation flow. | Do not copy source xattrs into staging; verify archive entries separately from the outer file's OS attributes. |
| 3. Normalize permissions, ownership, ACL | Link, alternate-stream and NT security settings exist; they are not a portable POSIX ownership policy. | Fresh staging, canonical permission bits and format-specific field validation; omit original account identifiers. |
| 4. Normalize archive timestamps | Per-format `tm`, `tc`, `ta`, `tp` settings and archive-mtime controls already exist. | Set one export timestamp on staged items and configure the selected writer; inspect mandatory timestamps as well as optional fields. |
| 5. Clear container comments and unnecessary extra fields | Writers are available; no reviewed privacy validator establishes this guarantee. | Require empty comments where supported and a documented format-specific extra-field allowlist, retaining necessary format fields. |
| 6. Scan personal clues and write a local report | No equivalent reviewed workflow. | Included when the switch is on: bounded UTF-8/path scan, no content rewriting, automatic private report outside inputs and archive. |
| 7. Use neutral top-level names | Existing path modes do not implement neutral item names. | Included when the switch is on: `Item-001` names with extensions retained, collision-free mapping and link-target handling. |
| 8. Exclude external symlinks and Finder aliases | Symbolic-link storage controls exist; extraction has separate link tests. | Included when the switch is on: classify without following links, omit Finder aliases and unsafe links, preserve validated internal relative links. |

The utility also offers compressed/uncompressed read-only DMG output. DMG is an
output format, not a privacy-cleaning step or a reason to split this feature into
release stages. Adding a new DMG creation backend to ShichiZip has not been
requested explicitly; leave that format question open while keeping the privacy
switch integrated with the existing format selector. Do not automatically change
the selected format to ZIP or DMG.

## Existing integration points

The following paths were inspected in the baseline checkout:

| Area | Source and implication |
| --- | --- |
| Dialog state and validation | [`CompressDialogModel.swift`](../../ShichiZip/Dialogs/CompressDialogModel.swift) builds `SZCompressionSettings`; `CompressDialogResult` in [`CompressDialogController.swift`](../../ShichiZip/Dialogs/CompressDialogController.swift) currently contains settings and destination only. Extend the result with an explicit export policy. |
| UI and capabilities | [`CompressDialogContentController.swift`](../../ShichiZip/Dialogs/CompressDialogContentController.swift) owns the existing filter controls. [`CompressDialogAdvancedOptions.swift`](../../ShichiZip/Dialogs/CompressDialogAdvancedOptions.swift) already handles format-dependent metadata controls. |
| Bridge settings | [`SZArchive.h`](../../ShichiZip/Bridge/SZArchive.h) declares tri-state metadata settings. Reuse these rather than adding parallel switches with conflicting meanings. |
| Creation and filtering | [`SZArchive+Mutation.mm`](../../ShichiZip/Bridge/SZArchive+Mutation.mm), especially `SZAddMacResourceFileExcludes` and the `UpdateArchive` call, applies filters and writer properties. Custom parameters are appended after built-in properties, so a preset alone can be overridden. |
| All creation entry points | [`AppDelegate.swift`](../../ShichiZip/App/AppDelegate.swift), [`AppQuickActionHandler.swift`](../../ShichiZip/App/AppQuickActionHandler.swift), and [`FileManagerWindowCommandSupport.swift`](../../ShichiZip/FileManager/Window/FileManagerWindowCommandSupport.swift) each call `SZArchive.create`. Route all three through one shared orchestration service. |
| Progress, cancellation and warnings | [`ArchiveOperationRunner.swift`](../../ShichiZip/Utilities/ArchiveOperationRunner.swift), [`SZOperationSession.h`](../../ShichiZip/Bridge/SZOperationSession.h), and [`OperationProgressModel.swift`](../../ShichiZip/Operations/OperationProgressModel.swift) provide the existing operation lifecycle. Integrate staging, verification and final publication into that lifecycle. |
| Download-origin handling | [`SZArchive.mm`](../../ShichiZip/Bridge/SZArchive.mm), the two `apply-macos-quarantine-during-extract` vendor patches, and [`QuarantineRegressionTests.swift`](../../ShichiZipTests/QuarantineRegressionTests.swift) implement extraction quarantine inheritance. Export cleanup must not alter that separate behavior. |
| Related discussion | [Issue #25](https://github.com/idawnlight/ShichiZip/issues/25) is already closed as completed for auxiliary-file exclusion. [PR #66](https://github.com/idawnlight/ShichiZip/pull/66) describes the independent office lock-file filter. Do not present either capability as newly introduced here. |

The pinned mainline vendor source also exposes metadata in
`CPP/7zip/UI/Common/UpdateCallback.cpp` and consumes ZIP timestamps, attributes and
comments in `CPP/7zip/Archive/Zip/ZipHandlerOut.cpp`. These are investigation points,
not a reason to patch vendor code before measuring the existing writer. Any
necessary writer fix must cover both mainline and Zstandard variants.

## Complete switch behavior

The following describes one feature, not optional implementation phases:

- Off by default, enabled for each export in the compression dialog; initially
  no global default or automatic migration of saved compression preferences.
- Apply the complete policy to local filesystem inputs using the format selected
  in the existing dialog. Assess each existing writer and option combination;
  ZIP, 7z and TAR need their own metadata checks. Do not impose a ZIP-only product
  restriction or claim every writer is already verified. Unsupported combinations
  need a specific explanation in the same dialog, not silent omission of steps.
  Existing archives selected as inputs remain opaque files; their internals are
  not cleaned.
- Produce a new archive rather than partially cleaning records in an existing
  archive. Reject source deletion and absolute stored paths. Check custom writer
  parameters for policy conflicts; assess encryption, splitting and other existing
  options against each writer instead of rejecting them all by default. Keep the
  user's ordinary dialog drafts so switching the mode off restores their choices.
  Validate below the UI as well.
- Reuse existing macOS auxiliary-file exclusions; keep the office lock-file
  option independent. Add any missing exclusion patterns with narrow file versus
  directory tests, rather than silently dropping all hidden files.
- Normalize ordinary file modes to `0644`, executable regular files and directories
  to `0755`; clear special permission bits. Preserve file type bits, especially
  for symlinks, and validate the format's stored attributes. Do not serialize original
  UID/GID, user/group names, ACLs or resource forks.
- Set all staged items' relevant writable times to one captured export instant.
  For ZIP, use DOS precision with creation/access-time extras disabled; other
  formats need equivalent writer-specific rules. Handle range limits and
  timezone conversion explicitly. The
  export time remains visible; the original file times should not be serialized.
- Preserve validated internal relative symlinks as links. Never dereference them
  while copying or cleaning. Exclude absolute, escaping, broken or cyclic links,
  links to omitted items, and Finder aliases, with a visible exclusion summary.
- Require empty archive and per-entry comments. Allow only necessary extra fields
  justified by fixtures, such as ZIP64 and a required Unicode name representation.
  Do not strip all extra fields indiscriminately.
- Scan original input paths and common UTF-8 text files, up to 8 MiB per file,
  for local account-name candidates, user-directory paths and email candidates.
  Do not change file contents. Preserve the original clues in a private local
  report so neutral naming does not hide the scan's findings.
- Automatically name selected top-level items `Item-001`, `Item-002`, etc.,
  retaining extensions. Use a deterministic, collision-free source-to-export map.
  Keep the remaining hierarchy; adjust validated link targets when renaming
  changes their destination. Explain neutral naming in the switch's help text.
- Automatically save the report beside the exported archive, outside selected
  input trees and never inside the archive. Create it with private permissions,
  avoid overwriting existing reports, and show an Open Report action on completion.
  Include exclusions and scan limits even if there are no candidate matches.
  A report-write failure must be visible as incomplete workflow, not full success.
- Keep source bytes and source metadata free of deliberate cleanup writes. A
  filesystem read can still affect access-time tracking; do not claim complete
  filesystem metadata immutability.

Resource forks and Finder metadata can be meaningful application data. The dialog
must explain that this mode omits them. It is not a general guarantee to
preserve every signed app bundle or metadata-dependent document format.

### Proposed UI copy

English: **Prepare for sharing**

> Clean archive metadata, use neutral top-level names, and save a local review
> report. Document contents are not changed and may still contain personal information.

Traditional Chinese: **分享前清理**

> 清理歸檔中繼資料、使用中性頂層名稱，並另存本地檢查報告。文件內容不改寫，仍可能包含個人資訊。

Simplified Chinese: **分享前清理**

> 清理归档元数据、使用中性顶层名称，并另存本地检查报告。文件内容不改写，仍可能包含个人信息。

Use `App.strings` for new strings, retaining the existing `Upstream.strings`
generation workflow. Explain unsupported combinations next to the relevant
controls. Show progress within the existing operation UI. On completion, give a
short summary of included/excluded items, scan findings and the local report.
Do not add an eight-item wizard or require the user to run a second tool.

## Proposed implementation

The names below are proposed components, not files that already exist.

1. **Policy and plan.** Add immutable `PrivacyExportOptions` and an export policy
   on the dialog result. Build a `PrivacyExportPlan` with validated source roots,
   destination, timestamp and effective writer settings. Reject overlapping roots,
   ambiguous archive paths, a destination inside an input tree, and unsupported
   combinations before copying. Plan neutral top-level names and a separate report
   destination; scan original paths before renaming. Preserve the relative hierarchy; do not include
   account paths or random staging directory names in archive entries.
2. **Fresh staging.** Create a private job directory (`0700`) and new regular-file
   inodes. Stream data without copying xattrs, resource forks, ACLs or source
   ownership; remove inherited ACLs from owned staging items where necessary.
   Do not use hardlinks to the originals. Recognize file types without
   following links; reject devices, FIFOs and sockets. Source hardlinks can become
   independent regular-file copies. Use descriptor-relative, no-follow operations
   and file-identity checks to detect replacement during traversal/copying. Abort
   on unreadable or changing input instead of silently creating an incomplete
   export. Apply directory modes and timestamps after populating descendants.
3. **Scan and report.** Run the bounded text/path scan during preparation, without
   modifying payloads. Keep findings and the name mapping out of the archive and
   generic logs. Prepare a private report and retain precise counts of excluded,
   scanned and skipped items, plus the limits of the scan.
4. **Create through the existing writer.** A shared `ArchiveCreationService` selects
   the ordinary path or privacy path and uses `ArchiveOperationRunner` and one
   cancellable session. Pass only staged items to `SZArchive.create`, with a
   validated policy-derived settings snapshot. Do not mutate the original dialog
   settings or defaults. Validate internal link chains before serialization.
5. **Validate the temporary archive.** Treat input warnings as incomplete export,
   not verified success. Test integrity and inspect format-specific names,
   comments, times, owner fields and attributes. For ZIP, inspect both local and
   central headers, DOS times and extra fields. Check the
   allowed entry manifest and streamed content digests. Use independently parsed
   raw format fields in tests so bridge listing does not hide metadata the writer
   serialized. If writer controls are insufficient, add a narrow source-level fix
   with fixtures; do not port the helper's binary rewriting blindly.
6. **Publish only after validation.** Write the temporary output in a private job
   location on the destination filesystem. Publish atomically without overwriting
   a concurrently created destination; handle cross-volume staging explicitly.
   Validate the identity of the file being published and save the separate report
   before reporting complete success. Define archive/report partial-publication
   recovery explicitly, since two files cannot be published as one atomic rename. Clean
   up owned temporary files on error/cancellation and report any cleanup failure.
   Return an outcome compatible with existing operation-result presentation.

These are internal engineering steps in one automatic operation. Staging isolates cleanup from
originals. This adds I/O and temporary disk usage. Preflight should estimate the
space required, support cancellation throughout, and fail clearly when free space
is insufficient. Callback-based metadata substitution can be evaluated later if
large exports show that staging is too costly.

### Archive metadata versus the outer file

Archive entries and the newly created archive file on the host filesystem are two
different surfaces. Fresh staging and writer validation target what is serialized
inside the selected archive format. macOS or the destination filesystem may attach xattrs to the outer
file independently, including protected attributes.

Local runtime checks reproduced protected `com.apple.provenance` on newly created
files: ordinary `fremovexattr` can return success while the attribute remains.
The implementation therefore first attempts ordinary cleanup and verifies its
result, then requests system administrator authorization only if needed.

The new source-available `ShichiZipMetadataHelper` is a small C executable, built
and signed with the app and embedded beside its executable. It is never installed
setuid. The build records the signed helper's SHA-256 in the app. Before requesting
authorization, the app checks the helper against that compiled value. The authorized
command copies it into a root-owned private directory and verifies the copy against
the same digest before execution, so replacing the bundled path cannot substitute
another executable. Copying preserves the helper bytes; signing and embedding must
be validated in a complete app build.

The app supplies device/inode/size values from an already-open newly-created
file descriptor, keeping that inode alive throughout cleanup. The helper validates
those values, the requested owner and a single-link regular-file type. Temporary
cleanup also requires the private job directory and its fixed working filenames.
An explicit published-file mode supports verification/cleanup after the final
rename; the same ownership and exact-inode checks still apply there. The helper
then runs Apple's `/usr/bin/xattr -c /dev/fd/0` on the pinned open file descriptor.
It does not modify ownership, contents, input files or arbitrary shell commands.
The helper and the calling app both verify that no xattrs remain. The app checks
again after publication and rolls back only its own output inodes if that check
fails. Cancellation or failure prevents verified success. The normal app process
is never elevated.

Signed helper execution and the system authorization dialog still require manual
acceptance in a complete app build; they have not been exercised by the unattended
tests. Tests inject the outer cleanup operation to avoid requesting passwords.

## Current implementation limits

- The same switch includes all eight policy areas and the local report.
- The local native bridge checks passed for 7z, ZIP, TAR, gzip, bzip2 and xz,
  including encrypted 7z, AES ZIP and ZipCrypto ZIP. Archive-entry verification
  includes extraction and comparison to the staged content digests; ZIP and TAR
  also receive raw serialized-field checks.
- WIM is rejected with an explanation because image/security metadata is not
  covered by the current verifier. Split volumes, SFX and arbitrary writer
  parameters also produce explicit validation errors rather than weakened cleanup.
- ZIP retains its selected method/encryption. TAR uses the GNU writer to avoid
  unreviewed PAX metadata. Source deletion, stored absolute paths and update mode
  are overridden by the sharing preset; the ordinary UI draft restores when the
  switch is disabled. Sharing exports do not overwrite ordinary saved preferences.
- Single-stream formats require one regular file. Zstandard-variant codecs still
  need runtime checks with that variant's built core.

## Implementation and review

Implement all eight policy areas as one feature: one switch, one compression
action and one completion result with a local report. Internal development can
proceed module by module without deferring the scan or neutral naming to later PRs.

Before claiming support for a format/configuration, measure the existing writer
with metadata fixtures and establish exact serialized-field expectations. Keep
format limits and protected outer-file attributes explicit; they are engineering
questions to resolve, not justification for silently providing half the policy.
DMG creation remains a separate output-format question rather than a third stage.

Run both variants' checks, manually inspect representative exports and obtain
human review before submission, as required by [README](../../README.md#contributing).

Detailed acceptance criteria are in
[privacy-export-validation.md](privacy-export-validation.md).

The source implementation, standalone/native service checks and helper validation
tests are local only. No full Xcode app build, complete unit/UI suite, signed
authorization acceptance, maintainer approval or PR submission is claimed.
