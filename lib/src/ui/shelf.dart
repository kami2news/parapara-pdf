// 設計メモ（KM1 AGENTS.md 2.3）
//   主役        = 書類の表紙の並び（数のない画面。帯も計器も置かない）
//   主役の見せ方 = 一覧の先頭（ピン留め → 最近開いた順）
//   次の一歩    = PDF を開く
//   画面の型    = 一覧 → 追加
//   まとまり    = ピン留め・書類
//   使う部品    = Km1Shell・Km1Page・Km1FilterChip・Km1ListSectionHeader・Km1EmptyState。表紙（DocCover）は KM1 にないので自作
import 'dart:async';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';

import '../account.dart';
import '../library.dart';
import '../models.dart';
import '../sample.dart';
import 'common.dart';
import 'koguchi.dart';
import 'page_face.dart';
import 'reader.dart';
import 'settings.dart';

class ShelfScreen extends ConsumerStatefulWidget {
  const ShelfScreen({super.key});
  @override
  ConsumerState<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends ConsumerState<ShelfScreen> {
  int _tab = 0;
  String? _folder;
  String _query = '';
  bool _byName = false;
  bool _dropping = false;

  Library get _lib => ref.read(libraryProvider.notifier);

  @override
  void initState() {
    super.initState();
    unawaited(_lib.sweep());
    _life = AppLifecycleListener(onResume: () => ref.read(accountProvider.notifier).sync());
    // 画面を出さずに済むなら、開いたときに同期する
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? ref.read(accountProvider.notifier).sync() : null);
  }

