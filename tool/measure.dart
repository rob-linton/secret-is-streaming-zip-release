import 'dart:io';
import 'dart:typed_data';

import 'package:streaming_zip_writer/streaming_zip_writer.dart';

/// Run the compiled executable in a fresh process for each input size.
Future<void> main(List<String> args) async {
  const mib = 1024 * 1024;
  final size = int.tryParse(args.single);
  if (size == null || size < 1 || size > 4095) {
    throw ArgumentError('Specify an integer from 1 to 4095 MiB');
  }
  final temp = await Directory.systemTemp.createTemp('streaming_zip_');
  try {
    final source = File('${temp.path}/data');
    final output = File('${temp.path}/out.zip');
    final chunk = Uint8List(mib);
    for (int i = 0; i < chunk.length; i++) {
      chunk[i] = i % 251;
    }
    final file = await source.open(mode: FileMode.write);
    try {
      for (var i = 0; i < size; i++) {
        await file.writeFrom(chunk);
      }
    } finally {
      await file.close();
    }

    final writer = StreamingZipWriter(output.path);
    final timer = Stopwatch()..start();
    await writer.initialize();
    try {
      await writer.addFile('data', source);
      await writer.finalize();
    } finally {
      await writer.abort();
    }
    timer.stop();
    final peak = ProcessInfo.maxRss / mib;
    print(
      'input $size MiB | archive ${await output.length()} bytes | '
      'write ${timer.elapsedMilliseconds} ms | peak RSS ${peak.toStringAsFixed(1)} MiB',
    );
  } finally {
    await temp.delete(recursive: true);
  }
}
