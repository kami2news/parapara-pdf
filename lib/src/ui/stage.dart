import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../render.dart';
import 'page_face.dart';
import 'sheaf.dart';

enum Tool { read, pen, marker, eraser, note }

/// ページを見せる台。めくる・拡大する・書く・付箋に触る、を 1 か所で受ける。
class Stage extends StatefulWidget {
  const Stage({
    super.key,
    required this.pages,
    required this.current,
    required this.two,
    required this.coverAlone,
    required this.rtl,
    required this.renderer,
    required this.tool,
    required this.color,
    required this.width,
    required this.penOnly,
    required this.scrubbing,
    required this.marks,
    required this.onPage,
    required this.onCenter,
    this.bleed = false,
    required this.onStroke,
    required this.onErase,
    required this.onEraseEnd,
    required this.onTouchCancel,
    this.eraser = 8,
    required this.onPlaceNote,
    required this.onOpenNote,
    required this.onMoveNote,
  });
  final List<PageRef> pages;
  final int current;
  final bool two, coverAlone, rtl, penOnly, scrubbing;
  final PageRenderer renderer;
  final Tool tool;
  final int color;
  final double width;
  final Map<int, List<Rect>> marks;
  final ValueChanged<int> onPage;

  /// ページの真ん中を押した
  final VoidCallback onCenter;

  /// まわりの余白をなくして、画面いっぱいに出す
  final bool bleed;
  final void Function(int page, Stroke s) onStroke;
  final void Function(int page, Offset at, double radius) onErase;
  final VoidCallback onEraseEnd;

  /// 2 本の指で拡大し始めた。最初の指が触れて変えた分を取り消す
  final VoidCallback onTouchCancel;

  /// 消しゴムの半径（画面の点）
  final double eraser;
  final void Function(int page, Offset at) onPlaceNote;
  final void Function(int page, Note n) onOpenNote;
  final void Function(int page, Note n, Offset at) onMoveNote;

  @override
  State<Stage> createState() => StageState();
}

