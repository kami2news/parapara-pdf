// 設計メモ（KM1 AGENTS.md 2.3）
//   主役        = 書類の表紙の並び（数のない画面。帯も計器も置かない）
//   主役の見せ方 = 読みかけの 1 冊を開いた姿で大きく、その下に厚みのある本の並び
//   次の一歩    = PDF を開く
//   画面の型    = 一覧 → 追加
//   まとまり    = 操作の 2 行（題名と追加・フォルダー）・続きから・本の並び
//   使う部品    = Km1Shell・Km1EmptyState。本（DocCover・ContinueReading・sheaf.dart）は、このアプリだけの表現
import 'dart:async';
import 'dart:math' as math;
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
import 'page_face.dart';
import 'reader.dart';
import 'settings.dart';
import 'sheaf.dart';

class ShelfScreen extends ConsumerStatefulWidget {
  const ShelfScreen({super.key});
  @override
  ConsumerState<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends ConsumerState<ShelfScreen> {
  int _tab = 0;
  String? _folder;
  String _query = '';
  final _find = TextEditingController();
  final _findFocus = FocusNode();
  bool _finding = false;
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
    _find.dispose();
    _findFocus.dispose();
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
    final c = context.km1;
    final all = s.docs.values.toList();
    final q = _query.trim().toLowerCase();
    int newer(Doc a, Doc b) => b.opened.compareTo(a.opened);
    final list = [
      for (final d in all)
        if ((_folder == null || d.folder == _folder) && d.title.toLowerCase().contains(q)) d
    ]..sort((a, b) => a.pinned != b.pinned ? (a.pinned ? -1 : 1) : (_byName ? a.title.compareTo(b.title) : newer(a, b)));
    // 読みかけのうち、いちばん最近開いた 1 冊
    final reading = [for (final d in all) if (d.last > 0) d]..sort(newer);
    final now = _folder == null && q.isEmpty && reading.isNotEmpty ? reading.first : null;
    return ColoredBox(
      color: c.surfaceMuted,
      child: LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= 720;
        final pad = wide ? Km1Space.xxl : Km1Space.lg;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _bar(c, all, s.folders, wide, pad),
          Expanded(
            child: ListView(padding: EdgeInsets.fromLTRB(pad, Km1Space.xl, pad, Km1Space.xxxl), children: [
              if (all.isEmpty)
                Km1EmptyState(
                  title: '書類はまだありません',
                  body: 'PDF を開くと、ここに表紙が並びます。${isTouchOs ? '' : 'ファイルをこの画面に置いても開けます。'}',
                  action: OutlinedButton(onPressed: _sample, child: const Text('使い方の書類で試す')),
                )
              else ...[
                if (now != null) ...[
                  ContinueReading(key: ValueKey('now-${now.id}'), doc: now, onOpen: () => _open(now)),
                  const SizedBox(height: Km1Space.xxl),
                ],
                if (list.isEmpty)
                  Km1EmptyState(title: '「${_query.trim()}」に合う書類はありません', body: '名前の一部だけでも探せます。')
                else
                  _books(list, box.maxWidth - pad * 2),
              ],
            ]),
          ),
        ]);
      }),
    );
  }

  /// 題名・探す・追加を 1 行に、フォルダーをその下の 1 行に収める
  Widget _bar(Km1Colors c, List<Doc> all, List<String> folders, bool wide, double pad) {
    final search = Semantics(
      label: '名前で探す',
      child: TextField(
        controller: _find,
        focusNode: _findFocus,
        onChanged: (v) => setState(() => _query = v),
        decoration: const InputDecoration(
          prefixIcon: Padding(padding: EdgeInsets.all(Km1Space.sm), child: Km1BIcon(Km1BIconName.search, inherit: true)),
          prefixIconConstraints: BoxConstraints(),
        ),
      ),
    );
    final finding = !wide && _finding;
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.strokeSubtle))),
      child: SafeArea(
        bottom: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: EdgeInsets.fromLTRB(pad, Km1Space.md, wide ? pad : Km1Space.sm, Km1Space.sm),
            child: Row(children: [
              if (finding) ...[
                Expanded(child: search),
                IconButton(
                    tooltip: '探すのを終える',
                    onPressed: () => setState(() {
                          _finding = false;
                          _query = '';
                          _find.clear();
                        }),
                    icon: const Km1BIcon(Km1BIconName.dismiss, inherit: true)),
              ] else ...[
                Expanded(
                  child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                    Semantics(header: true, child: Text('本棚', style: Km1Text.subtitle1.copyWith(color: c.ink))),
                    const SizedBox(width: Km1Space.sm),
                    if (all.isNotEmpty)
                      Flexible(
                          child: Text('${all.length}\u00a0冊',
                              overflow: TextOverflow.ellipsis, style: Km1Text.caption1.copyWith(color: c.inkSecondary))),
                  ]),
                ),
                if (wide && all.isNotEmpty) ...[SizedBox(width: 240, child: search), const SizedBox(width: Km1Space.sm)],
                if (!wide && all.isNotEmpty)
                  IconButton(
                      tooltip: '名前で探す',
                      onPressed: () {
                        setState(() => _finding = true);
                        WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _findFocus.requestFocus() : null);
                      },
                      icon: const Km1BIcon(Km1BIconName.search, inherit: true)),
                if (ref.watch(accountProvider).on) _SyncButton(onSettings: () => setState(() => _tab = 1)),
                if (wide)
                  TextButton.icon(
                      onPressed: _fromPhotos, icon: const Km1BIcon(Km1BIconName.camera, inherit: true), label: const Text('写真から'))
                else
                  IconButton(tooltip: '写真から作る', onPressed: _fromPhotos, icon: const Km1BIcon(Km1BIconName.camera, inherit: true)),
                const SizedBox(width: Km1Space.sm),
                FilledButton(onPressed: _pick, child: const Text('PDF を開く')),
                if (!wide) const SizedBox(width: Km1Space.sm),
              ],
            ]),
          ),
          if (all.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(left: pad - Km1Space.md, right: wide ? pad - Km1Space.md : 0),
              child: Row(children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [
                      _FolderTab('すべて', selected: _folder == null, onTap: () => setState(() => _folder = null)),
                      for (final f in folders) _FolderTab(f, selected: _folder == f, onTap: () => setState(() => _folder = f)),
                    ]),
                  ),
                ),
                if (wide)
                  TextButton.icon(
                      onPressed: () => setState(() => _byName = !_byName),
                      icon: const Km1BIcon(Km1BIconName.sort, inherit: true),
                      label: Text(_byName ? '名前順' : '開いた順'))
                else
                  Padding(
                    padding: const EdgeInsets.only(right: Km1Space.sm),
                    child: IconButton(
                        tooltip: _byName ? '名前順。開いた順に変える' : '開いた順。名前順に変える',
                        onPressed: () {
                          setState(() => _byName = !_byName);
                          toast(context, _byName ? '名前順に並べました' : '開いた順に並べました');
                        },
                        icon: const Km1BIcon(Km1BIconName.sort, inherit: true)),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }

  /// 本を棚に並べる。縦の本も横の資料も同じくらいの面積にし、下をそろえる
  Widget _books(List<Doc> docs, double width) {
    final phone = width < 560;
    const gap = Km1Space.xl;
    final cell = phone ? (width - gap) / 2 : 0.0;
    Size face(Doc d) {
      final p = d.pages.first;
      final r = p.width / p.height;
      final area = phone ? cell * cell * 1.05 : 168.0 * 220;
      var w = math.sqrt(area * r), h = w / r;
      final maxW = phone ? cell - 20 : 260.0, maxH = phone ? cell * 1.36 : 240.0;
      final k = math.min(1.0, math.min(maxW / w, maxH / h));
      w *= k;
      h *= k;
      return Size(w.floorToDouble(), h.floorToDouble());
    }

    return Wrap(
      spacing: gap,
      runSpacing: Km1Space.xxl,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        for (final d in docs)
          if (d.pages.isNotEmpty)
            SizedBox(
              width: phone ? cell : math.max(150, face(d).width) + 20,
              child: DocCover(key: ValueKey(d.id), doc: d, face: face(d), onOpen: () => _open(d), onMenu: () => _menu(d)),
            ),
      ],
    );
  }
}

