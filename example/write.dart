import 'dart:convert';
import 'dart:io';

import 'package:streaming_zip_writer/streaming_zip_writer.dart';

Future<void> main(List<String> args) async {
  final writer = StreamingZipWriter(args.isEmpty ? 'demo.zip' : args.single);
  await writer.initialize();
  try {
    await writer.addFile('docs/README.md', File('README.md'));
    await writer.addFileFromBytes(
      'notes/café.txt',
      utf8.encode('Hello from Dart!\n'),
    );
    await writer.finalize();
    print('Wrote two entries to ${writer.outputPath}');
  } finally {
    await writer.abort();
  }
}