  late final AppLifecycleListener _life;

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _open(Doc d) async {
    _lib.put(d.copyWith(opened: DateTime.now()));
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReaderScreen(id: d.id)));
    if (!mounted) return;
    _lib.openId = null;
    unawaited(ref.read(accountProvider.notifier).sync());
  }

  Future<void> _import(List<(String, Uint8List)> files) async {
    Doc? last;
    var ok = 0;
    final bad = <String>[];
    for (final (name, bytes) in files) {
      try {
        last = await _lib.importPdf(name, bytes, askPassword: passwordAsker(context, name), folder: _folder ?? '');
        ok++;
      } on PasswordCanceled {
        continue;
      } catch (e) {
        debugPrint('取り込み: $name $e');
        bad.add(name);
      }
      if (!mounted) return;
    }
    if (!mounted) return;
    if (bad.isNotEmpty) {
      toast(context, '「${bad.first}」${bad.length > 1 ? 'ほか ${bad.length - 1}\u00a0件' : ''}を開けませんでした。PDF が壊れていないか確かめてください。');
    } else if (ok == 1) {
      _open(last!);
    } else if (ok > 1) {
      toast(context, '$ok\u00a0冊を本棚に入れました');
    }
  }

  Future<void> _pick() async {
    final f = await pickPdfs();
    if (f.isNotEmpty) await _import(f);
  }

  Future<void> _fromPhotos() async {
    var camera = false;
    if (isPhone) {
      final c = await choose(context, '写真から書類を作る', const [
        Choice(true, 'カメラで撮る', Km1BIconName.camera),
        Choice(false, '写真を選ぶ', Km1BIconName.image, description: '複数選ぶと、選んだ順にページになります'),
      ]);
      if (c == null) return;
      camera = c;
    }
    final p = await pickPhotos(camera: camera);
    if (p.isEmpty || !mounted) return;
    final d = await busy(context, '写真 ${p.length}\u00a0枚を書類にしています',
        () async => _lib.addDoc('写真 ${dateLabel(DateTime.now())}', await _lib.photos(p, memo: false), folder: _folder ?? ''),
        failed: '写真を読めませんでした。JPEG か PNG の写真を選んでください。');
    if (d != null && mounted) _open(d);
  }

  Future<void> _sample() async {
    final d = await busy(context, '使い方の書類を作っています', () async => _lib.importPdf('ぱらぱらPDF の使い方', await samplePdf()),
        failed: '使い方の書類を作れませんでした。');
    if (d != null && mounted) _open(d);
  }

  Future<void> _menu(Doc d) async {
    final a = await choose<String>(context, d.title, [
      Choice('pin', d.pinned ? 'ピン留めを外す' : 'ピン留めする', Km1BIconName.pin),
      const Choice('name', '名前を変える', Km1BIconName.edit),
      Choice('folder', 'フォルダーに入れる', Km1BIconName.folder, description: d.folder.isEmpty ? null : 'いまは「${d.folder}」'),
      const Choice('copy', '写しを作る', Km1BIconName.copy),
      const Choice('share', 'PDF に書き出す', Km1BIconName.share, description: '書き込みと付箋を入れて 1\u00a0つの PDF にします'),
      const Choice('delete', '削除', Km1BIconName.delete),
    ]);
    if (a == null || !mounted) return;
    switch (a) {
      case 'pin':
        _lib.put(d.copyWith(pinned: !d.pinned));
      case 'name':
        final t = await askText(context,
            title: '名前を変える', label: '書類の名前', action: '保存', initial: d.title, check: (v) => v.isEmpty ? '名前を入力してください。' : null);
        if (t != null) _lib.put(d.copyWith(title: t));
      case 'folder':
        await _toFolder(d);
      case 'copy':
        _lib.duplicate(d);
        if (mounted) toast(context, '「${d.title}」の写しを作りました');
      case 'share':
        await output(context, ref, d, Out.share);
      case 'delete':
        final ok = await confirm(context,
            title: '「${d.title}」を削除しますか？', body: '${d.pages.length}\u00a0ページと、書き込み・付箋が消えます。元に戻せません。', action: '削除');
        if (ok) await _lib.remove(d.id);
    }
  }

  Future<void> _toFolder(Doc d) async {
    final folders = ref.read(libraryProvider).folders;
    final f = await choose<String>(context, 'フォルダーに入れる', [
      for (final f in folders) Choice(f, f, Km1BIconName.folder),
      const Choice('\n', '新しいフォルダー', Km1BIconName.add),
      if (d.folder.isNotEmpty) const Choice('', 'フォルダーから出す', Km1BIconName.folderOpen),
    ]);
    if (f == null || !mounted) return;
    if (f != '\n') return _lib.put(d.copyWith(folder: f));
    final name = await askText(context,
        title: '新しいフォルダー', label: 'フォルダーの名前', hint: '例：気象学', action: '作って入れる', check: (v) => v.isEmpty ? '名前を入力してください。' : null);
    if (name != null) _lib.put(d.copyWith(folder: name));
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(libraryProvider);
    if (_folder != null && !s.folders.contains(_folder)) _folder = null;
    return Km1Shell(
      appName: 'ぱらぱらPDF',
      destinations: const [
        Km1ShellDestination(icon: Km1BIconName.book, label: '本棚'),
        Km1ShellDestination(icon: Km1BIconName.settings, label: '設定', atEnd: true),
      ],
      selectedIndex: _tab,
      onSelect: (i) => setState(() => _tab = i),
      body: _tab == 1
          ? const SettingsPage()
          : DropTarget(
              onDragEntered: (_) => setState(() => _dropping = true),
              onDragExited: (_) => setState(() => _dropping = false),
              onDragDone: (d) async {
                setState(() => _dropping = false);
                final f = [
                  for (final x in d.files)
                    if (x.name.toLowerCase().endsWith('.pdf')) (titleOf(x.name), await x.readAsBytes())
                ];
                if (!context.mounted) return;
                if (f.isEmpty) return toast(context, 'PDF のファイルを置いてください。');
                await _import(f);
              },
              child: Container(
                foregroundDecoration: BoxDecoration(
                    border: Border.all(color: _dropping ? context.km1.brandStroke : Colors.transparent, width: Km1Size.strokeThick)),
                child: _shelf(context, s),
              ),
            ),
    );
  }

  Widget _shelf(BuildContext context, LibraryState s) {
    final all = s.docs.values.toList();
    final q = _query.toLowerCase();
    final list = [
      for (final d in all)
        if ((_folder == null || d.folder == _folder) && d.title.toLowerCase().contains(q)) d
    ]..sort(_byName ? (a, b) => a.title.compareTo(b.title) : (a, b) => b.opened.compareTo(a.opened));
    final pinned = [for (final d in list) if (d.pinned) d], rest = [for (final d in list) if (!d.pinned) d];
    return Km1Page(
      title: '本棚',
      wide: true,
      subtitle: all.isEmpty ? null : '${all.length}\u00a0冊・${all.fold(0, (n, d) => n + d.pages.length)}\u00a0ページ',
      actions: [
        if (ref.watch(accountProvider).on) _SyncButton(onSettings: () => setState(() => _tab = 1)),
        TextButton.icon(onPressed: _fromPhotos, icon: const Km1BIcon(Km1BIconName.camera, inherit: true), label: const Text('写真から')),
        FilledButton(onPressed: _pick, child: const Text('PDF を開く')),
      ],
      children: [
        if (all.isEmpty)
          Km1EmptyState(
            title: '書類はまだありません',
            body: 'PDF を開くと、ここに表紙が並びます。${isTouchOs ? '' : 'ファイルをこの画面に置いても開けます。'}',
            action: OutlinedButton(onPressed: _sample, child: const Text('使い方の書類で試す')),
          )
        else ...[
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: Km1Space.md, runSpacing: Km1Space.md, crossAxisAlignment: WrapCrossAlignment.end, children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Km1Field(
                  label: '名前で探す',
                  child: TextField(
                    onChanged: (v) => setState(() => _query = v),
                    decoration: const InputDecoration(prefixIcon: Padding(padding: EdgeInsets.all(Km1Space.sm), child: Km1BIcon(Km1BIconName.search, inherit: true)),
                        prefixIconConstraints: BoxConstraints()),
                  ),
                ),
              ),
              Km1Segmented<bool>(
                label: '並べ方',
                value: _byName,
                onChanged: (v) => setState(() => _byName = v),
                options: const [Km1SegmentOption(false, '開いた順'), Km1SegmentOption(true, '名前順')],
              ),
            ]),
            if (s.folders.isNotEmpty) ...[
              const SizedBox(height: Km1Space.md),
              Wrap(spacing: Km1Space.sm, runSpacing: Km1Space.xs, children: [
                Km1FilterChip(label: 'すべて', selected: _folder == null, onSelected: (_) => setState(() => _folder = null)),
                for (final f in s.folders)
                  Km1FilterChip(label: f, selected: _folder == f, onSelected: (v) => setState(() => _folder = v ? f : null)),
              ]),
            ],
          ]),
          if (pinned.isNotEmpty) _section('ピン留め', pinned),
          if (rest.isNotEmpty) _section(pinned.isEmpty ? (_folder ?? 'すべての書類') : 'ほかの書類', rest),
          if (list.isEmpty) Km1EmptyState(title: '「$_query」に合う書類はありません', body: '名前の一部だけでも探せます。'),
        ],
      ],
    );
  }

  Widget _section(String title, List<Doc> docs) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Km1ListSectionHeader(title: title, count: docs.length),
        const SizedBox(height: Km1Space.lg),
        LayoutBuilder(builder: (context, box) {
          const gap = Km1Space.lg;
          final cols = (box.maxWidth / 176).floor().clamp(2, 12);
          final w = (box.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(spacing: gap, runSpacing: Km1Space.xxl, children: [
            for (final d in docs) SizedBox(width: w, child: DocCover(key: ValueKey(d.id), doc: d, onOpen: () => _open(d), onMenu: () => _menu(d))),
          ]);
        }),
      ]);
}

