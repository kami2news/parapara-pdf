import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';

import '../export.dart';
import '../models.dart';
import '../render.dart';
import 'page_face.dart';

/// 前後のページを小さく並べた帯。いまのページがいつも真ん中に来る。
/// なぞるとページがぱらぱら送られ、押すとそのページへ飛ぶ。
class PageStrip extends StatefulWidget {
  const PageStrip({
    super.key,
    required this.pages,
    required this.current,
    required this.shown,
    required this.rtl,
    required this.renderer,
    required this.onScrub,
    required this.onEnd,
    this.compact = false,
  });
  final List<PageRef> pages;
  final int current;

  /// 台に出ているページ（見開きなら 2 枚）
  final Set<int> shown;
  final bool rtl;
  final PageRenderer renderer;
  final ValueChanged<int> onScrub;
  final VoidCallback onEnd;

  /// 高さの足りない画面では、番号を省いて低くする
  final bool compact;

  @override
  State<PageStrip> createState() => _PageStripState();
}

class _PageStripState extends State<PageStrip> {
  late final double _tall = widget.compact ? 40 : 60;
  late final double _slot = _slotOf(widget.pages.first);
  late final _scroll = ScrollController(initialScrollOffset: widget.current * _slot);

  /// 指やマウスでなぞっている間
  bool _user = false;

  double _slotOf(PageRef p) => (_tall * p.width / p.height).clamp(32.0, 108.0) + Km1Space.sm;

  @override
  void didUpdateWidget(PageStrip old) {
    super.didUpdateWidget(old);
    if (old.current != widget.current && !_user) _center();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _center() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _user || !_scroll.hasClients) return;
        final to = widget.current * _slot;
        final d = (to - _scroll.offset).abs();
        if (d < 0.5) return;
        if (d > _slot * 12 || MediaQuery.disableAnimationsOf(context)) {
          _scroll.jumpTo(to);
        } else {
          _scroll.animateTo(to, duration: Km1Motion.normal, curve: Curves.easeOut);
        }
      });

  void _pick(int p) {
    if (p < 0 || p >= widget.pages.length || p == widget.current) return;
    widget.onScrub(p);
    widget.onEnd();
  }

  bool _onScroll(ScrollNotification n) {
    final drag = switch (n) {
      ScrollStartNotification() => n.dragDetails != null,
      ScrollUpdateNotification() => n.dragDetails != null,
      _ => false,
    };
    if (drag) _user = true;
    if (!_user) return true;
    if (n is ScrollUpdateNotification) {
      final p = (n.metrics.pixels / _slot).round().clamp(0, widget.pages.length - 1);
      if (p != widget.current) widget.onScrub(p);
    } else if (n is ScrollEndNotification) {
      _user = false;
      widget.onEnd();
      _center();
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.km1;
    final n = widget.pages.length, cur = widget.current;
    final label = widget.compact ? 0.0 : MediaQuery.textScalerOf(context).scale(16) + Km1Space.xxs;
    return Semantics(
      slider: true,
      label: 'ページ',
      value: '${cur + 1} / $n',
      increasedValue: '${math.min(n, cur + 2)} / $n',
      decreasedValue: '${math.max(1, cur)} / $n',
      onIncrease: () => _pick(cur + 1),
      onDecrease: () => _pick(cur - 1),
      excludeSemantics: true,
      child: SizedBox(
        height: Km1Space.sm + _tall + label + Km1Space.sm,
        child: Listener(
          onPointerSignal: (e) {
            if (e is! PointerScrollEvent) return;
            GestureBinding.instance.pointerSignalResolver.register(e, (_) {
              final d = e.scrollDelta.dy.abs() > e.scrollDelta.dx.abs() ? e.scrollDelta.dy : e.scrollDelta.dx * (widget.rtl ? -1 : 1);
              if (d != 0) _pick(cur + (d > 0 ? 1 : -1));
            });
          },
          child: LayoutBuilder(
            builder: (context, box) => NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet(), scrollbars: false),
                child: ListView.builder(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  reverse: widget.rtl,
                  itemExtent: _slot,
                  itemCount: n,
                  padding: EdgeInsets.symmetric(horizontal: math.max(0, (box.maxWidth - _slot) / 2)),
                  itemBuilder: (context, i) => _thumb(c, i, label),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _thumb(Km1Colors c, int i, double label) {
    final p = widget.pages[i];
    final on = widget.shown.contains(i);
    final k = math.min(_tall / p.height, (_slot - Km1Space.sm) / p.width) * (on ? 1 : 0.84);
    final w = p.width * k, h = p.height * k;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _pick(i),
        child: Column(children: [
          const SizedBox(height: Km1Space.sm),
          SizedBox(
            height: _tall,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                width: w,
                height: h,
                foregroundDecoration: BoxDecoration(border: Border.all(color: on ? c.brandStroke : c.stroke, width: on ? 2 : 1)),
                child: Stack(children: [
                  PageFace(page: p, renderer: widget.renderer, width: w, sharp: false, rank: Rank.small, showNotes: false),
                  // 付箋のあるページは、右上の色でわかる
                  for (final (k, t) in p.notes.take(3).indexed)
                    Positioned(right: 0, top: Km1Space.xs + k * 8, child: Container(width: 12, height: 7, color: noteColors[t.color % noteColors.length].$1)),
                ]),
              ),
            ),
          ),
          if (label > 0)
            SizedBox(
              height: label,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Text('${i + 1}',
                    maxLines: 1,
                    softWrap: false,
                    style: Km1Text.caption1.copyWith(
                        color: on ? c.brandInk : c.inkSecondary,
                        fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ),
        ]),
      ),
    );
  }
}
