// Added standalone regression tests for source aliases, cleanup and Unicode.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:streaming_zip_writer/src/zip_layout.dart';
import 'package:streaming_zip_writer/streaming_zip_writer.dart';
import 'package:test/test.dart';

void main() {
  group('Classic ZIP boundaries without large allocations', () {
    void check({
      int bytes = 0,
      int entries = 0,
      int payload = 0,
      int name = 1,
    }) {
      ZipLayout.checkAddition(
        localBytes: bytes,
        directoryBytes: entries * 47,
        entries: entries,
        nameBytes: name,
        payloadBytes: payload,
      );
    }

    test('reserves both names, the descriptor and the end record', () {
      const payload = 0xfffffffe - (30 + 16 + 46 + 2 + 22);
      check(payload: payload);
      expect(() => check(payload: payload + 1), throwsUnsupportedError);
      expect(() => check(payload: payload, name: 2), throwsUnsupportedError);
    });

    test('includes all previous entries in the capacity check', () {
      const remaining = 0xfffffffe - 116 - 47 - 47;
      check(bytes: 47, entries: 1, payload: remaining);
      expect(
        () => check(bytes: 47, entries: 1, payload: remaining + 1),
        throwsUnsupportedError,
      );
    });

    test('rejects the ZIP64 entry-count sentinel', () {
      check(entries: 65533);
      expect(() => check(entries: 65534), throwsUnsupportedError);
    });

    test('respects the 16-bit filename byte count', () {
      check(name: 65535);
      expect(() => check(name: 65536), throwsArgumentError);
    });
  });

  group('Writer lifecycle and interoperability', () {
    late Directory dir;
    late File output;
    late StreamingZipWriter writer;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('writer_test_');
      output = File('${dir.path}/result.zip');
      writer = StreamingZipWriter(output.path);
    });
    tearDown(() async {
      await writer.abort();
      await dir.delete(recursive: true);
    });

    test('never overwrites existing files', () async {
      await output.writeAsString('keep this');
      await expectLater(
        writer.initialize(),
        throwsA(isA<FileSystemException>()),
      );
      expect(await output.readAsString(), 'keep this');
    });

    test('no writes before opening or after closing', () async {
      await expectLater(writer.finalize(), throwsStateError);
      await writer.initialize();
      await expectLater(writer.initialize(), throwsStateError);
      await writer.finalize();
      await expectLater(
        writer.addFileFromBytes('a', Uint8List(0)),
        throwsStateError,
      );
      await writer.abort();
      expect(await output.length(), 22);
    });

    test('aborting closes and removes partial output', () async {
      await writer.initialize();
      await writer.addFileFromBytes('item', Uint8List(1));
      await writer.abort();
      await writer.abort();
      expect(await output.exists(), isFalse);
    });

    test('a second write cannot interleave with a pending entry', () async {
      await writer.initialize();
      final first = writer.addFileFromBytes('a', Uint8List(42));
      await expectLater(writer.finalize(), throwsStateError);
      await first;
      await writer.finalize();
      expect(ZipDecoder().decodeBytes(await output.readAsBytes()).length, 1);
    });

    test('rejects the archive itself as input', () async {
      await writer.initialize();
      await expectLater(writer.addFile('loop', output), throwsArgumentError);
      expect(await output.exists(), isFalse);
    });

    test(
      'rejects a symbolic link to the archive itself',
      () async {
        await writer.initialize();
        await writer.addFileFromBytes('first', Uint8List(16));
        final alias = Link('${dir.path}/alias.zip');
        await alias.create(output.path);
        await expectLater(
          writer.addFile('loop', File(alias.path)),
          throwsArgumentError,
        );
        expect(await output.exists(), isFalse);
      },
      skip: Platform.isWindows
          ? 'Creating links can require elevated privileges on Windows'
          : false,
    );

    test(
      'streams a symbolic link to a separate regular file',
      () async {
        final source = File('${dir.path}/actual.txt');
        await source.writeAsString('payload');
        final alias = Link('${dir.path}/alias.txt');
        await alias.create(source.path);
        await writer.initialize();
        await writer.addFile('ok', File(alias.path));
        await writer.finalize();
        final archive = ZipDecoder().decodeBytes(
          await output.readAsBytes(),
          verify: true,
        );
        expect(archive.files.single.content, utf8.encode('payload'));
      },
      skip: Platform.isWindows
          ? 'Creating links can require elevated privileges on Windows'
          : false,
    );

    test(
      'a missing input discards earlier entries and closes the writer',
      () async {
        await writer.initialize();
        await writer.addFileFromBytes('first', Uint8List(16));
        await expectLater(
          writer.addFile('absent', File('${dir.path}/missing')),
          throwsArgumentError,
        );
        expect(await output.exists(), isFalse);
        await expectLater(writer.finalize(), throwsStateError);
      },
    );

    test(
      'rejects unpaired surrogates instead of changing the entry name',
      () async {
        await writer.initialize();
        final name = String.fromCharCodes([0x61, 0xd800]);
        await expectLater(
          writer.addFileFromBytes(name, Uint8List(0)),
          throwsArgumentError,
        );
        expect(await output.exists(), isFalse);
      },
    );

    test('preserves UTF-8 names in both headers', () async {
      await writer.initialize();
      const name = 'data/日本語/été.txt';
      await writer.addFileFromBytes(name, utf8.encode('123456789'));
      await writer.finalize();
      final bytes = await output.readAsBytes();
      final data = ByteData.sublistView(bytes);
      final central = data.getUint32(bytes.length - 6, Endian.little);
      expect(data.getUint16(6, Endian.little), 0x0808);
      expect(data.getUint16(central + 8, Endian.little), 0x0808);
      final entry = ZipDecoder().decodeBytes(bytes, verify: true).files.single;
      expect(entry.name, name);
      expect(entry.crc32, 0xcbf43926);
    });

    test('rejects overlong names by encoded byte count', () async {
      await writer.initialize();
      await expectLater(
        writer.addFileFromBytes('é' * 32768, Uint8List(0)),
        throwsArgumentError,
      );
      expect(await output.exists(), isFalse);
    });

    test('rejects duplicate names', () async {
      await writer.initialize();
      await writer.addFileFromBytes('same', Uint8List(0));
      await expectLater(
        writer.addFileFromBytes('same', Uint8List(0)),
        throwsArgumentError,
      );
      expect(await output.exists(), isFalse);
    });

    test('rejects empty, absolute and ambiguous paths', () async {
      for (final name in [
        '',
        '/out',
        '../out',
        'a//b',
        'a/./b',
        'C:/out',
        r'a\b',
        'a\x00b',
      ]) {
        final candidate = StreamingZipWriter(output.path);
        await candidate.initialize();
        await expectLater(
          candidate.addFileFromBytes(name, Uint8List(0)),
          throwsArgumentError,
        );
        expect(await output.exists(), isFalse);
      }
    });
  });
}
