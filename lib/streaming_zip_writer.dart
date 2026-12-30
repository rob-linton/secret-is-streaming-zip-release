// Copyright (c) 2025 PublicKeyServer Contributors. See LICENSE.
// Modified for standalone Dart use, classic ZIP limits, input checks and cleanup.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'src/zip_layout.dart';

/// A sequential, disk-backed writer for uncompressed classic ZIP archives.
///
/// Pass a new output path to [initialize]. Await each call before the next.
/// Use [finalize] to complete the archive or [abort] to discard partial output.
class StreamingZipWriter {
  final String outputPath;
  late RandomAccessFile _outputFile;
  final _centralDirectory = <_CentralDirectoryEntry>[];
  final _names = <String>{};
  int _currentOffset = 0;
  int _directoryBytes = 0;
  bool _busy = false;
  bool _started = false;
  bool _open = false;

  static const _localFileHeaderSignature = 0x04034b50;
  static const _centralFileHeaderSignature = 0x02014b50;
  static const _endOfCentralDirSignature = 0x06054b50;
  static const _dataDescriptorSignature = 0x08074b50;
  // Bit 3 indicates a trailing data descriptor. Bit 11 declares UTF-8.
  static const _flags = 0x0808;

  StreamingZipWriter(String outputPath)
    : outputPath = File(outputPath).absolute.path;

  /// Create a new output file. Existing files are never overwritten.
  Future<void> initialize() async {
    if (_started) throw StateError('Writer already initialized');
    _started = true;
    final file = File(outputPath);
    await file.parent.create(recursive: true);
    await file.create(exclusive: true);
    try {
      _outputFile = await file.open(mode: FileMode.writeOnly);
      _open = true;
    } catch (_) {
      await file.delete();
      rethrow;
    }
  }

  /// Copy a regular file in chunks. Keep its contents stable until completion.
  Future<void> addFile(String entryName, File sourceFile) => _write(() async {
    final stat = await sourceFile.stat();
    if (stat.type != FileSystemEntityType.file) {
      throw ArgumentError('A separate, readable source file is required');
    }
    // Comparing a link itself misses aliases of the output. Open the same
    // resolved path that we checked, before writing any entry bytes.
    final resolved = File(await sourceFile.resolveSymbolicLinks());
    if (await FileSystemEntity.identical(outputPath, resolved.path)) {
      throw ArgumentError('A separate, readable source file is required');
    }
    await _add(entryName, stat.size, stat.modified, resolved.openRead);
  });

  /// Store small in-memory data. Keep [data] unchanged until this completes.
  Future<void> addFileFromBytes(String entryName, Uint8List data) => _write(
    () =>
        _add(entryName, data.length, DateTime.now(), () => Stream.value(data)),
  );

  Future<void> _add(
    String name,
    int length,
    DateTime modTime,
    Stream<List<int>> Function() open,
  ) async {
    if (name.contains('\\') ||
        name.contains(':') ||
        name.contains('\x00') ||
        name.split('/').any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw ArgumentError('Entry names must be relative file paths using /');
    }
    final nameBytes = utf8.encode(name);
    if (utf8.decode(nameBytes) != name || !_names.add(name)) {
      throw ArgumentError('Entry names must be distinct and valid Unicode');
    }
    ZipLayout.checkAddition(
      localBytes: _currentOffset,
      directoryBytes: _directoryBytes,
      entries: _centralDirectory.length,
      nameBytes: nameBytes.length,
      payloadBytes: length,
    );

    final localHeaderOffset = _currentOffset;
    await _writeLocalFileHeader(nameBytes, modTime);
    final crc = Crc32();
    var copied = 0;
    await for (final chunk in open()) {
      copied += chunk.length;
      if (copied > length) throw StateError('Source grew while reading');
      crc.update(chunk);
      await _outputFile.writeFrom(chunk);
      _currentOffset += chunk.length;
    }
    if (copied != length) throw StateError('Source shrank while reading');

    await _writeDataDescriptor(crc.value, length, length);
    _directoryBytes += ZipLayout.directoryHeader + nameBytes.length;
    _centralDirectory.add(
      _CentralDirectoryEntry(
        name: name,
        crc32: crc.value,
        compressedSize: length,
        uncompressedSize: length,
        localHeaderOffset: localHeaderOffset,
        modificationTime: modTime,
      ),
    );
  }

