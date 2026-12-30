import 'dart:io';
import 'dart:typed_data';

import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';

/// PDF 本体の置き場。スマホ・PC ではアプリの領域のファイル。
class BlobStore {
  /// ファイルとして置くか
  static const files = true;
  BlobStore._(this._dir);
  final Directory _dir;

  static Future<BlobStore> open() async {
    final root = Directory('${(await getApplicationSupportDirectory()).path}/parapara');
    final dir = Directory('${root.path}/pdf');
    await dir.create(recursive: true);
    Hive.init(root.path);
    return BlobStore._(dir);
  }

  File _f(String id) => File('${_dir.path}/$id.pdf');
  Future<void> put(String id, Uint8List bytes) async {
    // 中身の変わらない置き場なので、同じ物があれば書かない（開いている最中のこともある）
    if (await _f(id).exists() && await _f(id).length() == bytes.length) return;
    // 途中で落ちても壊れたファイルを残さないよう、別名で書いてから置き換える
    final tmp = File('${_dir.path}/$id.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(_f(id).path);
  }

  Future<Uint8List?> get(String id) async => await _f(id).exists() ? _f(id).readAsBytes() : null;
  Future<String?> path(String id) async => await _f(id).exists() ? _f(id).path : null;
  Future<void> delete(String id) async {
    try {
      if (await _f(id).exists()) await _f(id).delete();
    } on FileSystemException {/* まだ開いている。次の片付けで消える */}
  }

  Future<List<String>> ids() async => [
        await for (final e in _dir.list())
          if (e.path.endsWith('.pdf')) e.uri.pathSegments.last.replaceAll('.pdf', '')
      ];
}

Future<int> fileLength(String path) => File(path).length();
