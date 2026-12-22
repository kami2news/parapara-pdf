import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:km1/km1.dart';

import '../export.dart';
import '../models.dart';

/// 小口（こぐち）。本を横から見たときの紙の束。
/// 線の 1 本が 1 ページ、いまのページの近くが盛り上がり、付箋は上にはみ出す。
/// なぞった場所のページへ、そのまま送る。
class Koguchi extends StatefulWidget {
  const Koguchi({
    super.key,
    required this.pages,
    required this.current,
    required this.rtl,
    required this.onScrub,
    required this.onEnd,
    this.height = 64,
    this.enabled = true,
  });
  final List<PageRef> pages;
  final int current;
  final bool rtl;
  final ValueChanged<int> onScrub;
  final VoidCallback onEnd;
  final double height;
  final bool enabled;

  @override
  State<Koguchi> createState() => _KoguchiState();
}

class _KoguchiState extends State<Koguchi> with SingleTickerProviderStateMixin {
  late final AnimationController _open = AnimationController(vsync: this, duration: Km1Motion.fast);

  @override
  void dispose() {
    _open.dispose();
    super.dispose();
  }

  void _go(double x, double w) {
    final n = widget.pages.length;
    final (left, span) = _bundle(w, n, _pad);
    var f = ((x - left) / span).clamp(0.0, 0.99999);
    if (widget.rtl) f = 0.99999 - f;
    final p = (f * n).floor();
    if (p != widget.current) widget.onScrub(p);
  }

  void _start(double x, double w) {
    _open.forward();
    _go(x, w);
  }

  void _stop() {
    _open.reverse();
    widget.onEnd();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.km1;
    final n = widget.pages.length;
    final cur = widget.current;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      return Semantics(
        slider: true,
        label: 'ページ',
        value: '${cur + 1} / $n',
        increasedValue: '${math.min(n, cur + 2)} / $n',
        decreasedValue: '${math.max(1, cur)} / $n',
        onIncrease: () {
          widget.onScrub(math.min(n - 1, cur + 1));
          widget.onEnd();
        },
        onDecrease: () {
          widget.onScrub(math.max(0, cur - 1));
          widget.onEnd();
        },
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeLeftRight,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _start(d.localPosition.dx, w),
            onTapUp: (_) => _stop(),
            onHorizontalDragStart: (d) => _start(d.localPosition.dx, w),
            onHorizontalDragUpdate: (d) => _go(d.localPosition.dx, w),
            onHorizontalDragEnd: (_) => _stop(),
            onHorizontalDragCancel: _open.reverse,
            child: CustomPaint(
              size: Size(w, widget.height),
              painter: KoguchiPainter(
                pages: widget.pages,
                current: cur,
                rtl: widget.rtl,
                line: c.strokeStrong,
                strong: c.brandStroke,
                memo: c.brandInk,
                open: _open,
              ),
            ),
          ),
        ),
      );
    });
  }
}

const _pad = Km1Space.sm;

/// 束の左端と幅。ページが少ないときは広げすぎず、真ん中に寄せる
(double, double) _bundle(double width, int n, double pad) {
  final w = math.max(1.0, math.min(width - pad * 2, n * Km1Space.xxxl));
  return ((width - w) / 2, w);
}

class KoguchiPainter extends CustomPainter {
  KoguchiPainter({
    required this.pages,
    required this.current,
    required this.rtl,
    required this.line,
    required this.strong,
    required this.memo,
    this.open,
    this.tabs = true,
    this.pad = _pad,
  }) : super(repaint: open);
  final List<PageRef> pages;
  final int current;
  final bool rtl;
  final Color line, strong, memo;
  final Animation<double>? open;
  final bool tabs;
  final double pad;

  @override
  void paint(Canvas canvas, Size size) {
    final n = pages.length;
    if (n == 0) return;
    final (pad, w) = tabs ? _bundle(size.width, n, this.pad) : (this.pad, size.width - this.pad * 2);
    final step = w / n;
    double xOf(int i) => pad + (rtl ? n - 1 - i + 0.5 : i + 0.5) * step;
    // 線が 3px より詰まるときは間引く。いまのページと付箋は必ず描く
    final skip = math.max(1, (3 / step).ceil());
    final o = open?.value ?? 0;
    final top = size.height * (tabs ? 0.42 : 0.2);
    final bump = size.height * (0.12 + 0.1 * o);
    final sigma = w * 0.035 + 6;
    final base = size.height - (tabs ? Km1Space.xs : 0);
    double topOf(double x) {
      final d = (x - xOf(current)) / sigma;
      return top - bump * math.exp(-d * d);
    }

    // 束の面。線の間を薄く塗って、1 つのかたまりに見せる
    final body = Path()..moveTo(pad, base);
    for (var x = pad; x < pad + w; x += 4) {
      body.lineTo(x, topOf(x));
    }
    body
      ..lineTo(pad + w, topOf(pad + w))
      ..lineTo(pad + w, base)
      ..close();
    canvas.drawPath(body, Paint()..color = line.withValues(alpha: 0.12));

    final p = Paint()..strokeWidth = math.min(2, math.max(1, step * 0.35));
    for (var i = 0; i < n; i += skip) {
      final x = xOf(i);
      canvas.drawLine(Offset(x, topOf(x)), Offset(x, base), p..color = line.withValues(alpha: i.isEven ? 0.75 : 0.45));
    }
    for (var i = 0; i < n; i++) {
      final g = pages[i];
      final x = xOf(i);
      if (g.memo || g.ink.isNotEmpty) {
        // 書き込みのあるページは、根元に印
        canvas.drawRect(Rect.fromCenter(center: Offset(x, base - 1), width: math.max(3, math.min(step, 6)), height: 3), Paint()..color = memo);
      }
      if (!tabs) continue;
      final tw = math.max(5.0, math.min(step * 0.9, 12.0));
      for (var k = 0; k < math.min(3, g.notes.length); k++) {
        final h = size.height * 0.2;
        final y = topOf(x) - h + 2 - k * 5;
        canvas.drawRect(Rect.fromLTWH(x - tw / 2, y, tw, h), Paint()..color = noteColors[g.notes[k].color % noteColors.length].$1);
      }
    }
    final x = xOf(current);
    canvas.drawRect(Rect.fromLTRB(x - 2, topOf(x), x + 2, base), Paint()..color = strong);
  }

  @override
  bool shouldRepaint(KoguchiPainter old) =>
      old.pages != pages || old.current != current || old.rtl != rtl || old.line != line || old.strong != strong;
}
