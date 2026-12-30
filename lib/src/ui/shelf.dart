// 設計メモ（KM1 AGENTS.md 2.3）
//   主役        = 書類の表紙の並び（数のない画面。帯も計器も置かない）
//   主役の見せ方 = 高さをそろえた表紙を、フォルダーごとの段に並べる
//   次の一歩    = PDF を開く（直前に開いていた本があれば、いちばん上に候補として出す）
//   画面の型    = 一覧 → 追加。起動したときは必ずここから始め、勝手に本を開かない
//   まとまり    = 操作の 1 行・前回開いていた本・フォルダーの段
//   使う部品    = Km1EmptyState。移動先が設定だけなので Km1Shell は使わない。本（DocCover）は自作
import 'dart:async';
import 'dart:math' as math;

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
import 'sheaf.dart' show paperColor;

class ShelfScreen extends ConsumerStatefulWidget {
  const ShelfScreen({super.key});
  @override
  ConsumerState<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends ConsumerState<ShelfScreen> with WidgetsBindingObserver {
  bool _settingsOpen = false;

  /// 1 段に入りきらないフォルダーのうち、すべて見せている物
  final _spread = <String>{};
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
    WidgetsBinding.instance.addObserver(this);
    unawaited(_lib.sweep());
    _life = AppLifecycleListener(
      onResume: () => ref.read(accountProvider.notifier).sync(),
      // 裏に回ったら絵を手放す。抱えたままだと、端末に終わらされやすい
      onHide: () => isTouchOs ? ref.read(rendererProvider).relax() : null,
    );
    // 画面を出さずに済むなら、開いたときに同期する
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? ref.read(accountProvider.notifier).sync() : null);
  }

  late final AppLifecycleListener _life;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _life.dispose();
    _find.dispose();
    _findFocus.dispose();
    super.dispose();
  }

  @override
  void didHaveMemoryPressure() => ref.read(rendererProvider).relax();

  Future<void> _open(Doc d) async {
    _lib.put(d.copyWith(opened: DateTime.now()));
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReaderScreen(id: d.id)));
    if (!mounted) return;
    _lib.openId = null;
    unawaited(ref.read(accountProvider.notifier).sync());
  }

  Future<void> _import(List<PdfFile> files) async {
    Doc? last;
    var ok = 0;
    final bad = <String>[];
    for (final (name, read) in files) {
      try {
        final ask = passwordAsker(context, name);
        last = await _lib.importPdf(name, await read(), askPassword: ask);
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
        () async => _lib.addDoc('写真 ${dateLabel(DateTime.now())}', await _lib.photos(p, memo: false)),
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
    return Scaffold(
      backgroundColor: context.km1.surface,
      body: _settingsOpen
          ? _settings()
          : DropTarget(
              onDragEntered: (_) => setState(() => _dropping = true),
              onDragExited: (_) => setState(() => _dropping = false),
              onDragDone: (d) async {
                setState(() => _dropping = false);
                final f = [
                  for (final x in d.files)
                    if (x.name.toLowerCase().endsWith('.pdf')) (titleOf(x.name), x.readAsBytes)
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

  /// 設定。戻る操作で本棚に戻る
  Widget _settings() => PopScope(
        canPop: false,
        onPopInvokedWithResult: (did, _) => did ? null : setState(() => _settingsOpen = false),
        child: SafeArea(
          bottom: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Km1Space.xs, Km1Space.sm, Km1Space.xs, 0),
              child: TextButton.icon(
                  onPressed: () => setState(() => _settingsOpen = false),
                  icon: const Km1BIcon(Km1BIconName.arrowLeft, inherit: true),
                  label: const Text('本棚に戻る')),
            ),
            const Expanded(child: SettingsPage()),
          ]),
        ),
      );

  Widget _shelf(BuildContext context, LibraryState s) {
    final c = context.km1;
    final all = [for (final d in s.docs.values) if (d.pages.isNotEmpty) d];
    final q = _query.trim().toLowerCase();
    int newer(Doc a, Doc b) => b.opened.compareTo(a.opened);
    all.sort((a, b) => a.pinned != b.pinned ? (a.pinned ? -1 : 1) : (_byName ? a.title.compareTo(b.title) : newer(a, b)));
    final last = q.isEmpty && all.length > 1 ? all.reduce((a, b) => newer(a, b) <= 0 ? a : b) : null;
    final hits = [for (final d in all) if (d.title.toLowerCase().contains(q)) d];
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 720;
      final pad = wide ? Km1Space.xxl : Km1Space.lg;
      final width = box.maxWidth - pad * 2;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _bar(c, all, wide, pad),
        Expanded(
          child: ListView(padding: EdgeInsets.fromLTRB(pad, Km1Space.sm, pad, Km1Space.xxxl), children: [
            if (all.isEmpty)
              Km1EmptyState(
                title: '書類はまだありません',
                body: 'PDF を開くと、ここに表紙が並びます。${isTouchOs ? '' : 'ファイルをこの画面に置いても開けます。'}',
                action: OutlinedButton(onPressed: _sample, child: const Text('使い方の書類で試す')),
              )
            else if (hits.isEmpty)
              Km1EmptyState(title: '「${_query.trim()}」に合う書類はありません', body: '名前の一部だけでも探せます。')
            else if (q.isNotEmpty)
              ..._group(c, '見つかった書類', hits, width, wide, all: true)
            else ...[
              if (last != null) ...[
                Align(alignment: Alignment.centerLeft, child: LastOpened(key: ValueKey('last-${last.id}'), doc: last, onOpen: () => _open(last))),
                const SizedBox(height: Km1Space.xxl),
              ],
              ..._groups(c, s.folders, all, width, wide),
            ],
          ]),
        ),
      ]);
    });
  }

  static const _gap = Km1Space.xl;

  /// 表紙の大きさ。高さをそろえ、極端に横長の物だけ幅で止める
  Size _face(Doc d, double width, bool wide) {
    final p = d.pages.first;
    final h = wide ? 208.0 : 176.0;
    final w = h * p.width / p.height;
    final max = math.min(width, h * 1.8);
    return w > max ? Size(max, max * p.height / p.width) : Size(w, h);
  }

  double _span(Doc d, double width, bool wide) => math.max(_face(d, width, wide).width, 96);

  /// フォルダーごとの段。冊数の少ないフォルダーは、入るだけ同じ段に並べて間延びを防ぐ
  List<Widget> _groups(Km1Colors c, List<String> folders, List<Doc> all, double width, bool wide) {
    if (folders.isEmpty) return _group(c, 'すべての書類', all, width, wide, all: true);
    const between = Km1Space.xxxl + Km1Space.lg;
    // 画面の外の段は組み立てない。冊数が増えても重くならないよう、1 段ずつ並びに入れる
    final out = <Widget>[];
    var line = <Widget>[];
    void close() {
      if (line.isEmpty) return;
      out.addAll([Row(crossAxisAlignment: CrossAxisAlignment.start, children: line), const SizedBox(height: Km1Space.xl)]);
      line = [];
    }

    var used = double.infinity;
    for (final f in [...folders, '']) {
      final docs = [for (final d in all) if (d.folder == f) d];
      if (docs.isEmpty) continue;
      final w = docs.fold(-_gap, (n, d) => n + _gap + _span(d, width, wide));
      final name = f.isEmpty ? 'フォルダーなし' : f;
      if (w <= width) {
        final item = SizedBox(width: math.min(width, math.max(w, 120)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _group(c, name, docs, width, wide, all: true)));
        if (used + between + w <= width) {
          line.addAll([const SizedBox(width: between), item]);
          used += between + w;
        } else {
          close();
          line.add(item);
          used = math.max(w, 120);
        }
      } else {
        close();
        out.addAll(_group(c, name, docs, width, wide,
            all: _spread.contains(f), onSpread: () => setState(() => _spread.contains(f) ? _spread.remove(f) : _spread.add(f))));
        out.add(const SizedBox(height: Km1Space.xl));
        used = double.infinity;
      }
    }
    close();
    return out;
  }

  /// 見出しと表紙の並び。[all] でなければ 1 段に入るだけ見せる
  List<Widget> _group(Km1Colors c, String name, List<Doc> docs, double width, bool wide, {required bool all, VoidCallback? onSpread}) {
    final rows = <List<Doc>>[];
    var used = double.infinity;
    for (final d in docs) {
      final w = _span(d, width, wide);
      if (used + _gap + w > width) {
        if (!all && rows.isNotEmpty) break;
        rows.add([d]);
        used = w;
      } else {
        rows.last.add(d);
        used += _gap + w;
      }
    }
    return [
      ConstrainedBox(
        constraints: BoxConstraints(minHeight: context.km1Target),
        child: Row(children: [
          Flexible(
            child: Semantics(
                header: true, child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Km1Text.subtitle2.copyWith(color: c.ink))),
          ),
          const SizedBox(width: Km1Space.sm),
          Text('${docs.length}\u00a0冊', style: Km1Text.caption1.copyWith(color: c.inkSecondary)),
          if (onSpread != null) ...[
            const SizedBox(width: Km1Space.sm),
            TextButton(
                onPressed: onSpread,
                child: Text(all ? '1\u00a0段に戻す' : 'すべて見る', semanticsLabel: all ? '「$name」を 1 段に戻す' : '「$name」をすべて見る')),
          ],
        ]),
      ),
      const SizedBox(height: Km1Space.xs),
      for (final (i, row) in rows.indexed) ...[
        if (i > 0) const SizedBox(height: Km1Space.md),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final (k, d) in row.indexed) ...[
            if (k > 0) const SizedBox(width: _gap),
            SizedBox(
              width: _span(d, width, wide),
              child: DocCover(
                  key: ValueKey(d.id),
                  doc: d,
                  face: _face(d, width, wide),
                  height: wide ? 208 : 176,
                  onOpen: () => _open(d),
                  onMenu: () => _menu(d)),
            ),
          ],
        ]),
      ],
    ];
  }

  /// 題名・探す・追加の 1 行
  Widget _bar(Km1Colors c, List<Doc> all, bool wide, double pad) {
    void sort() => setState(() => _byName = !_byName);
    final search = Semantics(
      label: '名前で探す',
      child: TextField(
        controller: _find,
        focusNode: _findFocus,
        onChanged: (v) => setState(() => _query = v),
        decoration: const InputDecoration(
          isDense: true,
          contentPadding: EdgeInsets.symmetric(vertical: Km1Space.sm),
          hintText: '名前で探す',
          prefixIcon: Padding(
              padding: EdgeInsets.symmetric(horizontal: Km1Space.sm), child: Km1BIcon(Km1BIconName.search, size: Km1Size.iconSm, inherit: true)),
          prefixIconConstraints: BoxConstraints(),
        ),
      ),
    );
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(pad, Km1Space.md, wide ? pad : Km1Space.sm, Km1Space.sm),
        child: Row(children: [
          if (!wide && _finding) ...[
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
              child: Semantics(
                  header: true,
                  child: Text('本棚', maxLines: 1, overflow: TextOverflow.ellipsis, style: Km1Text.subtitle1.copyWith(color: c.ink))),
            ),
            if (wide && all.length > 1)
              TextButton.icon(
                  onPressed: sort, icon: const Km1BIcon(Km1BIconName.sort, inherit: true), label: Text(_byName ? '名前順' : '開いた順')),
            if (wide && all.isNotEmpty) ...[const SizedBox(width: Km1Space.sm), SizedBox(width: 240, child: search), const SizedBox(width: Km1Space.sm)],
            if (!wide && all.isNotEmpty)
              IconButton(
                  tooltip: '名前で探す',
                  onPressed: () {
                    setState(() => _finding = true);
                    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _findFocus.requestFocus() : null);
                  },
                  icon: const Km1BIcon(Km1BIconName.search, inherit: true)),
            if (wide && ref.watch(accountProvider).on) _SyncButton(onSettings: () => setState(() => _settingsOpen = true)),
            if (wide)
              TextButton.icon(onPressed: _fromPhotos, icon: const Km1BIcon(Km1BIconName.camera, inherit: true), label: const Text('写真から')),
            if (wide)
              IconButton(
                  tooltip: '設定', onPressed: () => setState(() => _settingsOpen = true), icon: const Km1BIcon(Km1BIconName.settings, inherit: true))
            else
              IconButton(tooltip: 'そのほかの操作', onPressed: () => _more(all), icon: const Km1BIcon(Km1BIconName.more, inherit: true)),
            const SizedBox(width: Km1Space.sm),
            FilledButton(onPressed: _pick, child: const Text('PDF を開く')),
            if (!wide) const SizedBox(width: Km1Space.sm),
          ],
        ]),
      ),
    );
  }

  /// 狭い画面で、上の行に入らない操作
  Future<void> _more(List<Doc> all) async {
    final on = ref.read(accountProvider).on;
    final a = await choose<String>(context, '本棚', [
      const Choice('photo', '写真から作る', Km1BIconName.camera),
      if (all.length > 1) Choice('sort', _byName ? '開いた順に並べる' : '名前順に並べる', Km1BIconName.sort),
      if (on) const Choice('sync', 'いま同期する', Km1BIconName.sync),
      const Choice('settings', '設定', Km1BIconName.settings),
    ]);
    if (a == null || !mounted) return;
    switch (a) {
      case 'photo':
        await _fromPhotos();
      case 'sort':
        setState(() => _byName = !_byName);
      case 'sync':
        await syncNow(context, ref, () => setState(() => _settingsOpen = true));
      case 'settings':
        setState(() => _settingsOpen = true);
    }
  }
}

