import 'dart:typed_data';

/// Non-web stub for triggering a ZIP archive download.
Future<void> triggerBackupArchiveDownload(
  String filename,
  Uint8List bytes,
) async {
  throw UnsupportedError(
    'Direct browser file download is supported only on the web platform.',
  );
}