/// フォルダーの見出し。塗らずに、文字の濃さと下の線だけで示す
class _FolderTab extends StatelessWidget {
  const _FolderTab(this.label, {required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = context.km1;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: context.km1Target,
          padding: const EdgeInsets.symmetric(horizontal: Km1Space.md),
          alignment: Alignment.center,
          decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: selected ? c.brandStroke : Colors.transparent, width: Km1Size.strokeThick))),
          child: Text(label, style: (selected ? Km1Text.body1Strong : Km1Text.body1).copyWith(color: selected ? c.ink : c.inkSecondary)),
        ),
      ),
    );
  }
}

/// 読みかけの 1 冊を、開いた姿で出す。左右の紙の厚みが、読んだ量と残りの量になる
class ContinueReading extends ConsumerWidget {
  const ContinueReading({super.key, required this.doc, required this.onOpen});
  final Doc doc;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.km1;
    final d = doc, n = d.pages.length, at = d.last.clamp(0, n - 1);
    final r = ref.watch(rendererProvider);
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 640;
      final p = d.pages[at];
      // 縦の本は見開き、横の資料は 1 枚で見せる
      final two = wide && p.height > p.width && n > 1;
      final v = two ? viewsOf(n, two: true, coverAlone: d.coverAlone).firstWhere((v) => v.contains(at)) : [at];
      final h = wide ? 264.0 : 132.0;
      final w = math.min(h * p.width / p.height, wide ? 400.0 : 148.0);
      final ph = w * p.height / p.width;
      final max = wide ? 12.0 : 7.0;
      final read = sheafDepth(at, max: max), rest = sheafDepth(n - 1 - at, max: max);
      final (l, rr) = d.rtl ? (rest, read) : (read, rest);
      final faces = d.rtl ? v.reversed.toList() : v;
      final book = CustomPaint(
        painter: _OpenBook(l, rr, c.stroke),
        child: Padding(
          padding: EdgeInsets.only(left: l, right: rr, bottom: 2),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final (k, i) in faces.indexed)
              SizedBox(
                width: w,
                height: ph,
                child: i == null
                    ? null
                    : CustomPaint(
                        foregroundPainter: two ? GutterPainter(hingeLeft: k == 1) : null,
                        child: Container(
                          foregroundDecoration: BoxDecoration(border: Border.all(color: c.stroke)),
                          child: PageFace(page: d.pages[i], renderer: r, width: w),
                        ),
                      ),
              ),
          ]),
        ),
      );
      final text = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text('続きから', style: Km1Text.caption1.copyWith(color: c.inkSecondary)),
        const SizedBox(height: Km1Space.xs),
        Text(d.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: (wide ? Km1Text.title : Km1Text.subtitle2).copyWith(color: c.ink)),
        const SizedBox(height: Km1Space.xs),
        Text.rich(
            TextSpan(children: [
              TextSpan(text: '${at + 1}', style: Km1Text.body1Strong.copyWith(color: c.ink)),
              TextSpan(text: ' / $n\u00a0ページ'),
              if (d.noteCount > 0) TextSpan(text: '　付箋\u00a0${d.noteCount}\u00a0枚'),
            ]),
            style: Km1Text.body1.copyWith(color: c.inkSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
        if (wide) ...[
          const SizedBox(height: Km1Space.lg),
          OutlinedButton(onPressed: onOpen, child: const Text('続きを読む')),
        ],
      ]);
      return Semantics(
        button: !wide,
        label: wide ? null : '「${d.title}」の続きを読む',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onOpen,
            behavior: HitTestBehavior.opaque,
            child: Row(children: [book, SizedBox(width: wide ? Km1Space.xxl : Km1Space.lg), Expanded(child: text)]),
          ),
        ),
      );
    });
  }
}

