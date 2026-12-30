import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:km1/km1.dart';


/// 紙の色。印刷したときと同じに見せるため、明るさの設定によらず白い
final paperColor = Km1Colors.light.surface;

/// [n] 枚の紙の厚み（px）。1 枚でもわずかに見え、多いほど厚いが、厚くなり方はゆるくなる
double sheafDepth(int n, {double max = 12}) => n <= 0 ? 0 : math.min(max, 1 + math.sqrt(n) * max / 15);

/// 開いた本の左右に残る紙の重なり。読み進むほど、読み終えた側が厚くなる
void paintOpenSide(Canvas canvas, Rect page, double depth, {required bool left, required Color edge}) {
  if (depth <= 0) return;
  final r = left
      ? Rect.fromLTRB(page.left - depth, page.top + 2, page.left, page.bottom + 2)
      : Rect.fromLTRB(page.right, page.top + 2, page.right + depth, page.bottom + 2);
  canvas.drawRect(r, Paint()..color = Color.lerp(paperColor, Km1Colors.light.ink, 0.04)!);
  final line = Paint()
    ..color = Km1Colors.light.ink.withValues(alpha: 0.2)
    ..strokeWidth = 0.6;
  for (var k = 1.8; k < depth; k += 1.8) {
    final x = left ? page.left - k : page.right + k;
    canvas.drawLine(Offset(x, r.top), Offset(x, r.bottom), line);
  }
  canvas.drawRect(
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = edge);
}

/// 綴じ目に向かって紙が落ち込む影。見開きの左右のページに重ねる
class GutterPainter extends CustomPainter {
  const GutterPainter({required this.hingeLeft});
  final bool hingeLeft;
  @override
  void paint(Canvas canvas, Size size) {
    final w = math.min(size.width * 0.12, 48.0);
    final r = Rect.fromLTWH(hingeLeft ? 0 : size.width - w, 0, w, size.height);
    final ink = Km1Colors.light.ink;
    canvas.drawRect(
        r,
        Paint()
          // 主役の画面（本）だけの表現
          ..shader = LinearGradient( // km1-allow: GRADIENT 紙の曲がりを示す
            begin: hingeLeft ? Alignment.centerLeft : Alignment.centerRight,
            end: hingeLeft ? Alignment.centerRight : Alignment.centerLeft,
            colors: [ink.withValues(alpha: 0.13), ink.withValues(alpha: 0.035), ink.withValues(alpha: 0)],
            stops: const [0, 0.35, 1],
          ).createShader(r));
  }

  @override
  bool shouldRepaint(GutterPainter o) => o.hingeLeft != hingeLeft;
}
