# Streaming ZIP writer for Dart

Write files to disk as an uncompressed ZIP archive, one chunk at a time. This standalone component comes from the native file packaging path in Secret.is. It runs on the Dart VM with no runtime package dependencies.

The writer keeps per-entry metadata until the archive closes. In a local macOS arm64 run, a compiled process archived a single 512 MiB input with a peak resident set of 25.8 MiB. [See the workload, measurements and limitations](docs/design.md#memory-measurements).

## Run a round trip

Use Dart 3.12.2 and Python 3 from the repository root. Python is only needed for the independent check.

```sh
dart pub get --enforce-lockfile
dart run example/write.dart demo.zip
python3 tool/verify.py demo.zip
```

The [example](example/write.dart) copies this README from disk and adds a short UTF-8 text entry from memory. Python reads both entries, checks the stored bytes and validates their checksums. Expect `Verified both entry names, payloads and checksums.` Use a fresh output name on each run. The writer refuses to replace existing files.

## Write an archive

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

## Scope

| Property | Behavior |
| --- | --- |
| File format | Classic single-disk ZIP with stored entries, UTF-8 names and CRC32 checksums |
| Size | Maximum archive length of 4,294,967,294 bytes including headers, names, the directory and end record |
| Count | Up to 65,534 entries with names up to 65,535 UTF-8 bytes each |
| Inputs | Stable regular files or small byte buffers, distinct relative names with forward slashes |
| Unsupported | ZIP64, compression, encryption, web targets, simultaneous writes and appending to existing archives |

The current limits supersede the earlier parent application's large-file estimates. For details about admission checks, memory growth, failure handling and the source timeline, see the [design notes](docs/design.md).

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
