import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Offset;

final _rnd = math.Random();
String newId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_rnd.nextInt(1 << 30).toRadixString(36)}';

enum InkTool { pen, marker }

/// 1 本の線。座標はページの左上を原点にした pt（表示の向き）。
class Stroke {
  const Stroke({required this.tool, required this.color, required this.width, required this.points});
  final InkTool tool;
  final int color; // AARRGGBB
  final double width; // pt
  final List<Offset> points;

  Map<String, Object?> toJson() => {
        't': tool.index,
        'c': color,
        'w': width,
        'p': [for (final p in points) ...[(p.dx * 10).round(), (p.dy * 10).round()]],
      };

  factory Stroke.fromJson(Map<String, Object?> j) {
    final p = (j['p']! as List).cast<num>();
    return Stroke(
      tool: InkTool.values[j['t']! as int],
      color: j['c']! as int,
      width: (j['w']! as num).toDouble(),
      points: [for (var i = 0; i + 1 < p.length; i += 2) Offset(p[i] / 10, p[i + 1] / 10)],
    );
  }

  /// 線のどこかが [at] から [radius] 以内にあるか（消しゴム用）
  bool hit(Offset at, double radius) {
    final r = radius + width / 2;
    if (points.length == 1) return (points.first - at).distance <= r;
    for (var i = 0; i + 1 < points.length; i++) {
      final a = points[i], d = points[i + 1] - a;
      final l2 = d.distanceSquared;
      final t = l2 == 0 ? 0.0 : (((at - a).dx * d.dx + (at - a).dy * d.dy) / l2).clamp(0.0, 1.0);
      if ((a + d * t - at).distance <= r) return true;
    }
    return false;
  }
}

/// 付箋。[color] は noteColors の番号。
class Note {
  const Note({required this.id, required this.at, this.color = 0, this.text = ''});
  final String id;
  final Offset at;
  final int color;
  final String text;

  Note copyWith({Offset? at, int? color, String? text}) =>
      Note(id: id, at: at ?? this.at, color: color ?? this.color, text: text ?? this.text);

  Map<String, Object?> toJson() => {'i': id, 'x': at.dx, 'y': at.dy, 'c': color, 's': text};
  factory Note.fromJson(Map<String, Object?> j) => Note(
        id: j['i']! as String,
        at: Offset((j['x']! as num).toDouble(), (j['y']! as num).toDouble()),
        color: j['c']! as int,
        text: j['s']! as String,
      );
}

/// 書類の 1 ページ。どのページも「保存した PDF（src）の何ページ目か」で表す。
/// 白紙や写真も 1 ページの PDF にして持つので、表示も書き出しも同じ道を通る。
class PageRef {
  const PageRef({
    required this.id,
    required this.src,
    required this.index,
    required this.width,
    required this.height,
    this.memo = false,
    this.ink = const [],
    this.notes = const [],
  });
  final String id;
  final String src;
  final int index;
  final double width;
  final double height;
  final bool memo;
  final List<Stroke> ink;
  final List<Note> notes;

  PageRef copyWith({String? id, List<Stroke>? ink, List<Note>? notes}) => PageRef(
        id: id ?? this.id,
        src: src,
        index: index,
        width: width,
        height: height,
        memo: memo,
        ink: ink ?? this.ink,
        notes: notes ?? this.notes,
      );

  Map<String, Object?> toJson() => {
        'i': id,
        's': src,
        'n': index,
        'w': width,
        'h': height,
        if (memo) 'm': 1,
        if (ink.isNotEmpty) 'k': [for (final s in ink) s.toJson()],
        if (notes.isNotEmpty) 'o': [for (final n in notes) n.toJson()],
      };
  // 書き込みの多いページを、めくるたびに文字に直さないよう、直した物を覚えておく（中身は変わらない）
  static final _encoded = Expando<String>();
  String encode() => _encoded[this] ??= jsonEncode(toJson());

  factory PageRef.fromJson(Map<String, Object?> j) => PageRef(
        id: j['i']! as String,
        src: j['s']! as String,
        index: j['n']! as int,
        width: (j['w']! as num).toDouble(),
        height: (j['h']! as num).toDouble(),
        memo: j['m'] == 1,
        ink: [for (final s in (j['k'] as List? ?? const [])) Stroke.fromJson((s as Map).cast())],
        notes: [for (final n in (j['o'] as List? ?? const [])) Note.fromJson((n as Map).cast())],
      );
}

