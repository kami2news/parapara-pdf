import 'dart:js_interop';
import 'dart:typed_data';

import 'package:hive_ce/hive.dart';
import 'package:web/web.dart' as web;

/// PDF 本体の置き場。Web ではブラウザの中（IndexedDB）。
class BlobStore {
  /// ファイルとして置くか
  static const files = false;
  BlobStore._(this._box);
  final LazyBox<Uint8List> _box;

  static Future<BlobStore> open() async {
    // 空き容量が減ってもブラウザが勝手に消さないように頼む
    try {
      await web.window.navigator.storage.persist().toDart;
    } catch (_) {/* 対応していないブラウザ */}
    return BlobStore._(await Hive.openLazyBox<Uint8List>('parapara_pdf'));
  }

  Future<void> put(String id, Uint8List bytes) => _box.put(id, bytes);
  Future<Uint8List?> get(String id) => _box.get(id);
  Future<String?> path(String id) async => null;
  Future<void> delete(String id) => _box.delete(id);
  Future<List<String>> ids() async => [for (final k in _box.keys) '$k'];
}

Future<int> fileLength(String path) async => 0;