class StageState extends State<Stage> with SingleTickerProviderStateMixin {
  late final AnimationController _turn = AnimationController(vsync: this)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed || s == AnimationStatus.dismissed) _settle();
    });

  /// めくっている向き（1 = 次へ、-1 = 前へ、0 = 止まっている）
  int _dir = 0;
  bool _dragging = false;

  /// めくっている間に頼まれた、残りの枚数（向きつき）
  int _queue = 0;
  bool get waiting => _queue != 0;
  int? _landed;
  Timer? _ahead;

  double _zoom = 1;
  Offset _pan = Offset.zero;
  double _zoom0 = 1;
  Offset _focal0 = Offset.zero, _pan0 = Offset.zero;
  Size _size = Size.zero;

  final _live = ValueNotifier<Stroke?>(null);
  int? _livePage;
  int? _pen; // 書いている指・ペンの番号
  final _touch = <int>{};
  Duration _penAt = Duration.zero;
  final _rub = ValueNotifier<Offset?>(null); // 消しゴムの場所
  (int, Note, Offset)? _grab; // 動かしている付箋（ページ、付箋、つかんだ場所のずれ）
  Offset _down = Offset.zero;
  bool _moved = false;
  double _wheel = 0;
  DateTime _wheelAt = DateTime(0);

  List<List<int?>> get _views => viewsOf(widget.pages.length, two: widget.two, coverAlone: widget.coverAlone);
  int _viewOf(int page) => math.max(0, _views.indexWhere((v) => v.contains(page)));

  @override
  void didUpdateWidget(Stage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.current != widget.current || oldWidget.two != widget.two || oldWidget.pages.length != widget.pages.length) {
      _turn.stop();
      _dir = 0;
      _dragging = false;
      if (widget.current != _landed) _queue = 0;
    }
    if (oldWidget.current != widget.current || oldWidget.two != widget.two || oldWidget.scrubbing != widget.scrubbing || oldWidget.bleed != widget.bleed) _prepare();
  }

  @override
  void dispose() {
    _ahead?.cancel();
    _turn.dispose();
    _live.dispose();
    _rub.dispose();
    super.dispose();
  }

  // ---- めくる ----

  void next() => _flip(1);
  void prev() => _flip(-1);

  void _flip(int dir, {bool quick = false}) {
    final v = _views, now = _viewOf(widget.current);
    if (_dir != 0) {
      if (_dragging) return;
      // めくっている途中に次を求められたら、急いで終わらせ、頼まれた枚数だけ続ける
      _queue = (_queue + dir).clamp(-8, 8);
      if (_turn.isAnimating && _goal == 1) _run(1, Km1Motion.faster);
      return;
    }
    if (now + dir < 0 || now + dir >= v.length) {
      _queue = 0;
      return;
    }
    if (context.km1ReduceMotion) return _land(now + dir);
    setState(() => _dir = dir);
    // 続けて送るときは速く。1 枚だけのときは、紙とわかる長さにする
    _run(1, quick ? Km1Motion.faster : Km1Motion.slow * 0.7, quick ? Curves.linear : Km1Motion.easyEase);
  }

  double _goal = 1;
  void _run(double to, Duration d, [Curve curve = Curves.linear]) {
    _goal = to;
    _turn.animateTo(to, duration: d, curve: curve);
  }

  void _land(int view) {
    final v = _views;
    if (view < 0 || view >= v.length) return;
    _landed = v[view].firstWhere((p) => p != null)!;
    widget.onPage(_landed!);
  }

  void _settle() {
    if (_dir == 0 || _dragging) return;
    final done = _turn.value == 1, d = _dir;
    _dir = 0;
    _turn.value = 0;
    if (done) {
      _land(_viewOf(widget.current) + d);
    } else {
      setState(() {});
    }
    if (_queue == 0) return;
    final q = _queue.sign;
    _queue -= q;
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _flip(q, quick: true) : null);
    WidgetsBinding.instance.scheduleFrame();
  }

  /// 前後のページを先に描いておき、めくった瞬間からくっきり見せる
  void _prepare() {
    _ahead?.cancel();
    if (widget.scrubbing) return;
    _ahead = Timer(Km1Motion.normal, () async {
      final now = _viewOf(widget.current), at = widget.current;
      for (final v in [now + 1, now - 1]) {
        for (final e in _rects(v).entries) {
          if (!mounted || widget.current != at) return;
          try {
            (await widget.renderer.image(widget.pages[e.key], PageFace.sharpWidth(context, e.value.width),
                    rank: Rank.ahead, wanted: () => mounted && widget.current == at && !widget.scrubbing))
                ?.dispose();
          } catch (_) {/* 開けないページは PageFace が知らせる */}
        }
      }
    });
  }

  // ---- 拡大 ----

  double get zoom => _zoom;
  void zoomBy(double f) => _zoomAt(_size.center(Offset.zero), _zoom * f);
  void zoomReset() => setState(() {
        _zoom = 1;
        _pan = Offset.zero;
      });

  void _zoomAt(Offset focal, double z) => setState(() {
        z = z.clamp(1.0, 6.0);
        _pan = focal - (focal - _pan) * (z / _zoom);
        _zoom = z;
        _clamp();
      });

  void _clamp() => _pan = Offset(
        _pan.dx.clamp(_size.width * (1 - _zoom), 0.0),
        _pan.dy.clamp(_size.height * (1 - _zoom), 0.0),
      );

  Offset _toStage(Offset p) => (p - _pan) / _zoom;

  // ---- 場所 ----

  /// 組 [v] の各ページの置き場（拡大する前の座標）
  Map<int, Rect> _rects(int v) {
    final views = _views;
    if (v < 0 || v >= views.length) return const {};
    final out = <int, Rect>{};
    final m = widget.bleed ? 0.0 : Km1Space.md;
    final area = Rect.fromLTWH(m, m, math.max(1, _size.width - m * 2), math.max(1, _size.height - m * 2));
    for (final (slot, p) in views[v].indexed) {
      if (p == null) continue;
      final g = widget.pages[p];
      final w0 = widget.two ? area.width / 2 : area.width;
      final s = math.min(w0 / g.width, area.height / g.height);
      final w = g.width * s, h = g.height * s;
      final top = area.top + (area.height - h) / 2;
      if (!widget.two) {
        out[p] = Rect.fromLTWH(area.left + (area.width - w) / 2, top, w, h);
      } else {
        final left = widget.rtl ? slot == 1 : slot == 0;
        out[p] = Rect.fromLTWH(left ? area.center.dx - w : area.center.dx, top, w, h);
      }
    }
    return out;
  }

  /// 画面の点を、ページと、ページの中の点にする
  (int, Offset, double)? _hit(Offset local) {
    final p = _toStage(local);
    for (final e in _rects(_viewOf(widget.current)).entries) {
      if (!e.value.inflate(1).contains(p)) continue;
      final s = e.value.width / widget.pages[e.key].width;
      return (e.key, (p - e.value.topLeft) / s, s);
    }
    return null;
  }

  (int, Note)? _noteAt(Offset local) {
    final h = _hit(local);
    if (h == null) return null;
    final (page, at, s) = h;
    for (final n in widget.pages[page].notes.reversed) {
      // 小さく映っているときも、指で押せる大きさを保つ
      final r = n.at & const Size(noteSize, noteSize);
      final grow = math.max(0.0, (Km1Space.target / (s * _zoom) - noteSize) / 2);
      if (r.inflate(grow).contains(at)) return (page, n);
    }
    return null;
  }

  // ---- 指・ペン・マウス ----

  bool get _drawing => widget.tool == Tool.pen || widget.tool == Tool.marker || widget.tool == Tool.eraser;

  void _onDown(PointerDownEvent e) {
    if (e.kind == PointerDeviceKind.touch) _touch.add(e.pointer);
    if (_touch.length > 1) {
      // 専用のペンで書いている間に触れた手のひらは、相手にしない
      if (_pen != null && !_touch.contains(_pen)) return;
      // 2 本目の指が来たら、書くのをやめて拡大に回す。
      // ほぼ同時なら、初めから拡大のつもりなので、書いた分・消した分を取り消す。後から触れたのなら、そこまでを残す
      if (_pen != null && e.timeStamp - _penAt > const Duration(milliseconds: 400)) {
        _finish(true);
      } else {
        _pen = null;
        _live.value = null;
        _rub.value = null;
        widget.onTouchCancel();
      }
      _grab = null;
      return;
    }
    _down = e.localPosition;
    _moved = false;
    if (e.buttons == kSecondaryButton) return;
    if (_drawing) {
      if (widget.penOnly && e.kind == PointerDeviceKind.touch) return;
      _pen = e.pointer;
      _penAt = e.timeStamp;
      _draw(e, first: true);
      return;
    }
    final n = _noteAt(e.localPosition);
    if (n != null) _grab = (n.$1, n.$2, _hit(e.localPosition)!.$2 - n.$2.at);
  }

  void _draw(PointerEvent e, {bool first = false}) {
    final h = _hit(e.localPosition);
    final erase = widget.tool == Tool.eraser || (e.kind == PointerDeviceKind.invertedStylus);
    if (erase) {
      _rub.value = e.localPosition;
      if (h != null) widget.onErase(h.$1, h.$2, widget.eraser / (h.$3 * _zoom));
      return;
    }
    if (first) {
      if (h == null) {
        _pen = null;
        return;
      }
      _livePage = h.$1;
      _live.value = Stroke(
          tool: widget.tool == Tool.marker ? InkTool.marker : InkTool.pen, color: widget.color, width: widget.width, points: [h.$2]);
      setState(() {});
      return;
    }
    final s = _live.value;
    if (s == null) return;
    // 別のページや紙の外に出た分は書かない
    if (h == null || h.$1 != _livePage) return;
    if ((h.$2 - s.points.last).distance < 0.8 / _zoom) return;
    _live.value = Stroke(tool: s.tool, color: s.color, width: s.width, points: [...s.points, h.$2]);
  }

  void _onMove(PointerMoveEvent e) {
    if ((e.localPosition - _down).distance > kTouchSlop / 2) _moved = true;
    if (e.pointer == _pen) return _draw(e);
    final g = _grab;
    if (g != null && _moved) {
      final h = _hit(e.localPosition);
      if (h == null || h.$1 != g.$1) return;
      final p = widget.pages[g.$1];
      final at = h.$2 - g.$3;
      widget.onMoveNote(
          g.$1, g.$2, Offset(at.dx.clamp(0, math.max(0, p.width - noteSize)), at.dy.clamp(0, math.max(0, p.height - noteSize))));
    }
  }

  /// 書いている 1 画か、消しているひと続きを終える
  void _finish(bool keep) {
    _pen = null;
    final s = _live.value;
    _live.value = null;
    if (s != null && keep) widget.onStroke(_livePage!, s);
    if (_rub.value != null) widget.onEraseEnd();
    _rub.value = null;
  }

  void _onUp(PointerEvent e) {
    _touch.remove(e.pointer);
    if (e.pointer == _pen) return _finish(e is PointerUpEvent);
    final g = _grab;
    // 離した後のタップの判定より先に消さない
    if (g != null) Future.microtask(() => _grab = null);
  }

  void _onTap(TapUpDetails d) {
    if (_drawing && !(widget.penOnly && d.kind == PointerDeviceKind.touch)) return;
    final n = _noteAt(d.localPosition);
    if (n != null) return widget.onOpenNote(n.$1, n.$2);
    if (widget.tool == Tool.note) {
      final h = _hit(d.localPosition);
      if (h != null) {
        final p = widget.pages[h.$1];
        widget.onPlaceNote(
            h.$1,
            Offset((h.$2.dx - noteSize / 2).clamp(0, math.max(0, p.width - noteSize)),
                (h.$2.dy - noteSize / 2).clamp(0, math.max(0, p.height - noteSize))));
      }
      return;
    }
    final x = d.localPosition.dx / _size.width;
    if (widget.tool == Tool.read && x >= 0.25 && x <= 0.75) return widget.onCenter();
    if (_zoom > 1.01) return;
    if (x < 0.25) widget.rtl ? next() : prev();
    if (x > 0.75) widget.rtl ? prev() : next();
  }

  bool get _hold => _pen != null || _grab != null;

  void _onScaleStart(ScaleStartDetails d) {
    _zoom0 = _zoom;
    _pan0 = _pan;
    _focal0 = d.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (_hold) return;
    if (d.pointerCount > 1 || d.scale != 1 || _zoom > 1.01) {
      if (_dragging) return;
      setState(() {
        _zoom = (_zoom0 * d.scale).clamp(1.0, 6.0);
        _pan = d.localFocalPoint - (_focal0 - _pan0) * (_zoom / _zoom0);
        _clamp();
      });
      return;
    }
    if (widget.tool == Tool.note) return;
    final dx = d.localFocalPoint.dx - _focal0.dx;
    if (!_dragging) {
      if (_dir != 0) {
        // 前の 1 枚がまだ動いていても、次の払いを無駄にしない
        if (_turn.isAnimating && _goal == 1) _run(1, Km1Motion.faster * 0.5);
        _focal0 = d.localFocalPoint;
        return;
      }
      if (dx.abs() < kTouchSlop / 2) return;
      final dir = (dx < 0) != widget.rtl ? 1 : -1;
      final to = _viewOf(widget.current) + dir;
      if (to < 0 || to >= _views.length) return;
      _dragging = true;
      setState(() => _dir = dir);
    }
    final along = (dx < 0) != widget.rtl ? dx.abs() * _dir : -dx.abs() * _dir;
    _turn.value = (along / (_size.width * (widget.two ? 0.8 : 0.7))).clamp(0.0, 0.999);
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (!_dragging) return;
    _dragging = false;
    final v = d.velocity.pixelsPerSecond.dx * (widget.rtl ? 1 : -1) * _dir;
    final go = v > 300 || (v > -300 && _turn.value > 0.35);
    if (_turn.value == 0) return _settle();
    _run(go ? 1 : 0, context.km1ReduceMotion ? Duration.zero : Km1Motion.normal, Km1Motion.decelerate);
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is PointerScaleEvent) return _zoomAt(e.localPosition, _zoom * e.scale);
    if (e is! PointerScrollEvent) return;
    final k = HardwareKeyboard.instance;
    if (k.isControlPressed || k.isMetaPressed) {
      return _zoomAt(e.localPosition, _zoom * math.exp(-e.scrollDelta.dy / 300));
    }
    if (_zoom > 1.01) {
      setState(() {
        _pan -= e.scrollDelta;
        _clamp();
      });
      return;
    }
    // タッチパッドは細かい量が続けて来る。ためて 1 枚分になったらめくり、惰性の分は捨てる
    final now = DateTime.now();
    if (now.difference(_wheelAt) > const Duration(milliseconds: 220)) _wheel = 0;
    _wheelAt = now;
    if (_dir != 0) return;
    final d = e.scrollDelta;
    _wheel += d.dx.abs() > d.dy.abs() ? d.dx * (widget.rtl ? -1 : 1) : d.dy;
    if (_wheel.abs() < 50) return;
    final f = _wheel.sign.toInt();
    _wheel = 0;
    _flip(f);
  }

  // ---- 描く ----

  Widget _face(int p, Rect r) => PageFace(
        key: ValueKey(widget.pages[p].id),
        page: widget.pages[p],
        renderer: widget.renderer,
        width: r.width,
        scale: _zoom,
        sharp: !widget.scrubbing,
        live: _livePage == p && _drawing ? _live : null,
        marks: widget.marks[p] ?? const [],
      );

  Widget _put(int p, Rect r, Color edge) => Positioned.fromRect(
        key: ValueKey('put-${widget.pages[p].id}'),
        rect: r,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(border: Border.all(color: edge, width: 1 / _zoom)),
          child: _bound(p, r),
        ),
      );

  /// 見開きのときは、綴じ目に向かう影を重ねる
  Widget _bound(int p, Rect r) => widget.two
      ? CustomPaint(foregroundPainter: GutterPainter(hingeLeft: r.center.dx > _size.width / 2), child: _face(p, r))
      : _face(p, r);

  /// 綴じ目を軸に回る 1 枚
  Widget _leaf(int p, Rect r, {required bool hingeLeft, required double angle, required Color edge}) => Positioned.fromRect(
        key: ValueKey('leaf-${widget.pages[p].id}'),
        rect: r,
        child: Transform(
          alignment: hingeLeft ? Alignment.centerLeft : Alignment.centerRight,
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.6 / math.max(400, _size.width))
            ..rotateY(hingeLeft ? angle : -angle),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: Border.all(color: edge),
              // 立つほど暗くして、紙の向きが分かるようにする
              color: Km1Colors.light.ink.withValues(alpha: 0.22 * math.sin(angle)),
            ),
            child: _bound(p, r),
          ),
        ),
      );

  List<Widget> _scene(Color edge) {
    final now = _viewOf(widget.current);
    final here = _rects(now);
    if (_dir == 0) return [for (final e in here.entries) _put(e.key, e.value, edge)];
    final there = _rects(now + _dir);
    // 「次へ」の形で考える。前へ戻るときは、逆から再生する
    final from = _dir > 0 ? here : there, to = _dir > 0 ? there : here;
    final t = _dir > 0 ? _turn.value : 1 - _turn.value;
    if (!widget.two) {
      final f = from.entries.first, g = to.entries.first;
      return [
        _put(g.key, g.value, edge),
        if (t < 0.98) _leaf(f.key, f.value, hingeLeft: !widget.rtl, angle: t * math.pi / 2, edge: edge),
      ];
    }
    final mid = _size.width / 2;
    bool early(Rect r) => (r.center.dx < mid) != widget.rtl; // 読む順で先の側
    final out = <Widget>[];
    for (final e in from.entries) {
      if (early(e.value)) out.add(_put(e.key, e.value, edge));
    }
    for (final e in to.entries) {
      if (!early(e.value)) out.add(_put(e.key, e.value, edge));
    }
    if (t < 0.5) {
      for (final e in from.entries) {
        if (!early(e.value)) out.add(_leaf(e.key, e.value, hingeLeft: !widget.rtl, angle: t * math.pi, edge: edge));
      }
    } else {
      for (final e in to.entries) {
        if (early(e.value)) out.add(_leaf(e.key, e.value, hingeLeft: widget.rtl, angle: (1 - t) * math.pi, edge: edge));
      }
    }
    return out;
  }

  /// 左右に残る紙の厚み（ページの四角、厚み、左か）
  List<(Rect, double, bool)> _sides() {
    final n = widget.pages.length;
    final r = _rects(_viewOf(widget.current)).values.toList()..sort((a, b) => a.left.compareTo(b.left));
    if (r.isEmpty || n < 2) return const [];
    // めくっている間も、少しずつ移っていく
    final v = _views, now = _viewOf(widget.current);
    final done = ((now + _dir * _turn.value) / math.max(1, v.length - 1)).clamp(0.0, 1.0);
    final read = sheafDepth((done * (n - 1)).round(), max: 10), rest = sheafDepth(((1 - done) * (n - 1)).round(), max: 10);
    final hasLeft = !widget.two || r.first.center.dx < _size.width / 2;
    final hasRight = !widget.two || r.last.center.dx > _size.width / 2;
    return [
      if (hasLeft && (widget.two || widget.rtl)) (r.first, widget.rtl ? rest : read, true),
      if (hasRight && (widget.two || !widget.rtl)) (r.last, widget.rtl ? read : rest, false),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.km1;
    return LayoutBuilder(builder: (context, box) {
      if (_size != box.biggest) {
        _size = box.biggest;
        _clamp();
        _prepare();
      }
      return MouseRegion(
        cursor: switch (widget.tool) {
          Tool.read => MouseCursor.defer,
          Tool.note => SystemMouseCursors.copy,
          _ => SystemMouseCursors.precise,
        },
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _onDown,
          onPointerMove: _onMove,
          onPointerUp: _onUp,
          onPointerCancel: _onUp,
          onPointerSignal: _onSignal,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // 読み上げの操作は場所を持たず、いつも真ん中を押したことになる。
            // めくるのは小口（スライダー）とキーで足りるので、ここは読み上げの対象から外す
            excludeFromSemantics: true,
            onTapUp: _onTap,
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            onScaleEnd: _onScaleEnd,
            child: ClipRect(
              child: CustomPaint(
                foregroundPainter: _RubPainter(_rub, widget.eraser, c.ink, c.surface),
                child: ColoredBox(
                color: c.surfaceMuted,
                child: Transform(
                  transform: Matrix4.identity()
                    ..translateByDouble(_pan.dx, _pan.dy, 0, 1)
                    ..scaleByDouble(_zoom, _zoom, 1, 1),
                  child: AnimatedBuilder(
                    animation: _turn,
                    builder: (context, _) => CustomPaint(
                      painter: _SidesPainter(_sides(), c.stroke),
                      child: Stack(clipBehavior: Clip.none, children: _scene(c.stroke)),
                    ),
                  ),
                ),
              ),
              ),
            ),
          ),
        ),
      );
    });
  }
}