  /// Complete the central directory and close the output.
  Future<void> finalize() => _write(() async {
    final offset = _currentOffset;
    for (final entry in _centralDirectory) {
      await _writeCentralDirectoryEntry(entry);
    }
    assert(_currentOffset - offset == _directoryBytes);
    await _writeEndOfCentralDirectory(
      _centralDirectory.length,
      _directoryBytes,
      offset,
    );
    await _outputFile.close();
    _open = false;
    _releaseMetadata();
  });

  /// Discard partial output. Safe to call after completion or a failed write.
  Future<void> abort() async {
    if (_busy) throw StateError('Await the current operation first');
    if (_open) await _discard();
  }

  Future<void> _write(Future<void> Function() action) async {
    if (!_open || _busy) throw StateError('Writer must be open and idle');
    _busy = true;
    try {
      await action();
    } catch (_) {
      await _discard();
      rethrow;
    } finally {
      _busy = false;
    }
  }

  Future<void> _discard() async {
    _open = false;
    _releaseMetadata();
    try {
      await _outputFile.close();
    } finally {
      await File(outputPath).delete();
    }
  }

  void _releaseMetadata() {
    _names.clear();
    _centralDirectory.clear();
  }

  /// Write local file header (ZIP format)
  Future<void> _writeLocalFileHeader(
    Uint8List nameBytes,
    DateTime modTime,
  ) async {
    final buffer = BytesBuilder();

    // Local file header signature
    buffer.add(_uint32ToBytes(_localFileHeaderSignature));

    // Version needed to extract (2.0)
    buffer.add(_uint16ToBytes(20));

    // General purpose bit flag (bit 3 set for data descriptor)
    buffer.add(_uint16ToBytes(_flags));

    // Compression method (0 = stored, no compression)
    buffer.add(_uint16ToBytes(0));

    // Last mod file time and date (DOS format)
    final dosDateTime = _toDosDateTime(modTime);
    buffer.add(_uint16ToBytes(dosDateTime.time));
    buffer.add(_uint16ToBytes(dosDateTime.date));

    // CRC-32 (0 for now, will be in data descriptor)
    buffer.add(_uint32ToBytes(0));

    // Compressed size (0 for now)
    buffer.add(_uint32ToBytes(0));

    // Uncompressed size (0 for now)
    buffer.add(_uint32ToBytes(0));

    // File name length
    buffer.add(_uint16ToBytes(nameBytes.length));

    // Extra field length
    buffer.add(_uint16ToBytes(0));

    // File name
    buffer.add(nameBytes);

    final headerBytes = buffer.toBytes();
    await _outputFile.writeFrom(headerBytes);
    _currentOffset += headerBytes.length;
  }

  /// Write data descriptor (used in streaming mode)
  Future<void> _writeDataDescriptor(
    int crc32,
    int compressedSize,
    int uncompressedSize,
  ) async {
    final buffer = BytesBuilder();

    // Data descriptor signature
    buffer.add(_uint32ToBytes(_dataDescriptorSignature));

    // CRC-32
    buffer.add(_uint32ToBytes(crc32));

    // Compressed size
    buffer.add(_uint32ToBytes(compressedSize));

    // Uncompressed size
    buffer.add(_uint32ToBytes(uncompressedSize));

    final descriptorBytes = buffer.toBytes();
    await _outputFile.writeFrom(descriptorBytes);
    _currentOffset += descriptorBytes.length;
  }

