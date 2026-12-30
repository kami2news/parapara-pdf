import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

import 'blob_store.dart' show fileLength;
import 'models.dart';

class _Open {
  _Open(this.doc);
  final Future<PdfDocument> doc;
  int users = 0;

  /// PDF の大きさ。ファイルから直に読んでいても、描いた分は PDFium の中にたまるので数える
  int bytes = 0;

  /// ファイルから直に読んでいるか。すぐ開き直せる
  bool file = false;
  int drawn = 0;
}

/// 急ぐ順。大きいほど先に描く
enum Rank { warm, ahead, small, sharp, now }

class _Job {
  _Job(this.page, this.width, this.rank, this.order);
  final PageRef page;
  final int width;
  Rank rank;
  int order;
  bool cover = false;
  final wanted = <bool Function()>[];
  final done = Completer<void>();
}

/// PDF を開いておく係と、描いたページの画像の置き場。
///
/// 描くのは 1 枚ずつ。いま見えている物を先に描き、待っている間に見えなくなった物は描かずに捨てる。
class PageRenderer {
  PageRenderer(this._read, {this.pathOf, this.loadCover, this.saveCover});
  final Future<Uint8List?> Function(String src) _read;

  /// ファイルとして置いてあるなら、その場所。中身をメモリに載せずに開ける
  final Future<String?> Function(String src)? pathOf;

  /// 本棚に出す表紙の絵の控え。PDF を開かずに本棚を出すために使う
  final Future<Uint8List?> Function(String key)? loadCover;
  final Future<void> Function(String key, Uint8List png)? saveCover;

  static final _phone = defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;
  static const _maxDocs = 6;

  /// ファイルの PDF は、これだけ描いたら開き直して、PDFium にたまった分を捨てる
  static const _refresh = 12;

  /// メモリに載せておく PDF の合計。いま使っている 1 冊は、これを超えても閉じない
  static final _maxDocBytes = (_phone ? 48 : 128) << 20;
  static final _maxBytes = (_phone ? 96 : 180) << 20;
  static const thumbWidth = 240;

  /// 先に作っておく小さい絵の枚数。置き場の 1/3 までにして、見ているページの絵を追い出さない
  static final warmPages = _maxBytes ~/ 3 ~/ (thumbWidth * thumbWidth * 1.41 * 4).ceil();

  /// 本棚の表紙の絵の幅。横長の物は、同じ高さに並べると大きく映る
  static int coverWidth(PageRef p) => p.width > p.height ? 768 : 512;

  /// これより細かくは描かない。拡大したときの 1 枚が大きくなりすぎるのを防ぐ
  static final maxWidth = _phone ? 2048 : 3072;

  final LinkedHashMap<String, _Open> _docs = LinkedHashMap();
  final LinkedHashMap<String, ui.Image> _images = LinkedHashMap();
  final Map<String, _Job> _jobs = {};
  final Map<String, List<PdfPageText>> _text = {};
  int _bytes = 0, _order = 0;
  bool _drawing = false;

  @visibleForTesting
  int get imageBytes => _bytes;
  @visibleForTesting
  int drawn = 0;

  /// [src] を開いて [use] に渡す。使っている間は閉じない。
  Future<T> withDoc<T>(String src, Future<T> Function(PdfDocument d) use) async {
    var o = _docs.remove(src);
    if (o == null) {
      // 先に空けてから開く。大きい本を 2 冊同時に抱えないようにする
      _trimDocs(room: true);
      late final _Open n;
      n = _Open(Future(() async {
        final path = await pathOf?.call(src);
        if (path != null) {
          n
            ..file = true
            ..bytes = await fileLength(path);
          return PdfDocument.openFile(path);
        }
        final b = await _read(src);
        if (b == null) throw StateError('保存した PDF が見つかりません');
        n.bytes = b.length;
        // 写しを作らずに渡す。渡した後の b は使えない
        return PdfDocument.openData(b, sourceName: src, allowDataOwnershipTransfer: true);
      }));
      o = n;
    }
    _docs[src] = o;
    o.users++;
    try {
      return await use(await o.doc);
    } catch (_) {
      if (o.users == 1 && identical(_docs[src], o)) {
        _docs.remove(src);
        unawaited(o.doc.then((d) => d.dispose(), onError: (_) {}));
      }
      rethrow;
    } finally {
      o.users--;
      if (o.file && ++o.drawn >= _refresh && o.users == 0 && identical(_docs[src], o)) {
        _docs.remove(src);
        unawaited(o.doc.then((d) => d.dispose(), onError: (_) {}));
      }
      _trimDocs();
    }
  }

  void _trimDocs({bool room = false}) {
    final keys = _docs.keys.toList();
    var bytes = _docs.values.fold(0, (n, o) => n + o.bytes), count = _docs.length;
    for (final (i, k) in keys.indexed) {
      // いちばん新しい 1 冊は、大きくても開いておく（次の本を開くときは空ける）
      final newest = i == keys.length - 1 && !room;
      if (newest || (count <= _maxDocs - (room ? 1 : 0) && bytes <= (room ? _maxDocBytes ~/ 2 : _maxDocBytes))) return;
      final o = _docs[k]!;
      if (o.users > 0) continue;
      _docs.remove(k);
      count--;
      bytes -= o.bytes;
      unawaited(o.doc.then((d) => d.dispose(), onError: (_) {}));
    }
  }

  static String _key(PageRef p, int w) => '${p.src}/${p.index}/$w';
  static String coverKey(PageRef p) => '${p.src}_${p.index}';

