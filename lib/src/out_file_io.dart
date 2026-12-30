import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'pdf_overlay.dart' show PdfBytes;

/// 書き出しの途中のファイル。大きい PDF を丸ごとメモリに載せずに作るために使う。
class OutFile {
  OutFile._(this.path);
  final String path;
  RandomAccessFile? _w;

  static const supported = true;

  /// 前に作った物は、このとき片付ける（共有先のアプリが読み終わる時がわからないため、作った直後には消せない）
  static Future<OutFile> create(String name) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/parapara_out');
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {/* まだ使われている。次に消す */}
    await dir.create(recursive: true);
    return OutFile._('${dir.path}/$name');
  }

  Future<void> add(Uint8List chunk) async => (_w ??= await File(path).open(mode: FileMode.append)).writeFrom(chunk);
  Future<void> clear() async {
    await close();
    if (await File(path).exists()) await File(path).delete();
  }

  Future<void> close() async {
    await _w?.close();
    _w = null;
  }

  Future<int> length() => File(path).length();
  Future<Uint8List> bytes() => File(path).readAsBytes();
  Stream<Uint8List> stream() => File(path).openRead().map((c) => c is Uint8List ? c : Uint8List.fromList(c));

  /// 中身を、必要な所だけ読みながら調べる
  Future<T> look<T>(T Function(PdfBytes b) use) async {
    final f = File(path).openSync();
    try {
      return use(_FileBytes(f));
    } finally {
      f.closeSync();
    }
  }
}

class _FileBytes implements PdfBytes {
  _FileBytes(this._f) : length = _f.lengthSync();
  final RandomAccessFile _f;
  @override
  final int length;
  static const _block = 1 << 16;
  final _cache = <int, Uint8List>{};
  int _at = -1;
  Uint8List _now = Uint8List(0);

  @override
  int operator [](int i) {
    if (i < 0 || i >= length) throw RangeError.index(i, this, null, null, length);
    final k = i ~/ _block;
    if (k != _at) {
      if (_cache.length > 64) _cache.clear();
      _now = _cache[k] ??= (_f..setPositionSync(k * _block)).readSync(_block);
      _at = k;
    }
    return _now[i - k * _block];
  }

  @override
  Uint8List range(int a, int z) => (_f..setPositionSync(a)).readSync(z - a);
}