  /// Write central directory entry
  Future<void> _writeCentralDirectoryEntry(_CentralDirectoryEntry entry) async {
    final nameBytes = utf8.encode(entry.name);

    final buffer = BytesBuilder();

    // Central file header signature
    buffer.add(_uint32ToBytes(_centralFileHeaderSignature));

    // Version made by (2.0)
    buffer.add(_uint16ToBytes(20));

    // Version needed to extract (2.0)
    buffer.add(_uint16ToBytes(20));

    // General purpose bit flag
    buffer.add(_uint16ToBytes(_flags));

    // Compression method (0 = stored)
    buffer.add(_uint16ToBytes(0));

    // Last mod file time and date (DOS format)
    final dosDateTime = _toDosDateTime(entry.modificationTime);
    buffer.add(_uint16ToBytes(dosDateTime.time));
    buffer.add(_uint16ToBytes(dosDateTime.date));

    // CRC-32
    buffer.add(_uint32ToBytes(entry.crc32));

    // Compressed size
    buffer.add(_uint32ToBytes(entry.compressedSize));

    // Uncompressed size
    buffer.add(_uint32ToBytes(entry.uncompressedSize));

    // File name length
    buffer.add(_uint16ToBytes(nameBytes.length));

    // Extra field length
    buffer.add(_uint16ToBytes(0));

    // File comment length
    buffer.add(_uint16ToBytes(0));

    // Disk number start
    buffer.add(_uint16ToBytes(0));

    // Internal file attributes
    buffer.add(_uint16ToBytes(0));

    // External file attributes
    buffer.add(_uint32ToBytes(0));

    // Relative offset of local header
    buffer.add(_uint32ToBytes(entry.localHeaderOffset));

    // File name
    buffer.add(nameBytes);

    final entryBytes = buffer.toBytes();
    await _outputFile.writeFrom(entryBytes);
    _currentOffset += entryBytes.length;
  }

  /// Write end of central directory record
  Future<void> _writeEndOfCentralDirectory(
    int numEntries,
    int centralDirSize,
    int centralDirOffset,
  ) async {
    final buffer = BytesBuilder();

    // End of central dir signature
    buffer.add(_uint32ToBytes(_endOfCentralDirSignature));

    // Number of this disk
    buffer.add(_uint16ToBytes(0));

    // Number of the disk with the start of the central directory
    buffer.add(_uint16ToBytes(0));

    // Total number of entries in the central directory on this disk
    buffer.add(_uint16ToBytes(numEntries));

    // Total number of entries in the central directory
    buffer.add(_uint16ToBytes(numEntries));

    // Size of the central directory
    buffer.add(_uint32ToBytes(centralDirSize));

    // Offset of start of central directory
    buffer.add(_uint32ToBytes(centralDirOffset));

    // ZIP file comment length
    buffer.add(_uint16ToBytes(0));

    final endBytes = buffer.toBytes();
    await _outputFile.writeFrom(endBytes);
    _currentOffset += endBytes.length;
  }

  // Helper methods for byte conversion
  Uint8List _uint16ToBytes(int value) {
    final bytes = Uint8List(2);
    bytes[0] = value & 0xFF;
    bytes[1] = (value >> 8) & 0xFF;
    return bytes;
  }

  Uint8List _uint32ToBytes(int value) {
    final bytes = Uint8List(4);
    bytes[0] = value & 0xFF;
    bytes[1] = (value >> 8) & 0xFF;
    bytes[2] = (value >> 16) & 0xFF;
    bytes[3] = (value >> 24) & 0xFF;
    return bytes;
  }

  _DosDateTime _toDosDateTime(DateTime dateTime) {
    if (dateTime.year < 1980) dateTime = DateTime(1980);
    if (dateTime.year > 2107) dateTime = DateTime(2107, 12, 31, 23, 59, 58);
    final date =
        ((dateTime.year - 1980) << 9) | (dateTime.month << 5) | dateTime.day;
    final time =
        (dateTime.hour << 11) | (dateTime.minute << 5) | (dateTime.second ~/ 2);
    return _DosDateTime(date, time);
  }
}

