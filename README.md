# Secret.is · streaming ZIP writer for Dart

*System design and experimental results · Rob Linton*

## Introduction

The native file packaging path in Secret.is needed to put large files into a ZIP archive while keeping the working set small. A file's length is available before the first read. Its checksum becomes known only after the last byte. This writer uses that distinction to reserve the space a file needs up front and write its contents in one pass.

The release contains the standalone Dart VM writer, the archive layout calculations, tests and measurement tools. It runs without runtime package dependencies. The parent application's account, storage and sharing features are outside this component.

## Design summary

- **Stream the payload.** For each chunk, update the CRC32 checksum and await the disk write before consuming the next chunk. Store the checksum and sizes immediately after the payload.
- **Reserve the directory.** Every file consumes space twice for its name and once each for its header, descriptor and directory record. The writer checks the entire projected archive before admitting an entry.
- **Make completion explicit.** Until the directory and end record have been written, the output is incomplete. Only a successful `finalize()` makes it ready to share.
- **Measure the whole process.** A compiled Dart process stored one 512 MiB input with a peak resident set of **25.8 MiB** on macOS arm64. The writer retains metadata for each distinct entry, so the number and length of names matter independently of payload size.

## Index

1. [Writer architecture](#writer-architecture)
2. [Capacity and format limits](#capacity-and-format-limits)
3. [Output lifecycle and recovery](#output-lifecycle-and-recovery)
4. [Memory and write measurements](#memory-and-write-measurements)
5. [Run a round trip](#run-a-round-trip)
6. [Verify changes](#verify-changes)
7. [Source and license](#source-and-license)

## Writer architecture

The [writer](lib/streaming_zip_writer.dart) accepts a stable disk file through `addFile` or a caller-owned byte buffer through `addFileFromBytes`. Both feed the same entry writer. The file path reads incrementally. The buffer path holds the entire supplied value in memory and suits small generated entries.

```text
file stream ─┐
             ├─► validate name and size ─► local header ─► payload ─► descriptor
byte buffer ─┘                                                │
                                                CRC32 and byte count

archive on disk
[header | name | payload | descriptor] × N  [central directory] [end record]
```

### From the first byte to the directory

1. Resolve a disk input to a separate regular file. Validate a distinct relative entry name, encode it as UTF-8 and [check the proposed layout](lib/src/zip_layout.dart).
2. Save the local header offset. Write the header and name, setting the UTF-8 and data descriptor flags. Stored entries keep the original bytes, so compressed and uncompressed lengths agree.
3. Accumulate the checksum and byte count as chunks arrive. If the stream grows past the expected size or ends early, discard the partial archive.
4. Write a 16-byte data descriptor including its signature, CRC32 and both lengths. Retain the entry's name, offset, time, checksum and lengths for finalization.
5. At `finalize()`, write the central directory and its end record, close the output and release the in-memory metadata.

A reader can use the completed directory to find the payload. A sequential reader that requires a stored entry's size in the local header may be unable to read this layout. The [design notes](docs/design.md) link to the ZIP specification and explain the trade-off.

## Capacity and format limits

The [layout check](lib/src/zip_layout.dart) reserves a 22-byte end record for the entire archive. For an entry with a payload of `s` bytes and a UTF-8 name of `n` bytes, the additional space is exact.

| Record | Bytes |
| --- | ---: |
| Local header and name | 30 + n |
| Stored payload | s |
| Data descriptor | 16 |
| Central directory entry and name | 46 + n |
| **Total added** | **s + 92 + 2n** |

For example, `notes/café.txt` occupies 15 bytes in UTF-8. Its name contributes 30 bytes across the two records. Even a zero-length file under this name adds 122 bytes. The admission check includes space promised to earlier entries whose directory records have yet to be written.

| Property | Behavior |
| --- | --- |
| File format | Classic single-disk ZIP with stored entries, UTF-8 names and CRC32 checksums |
| Size | Maximum archive length of 4,294,967,294 bytes including headers, names, the directory and end record |
| Count | Up to 65,534 entries with names up to 65,535 UTF-8 bytes each |
| Inputs | Stable regular files or small byte buffers, distinct relative names with forward slashes |
| Unsupported | ZIP64, compression, encryption, web targets, simultaneous writes and appending to existing archives |

The current limits supersede the earlier parent application's large-file estimates. For details about admission checks, memory growth, failure handling and the source timeline, see the [design notes](docs/design.md).

The [boundary tests](test/boundaries_test.dart) check exact fits and overflows by arithmetic. Reserving the all-ones field values for ZIP64 keeps the supported count and length below their respective sentinels.

## Output lifecycle and recovery

```dart
import 'dart:convert';
import 'dart:io';

import 'package:streaming_zip_writer/streaming_zip_writer.dart';

Future<void> main() async {
  final zip = StreamingZipWriter('report.zip');
  await zip.initialize();
  try {
    await zip.addFile('docs/report.md', File('README.md'));
    await zip.addFileFromBytes('notes.txt', utf8.encode('Draft'));
    await zip.finalize();
  } finally {
    await zip.abort();
  }
}
```

Await each operation before starting another. The output path is visible while the writer runs. Share it only once `finalize()` completes. Calling `abort()` discards incomplete output and leaves completed output intact.

Initialization creates the destination exclusively. A writer is single-use. Overlapping operations fail a state check. A validation or I/O failure during an entry write or finalization triggers cleanup of the incomplete output.

Use a stable input or snapshot. A change that preserves a file's byte length can escape the size checks. Keep the output directory under your control. If readers must see a complete archive atomically, create it in a private staging directory on the same filesystem and rename it after success. A crashed process can leave an incomplete file behind. CRC32 checks for accidental corruption. Applications that require authentication must provide it separately.

## Memory and write measurements

The [measurement tool](tool/measure.dart) generates one file from a repeated 1 MiB buffer. Each input size ran once in a separate compiled process on macOS arm64 with Dart 3.12.2 on 30 December 2026. The timer covers initialization, storage and finalization. Peak RSS comes from `ProcessInfo.maxRss` and includes input generation and the Dart runtime.

| Input | Archive bytes | Elapsed write | Process peak RSS |
| ---: | ---: | ---: | ---: |
| 16 MiB | 16,777,338 | 334 ms | 20.3 MiB |
| 256 MiB | 268,435,578 | 6,404 ms | 25.1 MiB |
| 512 MiB | 536,871,034 | 11,497 ms | 25.8 MiB |

These measurements describe one environment and one entry per archive. Timing depends on storage and file caching. Metadata and the set of distinct names stay resident until finalization, so memory use grows with entry count and total filename length. The caller supplies the full buffer for `addFileFromBytes`. No peak-memory guarantee is implied.

The [reproduction commands](docs/design.md#memory-measurements) compile the test executable and run each size. Allow disk space for both the source and the archive. The example below tests reader compatibility separately.

## Run a round trip

Use Dart 3.12.2 and Python 3 from the repository root. Python is only needed for the independent check.

```sh
dart pub get --enforce-lockfile
dart run example/write.dart demo.zip
python3 tool/verify.py demo.zip
```

The [example](example/write.dart) copies this README from disk and adds a short UTF-8 text entry from memory. Python reads both entries, checks the stored bytes and validates their checksums. Expect `Verified both entry names, payloads and checksums.` Use a fresh output name on each run. The writer refuses to replace existing files.

## Verify changes

```sh
dart format --output=none --set-exit-if-changed lib test tool example
dart analyze --fatal-infos
dart test --reporter expanded
```

The [test suite](test) includes disk and memory round trips, Unicode names, write sequencing, cleanup and arithmetic checks at the classic ZIP boundaries. [CI](.github/workflows/ci.yml) also runs the Python interoperability check.

## Source and license

Rob Linton originally developed this writer as part of the Secret.is application. The standalone edition preserves the [six original writer and test revisions](docs/design.md#source-history) from September and October 2025. The Dart-only package, size checks, lifecycle changes, example and measurements were added later.

Copyright © 2025 PublicKeyServer Contributors. Distributed under the original [PublicKeyServer Non-Monetization Open Source License](LICENSE). The license restricts monetization and requires attribution, change notices and redistribution under the same terms. See [sections 3–5](LICENSE#L46-L82) before distributing a modified copy. The standalone writer and its adapted tests carry change notices.

This is a **source-available** release maintained by Rob Linton. Reuse is subject to the original licence above. The [design notes](docs/design.md) record the changes made for standalone use and the limits of the memory measurements.

See the [security policy](SECURITY.md) for safe use and private reporting.
