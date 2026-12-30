import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'models.dart';

/// 調べる PDF の中身。メモリの上の物と、ファイルの物がある
abstract interface class PdfBytes {
  int get length;
  int operator [](int i);
  Uint8List range(int a, int z);
}

class _MemoryBytes implements PdfBytes {
  const _MemoryBytes(this._b);
  final Uint8List _b;
  @override
  int get length => _b.length;
  @override
  int operator [](int i) => _b[i];
  @override
  Uint8List range(int a, int z) => Uint8List.sublistView(_b, a, z);
}

/// PDFium が書いた PDF の後ろに、手書きと付箋を足す（追記更新）。
/// ページを画像にしないので、文字の選択・検索・拡大はもとのまま残る。
///
/// 読むのは PDFium の出力だけなので、昔ながらの xref 表を前提にしている。
class PdfOverlay {
  PdfOverlay(this._b);
  final PdfBytes _b;
  final Map<int, int> _offsets = {};
  late int _size;
  late int _startXref;
  late Map<String, String> _trailer;

  /// [rotation] は各ページの向き（0〜3、時計回りに 90 度ずつ）は PDF から読む。
  static Uint8List apply(Uint8List pdf, List<PageRef> pages, {required int Function(int noteColor) noteRgb}) {
    final t = tail(_MemoryBytes(pdf), pages, noteRgb: noteRgb);
    return t.isEmpty ? pdf : (BytesBuilder(copy: false)..add(pdf)..add(t)).takeBytes();
  }

  /// [pdf] の後ろに足す分だけを返す。足す物がなければ空
  static Uint8List tail(PdfBytes pdf, List<PageRef> pages, {required int Function(int noteColor) noteRgb}) {
    if (pages.every((p) => p.ink.isEmpty && p.notes.isEmpty)) return Uint8List(0);
    return PdfOverlay(pdf)._tail(pages, noteRgb);
  }

  // ---- 読む ----

  static bool _ws(int c) => c == 32 || c == 10 || c == 13 || c == 9 || c == 12 || c == 0;
  static bool _delim(int c) => _ws(c) || '()<>[]{}/%'.codeUnits.contains(c);

  int _skip(int i) {
    while (i < _b.length) {
      if (_ws(_b[i])) {
        i++;
      } else if (_b[i] == 0x25) {
        while (i < _b.length && _b[i] != 10 && _b[i] != 13) {
          i++;
        }
      } else {
        break;
      }
    }
    return i;
  }

  String _str(int a, int z) => latin1.decode(_b.range(a, z));

  /// i から始まる値 1 つの終わり
  int _end(int i) {
    final c = _b[i];
    if (c == 0x28) {
      var d = 0;
      for (; i < _b.length; i++) {
        if (_b[i] == 0x5c) {
          i++;
        } else if (_b[i] == 0x28) {
          d++;
        } else if (_b[i] == 0x29 && --d == 0) {
          return i + 1;
        }
      }
      throw const FormatException('文字列が閉じていません');
    }
    if (c == 0x5b || (c == 0x3c && _b[i + 1] == 0x3c)) {
      final dict = c == 0x3c;
      i += dict ? 2 : 1;
      while (true) {
        i = _skip(i);
        if (dict ? (_b[i] == 0x3e && _b[i + 1] == 0x3e) : _b[i] == 0x5d) return i + (dict ? 2 : 1);
        i = _end(i);
      }
    }
    if (c == 0x3c) {
      while (_b[i] != 0x3e) {
        i++;
      }
      return i + 1;
    }
    i++;
    while (i < _b.length && !_delim(_b[i])) {
      i++;
    }
    return i;
  }

  static final _ref = RegExp(r'^(\d+)\s+\d+\s+R$');

  Map<String, String> _dict(int i) {
    i = _skip(i);
    if (_b[i] != 0x3c || _b[i + 1] != 0x3c) throw const FormatException('辞書ではありません');
    i += 2;
    final m = <String, String>{};
    while (true) {
      i = _skip(i);
      if (_b[i] == 0x3e) return m;
      final ke = _end(i);
      final key = _str(i, ke);
      final vs = _skip(ke);
      var ve = _end(vs);
      // 「12 0 R」は 3 語で 1 つの値
      if (_b[vs] >= 0x30 && _b[vs] <= 0x39) {
        final a = _skip(ve), ae = _end(a), r = _skip(ae);
        if (r < _b.length && _b[r] == 0x52 && _delim(_b[r + 1])) {
          if (RegExp(r'^\d+$').hasMatch(_str(a, ae))) ve = r + 1;
        }
      }
      m[key] = _str(vs, ve);
      i = ve;
    }
  }

  int _body(int obj) {
    final o = _offsets[obj];
    if (o == null) throw FormatException('オブジェクト $obj がありません');
    var i = _end(_skip(o)); // 番号
    i = _end(_skip(i)); // 世代
    i = _end(_skip(i)); // obj
    return _skip(i);
  }

  int? _refOf(String? raw) {
    final m = raw == null ? null : _ref.firstMatch(raw.trim());
    return m == null ? null : int.parse(m[1]!);
  }

