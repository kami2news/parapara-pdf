import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';

import '../library.dart';
import '../models.dart';
import 'page_face.dart';

/// 映す。1 枚ずつ画面いっぱいに出し、指やマウスの先に赤い点を出す。
class PresentScreen extends ConsumerStatefulWidget {
  const PresentScreen({super.key, required this.doc, required this.start});
  final Doc doc;
  final int start;
  @override
  ConsumerState<PresentScreen> createState() => _PresentScreenState();
}

class _PresentScreenState extends ConsumerState<PresentScreen> with SingleTickerProviderStateMixin {
  late int _i = widget.start;
  final _trail = ValueNotifier<List<(Offset, Duration)>>(const []);
  late final Ticker _tick;
  Duration _now = Duration.zero;
  bool _bar = true;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _tick = createTicker((t) {
      _now = t;
      final keep = [for (final e in _trail.value) if (t - e.$2 < const Duration(milliseconds: 260)) e];
      // 点は残し、尾だけ消す
      if (keep.isEmpty && _trail.value.isNotEmpty) keep.add(_trail.value.last);
      if (keep.length != _trail.value.length) _trail.value = keep;
    })
      ..start();
    _wake();
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _hide?.cancel();
    _tick.dispose();
    _trail.dispose();
    super.dispose();
  }

  void _wake() {
    if (!_bar) setState(() => _bar = true);
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () => mounted ? setState(() => _bar = false) : null);
  }

  void _go(int d) {
    final n = (_i + d).clamp(0, widget.doc.pages.length - 1);
    if (n != _i) setState(() => _i = n);
  }

  void _exit() => Navigator.pop(context, _i);

  void _point(Offset p) => _trail.value = [..._trail.value, (p, _now)];

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final fwd = widget.doc.rtl ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight;
    final back = widget.doc.rtl ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowLeft;
    if (k == fwd || k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.space) {
      _go(1);
    } else if (k == back || k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.pageUp) {
      _go(-1);
    } else if (k == LogicalKeyboardKey.escape) {
      _exit();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    // 映す間は、明るさの設定によらず周りを暗くする
    return Theme(
      data: Km1Theme.dark(),
      child: Builder(builder: (context) {
        final c = context.km1;
        final p = widget.doc.pages[_i];
        return Scaffold(
          backgroundColor: c.surfaceSunken,
          body: Focus(
            autofocus: true,
            onKeyEvent: _key,
            child: LayoutBuilder(builder: (context, box) {
              final fit = box.maxHeight / box.maxWidth > p.height / p.width ? box.maxWidth : box.maxHeight * p.width / p.height;
              return Listener(
                behavior: HitTestBehavior.opaque,
                onPointerHover: (e) {
                  _point(e.localPosition);
                  if (e.localPosition.dy > box.maxHeight - 96) _wake();
                },
                onPointerDown: (e) {
                  _wake();
                  _point(e.localPosition);
                },
                onPointerMove: (e) => _point(e.localPosition),
                onPointerUp: (e) => e.kind == PointerDeviceKind.touch ? _trail.value = const [] : null,
                child: Stack(fit: StackFit.expand, children: [
                  Center(child: PageFace(page: p, renderer: ref.watch(rendererProvider), width: fit, showNotes: false)),
                  IgnorePointer(child: CustomPaint(painter: _Laser(_trail, c.danger))),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: AnimatedOpacity(
                      opacity: _bar ? 1 : 0,
                      duration: context.km1ReduceMotion ? Duration.zero : Km1Motion.normal,
                      child: IgnorePointer(
                        ignoring: !_bar,
                        child: Container(
                          margin: const EdgeInsets.all(Km1Space.lg),
                          padding: const EdgeInsets.symmetric(horizontal: Km1Space.sm, vertical: Km1Space.xs),
                          decoration: BoxDecoration(
                              color: c.surface, borderRadius: BorderRadius.circular(Km1Radius.lg), boxShadow: Km1Shadow.shadow16),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                                tooltip: '前のページ', onPressed: () => _go(-1), icon: const Km1BIcon(Km1BIconName.chevronUp, inherit: true)),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: Km1Space.sm),
                              child: Text('${_i + 1} / ${widget.doc.pages.length}',
                                  style: Km1Text.body1.copyWith(color: c.ink, fontFeatures: const [FontFeature.tabularFigures()])),
                            ),
                            IconButton(
                                tooltip: '次のページ', onPressed: () => _go(1), icon: const Km1BIcon(Km1BIconName.chevronDown, inherit: true)),
                            const SizedBox(width: Km1Space.sm),
                            TextButton.icon(
                                onPressed: _exit, icon: const Km1BIcon(Km1BIconName.dismiss, inherit: true), label: const Text('閉じる')),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ]),
              );
            }),
          ),
        );
      }),
    );
  }
}

class _Laser extends CustomPainter {
  _Laser(this.trail, this.color) : super(repaint: trail);
  final ValueNotifier<List<(Offset, Duration)>> trail;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final t = trail.value;
    if (t.isEmpty) return;
    for (var i = 1; i < t.length; i++) {
      canvas.drawLine(
          t[i - 1].$1,
          t[i].$1,
          Paint()
            ..color = color.withValues(alpha: 0.5 * i / t.length)
            ..strokeWidth = 8 * i / t.length
            ..strokeCap = StrokeCap.round);
    }
    canvas.drawCircle(t.last.$1, 14, Paint()..color = color.withValues(alpha: 0.35));
    canvas.drawCircle(t.last.$1, 7, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Laser o) => o.color != color;
}
