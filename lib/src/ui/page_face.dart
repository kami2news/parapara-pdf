import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:km1/km1.dart';

import '../export.dart';
import '../models.dart';
import '../pdf_overlay.dart' show markerAlpha;
import '../render.dart';

/// ページ 1 枚。紙・手書き・検索の印・付箋を 1 つのキャンバスに描く
/// （マーカーの「かけ合わせ」が紙に効くように、層を分けない）。
class PageFace extends StatefulWidget {
  const PageFace({
    super.key,
    required this.page,
    required this.renderer,
    required this.width,
    this.sharp = true,
    this.rank = Rank.now,
    this.cover = false,
    this.scale = 1,
    this.live,
    this.marks = const [],
    this.showNotes = true,
  });
  final PageRef page;
  final PageRenderer renderer;

  /// 画面での幅
  final double width;

  /// false なら小さい絵だけで済ませる（ぱらぱら送っている間）
  final bool sharp;

  /// 小さい絵を描く順番。並びや一覧の絵は、読んでいるページの後に回す
  final Rank rank;

  /// 本棚の表紙か。控えの絵を使い、PDF を開かずに出す
  final bool cover;

  /// 拡大の倍率（描く細かさに使う）
  final double scale;

  /// 書いている途中の線
  final ValueNotifier<Stroke?>? live;
  final List<Rect> marks;
  final bool showNotes;

  /// 幅 [width] の置き場に、くっきり出すための画像の幅
  static int sharpWidth(BuildContext context, double width, [double scale = 1]) {
    final px = width * scale * MediaQuery.devicePixelRatioOf(context);
    // 少しの伸び縮みで描き直さないよう 256 刻みにする
    return math.min(PageRenderer.maxWidth, (px / 256).ceil() * 256);
  }

  @override
  State<PageFace> createState() => _PageFaceState();
}

class _PageFaceState extends State<PageFace> {
  ui.Image? _img;
  int _at = 0;
  Timer? _wait;
  Object? _error;

