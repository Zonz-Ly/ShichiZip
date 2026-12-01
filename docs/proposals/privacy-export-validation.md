# Privacy export validation plan

Status: local implementation checks completed as recorded below; the matrix is
the full acceptance plan, not a claim that every row has passed.
Baseline: upstream `125cbbf2f8254d1870e20a416052cbcfe5e99aba`, 2026-12-01.
Scope and proposed behavior: [privacy-export.md](privacy-export.md).

## Acceptance matrix

| Area | Fixture or action | Required evidence |
| --- | --- | --- |
| Source preservation | Regular files with xattrs, Finder tags, ACL, executable/set-id bits and known timestamps; one source hardlink | Source content hashes, links, modes, ownership, ACLs and xattrs remain unchanged by cleanup; no hardlinks between source and stage. Record access-time side effects of reading separately. |
| Data preservation | Binary, empty and large streamed files; nested and empty directories | Included payload digests and archive manifest match the plan after extraction; empty directory hierarchy survives. |
| Existing filters | `.DS_Store`, `._*`, `Icon\r`, `.VolumeIcon.icns`, `.apdisk`, indexing/trash/revision directories; proposed `.AppleDouble` and `.Trash` additions | Exact agreed omissions; ordinary hidden files and file/directory near-matches survive. Resource-fork bytes are not included. |
| Office filter independence | Office/WPS/LibreOffice lock files and near-matches with each setting combination | Existing office exclusion retains its meaning; privacy mode does not silently toggle its saved default. |
| Extended metadata | Source FinderInfo, ResourceFork, tags, provenance and custom attributes, as supported by the fixture filesystem | No source xattr values, resource forks, ACLs or original owner identifiers appear in archive representations. Distinguish absence from parser inability to display a field. |
| Timestamp serialization | Distinct source birth/mtime/atime, export across timezone/DST cases and ZIP range boundaries | Raw local and central DOS times follow the documented export-time policy; original times do not survive in NTFS/Unix or other extra fields. Account for two-second ZIP precision. |
| Permission serialization | Files `0600`, `0644`, `0755`, `04755`, directories `0700`, and internal symlinks | Canonical permission bits with correct file types; no special bits or source UID/GID/name metadata. Executable regular files remain executable. |
| ZIP structure | ASCII and non-ASCII names, empty files, ZIP64-sized fields via focused fixtures | Empty archive/per-entry comments, correct lengths/offsets, matching local/central records, only allowlisted extras. Preserve required ZIP64 and Unicode information. |
| Other selected formats | Each existing writable format/configuration offered with privacy mode, including 7z/TAR metadata fixtures | Writer-specific proof of the same policy, no silent fallback to ZIP and no silent omission of a cleaning step. Unsupported cases have a precise explanation in the existing dialog. |
| Personal-clue scan | Account-name boundaries, macOS/Windows user paths, email candidates, malformed/non-UTF-8 files and files around the 8 MiB limit | Scan original paths and eligible text before neutral naming; preserve all payload bytes; list candidate matches, skipped files and false-positive/coverage limits. |
| Neutral names | Multiple roots with identical original names, extensions, Unicode names, packages and links affected by root renaming | Deterministic unique `Item-001` mapping, extensions retained, hierarchy preserved and internal relative links still valid. Report the mapping locally, never in the archive. |
| Local report | No findings, many findings, existing report name, write failure, cancellation and partial publication | Report generated automatically outside inputs/archive with private permissions and no overwrite; findings excluded from generic logs; completion exposes the report. A failed report is not reported as a fully completed workflow. |
| Symlinks | Internal relative chains; absolute, escaping, dangling, cyclic, filtered-target links; source-root symlink | Safe internal links remain links and resolve within included content. Unsafe links and aliases are omitted with visible counts, never followed. Validate chains, not only lexical `..`. |
| Alias and file types | Finder alias, regular file with an alias-like extension, FIFO/socket/device where available | Actual alias classification without resolving its target; no suffix-only exclusion. Unsupported special files fail before publication rather than block a copy. |
| Source races | Replace a parent with a symlink, replace an open file, modify bytes or mutate directory contents during copy | Detect supported race cases, stop without publishing, never clean or traverse substituted external paths. Document any remaining consistency limits. |
| Input planning | Overlapping roots, duplicate basenames from different parents, selected input archive, destination inside input tree | Neutral names resolve top-level basename collisions; ambiguous/unsafe plans fail clearly. Opaque selected archives remain byte-identical and are described as uninspected. |
| Destination races | Existing destination, concurrent file/symlink creation, replaced output parent, different staging/output volumes | Existing/concurrent data is never replaced. Publication is atomic and exclusive on the destination filesystem, with validated file identity. |
| Failure and cancellation | Unreadable input, disk full, archive warning, write/verification error; cancel in each stage | No verified-success result or published partial export. Remove only owned temporary paths; report cleanup failures. |
| Outer file | APFS and a filesystem without xattr support; protected residual xattrs where reproducible | Archive checks remain distinct from host-file attributes. Resolve authentication/cleanup behavior before implementation acceptance; protected residuals cannot be silently skipped or presented as complete cleaning. |
| UI policy enforcement | Enable/disable the single switch; exercise formats, encryption, split volumes, SFX, update modes, deletion, raw parameters, absolute paths | One switch enables all eight areas including scanning, reporting and naming. Assess existing combinations rather than banning them all; conflicts cannot override the policy. Ordinary drafts restore when disabled. |
| Entry-point parity | New Archive menu, file manager compression, Finder Compress Quick Action | Same settings validation, progress/cancellation, archive semantics and completion summary. Finder dialog remains independent as in the baseline. |
| Ordinary behavior | Mode off, existing archive updates, encrypted/split exports | Existing workflows and preferences remain unchanged; metadata loss requires explicit opt-in. |
| Localization/accessibility | English, zh-Hans, zh-Hant; keyboard and VoiceOver | Clear scope copy, accessible control identifiers, visible exclusions/errors, no untranslated new keys in these locales. |
| Extraction regression | Existing quarantine and framework-symlink regression suites | Existing extraction quarantine inheritance and normal link extraction continue to pass. |
| Variant/platform coverage | Mainline and Zstandard builds, arm64 and x86_64; macOS 14 minimum and current supported macOS | Same metadata contract for both writers, successful build/tests in the supported CI matrix; record unavailable local environments. |