/// 見開きにするか。auto は横長の画面で見開き。
enum Spread { auto, single, double }

class Doc {
  const Doc({
    required this.id,
    required this.title,
    required this.added,
    required this.opened,
    required this.pages,
    this.folder = '',
    this.pinned = false,
    this.rtl = false,
    this.spread = Spread.auto,
    this.coverAlone = true,
    this.last = 0,
    this.mod = 0,
  });
  final String id;

  /// 最後に変えた時刻（ミリ秒）。同期で、どちらの端末が変わったかを見分ける
  final int mod;
  final String title;
  final DateTime added;
  final DateTime opened;
  final String folder;
  final bool pinned;
  final bool rtl;
  final Spread spread;
  final bool coverAlone;
  final int last;
  final List<PageRef> pages;

  int get noteCount => pages.fold(0, (n, p) => n + p.notes.length);

  Doc copyWith({
    String? id,
    String? title,
    DateTime? opened,
    String? folder,
    bool? pinned,
    bool? rtl,
    Spread? spread,
    bool? coverAlone,
    int? last,
    int? mod,
    List<PageRef>? pages,
  }) =>
      Doc(
        id: id ?? this.id,
        title: title ?? this.title,
        added: added,
        opened: opened ?? this.opened,
        folder: folder ?? this.folder,
        pinned: pinned ?? this.pinned,
        rtl: rtl ?? this.rtl,
        spread: spread ?? this.spread,
        coverAlone: coverAlone ?? this.coverAlone,
        last: last ?? this.last,
        mod: mod ?? this.mod,
        pages: pages ?? this.pages,
      );

  /// toJson を文字にした物。ページごとに覚えている分を使う
  String encode() {
    final head = jsonEncode(toJson(withPages: false));
    return '${head.substring(0, head.length - 1)},"pages":[${pages.map((p) => p.encode()).join(',')}]}';
  }

  Map<String, Object?> toJson({bool withPages = true}) => {
        'id': id,
        'title': title,
        'added': added.millisecondsSinceEpoch,
        'opened': opened.millisecondsSinceEpoch,
        'folder': folder,
        'pinned': pinned,
        'rtl': rtl,
        'spread': spread.index,
        'cover': coverAlone,
        'last': last,
        'mod': mod,
        if (withPages) 'pages': [for (final p in pages) p.toJson()],
      };
  factory Doc.fromJson(Map<String, Object?> j) => Doc(
        id: j['id']! as String,
        title: j['title']! as String,
        added: DateTime.fromMillisecondsSinceEpoch(j['added']! as int),
        opened: DateTime.fromMillisecondsSinceEpoch(j['opened']! as int),
        folder: j['folder'] as String? ?? '',
        pinned: j['pinned'] == true,
        rtl: j['rtl'] == true,
        spread: Spread.values[j['spread'] as int? ?? 0],
        coverAlone: j['cover'] != false,
        last: j['last'] as int? ?? 0,
        mod: j['mod'] as int? ?? 1,
        pages: [for (final p in j['pages']! as List) PageRef.fromJson((p as Map).cast())],
      );
}

/// 見開きの組み合わせ。1 組は読む順に並んだページ番号（null は空き）。
///
/// めくる間は毎コマ聞かれるので、直前の答えを覚えておく。
List<List<int?>> viewsOf(int n, {required bool two, required bool coverAlone}) {
  final k = (n, two, coverAlone);
  if (_viewsKey == k) return _viewsLast;
  _viewsKey = k;
  return _viewsLast = List.unmodifiable(_viewsOf(n, two, coverAlone));
}

(int, bool, bool)? _viewsKey;
List<List<int?>> _viewsLast = const [];

List<List<int?>> _viewsOf(int n, bool two, bool coverAlone) {
  if (!two) return [for (var i = 0; i < n; i++) [i]];
  final v = <List<int?>>[];
  var i = 0;
  if (coverAlone && n > 0) {
    v.add([null, 0]);
    i = 1;
  }
  for (; i < n; i += 2) {
    v.add([i, i + 1 < n ? i + 1 : null]);
  }
  return v;
}
