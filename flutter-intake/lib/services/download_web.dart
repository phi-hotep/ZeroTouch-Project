import 'dart:js_interop';

import 'package:web/web.dart' as web;

void downloadTextFile(
  String fileName,
  String content, {
  String mimeType = 'text/csv',
}) {
  // A UTF-8 BOM so Excel reads accented names correctly.
  final blob = web.Blob(
    ['\uFEFF$content'.toJS].toJS,
    web.BlobPropertyBag(type: '$mimeType;charset=utf-8'),
  );
  final url = web.URL.createObjectURL(blob);
  final anchor = web.HTMLAnchorElement()
    ..href = url
    ..download = fileName
    ..style.display = 'none';
  web.document.body?.append(anchor);
  anchor.click();
  anchor.remove();
  web.URL.revokeObjectURL(url);
}
