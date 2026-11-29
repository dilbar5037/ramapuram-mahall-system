import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Triggers a local browser file download for the generated ZIP archive.
Future<void> triggerBackupArchiveDownload(
  String filename,
  Uint8List bytes,
) async {
  final blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'application/zip'),
  );
  final objectUrl = web.URL.createObjectURL(blob);
  final anchor = web.HTMLAnchorElement()
    ..href = objectUrl
    ..download = filename
    ..style.display = 'none';

  final body = web.document.body;
  if (body == null) {
    web.URL.revokeObjectURL(objectUrl);
    throw StateError('Document body is unavailable for download preparation.');
  }

  body.append(anchor);
  try {
    anchor.click();
  } finally {
    anchor.remove();
    web.URL.revokeObjectURL(objectUrl);
  }
}
