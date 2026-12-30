// 設計メモ（KM1 AGENTS.md 2.3）
//   主役        = 開いているページ
//   主役の見せ方 = 画面の大半を占めるページの台（Stage）。帯も計器も置かない
//   次の一歩    = 書く（書いている間は「書き終える」）
//   画面の型    = KM1 に読む画面の型がないので、上に題名の行・中に台・下に前後のページの並び
//   まとまり    = 題名の行・ページ・道具の列（書くときだけ）・前後のページ
//   使う部品    = Km1Segmented・IconButton・FilledButton・showKm1BottomSheet。前後のページの並び（PageStrip）とページの台は自作
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';

import '../export.dart';
import '../library.dart';
import '../memo_pdf.dart';
import '../models.dart';
import '../render.dart';
import 'common.dart';
import 'overview.dart';
import 'page_strip.dart';
import 'present.dart';
import 'stage.dart';

final _penColors = [
  (Km1Colors.light.ink, '黒'),
  (Km1Category.red, '赤'),
  (Km1Category.blue, '青'),
];
const _markerColors = [
  (Km1Category.marigold, '黄'),
  (Km1Category.seafoam, '緑'),
  (Km1Category.pink, '桃'),
];
const _penWidths = [(1.0, '細い'), (2.0, 'ふつう'), (4.0, '太い')];
const _markerWidths = [(8.0, '細い'), (14.0, 'ふつう'), (22.0, '太い')];
const _eraserWidths = [(4.0, '細い'), (8.0, 'ふつう'), (20.0, '太い')];

class _Hit {
  _Hit(this.page, this.start, this.end, this.before, this.match, this.after);
  final int page, start, end;
  final String before, match, after;
}

class ReaderScreen extends ConsumerStatefulWidget {
  const ReaderScreen({super.key, required this.id});
  final String id;
  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends ConsumerState<ReaderScreen> with WidgetsBindingObserver {
  final _stage = GlobalKey<StageState>();
  final _focus = FocusNode();
  late int _page;
  Tool _tool = Tool.read;
  bool _scrub = false;
  /// 上下の帯を消して、ページだけにしているか
  bool _full = false;

  /// 戻り方は、起動してから最初の 1 回だけ知らせる
  static bool _told = false;
  Tools get _tools => ref.read(libraryProvider).tools;

  // 元に戻す用。ページの並びは書き換えずに作り直すので、前の並びを覚えておくだけでよい
  final _undo = <List<PageRef>>[], _redo = <List<PageRef>>[];
  List<PageRef>? _before; // 続けて動かしている間の、最初の並び

  bool _searching = false;
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  List<_Hit> _hits = const [];
  int _hit = 0;
  bool _looking = false;
  int _run = 0;
  Map<int, List<Rect>> _marks = const {};
  bool _closed = false;

  late final Library _lib = ref.read(libraryProvider.notifier);
  late final PageRenderer _r = ref.read(rendererProvider);
  Doc get _doc => ref.read(libraryProvider).docs[widget.id]!;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lib.openId = widget.id;
    _page = _doc.last.clamp(0, _doc.pages.length - 1);
    _warm();
  }