/// 直前に開いていた本の候補。押したときだけ、前回のページから開く
class LastOpened extends ConsumerWidget {
  const LastOpened({super.key, required this.doc, required this.onOpen});
  final Doc doc;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.km1;
    final n = doc.pages.length, at = doc.last.clamp(0, n - 1);
    final p = doc.pages[at];
    final w = math.min(96 * p.width / p.height, 128.0);
    final small = Km1Text.caption1.copyWith(color: c.inkSecondary, fontFeatures: const [FontFeature.tabularFigures()]);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 640),
      child: Material(
        color: c.surfaceMuted,
        borderRadius: BorderRadius.circular(Km1Radius.md),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Semantics(
            button: true,
            child: Padding(
              padding: const EdgeInsets.all(Km1Space.lg),
              child: Row(children: [
                Container(
                  foregroundDecoration: BoxDecoration(border: Border.all(color: c.stroke)),
                  child: PageFace(page: p, renderer: ref.watch(rendererProvider), width: w, cover: true),
                ),
                const SizedBox(width: Km1Space.lg),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text('前回開いていた本', style: small),
                    const SizedBox(height: Km1Space.xxs),
                    Text(doc.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: Km1Text.subtitle2.copyWith(color: c.ink)),
                    const SizedBox(height: Km1Space.xxs),
                    Text(at > 0 ? '${at + 1} / $n\u00a0ページ' : '$n\u00a0ページ', style: small),
                  ]),
                ),
                const SizedBox(width: Km1Space.sm),
                Km1BIcon(Km1BIconName.chevronRight, color: c.inkSecondary),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// いま同期して、結果を知らせる
Future<void> syncNow(BuildContext context, WidgetRef ref, VoidCallback onSettings) async {
  final p = ref.read(accountProvider).phase;
  if (p == SyncPhase.needsLogin || p == SyncPhase.full) return onSettings();
  await ref.read(accountProvider.notifier).sync();
  final b = ref.read(accountProvider);
  if (!context.mounted) return;
  if (b.phase == SyncPhase.idle) toast(context, syncedText(b));
  if (b.message != null) toast(context, b.message!);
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
      onPressed: () => syncNow(context, ref, onSettings),
      icon: Km1BIcon(icon, inherit: true),
      label: Text(label),
    );
  }
}