/// いまの同期の様子と、押したときの同期
class _SyncButton extends ConsumerWidget {
  const _SyncButton({required this.onSettings});
  final VoidCallback onSettings;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (label, icon) = switch (ref.watch(accountProvider).phase) {
      SyncPhase.running => ('同期しています', Km1BIconName.sync),
      SyncPhase.needsLogin => ('ログインし直す', Km1BIconName.warning),
      SyncPhase.full => ('容量がいっぱい', Km1BIconName.warning),
      SyncPhase.failed => ('同期できていません', Km1BIconName.warning),
      _ => ('同期', Km1BIconName.sync),
    };
    return TextButton.icon(
      onPressed: () async {
        final p = ref.read(accountProvider).phase;
        if (p == SyncPhase.needsLogin || p == SyncPhase.full) return onSettings();
        await ref.read(accountProvider.notifier).sync();
        final b = ref.read(accountProvider);
        if (!context.mounted) return;
        if (b.phase == SyncPhase.idle) toast(context, syncedText(b));
        if (b.message != null) toast(context, b.message!);
      },
      icon: Km1BIcon(icon, inherit: true),
      label: Text(label),
    );
  }
}

/// 本棚の 1 冊。表紙の上を横になぞると、開かずに中をぱらぱら見られる。
class DocCover extends ConsumerStatefulWidget {
  const DocCover({super.key, required this.doc, required this.onOpen, required this.onMenu});
  final Doc doc;
  final VoidCallback onOpen;
  final VoidCallback onMenu;
  @override
  ConsumerState<DocCover> createState() => _DocCoverState();
}