## Test implementation approach

- Add focused plan/settings tests for policy conflicts and path decisions, not
  tests that merely restate property assignments.
- Add staging tests with actual filesystem objects and injected failure/race
  points. Metadata fixtures must probe filesystem support and record legitimate
  skips explicitly, following the quarantine tests' pattern.
- Add end-to-end ZIP creation tests to compare raw metadata and extracted bytes.
  A small independent raw ZIP test reader should inspect comments, attributes,
  times and local/central extra fields; listings from the same writer are not
  sufficient evidence on their own.
- Add equivalent format-specific tests for every other writer/configuration
  exposed as supported. Add scan/report/name-map tests as part of this feature,
  including affected relative links and report publication failures.
- Keep any production ZIP verifier source-available, bounds-checked and explicit
  about ZIP64/data descriptors and supported compression methods. Corrupted and
  truncated ZIP fixtures must fail without publication.
- Reuse existing round-trip, compression-preference, operation-session and
  quarantine tests. Add UI tests only for the new interaction and entry-point
  guarantees. Do not copy the reference binary into test fixtures.

## Build and review procedure

Follow [BUILD.md](../../BUILD.md) and the current
[CI workflow](../../.github/workflows/build.yml), rechecking them before building.
Initialize submodules, build the required Zig static archives and SFX modules,
then generate/build with XcodeGen and Xcode. An unsigned project is appropriate
only for local compile checks, not signed Quick Action acceptance.

After implementation, run both unit-test targets:

```sh
xcodebuild -project ShichiZip.xcodeproj -scheme ShichiZip -configuration Debug -arch arm64 -only-testing:ShichiZipTests test
xcodebuild -project ShichiZip.xcodeproj -scheme ShichiZipZS -configuration Debug -arch arm64 -only-testing:ShichiZipZSTests test
```

Run affected UI tests in both variants with the machine available for automation;
use CI or an Intel environment for x86_64 evidence. Format touched app strings
with `project/scripts/format_app_strings.py` and regenerate localization through
the documented workflow. Record exact commands, environment, results and skips.

Manual acceptance must include a real export through each entry point, inspection
of the ZIP with an independent reader, extraction with Finder and ShichiZip, source
preservation checks, cancellation, and confirmation that the UI explains remaining
personal content. Obtain human review before opening the implementation PR.

## Local implementation evidence (2026-12-01)

