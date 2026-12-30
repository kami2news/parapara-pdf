import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';

import '../library.dart';
import '../models.dart';
import '../render.dart';
import 'common.dart';
import 'page_face.dart';

/// 全部のページを並べる。押すとそのページへ戻る。「選ぶ」で移動・切り出し・削除。
class OverviewScreen extends ConsumerStatefulWidget {
  const OverviewScreen({super.key, required this.id, required this.current, required this.onEdit});
  final String id;
  final int current;

  /// ページの並びを変える（読む画面の「元に戻す」に積むため、向こうで受ける）
  final void Function(List<PageRef>) onEdit;
  @override
  ConsumerState<OverviewScreen> createState() => _OverviewScreenState();
}

class _OverviewScreenState extends ConsumerState<OverviewScreen> {
  bool _notesOnly = false;
  bool _select = false;
  final _picked = <String>{};
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  void _done() => setState(() {
        _picked.clear();
        _select = false;
      });

  Future<void> _delete(Doc d) async {
    if (_picked.length == d.pages.length) return toast(context, 'すべてのページは削除できません。書類ごと消すときは、本棚で削除してください。');
    final n = _picked.length;
    widget.onEdit([for (final p in d.pages) if (!_picked.contains(p.id)) p]);
    _done();
    toast(context, '$n\u00a0ページを削除しました', action: SnackBarAction(label: '元に戻す', onPressed: () => widget.onEdit(d.pages)));
  }

  Future<void> _move(Doc d) async {
    final t = await askText(context,
        title: '${_picked.length}\u00a0ページを移動',
        label: '入れる場所',
        hint: 'このページの前に入れます。最後に入れるときは ${d.pages.length + 1}。',
        action: '移動',
        keyboard: TextInputType.number, check: (v) {
      final n = int.tryParse(v);
      return n == null || n < 1 || n > d.pages.length + 1 ? '1 から ${d.pages.length + 1} までの数を入力してください。' : null;
    });
    if (t == null) return;
    final at = int.parse(t) - 1;
    final moving = [for (final p in d.pages) if (_picked.contains(p.id)) p];
    widget.onEdit([
      for (final p in d.pages.take(at)) if (!_picked.contains(p.id)) p,
      ...moving,
      for (final p in d.pages.skip(at)) if (!_picked.contains(p.id)) p,
    ]);
    _done();
  }