/// Central directory entry metadata
class _CentralDirectoryEntry {
  final String name;
  final int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  final DateTime modificationTime;

  _CentralDirectoryEntry({
    required this.name,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.modificationTime,
  });
}

/// DOS date/time format
class _DosDateTime {
  final int date;
  final int time;

  _DosDateTime(this.date, this.time);
}

/// CRC32 implementation for data integrity
class Crc32 {
  static const _table = <int>[
    0x00000000,
    0x77073096,
    0xee0e612c,
    0x990951ba,
    0x076dc419,
    0x706af48f,
    0xe963a535,
    0x9e6495a3,
    0x0edb8832,
    0x79dcb8a4,
    0xe0d5e91e,
    0x97d2d988,
    0x09b64c2b,
    0x7eb17cbd,
    0xe7b82d07,
    0x90bf1d91,
    0x1db71064,
    0x6ab020f2,
    0xf3b97148,
    0x84be41de,
    0x1adad47d,
    0x6ddde4eb,
    0xf4d4b551,
    0x83d385c7,
    0x136c9856,
    0x646ba8c0,
    0xfd62f97a,
    0x8a65c9ec,
    0x14015c4f,
    0x63066cd9,
    0xfa0f3d63,
    0x8d080df5,
    0x3b6e20c8,
    0x4c69105e,
    0xd56041e4,
    0xa2677172,
    0x3c03e4d1,
    0x4b04d447,
    0xd20d85fd,
    0xa50ab56b,
    0x35b5a8fa,
    0x42b2986c,
    0xdbbbc9d6,
    0xacbcf940,
    0x32d86ce3,
    0x45df5c75,
    0xdcd60dcf,
    0xabd13d59,
    0x26d930ac,
    0x51de003a,
    0xc8d75180,
    0xbfd06116,
    0x21b4f4b5,
    0x56b3c423,
    0xcfba9599,
    0xb8bda50f,
    0x2802b89e,
    0x5f058808,
    0xc60cd9b2,
    0xb10be924,
    0x2f6f7c87,
    0x58684c11,
    0xc1611dab,
    0xb6662d3d,
    0x76dc4190,
    0x01db7106,
    0x98d220bc,
    0xefd5102a,
    0x71b18589,
    0x06b6b51f,
    0x9fbfe4a5,
    0xe8b8d433,
    0x7807c9a2,
    0x0f00f934,
    0x9609a88e,
    0xe10e9818,
    0x7f6a0dbb,
    0x086d3d2d,
    0x91646c97,
    0xe6635c01,
    0x6b6b51f4,
    0x1c6c6162,
    0x856530d8,
    0xf262004e,
    0x6c0695ed,
    0x1b01a57b,
    0x8208f4c1,
    0xf50fc457,
    0x65b0d9c6,
    0x12b7e950,
    0x8bbeb8ea,
    0xfcb9887c,
    0x62dd1ddf,
    0x15da2d49,
    0x8cd37cf3,
    0xfbd44c65,
    0x4db26158,
    0x3ab551ce,
    0xa3bc0074,
    0xd4bb30e2,
    0x4adfa541,
    0x3dd895d7,
    0xa4d1c46d,
    0xd3d6f4fb,
    0x4369e96a,
    0x346ed9fc,
    0xad678846,
    0xda60b8d0,
    0x44042d73,
    0x33031de5,
    0xaa0a4c5f,
    0xdd0d7cc9,
    0x5005713c,
    0x270241aa,
    0xbe0b1010,
    0xc90c2086,
    0x5768b525,
    0x206f85b3,
    0xb966d409,
    0xce61e49f,
    0x5edef90e,
    0x29d9c998,
    0xb0d09822,
    0xc7d7a8b4,
    0x59b33d17,
    0x2eb40d81,
    0xb7bd5c3b,
    0xc0ba6cad,
    0xedb88320,
    0x9abfb3b6,
    0x03b6e20c,
    0x74b1d29a,
    0xead54739,
    0x9dd277af,
    0x04db2615,
    0x73dc1683,
    0xe3630b12,
    0x94643b84,
    0x0d6d6a3e,
    0x7a6a5aa8,
    0xe40ecf0b,
    0x9309ff9d,
    0x0a00ae27,
    0x7d079eb1,
    0xf00f9344,
    0x8708a3d2,
    0x1e01f268,
    0x6906c2fe,
    0xf762575d,
    0x806567cb,
    0x196c3671,
    0x6e6b06e7,
    0xfed41b76,
    0x89d32be0,
    0x10da7a5a,
    0x67dd4acc,
    0xf9b9df6f,
    0x8ebeeff9,
    0x17b7be43,
    0x60b08ed5,
    0xd6d6a3e8,
    0xa1d1937e,
    0x38d8c2c4,
    0x4fdff252,
    0xd1bb67f1,
    0xa6bc5767,
    0x3fb506dd,
    0x48b2364b,
    0xd80d2bda,
    0xaf0a1b4c,
    0x36034af6,
    0x41047a60,
    0xdf60efc3,
    0xa867df55,
    0x316e8eef,
    0x4669be79,
    0xcb61b38c,
    0xbc66831a,
    0x256fd2a0,
    0x5268e236,
    0xcc0c7795,
    0xbb0b4703,
    0x220216b9,
    0x5505262f,
    0xc5ba3bbe,
    0xb2bd0b28,
    0x2bb45a92,
    0x5cb36a04,
    0xc2d7ffa7,
    0xb5d0cf31,
    0x2cd99e8b,
    0x5bdeae1d,
    0x9b64c2b0,
    0xec63f226,
    0x756aa39c,
    0x026d930a,
    0x9c0906a9,
    0xeb0e363f,
    0x72076785,
    0x05005713,
    0x95bf4a82,
    0xe2b87a14,
    0x7bb12bae,
    0x0cb61b38,
    0x92d28e9b,
    0xe5d5be0d,
    0x7cdcefb7,
    0x0bdbdf21,
    0x86d3d2d4,
    0xf1d4e242,
    0x68ddb3f8,
    0x1fda836e,
    0x81be16cd,
    0xf6b9265b,
    0x6fb077e1,
    0x18b74777,
    0x88085ae6,
    0xff0f6a70,
    0x66063bca,
    0x11010b5c,
    0x8f659eff,
    0xf862ae69,
    0x616bffd3,
    0x166ccf45,
    0xa00ae278,
    0xd70dd2ee,
    0x4e048354,
    0x3903b3c2,
    0xa7672661,
    0xd06016f7,
    0x4969474d,
    0x3e6e77db,
    0xaed16a4a,
    0xd9d65adc,
    0x40df0b66,
    0x37d83bf0,
    0xa9bcae53,
    0xdebb9ec5,
    0x47b2cf7f,
    0x30b5ffe9,
    0xbdbdf21c,
    0xcabac28a,
    0x53b39330,
    0x24b4a3a6,
    0xbad03605,
    0xcdd70693,
    0x54de5729,
    0x23d967bf,
    0xb3667a2e,
    0xc4614ab8,
    0x5d681b02,
    0x2a6f2b94,
    0xb40bbe37,
    0xc30c8ea1,
    0x5a05df1b,
    0x2d02ef8d,
  ];

  int _crc = 0xffffffff;

  int get value => _crc ^ 0xffffffff;

  void update(List<int> data) {
    for (final byte in data) {
      _crc = (_crc >> 8) ^ _table[(_crc ^ byte) & 0xff];
    }
  }
}