class _OpenBook extends CustomPainter {
  const _OpenBook(this.left, this.right, this.edge);
  final double left, right;
  final Color edge;
  @override
  void paint(Canvas canvas, Size size) {
    final page = Rect.fromLTRB(left, 0, size.width - right, size.height - 2);
    paintOpenSide(canvas, page, left, left: true, edge: edge);
    paintOpenSide(canvas, page, right, left: false, edge: edge);
  }

  @override
  bool shouldRepaint(_OpenBook o) => o.left != left || o.right != right || o.edge != edge;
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
  const DocCover({super.key, required this.doc, required this.face, required this.onOpen, required this.onMenu});
  final Doc doc;
  final Size face;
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
    final d = widget.doc, n = d.pages.length;
    final i = (_peek ?? 0).clamp(0, n - 1);
    final p = d.pages[i];
    final Size(width: w, height: h) = widget.face;
    final depth = sheafDepth(n);
    // 中のページの形が表紙と違っても、表紙の枠に収める
    final fit = math.min(w, h * p.width / p.height);
    final small = Km1Text.caption1.copyWith(color: c.inkSecondary, fontFeatures: const [FontFeature.tabularFigures()]);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Semantics(
        button: true,
        label: '${d.title}、$n ページを開く',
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
            child: CustomPaint(
              painter: BookSidePainter(pages: d.pages, face: widget.face, depth: depth, edge: c.stroke),
              child: Padding(
                padding: EdgeInsets.only(right: depth, bottom: depth * 0.6), // km1-allow: SPACE 余白ではなく、紙の厚みの分の場所
                child: Container(
                  width: w,
                  height: h,
                  color: paperColor,
                  foregroundDecoration: BoxDecoration(border: Border.all(color: c.stroke)),
                  alignment: Alignment.center,
                  child: PageFace(page: p, renderer: ref.watch(rendererProvider), width: fit, sharp: _peek == null, showNotes: false),
                ),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: Km1Space.sm),
      // 題名が 1 行でも 2 行でも、本の足元がそろう高さにする
      SizedBox(
        height: MediaQuery.textScalerOf(context).scale(60),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(d.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: Km1Text.body1Strong.copyWith(color: c.ink)),
              Row(children: [
                if (d.pinned) ...[
                  Km1BIcon(Km1BIconName.pin, size: Km1Size.iconSm, color: c.inkSecondary, semanticLabel: 'ピン留め'),
                  const SizedBox(width: Km1Space.xxs),
                ],
                Flexible(
                  child: Text(_peek != null ? '${i + 1} / $n' : d.last > 0 ? '${d.last + 1} / $n' : '$n\u00a0ページ',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
                ),
              ]),
            ]),
          ),
          IconButton(
              tooltip: '「${d.title}」の操作',
              color: c.inkSecondary,
              onPressed: widget.onMenu,
              icon: const Km1BIcon(Km1BIconName.moreVertical, inherit: true)),
        ]),
      ),
    ]);
  }
}