  void _split(Doc d) {
    final n = _picked.length;
    ref.read(libraryProvider.notifier).addDoc(
        '${d.title}（抜き出し）', [for (final p in d.pages) if (_picked.contains(p.id)) p.copyWith(id: newId())],
        folder: d.folder);
    _done();
    toast(context, '$n\u00a0ページを、新しい書類として本棚に入れました');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.km1;
    final d = ref.watch(libraryProvider.select((s) => s.docs[widget.id]));
    if (d == null) return const SizedBox.shrink();
    final list = [for (final (i, p) in d.pages.indexed) if (!_notesOnly || p.notes.isNotEmpty) (i, p)];
    final noted = d.pages.where((p) => p.notes.isNotEmpty).length;
    return Scaffold(
      backgroundColor: c.surface,
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Km1Space.sm, Km1Space.sm, Km1Space.lg, Km1Space.sm),
            child: Row(children: [
              IconButton(
                  tooltip: '戻る', onPressed: () => Navigator.pop(context), icon: const Km1BIcon(Km1BIconName.arrowLeft, inherit: true)),
              const SizedBox(width: Km1Space.xs),
              Expanded(
                child: Text(_select ? '${_picked.length}\u00a0ページを選択中' : 'ページの一覧',
                    overflow: TextOverflow.ellipsis, style: Km1Text.subtitle2.copyWith(color: c.ink)),
              ),
              if (_select)
                TextButton.icon(onPressed: _done, icon: const Km1BIcon(Km1BIconName.dismiss, inherit: true), label: const Text('選択を終える'))
              else
                TextButton.icon(
                    onPressed: () => setState(() => _select = true),
                    icon: const Km1BIcon(Km1BIconName.selectAll, inherit: true),
                    label: const Text('選ぶ')),
            ]),
          ),
          if (_select)
            Padding(
              padding: const EdgeInsets.fromLTRB(Km1Space.lg, 0, Km1Space.lg, Km1Space.sm),
              child: Wrap(spacing: Km1Space.sm, runSpacing: Km1Space.sm, children: [
                for (final (label, icon, run) in [
                  ('移動', Km1BIconName.sort, _move),
                  ('抜き出す', Km1BIconName.copy, (Doc d) async => _split(d)),
                  ('削除', Km1BIconName.delete, _delete),
                ])
                  OutlinedButton.icon(
                    onPressed: () => _picked.isEmpty ? toast(context, '先にページを選んでください。') : run(d),
                    icon: Km1BIcon(icon, inherit: true),
                    label: Text(label),
                  ),
              ]),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(Km1Space.lg, 0, Km1Space.lg, Km1Space.sm),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Km1Segmented<bool>(
                  label: '出すページ',
                  value: _notesOnly,
                  onChanged: (v) => setState(() => _notesOnly = v),
                  options: [Km1SegmentOption(false, 'すべて ${d.pages.length}'), Km1SegmentOption(true, '付箋だけ $noted')],
                ),
              ),
            ),
          Divider(height: 1, color: c.strokeSubtle),
          Expanded(
            child: list.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(Km1Space.lg),
                    child: Align(
                        alignment: Alignment.topLeft, child: Km1EmptyState(title: '付箋を貼ったページはありません', body: '読む画面の「付箋」で、ページに貼れます。')))
                : LayoutBuilder(builder: (context, box) {
                    const gap = Km1Space.lg;
                    final cols = (box.maxWidth / 156).floor().clamp(2, 12);
                    final w = (box.maxWidth - gap * (cols + 1)) / cols;
                    const cap = 32.0;
                    final h = w * 1.42 + cap;
                    _scroll ??= ScrollController(
                        initialScrollOffset: (widget.current ~/ cols * (h + gap) - box.maxHeight / 3).clamp(0, double.infinity));
                    return GridView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.all(gap),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols, crossAxisSpacing: gap, mainAxisSpacing: gap, mainAxisExtent: h),
                      itemCount: list.length,
                      itemBuilder: (context, k) {
                        final (i, p) = list[k];
                        final on = _select ? _picked.contains(p.id) : i == widget.current;
                        final fit = 1.42 > p.height / p.width ? w - 4 : (w * 1.42 - 4) * p.width / p.height;
                        return Semantics(
                          button: true,
                          selected: on,
                          label: '${i + 1} ページ${p.notes.isEmpty ? '' : '、付箋 ${p.notes.length} 枚'}',
                          child: InkWell(
                            onTap: () => _select
                                ? setState(() => _picked.contains(p.id) ? _picked.remove(p.id) : _picked.add(p.id))
                                : Navigator.pop(context, i),
                            onLongPress: () => setState(() {
                              _select = true;
                              _picked.add(p.id);
                            }),
                            child: Column(children: [
                              Expanded(
                                child: Align(
                                  alignment: Alignment.bottomCenter,
                                  child: Container(
                                    decoration: BoxDecoration(
                                        border: Border.all(color: on ? c.brandStroke : c.stroke, width: on ? 2 : 1)),
                                    child: PageFace(page: p, renderer: ref.watch(rendererProvider), width: fit, sharp: false, rank: Rank.small),
                                  ),
                                ),
                              ),
                              SizedBox(
                                height: cap,
                                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                                  if (_select && on) ...[
                                    const Km1BIcon(Km1BIconName.check, size: Km1Size.iconSm),
                                    const SizedBox(width: Km1Space.xs),
                                  ],
                                  Text('${i + 1}',
                                      style: (on ? Km1Text.body1Strong : Km1Text.body1)
                                          .copyWith(color: c.ink, fontFeatures: const [FontFeature.tabularFigures()])),
                                ]),
                              ),
                            ]),
                          ),
                        );
                      },
                    );
                  }),
          ),
        ]),
      ),
    );
  }
}