  @override
  void dispose() {
    _closed = true;
    _warmer?.cancel();
    if (_full) unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    if (_lib.openId == widget.id) _lib.openId = null;
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    _query.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s != AppLifecycleState.resumed) unawaited(_lib.flush());
  }

  Timer? _warmer;

  /// 小さい絵を先に作っておき、なぞったときに白いページが出ないようにする。
  /// めくっている間は手を止め、落ち着いてから、いまのページの近くから外へ作る。
  void _warm() {
    _warmer?.cancel();
    late final Timer me;
    bool on() => !_closed && identical(_warmer, me);
    me = _warmer = Timer(const Duration(milliseconds: 900), () async {
      final n = _doc.pages.length, from = _page;
      for (var k = 0, made = 0; k < n * 2 && made < PageRenderer.warmPages && on(); k++) {
        final i = from + (k.isEven ? k ~/ 2 : -(k ~/ 2) - 1);
        if (i < 0 || i >= _doc.pages.length) continue;
        made++;
        try {
          (await _r.image(_doc.pages[i], PageRenderer.thumbWidth, rank: Rank.warm, wanted: on))?.dispose();
        } catch (_) {/* 開けないページは PageFace が知らせる */}
      }
    });
  }

  /// ページだけの画面に切り替える。もう一度押すと戻る
  void _toggleFull() {
    if (_tool != Tool.read || _searching) return;
    setState(() => _full = !_full);
    unawaited(SystemChrome.setEnabledSystemUIMode(_full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge));
    if (_full && !_told) toast(context, isTouchOs ? '真ん中を押すと、元の画面に戻ります' : '真ん中を押すか Esc で、元の画面に戻ります');
    _told = true;
    _focus.requestFocus();
  }

  void _go(int p) {
    if (p == _page || p < 0 || p >= _doc.pages.length) return;
    setState(() => _page = p);
    _warm();
    if (!_scrub) _lib.put(_doc.copyWith(last: p));
  }

  // ---- 直す ----

  void _set(List<PageRef> pages, {bool remember = true}) {
    if (remember) {
      _undo.add(_doc.pages);
      if (_undo.length > 100) _undo.removeAt(0);
      _redo.clear();
    }
    setState(() => _page = _page.clamp(0, pages.length - 1));
    _lib.put(_doc.copyWith(pages: pages, last: _page));
  }

  void _setPage(int i, PageRef p, {bool remember = true}) =>
      _set([for (final (k, q) in _doc.pages.indexed) k == i ? p : q], remember: remember);

  void _back(List<List<PageRef>> from, List<List<PageRef>> to) {
    if (from.isEmpty) return toast(context, identical(from, _undo) ? '戻す操作はもうありません。' : 'やり直す操作はありません。');
    to.add(_doc.pages);
    final p = from.removeLast();
    setState(() => _page = _page.clamp(0, p.length - 1));
    _lib.put(_doc.copyWith(pages: p, last: _page));
  }

  /// なぞる間は 1 つの操作にまとめる
  void _begin() => _before ??= _doc.pages;
  void _commit() {
    final b = _before;
    _before = null;
    if (b == null || identical(b, _doc.pages)) return;
    setState(() {
      _undo.add(b);
      _redo.clear();
    });
  }

  /// 2 本の指で拡大し始めたとき、最初の指が触れて変えた分を元に戻す
  void _cancel() {
    final b = _before;
    _before = null;
    if (b != null && !identical(b, _doc.pages)) _set(b, remember: false);
  }

  void _erase(int i, Offset at, double r) {
    final p = _doc.pages[i];
    final left = [for (final s in p.ink) if (!s.hit(at, r)) s];
    if (left.length == p.ink.length) return;
    _begin();
    _setPage(i, p.copyWith(ink: left), remember: false);
  }

  void _moveNote(int i, Note n, Offset at) {
    _begin();
    final p = _doc.pages[i];
    _setPage(i, p.copyWith(notes: [for (final m in p.notes) m.id == n.id ? m.copyWith(at: at) : m]), remember: false);
  }

  void _placeNote(int i, Offset at) {
    final p = _doc.pages[i];
    final n = Note(id: newId(), at: at, color: _tools.noteColor);
    _setPage(i, p.copyWith(notes: [...p.notes, n]));
    setState(() => _tool = Tool.read);
    unawaited(_openNote(i, n));
  }

  Future<void> _openNote(int i, Note n) async {
    _commit();
    // どの閉じ方（保存・×・Esc・外を押す）でも、書いた文を失わない
    var r = n;
    final deleted = await showKm1BottomSheet<bool>(
            context: context, title: '付箋', builder: (_) => _NoteEditor(note: n, onChanged: (v) => r = v)) ==
        true;
    if (!mounted) return;
    final k = _doc.pages.indexWhere((p) => p.notes.any((m) => m.id == n.id));
    if (k < 0) return;
    final p = _doc.pages[k];
    if (deleted) {
      _setPage(k, p.copyWith(notes: [for (final m in p.notes) if (m.id != n.id) m]));
    } else if (r.text != n.text || r.color != n.color) {
      _lib.setTools(_tools.copyWith(noteColor: r.color));
      _setPage(k, p.copyWith(notes: [for (final m in p.notes) m.id == n.id ? m.copyWith(text: r.text, color: r.color) : m]));
    }
    _focus.requestFocus();
  }

  Future<void> _insert() async {
    final k = await choose<String>(context, '${_page + 1}\u00a0ページの後に挟む', [
      const Choice('blank', '白紙', Km1BIconName.document),
      const Choice('ruled', '罫線', Km1BIconName.list, description: '8\u00a0mm 幅'),
      const Choice('grid', '方眼', Km1BIconName.grid, description: '5\u00a0mm 方眼'),
      const Choice('photo', '写真', Km1BIconName.image),
      if (isPhone) const Choice('camera', 'カメラで撮る', Km1BIconName.camera),
      const Choice('pdf', '別の PDF', Km1BIconName.attach),
    ]);
    if (k == null || !mounted) return;
    final now = _doc.pages[_page];
    Future<List<PageRef>> make() async {
      switch (k) {
        case 'photo' || 'camera':
          final p = await pickPhotos(camera: k == 'camera');
          return p.isEmpty ? const [] : _lib.photos(p);
        case 'pdf':
          final out = <PageRef>[];
          for (final (name, read) in await pickPdfs()) {
            if (!mounted) return const [];
            final ask = passwordAsker(context, name);
            out.addAll(await _lib.addPdf(await read(), askPassword: ask));
          }
          return out;
        default:
          return _lib.memo(MemoKind.values.byName(k), now.width, now.height);
      }
    }

    try {
      final add = await make();
      if (add.isEmpty || !mounted) return;
      final at = _page + 1;
      _set([..._doc.pages.take(at), ...add, ..._doc.pages.skip(at)]);
      _go(at);
    } on PasswordCanceled {
      return;
    } catch (e) {
      debugPrint('挟む: $e');
      if (mounted) toast(context, 'ページを挟めませんでした。ファイルが壊れていないか確かめてください。');
    }
  }

  // ---- 探す ----

  Future<void> _search() async {
    final q = _query.text.trim().toLowerCase();
    final run = ++_run;
    setState(() {
      _hits = const [];
      _marks = const {};
      _hit = 0;
      _looking = q.isNotEmpty;
    });
    if (q.isEmpty) return;
    // PDF の文字は途中で改行や空白が入るので、詰めてから比べる
    final key = q.replaceAll(RegExp(r'\s'), '');
    final pages = _doc.pages;
    final found = <_Hit>[];
    for (var i = 0; i < pages.length; i++) {
      try {
        final t = (await _r.text(pages[i]))?.fullText ?? '';
        if (run != _run || !mounted) return;
        final map = <int>[];
        final b = StringBuffer();
        for (var k = 0; k < t.length; k++) {
          if (t[k].trim().isEmpty) continue;
          final l = t[k].toLowerCase();
          b.write(l.length == 1 ? l : t[k]);
          map.add(k);
        }
        final s = b.toString();
        for (var at = s.indexOf(key); at >= 0; at = s.indexOf(key, at + key.length)) {
          final a = map[at], z = map[at + key.length - 1] + 1;
          String flat(String v) => v.replaceAll(RegExp(r'\s+'), ' ');
          found.add(_Hit(i, a, z, flat(t.substring((a - 12).clamp(0, a), a)), flat(t.substring(a, z)),
              flat(t.substring(z, (z + 24).clamp(z, t.length)))));
        }
      } catch (e) {
        debugPrint('検索: ${i + 1} ページ $e');
      }
      if (found.length > 500) break;
    }
    if (run != _run || !mounted) return;
    setState(() {
      _hits = found;
      _looking = false;
    });
    if (found.isEmpty) return;
    final near = found.indexWhere((h) => h.page >= _page);
    await _showHit(near < 0 ? 0 : near);
  }

  Future<void> _showHit(int k) async {
    if (_hits.isEmpty) return;
    k = (k + _hits.length) % _hits.length;
    final h = _hits[k], run = _run;
    setState(() => _hit = k);
    _go(h.page);
    final r = await _r.rects(_doc.pages[h.page], h.start, h.end);
    if (mounted && run == _run) setState(() => _marks = {h.page: r});
  }

  void _openSearch() {
    setState(() => _searching = true);
    // ページの方が入力を持っているので、欄ができてから移す
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _queryFocus.requestFocus() : null);
  }

  void _closeSearch() {
    _run++;
    _query.clear();
    setState(() {
      _searching = _looking = false;
      _hits = const [];
      _marks = const {};
    });
    _focus.requestFocus();
  }

  // ---- ほかの画面 ----

  Future<void> _overview() async {
    final i = await Navigator.push(
        context, MaterialPageRoute<int>(builder: (_) => OverviewScreen(id: widget.id, current: _page, onEdit: _set)));
    if (!mounted) return;
    if (i != null) _go(i);
    _focus.requestFocus();
  }

  Future<void> _present() async {
    await _lib.flush();
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars(); // 映す画面に通知を残さない
    final i = await Navigator.push(context, MaterialPageRoute<int>(builder: (_) => PresentScreen(doc: _doc, start: _page)));
    if (!mounted) return;
    if (i != null) _go(i);
    _focus.requestFocus();
  }

  Future<void> _layout() => showKm1BottomSheet<void>(
        context: context,
        title: 'ページの見せ方',
        builder: (_) => Consumer(builder: (context, ref, _) {
          final d = ref.watch(libraryProvider.select((s) => s.docs[widget.id]))!;
          return Km1SettingGroup(title: d.title, children: [
            Km1SettingRow(
              title: '並べ方',
              description: '自動は、横長の画面で見開きになります。',
              control: Km1Segmented<Spread>(
                label: '並べ方',
                value: d.spread,
                onChanged: (v) => _lib.put(d.copyWith(spread: v)),
                options: const [
                  Km1SegmentOption(Spread.auto, '自動'),
                  Km1SegmentOption(Spread.single, '1 枚'),
                  Km1SegmentOption(Spread.double, '見開き'),
                ],
              ),
            ),
            Km1SettingRow(
                title: '右から左へめくる', description: '縦書きの本や漫画に。', switchValue: d.rtl, onSwitch: (v) => _lib.put(d.copyWith(rtl: v))),
            Km1SettingRow(
                title: '1 ページ目を表紙にする',
                description: '見開きのとき、1 ページ目だけを 1 枚で出します。',
                switchValue: d.coverAlone,
                onSwitch: (v) => _lib.put(d.copyWith(coverAlone: v))),
          ]);
        }),
      );

  Future<void> _more(bool narrow) async {
    final k = await choose<String>(context, _doc.title, [
      if (narrow) const Choice('search', '文字を探す', Km1BIconName.search),
      if (narrow) const Choice('insert', 'ページを挟む', Km1BIconName.add, description: '白紙・罫線・方眼・写真・別の PDF'),
      if (narrow) const Choice('present', '映す', Km1BIconName.devices, description: '画面いっぱいに出して、赤い点で指します'),
      const Choice('full', '全画面で読む', Km1BIconName.expand, description: 'ページの真ん中を押しても切り替わります'),
      const Choice('layout', 'ページの見せ方', Km1BIconName.book, description: '見開き・めくる向き'),
      const Choice('share', 'PDF に書き出す', Km1BIconName.share, description: '書き込みと付箋を入れます'),
      const Choice('one', 'このページだけ書き出す', Km1BIconName.document),
      const Choice('print', '印刷', Km1BIconName.print),
      if (!isTouchOs) const Choice('keys', 'キーボードの操作', Km1BIconName.keyboard),
    ]);
    if (!mounted) return;
    switch (k) {
      case 'search':
        _openSearch();
      case 'insert':
        await _insert();
      case 'present':
        await _present();
      case 'full':
        _toggleFull();
      case 'layout':
        await _layout();
      case 'share':
        await output(context, ref, _doc, Out.share);
      case 'one':
        await output(context, ref, _doc.copyWith(title: '${_doc.title} p${_page + 1}'), Out.share, pages: [_doc.pages[_page]]);
      case 'print':
        await output(context, ref, _doc, Out.print);
      case 'keys':
        await showKm1BottomSheet<void>(
          context: context,
          title: 'キーボードの操作',
          builder: (_) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (a, b) in const [
              ('めくる', '← → ・ PageUp PageDown ・ スペース'),
              ('最初・最後へ', 'Home ・ End'),
              ('元に戻す・やり直す', 'Ctrl+Z ・ Ctrl+Y'),
              ('文字を探す', 'Ctrl+F'),
              ('拡大・縮小', '+ ・ − ・ 0 で元の大きさ'),
              ('ページだけの全画面', 'F ・ 戻るときは Esc'),
              ('書く・付箋・映す', 'P ・ N ・ F5'),
            ])
              Km1ListItem(title: a, description: b),
          ]),
        );
    }
    if (mounted && !_searching) _focus.requestFocus();
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent || _queryFocus.hasFocus) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final kb = HardwareKeyboard.instance;
    // ボタンに移っているときは、ボタンの操作（スペース・矢印・文字）を横取りしない
    if (!node.hasPrimaryFocus &&
        !kb.isControlPressed &&
        !kb.isMetaPressed &&
        k != LogicalKeyboardKey.f5 &&
        k != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    final s = _stage.currentState;
    final rtl = _doc.rtl;
    // 押しっぱなしの分はためない。離したら、すぐ止まる
    if (e is KeyRepeatEvent && (s?.waiting ?? false)) return KeyEventResult.handled;
    if (kb.isControlPressed || kb.isMetaPressed) {
      if (k == LogicalKeyboardKey.keyZ) {
        kb.isShiftPressed ? _back(_redo, _undo) : _back(_undo, _redo);
      } else if (k == LogicalKeyboardKey.keyY) {
        _back(_redo, _undo);
      } else if (k == LogicalKeyboardKey.keyF) {
        _openSearch();
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight) {
      rtl ? s?.prev() : s?.next();
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      rtl ? s?.next() : s?.prev();
    } else if (k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.arrowDown) {
      s?.next();
    } else if (k == LogicalKeyboardKey.pageUp || k == LogicalKeyboardKey.arrowUp) {
      s?.prev();
    } else if (k == LogicalKeyboardKey.home) {
      _go(0);
    } else if (k == LogicalKeyboardKey.end) {
      _go(_doc.pages.length - 1);
    } else if (e.character == '+' || e.character == '=') {
      s?.zoomBy(1.25);
    } else if (e.character == '-') {
      s?.zoomBy(0.8);
    } else if (e.character == '0') {
      s?.zoomReset();
    } else if (k == LogicalKeyboardKey.keyP) {
      setState(() => _tool = _writing ? Tool.read : Tool.pen);
    } else if (k == LogicalKeyboardKey.keyF) {
      _toggleFull();
    } else if (k == LogicalKeyboardKey.keyN) {
      setState(() => _tool = Tool.note);
    } else if (k == LogicalKeyboardKey.f5) {
      unawaited(_present());
    } else if (k == LogicalKeyboardKey.escape) {
      if (_tool != Tool.read) {
        setState(() => _tool = Tool.read);
      } else if (_full) {
        _toggleFull();
      } else {
        Navigator.maybePop(context);
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  bool get _writing => _tool == Tool.pen || _tool == Tool.marker || _tool == Tool.eraser;

  // ---- 画面 ----

  @override
  Widget build(BuildContext context) {
    final c = context.km1;
    final d = ref.watch(libraryProvider.select((s) => s.docs[widget.id]));
    final penOnly = ref.watch(libraryProvider.select((s) => s.penOnly));
    final pens = ref.watch(libraryProvider.select((s) => s.tools));
    if (d == null) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < Km1Breakpoint.lg;
    final two = switch (d.spread) {
      Spread.auto => size.width > size.height * 1.1 && size.width >= Km1Breakpoint.lg,
      Spread.single => false,
      Spread.double => true,
    };
    final marker = _tool == Tool.marker;
    final full = _full && _tool == Tool.read && !_searching;
    return PopScope(
      onPopInvokedWithResult: (_, _) => unawaited(_lib.flush()),
      child: Scaffold(
        backgroundColor: c.surface,
        body: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _key,
          child: SafeArea(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (!full) ...[_searching ? _searchBar(c, narrow) : _head(c, d, narrow), Divider(height: 1, color: c.strokeSubtle)],
              Expanded(
                child: Semantics(
                  // 読み上げでも、ページだけの画面から戻れるようにする
                  container: full,
                  button: full ? true : null,
                  label: full ? '元の画面に戻る' : null,
                  onTap: full ? _toggleFull : null,
                  child: Listener(
                  onPointerDown: (_) => _focus.requestFocus(),
                  // 付箋を動かし終えたら、そこまでを 1 つの操作にする
                  onPointerUp: (_) => WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _commit() : null),
                  child: Stage(
                    key: _stage,
                    pages: d.pages,
                    current: _page.clamp(0, d.pages.length - 1),
                    two: two,
                    coverAlone: d.coverAlone,
                    rtl: d.rtl,
                    renderer: _r,
                    tool: _tool,
                    color: (marker ? _markerColors[pens.markerColor] : _penColors[pens.penColor]).$1.toARGB32(),
                    width: (marker ? _markerWidths[pens.markerWidth] : _penWidths[pens.penWidth]).$1,
                    penOnly: penOnly,
                    scrubbing: _scrub,
                    marks: _marks,
                    onPage: _go,
                    onCenter: _toggleFull,
                    bleed: full,
                    onStroke: (i, s) => _setPage(i, _doc.pages[i].copyWith(ink: [..._doc.pages[i].ink, s])),
                    onErase: _erase,
                    onEraseEnd: _commit,
                    onTouchCancel: _cancel,
                    eraser: _eraserWidths[pens.eraserWidth].$1,
                    onPlaceNote: _placeNote,
                    onOpenNote: _openNote,
                    onMoveNote: _moveNote,
                  ),
                ),
                ),
              ),
              if (!full) Divider(height: 1, color: c.strokeSubtle),
              if (_writing) _pens(c, pens, narrow),
              if (_tool == Tool.note)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Km1Space.lg, vertical: Km1Space.sm),
                  child: Row(children: [
                    Expanded(child: Text('付箋を貼る場所を押してください。', style: Km1Text.body1.copyWith(color: c.ink))),
                    OutlinedButton(onPressed: () => setState(() => _tool = Tool.read), child: const Text('キャンセル')),
                  ]),
                ),
              if (!full) _foot(c, d, two, size.height < 480),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _head(Km1Colors c, Doc d, bool narrow) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: Km1Space.sm, vertical: Km1Space.xs),
        child: Row(children: [
          IconButton(
              tooltip: '本棚に戻る', onPressed: () => Navigator.pop(context), icon: const Km1BIcon(Km1BIconName.arrowLeft, inherit: true)),
          const SizedBox(width: Km1Space.xs),
          Expanded(child: Text(d.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Km1Text.body1Strong.copyWith(color: c.ink))),
          if (!narrow) ...[
            for (final (l, i, f) in [
              ('探す', Km1BIconName.search, () => _openSearch()),
              ('挟む', Km1BIconName.add, _insert),
              ('映す', Km1BIconName.devices, _present),
            ])
              TextButton.icon(onPressed: f, icon: Km1BIcon(i, inherit: true), label: Text(l)),
          ],
          IconButton(tooltip: 'そのほかの操作', onPressed: () => _more(narrow), icon: const Km1BIcon(Km1BIconName.more, inherit: true)),
          const SizedBox(width: Km1Space.xs),
          TextButton(onPressed: () => setState(() => _tool = _tool == Tool.note ? Tool.read : Tool.note), child: const Text('付箋')),
          const SizedBox(width: Km1Space.sm),
          FilledButton(
              onPressed: () => setState(() => _tool = _writing ? Tool.read : Tool.pen), child: Text(_writing ? '書き終える' : '書く')),
        ]),
      );

  Widget _searchBar(Km1Colors c, bool narrow) {
    final h = _hits.isEmpty ? null : _hits[_hit];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Km1Space.sm, vertical: Km1Space.xs),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          IconButton(tooltip: '検索を閉じる', onPressed: _closeSearch, icon: const Km1BIcon(Km1BIconName.dismiss, inherit: true)),
          const SizedBox(width: Km1Space.xs),
          Expanded(
            child: Semantics(
              label: '書類の中の文字を探す',
              child: CallbackShortcuts(
                bindings: {const SingleActivator(LogicalKeyboardKey.escape): _closeSearch},
                child: TextField(
                  controller: _query,
                  focusNode: _queryFocus,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _hits.isNotEmpty ? _showHit(_hit + 1) : _search(),
                  onChanged: (_) => setState(() => _hits = const []),
                ),
              ),
            ),
          ),
          const SizedBox(width: Km1Space.sm),
          if (h == null)
            FilledButton(onPressed: _search, child: const Text('探す'))
          else ...[
            IconButton(tooltip: '前の一致', onPressed: () => _showHit(_hit - 1), icon: const Km1BIcon(Km1BIconName.chevronUp, inherit: true)),
            IconButton(tooltip: '次の一致', onPressed: () => _showHit(_hit + 1), icon: const Km1BIcon(Km1BIconName.chevronDown, inherit: true)),
          ],
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(Km1Space.md, Km1Space.xs, Km1Space.md, Km1Space.xs),
          child: Semantics(
            liveRegion: true,
            child: h == null
                ? Text(
                    _looking
                        ? '探しています'
                        : _run > 0 && _query.text.trim().isNotEmpty && _marks.isEmpty
                            ? '見つかっていません。写真やスキャンの文字は探せません。'
                            : '書類の中の文字を探します。',
                    style: Km1Text.caption1.copyWith(color: c.inkSecondary))
                : Text.rich(
                    TextSpan(children: [
                      TextSpan(text: '${_hit + 1} / ${_hits.length}\u00a0件　p${h.page + 1}　'),
                      TextSpan(text: h.before),
                      TextSpan(text: h.match, style: Km1Text.caption1.copyWith(color: c.ink, fontWeight: FontWeight.w600)),
                      TextSpan(text: h.after),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Km1Text.caption1.copyWith(color: c.inkSecondary)),
          ),
        ),
      ]),
    );
  }

  Widget _pens(Km1Colors c, Tools t, bool narrow) {
    void undo() => _back(_undo, _redo);
    void redo() => _back(_redo, _undo);
    const undoIcon = Km1BIcon(Km1BIconName.undo, inherit: true), redoIcon = Km1BIcon(Km1BIconName.redo, inherit: true);
    // 狭い画面では絵だけにして道具と同じ段に置き、紙の高さを残す
    final back = Row(mainAxisSize: MainAxisSize.min, children: [
      if (narrow) ...[
        IconButton(tooltip: '元に戻す', onPressed: undo, icon: undoIcon),
        IconButton(tooltip: 'やり直す', onPressed: redo, icon: redoIcon),
      ] else ...[
        TextButton.icon(onPressed: undo, icon: undoIcon, label: const Text('元に戻す')),
        TextButton.icon(onPressed: redo, icon: redoIcon, label: const Text('やり直す')),
      ],
    ]);
    final marker = _tool == Tool.marker;
    final colors = marker ? _markerColors : _penColors;
    final widths = marker ? _markerWidths : _penWidths;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Km1Space.lg, Km1Space.sm, Km1Space.lg, 0),
      child: Wrap(spacing: Km1Space.lg, runSpacing: Km1Space.sm, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Km1Segmented<Tool>(
          label: '書く道具',
          value: _tool,
          onChanged: (t) => setState(() => _tool = t),
          options: const [
            Km1SegmentOption(Tool.pen, 'ペン'),
            Km1SegmentOption(Tool.marker, 'マーカー'),
            Km1SegmentOption(Tool.eraser, '消しゴム'),
          ],
        ),
        if (narrow) back,
        if (_tool == Tool.eraser)
          Km1Segmented<int>(
            label: '消しゴムの太さ',
            value: t.eraserWidth,
            onChanged: (i) => _lib.setTools(t.copyWith(eraserWidth: i)),
            options: [for (final (i, w) in _eraserWidths.indexed) Km1SegmentOption(i, w.$2)],
          )
        else ...[
          Row(mainAxisSize: MainAxisSize.min, children: [
            for (final (i, (col, name)) in colors.indexed)
              Swatch(
                color: col,
                name: name,
                selected: i == (marker ? t.markerColor : t.penColor),
                onTap: () => _lib.setTools(marker ? t.copyWith(markerColor: i) : t.copyWith(penColor: i)),
              ),
          ]),
          Km1Segmented<int>(
            label: '線の太さ',
            value: marker ? t.markerWidth : t.penWidth,
            onChanged: (i) => _lib.setTools(marker ? t.copyWith(markerWidth: i) : t.copyWith(penWidth: i)),
            options: [for (final (i, w) in widths.indexed) Km1SegmentOption(i, w.$2)],
          ),
        ],
        if (t.saved.isNotEmpty || _tool != Tool.eraser) _savedPens(c, t),
        if (!narrow) back,
      ]),
    );
  }

  /// 登録したペン。押すと、道具・色・太さがまとめて切り替わる
  Widget _savedPens(Km1Colors c, Tools t) {
    final now = _tool == Tool.eraser ? null : t.now(_tool == Tool.marker);
    final has = t.saved.contains(now);
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
      for (final p in t.saved)
        PenChip(
          pen: p,
          selected: p == now,
          onTap: () {
            setState(() => _tool = p.marker ? Tool.marker : Tool.pen);
            _lib.setTools(t.use(p));
          },
        ),
      if (now != null)
        has || t.saved.length < Tools.maxSaved
            ? TextButton(onPressed: () => _lib.setTools(t.toggle(now)), child: Text(has ? '登録を外す' : 'このペンを登録'))
            : Text('登録は ${Tools.maxSaved}\u00a0本まで', style: Km1Text.caption1.copyWith(color: c.inkSecondary)),
    ]);
  }

  Widget _foot(Km1Colors c, Doc d, bool two, bool low) {
    final at = _page.clamp(0, d.pages.length - 1);
    final shown = {for (final v in viewsOf(d.pages.length, two: two, coverAlone: d.coverAlone)) if (v.contains(at)) ...v.nonNulls};
    return Padding(
        // 指の端末では、画面の下の端から払う操作とぶつからないように離す
        padding: EdgeInsets.only(right: Km1Space.sm, bottom: isTouchOs ? Km1Space.md : 0),
        child: Row(children: [
          Expanded(
            child: PageStrip(
              key: ValueKey(low),
              pages: d.pages,
              current: at,
              shown: shown,
              rtl: d.rtl,
              renderer: _r,
              compact: low,
              onScrub: (p) {
                _scrub = true;
                _go(p);
              },
              onEnd: () {
                setState(() => _scrub = false);
                _lib.put(_doc.copyWith(last: _page));
                _focus.requestFocus();
              },
            ),
          ),
          const SizedBox(width: Km1Space.xs),
          // 全部のページを一度に見るのが、遠くのページへいちばん速い。言葉を付けて気づけるようにする
          Semantics(
            button: true,
            label: 'ページの一覧。いま ${_page + 1} / ${d.pages.length}',
            excludeSemantics: true,
            onTap: _overview,
            child: TextButton(
              onPressed: _overview,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Km1BIcon(Km1BIconName.grid, size: Km1Size.iconSm, inherit: true),
                  const SizedBox(width: Km1Space.xs),
                  Text('一覧', style: Km1Text.body1Strong.copyWith(color: c.ink)),
                ]),
                Text('${_page + 1} / ${d.pages.length}',
                    style: Km1Text.caption1.copyWith(color: c.inkSecondary, fontFeatures: const [FontFeature.tabularFigures()])),
              ]),
            ),
          ),
        ]),
      );
  }
}