  /// すでにある画像（写しを返す。使い終わったら dispose）
  ui.Image? peek(PageRef p, int width) {
    final k = _key(p, width);
    final i = _images.remove(k);
    if (i == null) return null;
    _images[k] = i;
    return i.clone();
  }

  /// 本棚の表紙。控えがあれば、PDF を開かずに返す
  Future<ui.Image?> cover(PageRef p, {bool Function()? wanted}) => image(p, coverWidth(p), wanted: wanted, cover: true);

  /// [wanted] が false を返すようになったら、描かずに null を返す
  Future<ui.Image?> image(PageRef p, int width, {Rank rank = Rank.now, bool Function()? wanted, bool cover = false}) async {
    final hit = peek(p, width);
    if (hit != null) return hit;
    final j = _jobs.putIfAbsent(_key(p, width), () => _Job(p, width, rank, 0));
    if (rank.index >= j.rank.index) {
      j
        ..rank = rank
        ..order = ++_order;
    }
    if (cover) j.cover = true;
    j.wanted.add(wanted ?? () => true);
    unawaited(_pump());
    await j.done.future;
    return peek(p, width);
  }

  Future<void> _pump() async {
    if (_drawing) return;
    _drawing = true;
    try {
      while (_jobs.isNotEmpty) {
        MapEntry<String, _Job>? next;
        for (final e in _jobs.entries.toList()) {
          final j = e.value;
          if (!j.wanted.any((f) => f())) {
            _jobs.remove(e.key);
            j.done.complete();
            continue;
          }
          final n = next?.value;
          if (n == null || j.rank.index > n.rank.index || (j.rank == n.rank && j.order > n.order)) next = e;
        }
        if (next == null) break;
        final j = next.value;
        try {
          await _draw(j, next.key);
          _jobs.remove(next.key);
          j.done.complete();
        } catch (e, s) {
          _jobs.remove(next.key);
          j.done.completeError(e, s);
        }
      }
    } finally {
      _drawing = false;
    }
  }

  void _keep(String k, ui.Image img) {
    final old = _images.remove(k);
    if (old != null) {
      _bytes -= old.width * old.height * 4;
      old.dispose();
    }
    _images[k] = img;
    _bytes += img.width * img.height * 4;
    _trimImages(_maxBytes);
  }

  void _trimImages(int max) {
    while (_bytes > max && _images.length > 1) {
      final old = _images.remove(_images.keys.first)!;
      _bytes -= old.width * old.height * 4;
      old.dispose();
    }
  }

  Future<void> _draw(_Job j, String k) async {
    final p = j.page, width = j.width;
    if (_images.containsKey(k)) return;
    final cover = j.cover ? coverKey(p) : null;
    if (cover != null) {
      final b = await loadCover?.call(cover);
      if (b != null) {
        try {
          final codec = await ui.instantiateImageCodec(b);
          final img = (await codec.getNextFrame()).image;
          codec.dispose();
          return _keep(k, img);
        } catch (_) {/* 壊れた控えは、描き直す */}
      }
    }
    await withDoc(p.src, (d) async {
      final h = width * p.height / p.width;
      // Web ではワーカーが作った画像をそのまま受け取れる、表示用の口を使う
      final img = await d.pages[p.index].renderForDisplay(fullWidth: width.toDouble(), fullHeight: h, backgroundColor: 0xffffffff);
      drawn++;
      if (img == null) return;
      final copy = cover == null || saveCover == null ? null : img.clone();
      _keep(k, img);
      if (copy != null) {
        try {
          final b = await copy.toByteData(format: ui.ImageByteFormat.png);
          if (b != null) await saveCover!(cover!, b.buffer.asUint8List(b.offsetInBytes, b.lengthInBytes));
        } catch (_) {/* 控えが残せなくても、次に描き直すだけ */} finally {
          copy.dispose();
        }
      }
    });
  }

  /// メモリが足りないと端末に言われたとき。見えている分のほかを手放す
  void relax() {
    _trimImages(_maxBytes ~/ 8);
    for (final k in _docs.keys.toList()) {
      final o = _docs[k]!;
      if (o.users > 0 || k == _docs.keys.last) continue;
      _docs.remove(k);
      unawaited(o.doc.then((d) => d.dispose(), onError: (_) {}));
    }
    _text.clear();
  }

  /// ページの文字（検索用）
  Future<PdfPageText?> text(PageRef p) => withDoc(p.src, (d) async {
        final cache = _text[p.src] ??= [];
        for (final t in cache) {
          if (t.pageNumber == p.index + 1) return t;
        }
        final t = await d.pages[p.index].loadStructuredText();
        cache.add(t);
        return t;
      });

  /// 文字の範囲を、ページの左上を原点にした四角にする
  Future<List<ui.Rect>> rects(PageRef p, int start, int end) => withDoc(p.src, (d) async {
        final t = await text(p);
        if (t == null) return const [];
        final page = d.pages[p.index];
        final out = <ui.Rect>[];
        for (var i = start; i < end && i < t.charRects.length; i++) {
          final r = t.charRects[i].toRect(page: page);
          if (r.isEmpty) continue;
          // 同じ行の隣の字はつなげる
          if (out.isNotEmpty && (out.last.center.dy - r.center.dy).abs() < r.height / 2 && r.left - out.last.right < r.height) {
            out[out.length - 1] = out.last.expandToInclude(r);
          } else {
            out.add(r);
          }
        }
        return out;
      });

  Future<void> forget(String src) async {
    _text.remove(src);
    await _docs.remove(src)?.doc.then((d) => d.dispose(), onError: (_) {});
  }
}
