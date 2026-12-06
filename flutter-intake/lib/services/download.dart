/// Saves a text file in the browser (web build). Other platforms (the test VM)
/// get a stub that throws [UnsupportedError].
library;

export 'download_stub.dart' if (dart.library.js_interop) 'download_web.dart';
