import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Loads the generated A4 HTML document into a hidden iframe, invokes the
/// browser print dialog (supporting direct A4 printing or "Save as PDF"),
/// and cleans up the iframe and object URL afterwards.
Future<bool> triggerBrowserPrintHtml(String html) async {
  final body = web.document.body;
  if (body == null) return false;

  final blob = web.Blob(
    <JSAny>[html.toJS].toJS,
    web.BlobPropertyBag(type: 'text/html;charset=utf-8'),
  );
  final objectUrl = web.URL.createObjectURL(blob);

  final iframe = web.HTMLIFrameElement()
    ..style.position = 'fixed'
    ..style.right = '0'
    ..style.bottom = '0'
    ..style.width = '0'
    ..style.height = '0'
    ..style.border = '0'
    ..style.visibility = 'hidden';

  var cleaned = false;
  void cleanup() {
    if (cleaned) return;
    cleaned = true;
    iframe.remove();
    web.URL.revokeObjectURL(objectUrl);
  }

  final completer = Completer<bool>();
  iframe.addEventListener(
    'load',
    ((web.Event _) {
      try {
        final win = iframe.contentWindow;
        if (win == null) {
          cleanup();
          if (!completer.isCompleted) completer.complete(false);
          return;
        }
        win.focus();
        win.print();
        if (!completer.isCompleted) completer.complete(true);
        // Delay cleanup so browser print preview keeps access to the frame.
        Timer(const Duration(seconds: 60), cleanup);
      } catch (_) {
        cleanup();
        if (!completer.isCompleted) completer.complete(false);
      }
    }).toJS,
  );

  iframe.addEventListener(
    'error',
    ((web.Event _) {
      cleanup();
      if (!completer.isCompleted) completer.complete(false);
    }).toJS,
  );

  iframe.src = objectUrl;
  body.append(iframe);

  return completer.future.timeout(
    const Duration(seconds: 10),
    onTimeout: () {
      cleanup();
      return false;
    },
  );
}