/// 登録したペン 1 本。その色と太さの線で見せる
class PenChip extends StatelessWidget {
  const PenChip({super.key, required this.pen, required this.selected, required this.onTap});
  final SavedPen pen;
  final bool selected;
  final VoidCallback onTap;

  String get name {
    final (colors, widths) = pen.marker ? (_markerColors, _markerWidths) : (_penColors, _penWidths);
    return '${pen.marker ? 'マーカー' : 'ペン'}・${colors[pen.color].$2}・${widths[pen.width].$2}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.km1;
    final color = (pen.marker ? _markerColors : _penColors)[pen.color].$1;
    final h = (pen.marker ? _markerWidths : _penWidths)[pen.width].$1;
    return Semantics(
      button: true,
      selected: selected,
      label: '登録したペン。$name',
      child: Tooltip(
        message: name,
        excludeFromSemantics: true,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 44,
            height: context.km1Target,
            child: Center(
              child: Container(
                width: 36,
                height: 28,
                decoration: BoxDecoration(
                  // 書く先の紙の色で見せる
                  color: Km1Colors.light.surface,
                  borderRadius: BorderRadius.circular(Km1Radius.md),
                  border: Border.all(color: selected ? c.brandStroke : c.strokeSubtle, width: selected ? 2 : 1),
                ),
                alignment: Alignment.center,
                child: Container(width: 24, height: h, color: color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 色を 1 つ選ぶ四角
class Swatch extends StatelessWidget {
  const Swatch({super.key, required this.color, required this.name, required this.selected, required this.onTap});
  final Color color;
  final String name;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = context.km1;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      label: name,
      child: Tooltip(
        message: name,
        excludeFromSemantics: true,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 40,
            height: context.km1Target,
            child: Center(
              child: Container(
                width: 28,
                height: 28,
                padding: const EdgeInsets.all(Km1Space.xxs),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Km1Radius.md),
                  border: Border.all(color: selected ? c.brandStroke : c.strokeSubtle, width: selected ? 2 : 1),
                ),
                child: DecoratedBox(
                    decoration:
                        BoxDecoration(color: color, borderRadius: BorderRadius.circular(Km1Radius.sm), border: Border.all(color: c.strokeSubtle))),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NoteEditor extends StatefulWidget {
  const _NoteEditor({required this.note, required this.onChanged});
  final Note note;
  final ValueChanged<Note> onChanged;
  @override
  State<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<_NoteEditor> {
  late final _t = TextEditingController(text: widget.note.text);
  late int _color = widget.note.color;
  void _tell() => widget.onChanged(widget.note.copyWith(text: _t.text.trim(), color: _color));
  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(top: Km1Space.sm, bottom: MediaQuery.viewInsetsOf(context).bottom + Km1Space.sm),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Km1Field(label: 'メモ', child: TextField(controller: _t, autofocus: true, minLines: 3, maxLines: 6, onChanged: (_) => _tell())),
          const SizedBox(height: Km1Space.md),
          Row(children: [
            for (final (i, (c, name)) in noteColors.indexed)
              Swatch(color: c, name: name, selected: i == _color, onTap: () {
                setState(() => _color = i);
                _tell();
              }),
          ]),
          const SizedBox(height: Km1Space.lg),
          Wrap(alignment: WrapAlignment.end, spacing: Km1Space.sm, runSpacing: Km1Space.sm, children: [
            OutlinedButton.icon(
                onPressed: () => Navigator.pop(context, true),
                icon: const Km1BIcon(Km1BIconName.delete, inherit: true),
                label: const Text('付箋を削除')),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('保存')),
          ]),
        ]),
      );
}