/// 本棚の 1 冊。表紙の上を横になぞると、開かずに中をぱらぱら見られる。
class DocCover extends ConsumerStatefulWidget {
  const DocCover({super.key, required this.doc, required this.face, required this.height, required this.onOpen, required this.onMenu});
  final Doc doc;
  final Size face;

  /// 段の高さ。低い表紙は、下にそろえる
  final double height;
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
            child: Container(
              height: widget.height,
              alignment: Alignment.bottomLeft,
              child: Container(
                width: w,
                height: h,
                color: paperColor,
                foregroundDecoration: BoxDecoration(border: Border.all(color: c.stroke)),
                alignment: Alignment.center,
                child: PageFace(page: p, renderer: ref.watch(rendererProvider), width: fit, sharp: _peek == null, cover: _peek == null, showNotes: false),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: Km1Space.sm),
      // 題名を押しても開く。読み上げでは、表紙のボタンが同じ役目をする
      MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: widget.onOpen,
          onLongPress: widget.onMenu,
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            width: double.infinity,
            child: Text(d.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: Km1Text.body1Strong.copyWith(color: c.ink)),
          ),
        ),
      ),
      Row(children: [
        if (d.pinned) ...[
          Km1BIcon(Km1BIconName.pin, size: Km1Size.iconSm, color: c.inkSecondary, semanticLabel: 'ピン留め'),
          const SizedBox(width: Km1Space.xxs),
        ],
        Expanded(
          child: Text(_peek != null ? '${i + 1} / $n' : d.last > 0 ? '${d.last + 1} / $n' : '$n\u00a0ページ',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
        ),
        IconButton(
            tooltip: '「${d.title}」の操作',
            color: c.inkSecondary,
            onPressed: widget.onMenu,
            icon: const Km1BIcon(Km1BIconName.moreVertical, inherit: true)),
      ]),
    ]);
  }
}