  @override
  void initState() {
    super.initState();
    // 画面の細かさ（MediaQuery）は didChangeDependencies で読む
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  @override
  void didUpdateWidget(PageFace old) {
    super.didUpdateWidget(old);
    if (old.page.src != widget.page.src || old.page.index != widget.page.index) {
      _set(null, 0);
      _error = null;
      _load();
    } else if (old.width != widget.width || old.scale != widget.scale || old.sharp != widget.sharp || old.cover != widget.cover) {
      _load();
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _img?.dispose();
    super.dispose();
  }

  void _set(ui.Image? i, int w) {
    _img?.dispose();
    _img = i;
    _at = w;
  }

  int get _want => widget.cover ? PageRenderer.coverWidth(widget.page) : PageFace.sharpWidth(context, widget.width, widget.scale);

  void _load() {
    _wait?.cancel();
    if (_img == null) {
      final t = widget.renderer.peek(widget.page, PageRenderer.thumbWidth);
      if (t != null) {
        _set(t, PageRenderer.thumbWidth);
      } else if (!widget.cover || !widget.sharp) {
        unawaited(_get(PageRenderer.thumbWidth, widget.rank));
      }
    }
    if (!widget.sharp || _want <= _at) return;
    final now = widget.renderer.peek(widget.page, _want);
    if (now != null) {
      _set(now, _want);
      return;
    }
    if (widget.cover) return unawaited(_get(_want, Rank.now));
    // 止まってから描く。送っている途中のページは描かない
    _wait = Timer(const Duration(milliseconds: 90), () => _get(_want, Rank.sharp));
  }

  Future<void> _get(int w, Rank rank) async {
    final p = widget.page;
    bool same() => mounted && p.src == widget.page.src && p.index == widget.page.index;
    // 待っている間にページが変わったり、細かい絵が要らなくなったりしたら、描くのをやめる
    bool wanted() => same() && (w == PageRenderer.thumbWidth ? _img == null : widget.sharp && w == _want);
    try {
      final i = await (widget.cover && w == _want
          ? widget.renderer.cover(p, wanted: wanted)
          : widget.renderer.image(p, w, rank: rank, wanted: wanted));
      if (i == null) return;
      if (!same() || w <= _at) {
        i.dispose();
        return;
      }
      setState(() => _set(i, w));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return ColoredBox(
        color: Km1Colors.light.surface,
        child: Center(child: Text('このページを\n表示できません', textAlign: TextAlign.center, style: Km1Text.caption1.copyWith(color: Km1Colors.light.ink))),
      );
    }
    return RepaintBoundary(
      child: CustomPaint(
        size: Size(widget.width, widget.width * widget.page.height / widget.page.width),
        painter: _PagePainter(widget.page, _img, widget.live, widget.marks, widget.showNotes),
      ),
    );
  }
}

/// 作った曲線を線ごとに覚えておく。書き込みの多いページでも、めくるたびに作り直さない
final _paths = Expando<Path>();

/// 線をなめらかな曲線にする。書き出し（PdfOverlay）と同じ形になる。
Path strokePath(List<Offset> p) {
  final path = Path()..moveTo(p.first.dx, p.first.dy);
  if (p.length < 3) return path..lineTo(p.last.dx + (p.length == 1 ? 0.01 : 0), p.last.dy);
  for (var k = 1; k < p.length - 1; k++) {
    final z = k == p.length - 2 ? p.last : (p[k] + p[k + 1]) / 2;
    path.quadraticBezierTo(p[k].dx, p[k].dy, z.dx, z.dy);
  }
  return path;
}

class _PagePainter extends CustomPainter {
  _PagePainter(this.page, this.img, this.live, this.marks, this.showNotes) : super(repaint: live);
  final PageRef page;
  final ui.Image? img;
  final ValueNotifier<Stroke?>? live;
  final List<Rect> marks;
  final bool showNotes;

  // 紙は明るさの設定によらず白（印刷したときと同じに見せる）
  static final _paper = Paint()..color = Km1Colors.light.surface;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, _paper);
    final i = img;
    if (i != null) {
      canvas.drawImageRect(i, Rect.fromLTWH(0, 0, i.width.toDouble(), i.height.toDouble()), Offset.zero & size,
          Paint()..filterQuality = FilterQuality.medium);
    }
    canvas.scale(size.width / page.width);
    for (final m in marks) {
      canvas.drawRect(
          m.inflate(1),
          Paint()
            ..color = Km1Category.marigold.withValues(alpha: 0.5)
            ..blendMode = BlendMode.multiply);
    }
    final all = [...page.ink, ?live?.value];
    for (final t in const [InkTool.marker, InkTool.pen]) {
      for (final s in all) {
        if (s.tool != t) continue;
        final m = t == InkTool.marker;
        canvas.drawPath(
          _paths[s] ??= strokePath(s.points),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..strokeWidth = s.width
            ..color = Color(s.color).withValues(alpha: m ? markerAlpha : 1)
            ..blendMode = m ? BlendMode.multiply : BlendMode.srcOver,
        );
      }
    }
    if (!showNotes) return;
    for (final n in page.notes) {
      paintNote(canvas, n.at & const Size(noteSize, noteSize), n);
    }
  }

  @override
  bool shouldRepaint(_PagePainter o) =>
      o.page != page || o.img != img || o.live != live || o.marks != marks || o.showNotes != showNotes;
}

/// ページの上での付箋の大きさ（pt）
const noteSize = 24.0;

void paintNote(Canvas canvas, Rect r, Note n) {
  final c = noteColors[n.color % noteColors.length].$1;
  final fold = r.width * 0.3;
  final body = Path()
    ..moveTo(r.left, r.top)
    ..lineTo(r.right, r.top)
    ..lineTo(r.right, r.bottom - fold)
    ..lineTo(r.right - fold, r.bottom)
    ..lineTo(r.left, r.bottom)
    ..close();
  canvas.drawPath(body, Paint()..color = c);
  canvas.drawPath(
      Path()
        ..moveTo(r.right, r.bottom - fold)
        ..lineTo(r.right - fold, r.bottom - fold)
        ..lineTo(r.right - fold, r.bottom)
        ..close(),
      Paint()..color = Km1Colors.light.surface.withValues(alpha: 0.6));
  if (n.text.isEmpty) return;
  // 中に文があることを、2 本の線で示す
  final l = Paint()
    ..color = Km1Colors.light.ink
    ..strokeWidth = r.width * 0.07;
  for (final (y, x) in const [(0.28, 0.8), (0.48, 0.65)]) {
    canvas.drawLine(r.topLeft + Offset(r.width * 0.2, r.height * y), r.topLeft + Offset(r.width * x, r.height * y), l);
  }
}