  /// 参照なら中身の文字列、そうでなければそのまま
  String? _resolve(String? raw) {
    final r = _refOf(raw);
    if (r == null) return raw;
    final i = _body(r);
    return _str(i, _end(i));
  }

  static Map<String, String> _parse(String? raw) =>
      raw == null ? {} : PdfOverlay(_MemoryBytes(latin1.encode('$raw ')))._dict(0);

  void _load() {
    final tail = _str(_b.length > 2048 ? _b.length - 2048 : 0, _b.length);
    _startXref = int.parse(RegExp(r'startxref\s+(\d+)').allMatches(tail).last[1]!);
    int? at = _startXref;
    Map<String, String>? first;
    while (at != null) {
      var i = _skip(at);
      if (_b[i] != 0x78) throw const FormatException('xref 表がありません');
      i = _skip(_end(i));
      while (_b[i] != 0x74) {
        final se = _end(i);
        final start = int.parse(_str(i, se));
        final cs = _skip(se), ce = _end(cs);
        final count = int.parse(_str(cs, ce));
        i = _skip(ce);
        for (var k = 0; k < count; k++) {
          final oe = _end(i), gs = _skip(oe), ge = _end(gs), fs = _skip(ge);
          if (_b[fs] == 0x6e) _offsets.putIfAbsent(start + k, () => int.parse(_str(i, oe)));
          i = _skip(fs + 1);
        }
      }
      final t = _dict(_end(i));
      first ??= t;
      at = t['/Prev'] == null ? null : int.parse(t['/Prev']!);
    }
    _trailer = first!;
    _size = int.parse(_trailer['/Size']!);
  }

  static List<int> _refs(String array) => [for (final m in RegExp(r'(\d+)\s+\d+\s+R').allMatches(array)) int.parse(m[1]!)];

  /// ページの順に（番号, 辞書）。箱や資源は親から受け継ぐ。
  List<(int, Map<String, String>)> _pages() {
    final out = <(int, Map<String, String>)>[];
    void walk(int n, Map<String, String> from) {
      final d = _dict(_body(n));
      final inherit = {
        ...from,
        for (final k in const ['/Resources', '/MediaBox', '/CropBox', '/Rotate'])
          if (d[k] != null) k: d[k]!,
      };
      if (d['/Kids'] != null) {
        for (final k in _refs(_resolve(d['/Kids'])!)) {
          walk(k, inherit);
        }
      } else {
        out.add((n, {...inherit, ...d}));
      }
    }

    walk(_refOf(_dict(_body(_refOf(_trailer['/Root'])!))['/Pages'])!, const {});
    return out;
  }

  // ---- 書く ----

  static String _n(double v) => v.toStringAsFixed(2);
  static String _c(double v) => v.toStringAsFixed(4); // 色は 256 段がずれない桁で

  static List<double> _box(String raw) =>
      [for (final m in RegExp(r'-?\d*\.?\d+').allMatches(raw)) double.parse(m[0]!)];