/// 消しゴムの大きさを、触れている間だけ輪で見せる
class _RubPainter extends CustomPainter {
  _RubPainter(this.at, this.radius, this.ink, this.halo) : super(repaint: at);
  final ValueNotifier<Offset?> at;
  final double radius;
  final Color ink, halo;
  @override
  void paint(Canvas canvas, Size size) {
    final p = at.value;
    if (p == null) return;
    // 白い紙でも濃い絵でも見えるよう、2 色の輪を重ねる
    for (final (c, w) in [(halo, 3.0), (ink, 1.0)]) {
      canvas.drawCircle(p, radius, Paint()..style = PaintingStyle.stroke..strokeWidth = w..color = c);
    }
  }

  @override
  bool shouldRepaint(_RubPainter o) => o.at != at || o.radius != radius || o.ink != ink || o.halo != halo;
}

class _SidesPainter extends CustomPainter {
  const _SidesPainter(this.sides, this.edge);
  final List<(Rect, double, bool)> sides;
  final Color edge;
  @override
  void paint(Canvas canvas, Size size) {
    for (final (r, d, left) in sides) {
      paintOpenSide(canvas, r, d, left: left, edge: edge);
    }
  }

  @override
  bool shouldRepaint(_SidesPainter o) => o.sides != sides || o.edge != edge;
}
