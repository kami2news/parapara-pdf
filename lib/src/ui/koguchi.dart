import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:km1/km1.dart';

import '../export.dart';
import '../models.dart';

/// 小口（こぐち）。本を横から見たときの紙の束。
/// 左端が最初、右端が最後のページ。いまのページの近くが盛り上がり、付箋は上にはみ出す。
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
                paper: Theme.of(context).brightness == Brightness.dark
                    ? Color.lerp(Km1Colors.light.surface, Km1Colors.light.ink, 0.22)!
                    : Km1Colors.light.surface,
                line: c.stroke,
                strong: Km1Colors.light.brandStroke,
                memo: Km1Colors.light.brandStroke,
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
    required this.paper,
    this.open,
    this.tabs = true,
    this.pad = _pad,
  }) : super(repaint: open);
  final List<PageRef> pages;
  final int current;
  final bool rtl;
  final Color line, strong, memo;

  /// 紙の色。暗い画面では、まぶしくないよう少し落とす
  final Color paper;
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
    final o = open?.value ?? 0;
    final top = size.height * (tabs ? 0.42 : 0.2);
    final bump = size.height * (0.12 + 0.1 * o);
    final sigma = w * 0.035 + 6;
    final base = size.height - (tabs ? Km1Space.xs : 0);
    double topOf(double x) {
      final d = (x - xOf(current)) / sigma;
      return top - bump * math.exp(-d * d);
    }

    for (var i = 0; tabs && i < n; i++) {
      // 付箋は紙より後ろから出る
      final g = pages[i];
      final x = xOf(i), tw = math.max(5.0, math.min(step * 0.9, 9.0));
      for (var k = 0; k < math.min(3, g.notes.length); k++) {
        canvas.drawRect(Rect.fromLTRB(x - tw / 2, topOf(x) - 11 - k * 5, x + tw / 2, base),
            Paint()..color = noteColors[g.notes[k].color % noteColors.length].$1);
      }
    }
    final crest = Path()..moveTo(pad, topOf(pad));
    for (var x = pad; x < pad + w; x += 3) {
      crest.lineTo(x, topOf(x));
    }
    crest.lineTo(pad + w, topOf(pad + w));
    final body = Path.from(crest)
      ..lineTo(pad + w, base)
      ..lineTo(pad, base)
      ..close();
    canvas.drawPath(body, Paint()..color = paper);
    // 紙の重なり
    final p = Paint()
      ..strokeWidth = 0.8;
    // ページが少ないときも間を詰めて引く。広い等間隔だと、紙ではなく目盛りに見える
    final lines = math.max(1, (w / 2.4).floor());
    for (var i = 1; i < lines; i++) {
      final x = pad + w * i / lines;
      p.color = Km1Colors.light.ink.withValues(alpha: const [0.10, 0.20, 0.13, 0.17, 0.09][i * 7 % 5]);
      canvas.drawLine(Offset(x, topOf(x) + 0.5), Offset(x, base), p);
    }
    for (var i = 0; i < n; i++) {
      final g = pages[i];
      if (!g.memo && g.ink.isEmpty) continue;
      // 書き込みのあるページは、根元に印
      canvas.drawRect(Rect.fromCenter(center: Offset(xOf(i), base - 1.5), width: math.max(3, math.min(step, 6)), height: 3), Paint()..color = memo);
    }
    canvas.drawPath(
        body,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = line);
    final x = xOf(current);
    canvas.drawRect(Rect.fromLTRB(x - 1.5, topOf(x) - 4, x + 1.5, base), Paint()..color = strong);
  }

  @override
  bool shouldRepaint(KoguchiPainter old) =>
      old.pages != pages || old.current != current || old.rtl != rtl || old.line != line || old.paper != paper || old.strong != strong;
}