  Uint8List _tail(List<PageRef> pages, int Function(int) noteRgb) {
    _load();
    final real = _pages();
    if (real.length != pages.length) throw FormatException('ページ数が合いません（${real.length} / ${pages.length}）');
    final out = BytesBuilder(copy: false);
    final added = <int, int>{};
    var next = _size;
    void obj(int n, String body, [List<int>? stream]) {
      added[n] = _b.length + out.length;
      out.add(latin1.encode('\n$n 0 obj\n'));
      // 位置は「番号」の先頭
      added[n] = added[n]! + 1;
      out.add(latin1.encode(body));
      if (stream != null) {
        out.add(latin1.encode('\nstream\n'));
        out.add(stream);
        out.add(latin1.encode('\nendstream'));
      }
      out.add(latin1.encode('\nendobj\n'));
    }

    final gsPen = next++, gsMarker = next++, save = next++;
    obj(gsPen, '<</Type/ExtGState/CA 1/BM/Normal>>');
    obj(gsMarker, '<</Type/ExtGState/CA $markerAlpha/BM/Multiply>>');
    obj(save, '<</Length 2>>', latin1.encode('q\n'));

    for (var i = 0; i < pages.length; i++) {
      final p = pages[i];
      if (p.ink.isEmpty && p.notes.isEmpty) continue;
      final (num_, d) = real[i];
      var box = _box(_resolve(d['/CropBox'] ?? d['/MediaBox'])!);
      final media = _box(_resolve(d['/MediaBox'])!);
      // 切り抜きの箱がはみ出していたら、用紙の箱に収める
      double lo(int k) => box[k] < box[k + 2] ? box[k] : box[k + 2];
      double hi(int k) => box[k] < box[k + 2] ? box[k + 2] : box[k];
      var b2 = [lo(0), lo(1), hi(0), hi(1)];
      box = media;
      final m2 = [lo(0), lo(1), hi(0), hi(1)];
      b2 = [
        b2[0] > m2[0] ? b2[0] : m2[0],
        b2[1] > m2[1] ? b2[1] : m2[1],
        b2[2] < m2[2] ? b2[2] : m2[2],
        b2[3] < m2[3] ? b2[3] : m2[3],
      ];
      final [x0, y0, x1, y1] = b2;
      final rot = (((int.tryParse(_resolve(d['/Rotate']) ?? '0') ?? 0) ~/ 90) % 4 + 4) % 4;
      Offset at(Offset q) => switch (rot) {
            0 => Offset(x0 + q.dx, y1 - q.dy),
            1 => Offset(x0 + q.dy, y0 + q.dx),
            2 => Offset(x1 - q.dx, y0 + q.dy),
            _ => Offset(x1 - q.dy, y1 - q.dx),
          };

      if (p.ink.isNotEmpty) {
        final s = StringBuffer('\nQ\nq\n1 J 1 j\n');
        // マーカーを先に置き、ペンの線を上にする（画面と同じ順）
        for (final st in [...p.ink.where((e) => e.tool == InkTool.marker), ...p.ink.where((e) => e.tool == InkTool.pen)]) {
          double ch(int shift) => ((st.color >> shift) & 0xff) / 255;
          s.write('${st.tool == InkTool.marker ? '/PPm' : '/PPn'} gs ${_c(ch(16))} ${_c(ch(8))} ${_c(ch(0))} RG ${_n(st.width)} w\n');
          final q = [for (final o in st.points) at(o)];
          s.write('${_n(q.first.dx)} ${_n(q.first.dy)} m\n');
          if (q.length < 3) {
            s.write('${_n(q.last.dx)} ${_n(q.last.dy)} l\n');
          } else {
            var a = q.first;
            for (var k = 1; k < q.length - 1; k++) {
              final c = q[k], z = k == q.length - 2 ? q.last : (q[k] + q[k + 1]) / 2;
              final c1 = a + (c - a) * (2 / 3), c2 = z + (c - z) * (2 / 3);
              s.write('${_n(c1.dx)} ${_n(c1.dy)} ${_n(c2.dx)} ${_n(c2.dy)} ${_n(z.dx)} ${_n(z.dy)} c\n');
              a = z;
            }
          }
          s.write('S\n');
        }
        s.write('Q\n');
        final body = latin1.encode(s.toString());
        final draw = next++;
        obj(draw, '<</Length ${body.length}>>', body);
        final raw = d['/Contents'];
        final inner = raw == null
            ? ''
            : (_resolve(raw)!.startsWith('[') ? _resolve(raw)!.substring(1, _resolve(raw)!.length - 1) : raw);
        d['/Contents'] = '[$save 0 R $inner $draw 0 R]';
        final res = _parse(_resolve(d['/Resources']));
        final gs = _parse(_resolve(res['/ExtGState']));
        gs['/PPn'] = '$gsPen 0 R';
        gs['/PPm'] = '$gsMarker 0 R';
        res['/ExtGState'] = _write(gs);
        d['/Resources'] = _write(res);
      }

      if (p.notes.isNotEmpty) {
        final ids = <int>[];
        for (final n in p.notes) {
          final c = noteRgb(n.color);
          final a = at(n.at), z = at(n.at + const Offset(20, 20));
          final l = a.dx < z.dx ? a.dx : z.dx, r = a.dx < z.dx ? z.dx : a.dx;
          final bt = a.dy < z.dy ? a.dy : z.dy, tp = a.dy < z.dy ? z.dy : a.dy;
          final id = next++;
          ids.add(id);
          obj(
              id,
              '<</Type/Annot/Subtype/Text/Name/Note/F 28/Open false'
              '/Rect[${_n(l)} ${_n(bt)} ${_n(r)} ${_n(tp)}]'
              '/C[${_c((c >> 16 & 255) / 255)} ${_c((c >> 8 & 255) / 255)} ${_c((c & 255) / 255)}]'
              '/Contents<${_utf16(n.text)}>>>');
        }
        final old = _resolve(d['/Annots']);
        final inner = old == null || !old.startsWith('[') ? '' : old.substring(1, old.length - 1);
        d['/Annots'] = '[$inner ${ids.map((e) => '$e 0 R').join(' ')}]';
      }
      obj(num_, _write(d));
    }

    // 追記分の xref
    final xref = _b.length + out.length + 1;
    final t = StringBuffer('\nxref\n');
    final keys = added.keys.toList()..sort();
    for (final k in keys) {
      t.write('$k 1\n${added[k]!.toString().padLeft(10, '0')} 00000 n \n');
    }
    final tr = {..._trailer, '/Size': '$next', '/Prev': '$_startXref'};
    t.write('trailer\n${_write(tr)}\nstartxref\n$xref\n%%EOF\n');
    out.add(latin1.encode(t.toString()));
    return out.takeBytes();
  }

  static String _write(Map<String, String> d) => '<<${d.entries.map((e) => '${e.key} ${e.value}').join('\n')}>>';

  static String _utf16(String s) =>
      'FEFF${s.replaceAll('\n', '\r').codeUnits.map((c) => c.toRadixString(16).padLeft(4, '0')).join()}';
}

/// マーカーの濃さ（画面と書き出しで同じ値を使う）
const markerAlpha = 0.45;