class _DocCoverState extends ConsumerState<DocCover> {
  int? _peek;

  void _at(double x, double w) {
    final n = widget.doc.pages.length;
    final f = (x / w).clamp(0.0, 0.999);
    final p = ((widget.doc.rtl ? 0.999 - f : f) * n).floor();
    if (p != _peek) setState(() => _peek = p);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.km1;
    final d = widget.doc;
    if (d.pages.isEmpty) return const SizedBox.shrink();
    final i = (_peek ?? 0).clamp(0, d.pages.length - 1);
    final p = d.pages[i];
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth, h = w * 1.36;
      // 表紙の枠に収まる大きさ。横長の書類は下にそろえる
      final fit = (h / w > p.height / p.width) ? w : h * p.width / p.height;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Semantics(
          button: true,
          label: '${d.title}、${d.pages.length} ページを開く',
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onHover: (e) => _at(e.localPosition.dx, w),
            onExit: (_) => setState(() => _peek = null),
            child: GestureDetector(
              onTap: widget.onOpen,
              onLongPress: widget.onMenu,
              onHorizontalDragUpdate: (e) => _at(e.localPosition.dx, w),
              onHorizontalDragEnd: (_) => setState(() => _peek = null),
              onHorizontalDragCancel: () => setState(() => _peek = null),
              child: SizedBox(
                height: h,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Container(
                    foregroundDecoration: BoxDecoration(border: Border.all(color: c.stroke)),
                    child: PageFace(page: p, renderer: ref.watch(rendererProvider), width: fit, sharp: _peek == null),
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          height: Km1Space.lg,
          child: CustomPaint(
            size: Size.infinite,
            painter: KoguchiPainter(
                pages: d.pages, current: i, rtl: d.rtl, line: c.strokeStrong, strong: c.brandStroke, memo: c.brandInk, tabs: false, pad: 0),
          ),
        ),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: Km1Space.xs),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(d.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: Km1Text.body1Strong.copyWith(color: c.ink)),
                Text(
                  _peek != null
                      ? '${i + 1} / ${d.pages.length}\u00a0ページ'
                      : '${d.pages.length}\u00a0ページ${d.noteCount > 0 ? '・付箋 ${d.noteCount}\u00a0枚' : ''}',
                  style: Km1Text.caption1.copyWith(color: c.inkSecondary, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ]),
            ),
          ),
          IconButton(tooltip: '「${d.title}」の操作', onPressed: widget.onMenu, icon: const Km1BIcon(Km1BIconName.more, inherit: true)),
        ]),
      ]);
    });
  }
}
