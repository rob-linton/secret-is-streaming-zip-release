# Streaming and archive limits

## Why use a data descriptor?

The source may be large and its CRC32 is unknown when writing the local header. Reading twice would require an extra pass over each input. Instead the [writer](../lib/streaming_zip_writer.dart) sets the descriptor and UTF-8 flags, writes the header, copies chunks in order, then appends a descriptor with the checksum and size. A file entry moves through these steps.

```text
File.openRead() ──► update CRC32 ──► await disk write ──► next chunk

[local header + UTF-8 name][stored payload][descriptor]  × N
[central directory with N entries][end record]
```

The choice of stored entries trades compression for a simple capacity calculation. The on-disk payload size equals the byte count of the input. A reader can locate each file using the central directory once the archive is complete. A streaming reader that expects the length in the local header may be unable to read stored entries with descriptors.

## Capacity before I/O

The [layout check](../lib/src/zip_layout.dart) reserves the 22-byte end record up front. For a new entry of length `s` with a UTF-8 name of length `n`, it reserves a further `30 + n + s + 16 + 46 + n` bytes. That accounts for the local header, payload, signed descriptor, central directory entry and both copies of the name. Prior entries count toward the total even if their directory entries have yet to be written.

The writer conservatively caps the whole archive below the 32-bit sentinel and the count below the 16-bit sentinel. These are implementation limits. [Boundary tests](../test/boundaries_test.dart) exercise exact fits and overflows using arithmetic, without allocating a multi-gigabyte payload. See the [ZIP format specification](https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT) for record layouts.

## Failure behavior

- A write to a new output path uses exclusive file creation. A second initialization or concurrent write raises a state error.
- The writer resolves input links before comparing the file with the output. A link to a separate regular file works. A link back to the archive is rejected before an entry header is written. This check assumes a stable source directory.
- Duplicate names, invalid relative paths, unrepresentable entries and input size changes cause the writer to discard partial output. A changed file that retains its byte length cannot be detected reliably. Use a stable source or a snapshot.
- Keep the output directory under your control. The file is visible before finalization, and a process crash can leave an incomplete archive. For atomic publication, write a new file in a private staging directory on the same filesystem and rename it after success.
- CRC32 catches accidental corruption. Applications requiring authentication must provide it separately.

## Memory measurements

Run the measurement tool from the project root. Ensure free disk space for both the generated input and the archive. Each process removes its temporary directory on normal exit.

```sh
mkdir -p build
dart compile exe tool/measure.dart -o build/measure
build/measure 16
build/measure 256
build/measure 512
```

Each [process](../tool/measure.dart) generates one file by repeatedly writing a 1 MiB buffer and then stores the file in a new archive. The timer covers initialization, storage and finalization. Peak RSS comes from `ProcessInfo.maxRss` and includes input generation and the Dart runtime. Each input size was run once on macOS arm64 with Dart 3.12.2 on 30 December 2026.

| Input | Archive bytes | Elapsed write | Process peak RSS |
| ---: | ---: | ---: | ---: |
| 16 MiB | 16,777,338 | 334 ms | 20.3 MiB |
| 256 MiB | 268,435,578 | 6,404 ms | 25.1 MiB |
| 512 MiB | 536,871,034 | 11,497 ms | 25.8 MiB |

These measurements describe one environment and one entry per archive. Timing depends on storage and file caching. Metadata and the set of distinct names stay resident until finalization, so memory use grows with entry count and total filename length. The caller supplies the full buffer for `addFileFromBytes`. No peak-memory guarantee is implied.

## Source history

The first six commits retain the source and test blobs from the original application, with shorter paths. They preserve order, author and committer names, timestamps with UTC offsets and the co-author attribution. Commit descriptions have been scoped to these files and the author address mapped to Rob's GitHub noreply identity. Filtering changes Git object IDs. These snapshots predate the standalone build and may refer to app-specific imports.

| Original author and committer time | Change |
| --- | --- |
| 2025-09-18 19:18:49 +10:00 | Added the streaming writer with data descriptors |
| 2025-09-18 19:29:04 +10:00 | Added archive tests |
| 2025-09-18 19:59:46 +10:00 | Updated reader compatibility tests |
| 2025-09-19 15:30:29 +10:00 | Integrated the parent application's debug settings |
| 2025-09-24 21:16:05 +10:00 | Formatted the writer and simplified message interpolation |
| 2025-10-20 14:12:35 +11:00 | Rejected double finalization |

The standalone version removes Flutter and the parent application's logger. It adds capacity checks, explicit path and lifecycle rules, UTF-8 flags, cleanup, a demo and an independent reader check. The [original license](../LICENSE) is retained.
