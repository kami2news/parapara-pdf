import 'dart:typed_data';

import 'pdf_overlay.dart' show PdfBytes;

/// ブラウザにはファイルの置き場がないので、書き出しはメモリの上で作る。
class OutFile {
  static const supported = false;
  static Future<OutFile> create(String name) => throw UnsupportedError('OutFile');
  String get path => throw UnsupportedError('OutFile');
  Future<void> add(Uint8List chunk) => throw UnsupportedError('OutFile');
  Future<void> clear() => throw UnsupportedError('OutFile');
  Future<void> close() => throw UnsupportedError('OutFile');
  Future<int> length() => throw UnsupportedError('OutFile');
  Future<Uint8List> bytes() => throw UnsupportedError('OutFile');
  Stream<Uint8List> stream() => throw UnsupportedError('OutFile');
  Future<T> look<T>(T Function(PdfBytes b) use) => throw UnsupportedError('OutFile');
}
