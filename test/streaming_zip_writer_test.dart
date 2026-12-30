// Copyright (c) 2025 PublicKeyServer Contributors. See LICENSE.
// Modified for standalone Dart, checksum verification and accurate test scope.
import 'package:test/test.dart';
import 'dart:io';
import 'dart:typed_data';
import 'dart:convert';
import 'package:path/path.dart' as path;
import 'package:archive/archive.dart';
import 'package:streaming_zip_writer/streaming_zip_writer.dart';

void main() {
  group('StreamingZipWriter Tests', () {
    late Directory tempDir;
    late File tempZipFile;
    late StreamingZipWriter writer;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('streaming_zip_test_');
      tempZipFile = File(path.join(tempDir.path, 'test.zip'));
      writer = StreamingZipWriter(tempZipFile.path);
      await writer.initialize();
    });

    tearDown(() async {
      await writer.abort();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('creates valid ZIP file with single small file', () async {
      // Add a small text file
      final content = utf8.encode('Hello, World!');
      await writer.addFileFromBytes('hello.txt', Uint8List.fromList(content));
      await writer.finalize();

      // Verify ZIP file exists
      expect(await tempZipFile.exists(), isTrue);

      // Verify ZIP can be read with archive package
      final bytes = await tempZipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);

      expect(archive.files.length, equals(1));
      expect(archive.files[0].name, equals('hello.txt'));
      expect(archive.files[0].content, equals(content));
    });

    test('handles multiple files', () async {
      // Add multiple files
      await writer.addFileFromBytes(
        'file1.txt',
        Uint8List.fromList(utf8.encode('File 1')),
      );
      await writer.addFileFromBytes(
        'file2.txt',
        Uint8List.fromList(utf8.encode('File 2')),
      );
      await writer.addFileFromBytes(
        'file3.txt',
        Uint8List.fromList(utf8.encode('File 3')),
      );
      await writer.finalize();

      // Verify ZIP contains all files
      final bytes = await tempZipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);

      expect(archive.files.length, equals(3));
      expect(
        archive.files.map((f) => f.name).toSet(),
        equals({'file1.txt', 'file2.txt', 'file3.txt'}),
      );
    });

    test('handles files in subdirectories', () async {
      // Add files with directory paths
      await writer.addFileFromBytes(
        'dir1/file1.txt',
        Uint8List.fromList(utf8.encode('File in dir1')),
      );
      await writer.addFileFromBytes(
        'dir2/subdir/file2.txt',
        Uint8List.fromList(utf8.encode('File in subdir')),
      );
      await writer.finalize();

      // Verify directory structure
      final bytes = await tempZipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);

      expect(archive.files.length, equals(2));
      expect(archive.findFile('dir1/file1.txt'), isNotNull);
      expect(archive.findFile('dir2/subdir/file2.txt'), isNotNull);
    });

    test('handles large in-memory data (1MB)', () async {
      // Create 1MB of data
      final largeData = Uint8List(1024 * 1024);
      for (int i = 0; i < largeData.length; i++) {
        largeData[i] = i % 256;
      }

      await writer.addFileFromBytes('large.bin', largeData);
      await writer.finalize();

      // Verify data integrity
      final bytes = await tempZipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);

      expect(archive.files.length, equals(1));
      expect(archive.files[0].content, equals(largeData));
    });

    test('streams from disk file without loading into memory', () async {
      // Create a test file on disk
      final testFile = File(path.join(tempDir.path, 'source.txt'));
      final content = 'Test file content for streaming';
      await testFile.writeAsString(content);

      // Add file using streaming
      await writer.addFile('streamed.txt', testFile);
      await writer.finalize();

      // Verify content
      final bytes = await tempZipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);

      expect(archive.files.length, equals(1));
      expect(
        utf8.decode(archive.files[0].content as List<int>),
        equals(content),
      );
    });

    test('calculates correct CRC32 checksums', () async {
      // Add file with known content
      final content = utf8.encode('CRC32 test content');
      await writer.addFileFromBytes(
        'crc_test.txt',
        Uint8List.fromList(content),
      );
      await writer.finalize();

      // Read and verify CRC32
      final bytes = await tempZipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);

      expect(archive.files[0].crc32, getCrc32(content));
    });

    test('handles empty files', () async {
      await writer.addFileFromBytes('empty.txt', Uint8List(0));
      await writer.finalize();

      final bytes = await tempZipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);

      expect(archive.files.length, equals(1));
      expect(archive.files[0].size, equals(0));
      expect(archive.files[0].content.length, equals(0));
    });

    test('handles special characters in filenames', () async {
      const specialName = 'file with spaces & special-chars!@#.txt';
      await writer.addFileFromBytes(
        specialName,
        Uint8List.fromList(utf8.encode('Special file')),
      );
      await writer.finalize();

      final bytes = await tempZipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);

      expect(archive.files.length, equals(1));
      expect(archive.files[0].name, equals(specialName));
    });

    test('properly closes file handles', () async {
      await writer.addFileFromBytes(
        'test.txt',
        Uint8List.fromList(utf8.encode('Test')),
      );
      await writer.finalize();

      // Should be able to delete the file immediately after finalize
      await tempZipFile.delete();
      expect(await tempZipFile.exists(), isFalse);
    });

    test('throws error if finalized twice', () async {
      await writer.addFileFromBytes(
        'test.txt',
        Uint8List.fromList(utf8.encode('Test')),
      );
      await writer.finalize();

      // Second finalize should throw
      await expectLater(() => writer.finalize(), throwsA(isA<StateError>()));
    });

    test('handles binary data correctly', () async {
      // Create binary data with all byte values
      final binaryData = Uint8List(256);
      for (int i = 0; i < 256; i++) {
        binaryData[i] = i;
      }

      await writer.addFileFromBytes('binary.dat', binaryData);
      await writer.finalize();

      // Verify binary integrity
      final bytes = await tempZipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);

      expect(archive.files[0].content, equals(binaryData));
    });

    test(
      'creates valid ZIP with no compression for already compressed files',
      () async {
        // Note: Current implementation doesn't support per-file compression settings
        // This test verifies that compressed data is stored correctly

        // Simulate already compressed data (e.g., JPEG header)
        final compressedData = Uint8List.fromList([
          0xFF, 0xD8, 0xFF, 0xE0, // JPEG magic bytes
          0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, // JFIF marker
        ]);

        await writer.addFileFromBytes('image.jpg', compressedData);
        await writer.finalize();

        final bytes = await tempZipFile.readAsBytes();
        final archive = ZipDecoder().decodeBytes(bytes, verify: true);

        expect(archive.files[0].content, equals(compressedData));
      },
    );
  });

  group('StreamingZipWriter Large File Tests', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'streaming_zip_large_test_',
      );
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('round-trips a 10 MiB file and checks archive size', () async {
      // Create a 10MB test file
      final testFile = File(path.join(tempDir.path, 'large.dat'));
      const chunkSize = 1024 * 1024; // 1MB chunks
      const totalSize = 10 * chunkSize; // 10MB total

      final sink = testFile.openWrite();
      final chunk = Uint8List(chunkSize);
      for (int i = 0; i < chunk.length; i++) {
        chunk[i] = i % 256;
      }

      for (int i = 0; i < 10; i++) {
        sink.add(chunk);
      }
      await sink.close();

      // Create ZIP with streaming
      final zipFile = File(path.join(tempDir.path, 'large.zip'));
      final writer = StreamingZipWriter(zipFile.path);
      await writer.initialize();

      await writer.addFile('large.dat', testFile);
      await writer.finalize();

      // Verify ZIP file size is reasonable (should be close to original)
      final zipSize = await zipFile.length();
      expect(
        zipSize,
        greaterThan(totalSize * 0.9),
      ); // Allow for some compression
      expect(zipSize, lessThan(totalSize * 1.1)); // But not too much overhead

      // Verify we can read it back
      final bytes = await zipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);
      expect(archive.files[0].size, equals(totalSize));
      expect(archive.files[0].content, equals(await testFile.readAsBytes()));
    });
  });
}