| Check | Observed result | Scope |
| --- | --- | --- |
| Core/service compilation | Passed strict Swift 6 type checks with warnings treated as errors. | Real bridge headers and minimal host/localization shims; not a complete app build. |
| Native bridge compilation | Passed for the relevant Objective-C/Objective-C++ sources, including settings copying. | CLT clang with a scratch copy of the pinned vendor tree and its repository patches. Original vendor checkouts were not modified. |
| Filesystem core harness | Passed source byte/mode/custom-xattr preservation, fresh inode creation, neutral names, text/path findings, exclusions, safe links, source mutation/cancellation, destination races and private report publication checks. | A standalone harness against the actual new core files. Outer attribute cleanup was injected for publication-mechanics checks. |
| ZIP/TAR fields | Passed raw inspection of outputs from a CLI built from the pinned mainline 7-Zip source; malformed/comment-bearing ZIP fixtures rejected. | Includes names, canonical modes, times, extra fields and TAR ownership; does not cover every ZIP64 boundary yet. |
| Native service harness | Passed 7z, ZIP, TAR, gzip, bzip2, xz, encrypted 7z, AES ZIP and ZipCrypto ZIP. | Current bridge sources linked to the locally installed ArchiveCore whose app reports the exact baseline hash `125cbbf`; outer authorization was injected. Integrity, extraction, expected manifests and content digests were checked. |
| Helper validation | `python3 project/privacy-export-helper/test_helper.py`: 9 rejection-path tests. | No administrator rights requested. Covers non-root rejection, inode changes, symlinks, hardlinks, private-job permissions/names and published-file identity checks. Does not prove successful privileged cleanup. |
| Helper identity | Generated digest header matched the locally compiled helper; current authorization code and identity bridge compiled successfully. | The app pins the built helper digest and verifies a root-owned copy before elevated execution. Signed embedding and elevated execution remain untested. |
| Progress UI compilation | Model/view type checks passed using compatibility copies that remove newer trailing-call commas for the available Swift 6.0 compiler. | Not full UI compilation or GUI acceptance. |
| Project generation | XcodeGen generated the unsigned project with the helper embedded in both app variants and test sources included in both test targets. | Uses the documented [XcodeGen dependency-copy configuration](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md#dependency). No Xcode app build was run. |

New XCTest coverage is in `PrivacyExportTests`, `CompressDialogPreferencesTests`
and `OperationProgressModelTests`. The complete XCTest/UI suites have not run in
this environment; do not represent the standalone harness results as those suites.

### Remaining acceptance

- Build both variants with the repository's required Xcode/Zig toolchain, run the
  affected/full suites and the Intel matrix. Verify embedded-helper signing and
  byte identity against the app's compiled digest in both variants.
- Manually enable/disable the switch through each entry point, inspect layout and
  draft restoration, and open the report from the completion view.
- In the signed app, accept and cancel the system authorization dialog. Verify
  protected outer attributes are actually removed, original files remain intact,
  and denied/failed cleanup never publishes a verified-success result.
- Exercise the Zstandard variant's extra stream codecs, ZIP64/large exports,
  supported filesystem variations, disk-full cases and the remaining race fixtures.
- Obtain human review before submitting the PR.

### CI follow-up (2026-12-02)

The initial Xcode 27 and macOS 26 arm64 jobs could not acquire hosted runners.
The manual workflow now offers an Intel macOS 26 / Xcode 26.6 fallback; arm64
packages are cross-compiled there and their runtime tests are explicitly skipped.

[The Intel run](https://github.com/Zonz-Ly/ShichiZip/actions/runs/46735311927)
built the archive cores and passed helper validation, then all four app builds
failed because the Quick Look extensions also compiled the app-only helper
identity implementation without its generated header. The shared preview source
list now excludes that implementation. Generated-project membership was checked
for both app and preview variants; a complete successful app build is still pending.

## Preparation baseline

- Fork `main` was fast-forwarded by 11 commits to match the upstream baseline.
- Both vendor trees and the nested Zstandard dependency were initialized at their
  recorded commits, without applying vendor patches or building.
- Reference inspection was static only. It is not runtime verification.
- The selected developer directory was `/Library/Developer/CommandLineTools`;
  `xcodebuild -version` could not run there. Zig was not found on `PATH`.
  XcodeGen 2.45.3 and Python 3.9.6 were available.
- The current workspace now contains the feature implementation and tests. A full
  Xcode app build, complete unit/UI suites and signed privileged cleanup remain
  unverified; no PR has been submitted.
