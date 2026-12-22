import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';

import 'models.dart';

class _Open {
  _Open(this.doc);
  final Future<PdfDocument> doc;
  int users = 0;
}

/// PDF を開いておく係と、描いたページの画像の置き場。
class PageRenderer {
  PageRenderer(this._read);
  final Future<Uint8List?> Function(String src) _read;

  static const _maxDocs = 6;
  static const _maxBytes = 220 << 20;
  static const thumbWidth = 240;

  final LinkedHashMap<String, _Open> _docs = LinkedHashMap();
  final LinkedHashMap<String, ui.Image> _images = LinkedHashMap();
  final Map<String, Future<ui.Image?>> _busy = {};
  final Map<String, List<PdfPageText>> _text = {};
  int _bytes = 0;

  /// [src] を開いて [use] に渡す。使っている間は閉じない。
  Future<T> withDoc<T>(String src, Future<T> Function(PdfDocument d) use) async {
    var o = _docs.remove(src);
    o ??= _Open(() async {
      final b = await _read(src);
      if (b == null) throw StateError('保存した PDF が見つかりません');
      return PdfDocument.openData(b, sourceName: src);
    }());
    _docs[src] = o;
    o.users++;
    try {
      return await use(await o.doc);
    } catch (_) {
      if (o.users == 1) _docs.remove(src);
      rethrow;
    } finally {
      o.users--;
      _trimDocs();
    }
  }

  void _trimDocs() {
    for (final k in _docs.keys.toList()) {
      if (_docs.length <= _maxDocs) return;
      if (_docs[k]!.users > 0) continue;
      unawaited(_docs.remove(k)!.doc.then((d) => d.dispose()));
    }
  }

  static String _key(PageRef p, int w) => '${p.src}/${p.index}/$w';

  /// すでにある画像（写しを返す。使い終わったら dispose）
  ui.Image? peek(PageRef p, int width) {
    final k = _key(p, width);
    final i = _images.remove(k);
    if (i == null) return null;
    _images[k] = i;
    return i.clone();
  }

  Future<ui.Image?> image(PageRef p, int width) async {
    final k = _key(p, width);
    final hit = peek(p, width);
    if (hit != null) return hit;
    await (_busy[k] ??= _draw(p, width, k).whenComplete(() {
      // 波かっこで包む。矢印の形だと remove が返す「自分自身」を待ってしまい、終わらなくなる
      _busy.remove(k);
    }));
    return peek(p, width);
  }

  Future<ui.Image?> _draw(PageRef p, int width, String k) => withDoc(p.src, (d) async {
        final h = width * p.height / p.width;
        // Web ではワーカーが作った画像をそのまま受け取れる、表示用の口を使う
        final img = await d.pages[p.index].renderForDisplay(
          fullWidth: width.toDouble(),
          fullHeight: h,
          backgroundColor: 0xffffffff,
        );
        if (img == null) return null;
        _images[k] = img;
        _bytes += img.width * img.height * 4;
        while (_bytes > _maxBytes && _images.length > 1) {
          final old = _images.remove(_images.keys.first)!;
          _bytes -= old.width * old.height * 4;
          old.dispose();
        }
        return img;
      });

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

  void forget(String src) {
    _text.remove(src);
    final o = _docs.remove(src);
    if (o != null) unawaited(o.doc.then((d) => d.dispose(), onError: (_) {}));
  }
}
