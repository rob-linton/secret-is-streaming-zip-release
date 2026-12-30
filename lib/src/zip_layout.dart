/// The space reserved by a stored archive that uses signed data descriptors.
///
/// Reserve the end record and every central directory entry *before* copying
/// each payload. Even small files can collectively exhaust the offset field.
class ZipLayout {
  static const maxBytes = 0xfffffffe;
  static const maxEntries = 0xfffe;
  static const maxNameBytes = 0xffff;
  static const localHeader = 30;
  static const descriptor = 16;
  static const directoryHeader = 46;
  static const endRecord = 22;

  static void checkAddition({
    required int localBytes,
    required int directoryBytes,
    required int entries,
    required int nameBytes,
    required int payloadBytes,
  }) {
    if (nameBytes > maxNameBytes) {
      throw ArgumentError('Entry name exceeds 65,535 UTF-8 bytes');
    }
    if (entries >= maxEntries) {
      throw UnsupportedError('Entry count would require ZIP64');
    }
    final overhead = localHeader + descriptor + directoryHeader + 2 * nameBytes;
    final available =
        maxBytes - endRecord - directoryBytes - localBytes - overhead;
    if (payloadBytes > available) {
      throw UnsupportedError('Archive would exceed the classic ZIP size cap');
    }
  }
}
