import 'dart:js_interop';

@JS('window.open')
external JSAny? _windowOpen(String url, String target, String features);

bool openWhatsAppUri(Uri uri) {
  if (uri.scheme != 'https' || uri.host != 'wa.me') {
    return false;
  }
  try {
    _windowOpen(uri.toString(), '_blank', 'noopener,noreferrer');
    return true;
  } catch (_) {
    return false;
  }
}
