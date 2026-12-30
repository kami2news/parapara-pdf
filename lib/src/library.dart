import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce/hive.dart';
import 'package:pdfrx/pdfrx.dart';

import 'blob_store.dart';
import 'memo_pdf.dart';
import 'models.dart';
import 'render.dart';

enum Appearance { system, light, dark }

/// 書く道具の選び。値は、画面に並べた色・太さの何番目か
class Tools {
  const Tools({this.penColor = 0, this.markerColor = 0, this.penWidth = 1, this.markerWidth = 1, this.noteColor = 0});
  final int penColor, markerColor, penWidth, markerWidth, noteColor;

  Tools copyWith({int? penColor, int? markerColor, int? penWidth, int? markerWidth, int? noteColor}) => Tools(
        penColor: penColor ?? this.penColor,
        markerColor: markerColor ?? this.markerColor,
        penWidth: penWidth ?? this.penWidth,
        markerWidth: markerWidth ?? this.markerWidth,
        noteColor: noteColor ?? this.noteColor,
      );

  String encode() => [penColor, markerColor, penWidth, markerWidth, noteColor].join(',');

  /// 読めない記録は、初めの選びに戻す
  static Tools decode(String? s) {
    final v = [for (final x in (s ?? '').split(',')) int.tryParse(x)];
    if (v.length != 5 || v.any((x) => x == null || x < 0)) return const Tools();
    // 色と太さは 3 つずつ、付箋の色は noteColors の数だけある
    if (v.take(4).any((x) => x! > 2)) return const Tools();
    return Tools(penColor: v[0]!, markerColor: v[1]!, penWidth: v[2]!, markerWidth: v[3]!, noteColor: v[4]!);
  }
}

class LibraryState {
  const LibraryState({this.docs = const {}, this.penOnly = false, this.appearance = Appearance.system, this.tools = const Tools()});
  final Map<String, Doc> docs;

  /// 書くのはペンだけにして、指はめくるのに使う
  final bool penOnly;
  final Appearance appearance;

  /// 最後に使ったペン・マーカー・付箋の色と太さ。どの書類でも続きから使う
  final Tools tools;

  LibraryState copyWith({Map<String, Doc>? docs, bool? penOnly, Appearance? appearance, Tools? tools}) => LibraryState(
        docs: docs ?? this.docs,
        penOnly: penOnly ?? this.penOnly,
        appearance: appearance ?? this.appearance,
        tools: tools ?? this.tools,
      );

  List<String> get folders => ({for (final d in docs.values) d.folder}..remove('')).toList()..sort();
}

/// 保存の口。テストではメモリだけの物に差し替える。
abstract class Storage {
  Map<String, String> loadDocs();
  Map<String, String> loadSettings();
  Future<void> saveDoc(String id, String json);
  Future<void> deleteDoc(String id);
  Future<void> saveSetting(String key, String value);
  Future<void> putPdf(String id, Uint8List bytes);
  Future<Uint8List?> getPdf(String id);
  Future<void> deletePdf(String id);
  Future<List<String>> pdfIds();
}

class HiveStorage implements Storage {
  HiveStorage._(this._docs, this._settings, this._blobs);
  final Box<String> _docs;
  final Box<String> _settings;
  final BlobStore _blobs;

  static Future<HiveStorage> open() async {
    final blobs = await BlobStore.open();
    return HiveStorage._(await Hive.openBox<String>('parapara_docs'), await Hive.openBox<String>('parapara_settings'), blobs);
  }

  @override
  Map<String, String> loadDocs() => _docs.toMap().cast();
  @override
  Map<String, String> loadSettings() => _settings.toMap().cast();
  @override
  Future<void> saveDoc(String id, String json) => _docs.put(id, json);
  @override
  Future<void> deleteDoc(String id) => _docs.delete(id);
  @override
  Future<void> saveSetting(String key, String value) => _settings.put(key, value);
  @override
  Future<void> putPdf(String id, Uint8List bytes) => _blobs.put(id, bytes);
  @override
  Future<Uint8List?> getPdf(String id) => _blobs.get(id);
  @override
  Future<void> deletePdf(String id) => _blobs.delete(id);
  @override
  Future<List<String>> pdfIds() => _blobs.ids();
}

class MemoryStorage implements Storage {
  final docs = <String, String>{}, settings = <String, String>{};
  final pdfs = <String, Uint8List>{};
  @override
  Map<String, String> loadDocs() => docs;
  @override
  Map<String, String> loadSettings() => settings;
  @override
  Future<void> saveDoc(String id, String json) async => docs[id] = json;
  @override
  Future<void> deleteDoc(String id) async => docs.remove(id);
  @override
  Future<void> saveSetting(String key, String value) async => settings[key] = value;
  @override
  Future<void> putPdf(String id, Uint8List bytes) async => pdfs[id] = bytes;
  @override
  Future<Uint8List?> getPdf(String id) async => pdfs[id];
  @override
  Future<void> deletePdf(String id) async => pdfs.remove(id);
  @override
  Future<List<String>> pdfIds() async => pdfs.keys.toList();
}

final storageProvider = Provider<Storage>((ref) => throw UnimplementedError());
final rendererProvider = Provider<PageRenderer>((ref) => PageRenderer(ref.watch(storageProvider).getPdf));
final libraryProvider = NotifierProvider<Library, LibraryState>(Library.new);

/// パスワードを聞く。null なら取り込みをキャンセル。
typedef AskPassword = Future<String?> Function(bool again);

class PasswordCanceled implements Exception {}

class Library extends Notifier<LibraryState> {
  late Storage _s;
  final Map<String, Timer> _pending = {};

  // ---- 同期の記録 ----
  Map<String, int> _base = {};
  Set<String> _deleted = {};
  int _holds = 0;

  /// 読む画面で開いている書類。同期はこれを書き換えない
  String? openId;

  @override
  LibraryState build() {
    _s = ref.watch(storageProvider);
    final docs = <String, Doc>{};
    for (final e in _s.loadDocs().entries) {
      try {
        docs[e.key] = Doc.fromJson((jsonDecode(e.value) as Map).cast());
      } catch (err) {
        debugPrint('読めない書類の記録を飛ばしました: ${e.key} $err');
      }
    }
    final set = _s.loadSettings();
    _base = (jsonDecode(set['syncBase'] ?? '{}') as Map).cast();
    _deleted = {...(jsonDecode(set['syncDeleted'] ?? '[]') as List).cast<String>()};
    return LibraryState(
      docs: docs,
      penOnly: set['penOnly'] == '1',
      appearance: Appearance.values.asNameMap()[set['appearance']] ?? Appearance.system,
      tools: Tools.decode(set['tools']),
    );
  }

  Doc? operator [](String id) => state.docs[id];

  /// 書類を置き換える。保存は少し待ってまとめる（1 画ごとに書かない）。
  void put(Doc d, {bool now = false}) {
    final old = state.docs[d.id];
    // 開いた時刻だけの違いは、同期の対象にしない
    final same = old != null &&
        identical(old.pages, d.pages) &&
        (old.title, old.folder, old.pinned, old.rtl, old.spread, old.coverAlone, old.last) ==
            (d.title, d.folder, d.pinned, d.rtl, d.spread, d.coverAlone, d.last);
    // 時計が戻っても、必ず前より大きくする
    if (!same) d = d.copyWith(mod: math.max(DateTime.now().millisecondsSinceEpoch, (old?.mod ?? 0) + 1));
    _put(d, now: now);
  }

  void _put(Doc d, {bool now = false}) {
    state = state.copyWith(docs: {...state.docs, d.id: d});
    _pending.remove(d.id)?.cancel();
    if (now) {
      unawaited(_save(d.id));
    } else {
      _pending[d.id] = Timer(const Duration(milliseconds: 400), () => _save(d.id));
    }
  }

  Future<void> _save(String id) async {
    _pending.remove(id)?.cancel();
    final d = state.docs[id];
    if (d != null) await _s.saveDoc(id, jsonEncode(d.toJson()));
  }

  Map<String, Doc> get docs => state.docs;
  Set<String> get deleted => Set.of(_deleted);
  int? base(String id) => _base[id];

  Future<void> _saveSync() async {
    await _s.saveSetting('syncBase', jsonEncode(_base));
    await _s.saveSetting('syncDeleted', jsonEncode([..._deleted]));
  }

  Future<void> setBase(String id, int mod) async {
    _base[id] = mod;
    _deleted.remove(id);
    await _saveSync();
  }

  Future<void> forgetBase(String id) async {
    if (_base.remove(id) == null && !_deleted.contains(id)) return;
    _deleted.remove(id);
    await _saveSync();
  }

  Future<void> resetBases() async {
    _base = {};
    _deleted = {};
    await _saveSync();
  }

  /// 同期先の書類を、この端末に入れる
  Future<void> applyRemote(Doc d, int mod) async {
    final opened = state.docs[d.id]?.opened;
    _put(d.copyWith(mod: mod, opened: opened), now: true);
    await setBase(d.id, mod);
  }

  Future<void> removeByRemote(String id) async {
    await _drop(id);
    await forgetBase(id);
  }

  /// 同期で受け取った PDF は、書類に入るまで「使われていない」ように見える。その間は片付けない
  Future<T> holdSweep<T>(Future<T> Function() run) async {
    _holds++;
    try {
      return await run();
    } finally {
      _holds--;
    }
  }

  /// 待っている保存をすぐ書く
  Future<void> flush() async {
    for (final id in _pending.keys.toList()) {
      await _save(id);
    }
  }

  void setPenOnly(bool v) {
    state = state.copyWith(penOnly: v);
    unawaited(_s.saveSetting('penOnly', v ? '1' : '0'));
  }

  void setTools(Tools t) {
    state = state.copyWith(tools: t);
    unawaited(_s.saveSetting('tools', t.encode()));
  }

  void setAppearance(Appearance a) {
    state = state.copyWith(appearance: a);
    unawaited(_s.saveSetting('appearance', a.name));
  }

  /// PDF を保存して、そのページの並びを返す
  Future<List<PageRef>> addPdf(Uint8List bytes, {bool memo = false, AskPassword? askPassword}) async {
    final src = newId();
    var asked = 0;
    var canceled = false;
    final PdfDocument d;
    try {
      d = await PdfDocument.openData(
        Uint8List.fromList(bytes),
        sourceName: src,
        passwordProvider: () async {
          final p = await askPassword?.call(asked++ > 0);
          if (p == null) canceled = true;
          return p;
        },
      );
    } catch (_) {
      if (canceled && askPassword != null) throw PasswordCanceled();
      rethrow;
    }
    try {
      final pages = [
        for (final p in d.pages)
          PageRef(id: newId(), src: src, index: p.pageNumber - 1, width: p.width, height: p.height, memo: memo)
      ];
      if (pages.isEmpty) throw const FormatException('ページのない PDF です');
      // パスワードで開いた物は、次から聞かなくて済むように外して保存する
      await _s.putPdf(src, asked > 0 ? await d.encodePdf(removeSecurity: true) : bytes);
      return pages;
    } finally {
      await d.dispose();
    }
  }

  Future<Doc> importPdf(String title, Uint8List bytes, {AskPassword? askPassword, String folder = ''}) async =>
      addDoc(title, await addPdf(bytes, askPassword: askPassword), folder: folder);

  Doc addDoc(String title, List<PageRef> pages, {String folder = ''}) {
    final now = DateTime.now();
    final d = Doc(id: newId(), title: title, added: now, opened: now, folder: folder, pages: pages);
    put(d, now: true);
    // 保存で版の番号が付くので、付いた後の物を返す
    return state.docs[d.id]!;
  }

  Future<List<PageRef>> memo(MemoKind kind, double w, double h) async => addPdf(await memoPdf(kind, w, h), memo: true);
  Future<List<PageRef>> photos(List<Uint8List> b, {bool memo = true}) async => addPdf(await photosPdf(b), memo: memo);

  /// 写し。PDF 本体は同じ物を指すので、容量はほとんど増えない。
  Doc duplicate(Doc d) => addDoc('${d.title} の写し', [for (final p in d.pages) p.copyWith(id: newId())], folder: d.folder);

  Future<void> remove(String id) async {
    // 同期したことのある書類は、消したことをほかの端末にも伝える
    if (_base.containsKey(id)) {
      _deleted.add(id);
      await _saveSync();
    }
    await _drop(id);
    await sweep();
  }

  Future<void> _drop(String id) async {
    _pending.remove(id)?.cancel();
    state = state.copyWith(docs: {...state.docs}..remove(id));
    await _s.deleteDoc(id);
  }

  /// どの書類からも使われていない PDF 本体を消す
  Future<void> sweep() async {
    // 同期の途中と、書類を開いている間（消したページを元に戻せるように）は片付けない
    if (_holds > 0 || openId != null) return;
    final used = {for (final d in state.docs.values) for (final p in d.pages) p.src};
    for (final id in await _s.pdfIds()) {
      if (used.contains(id)) continue;
      ref.read(rendererProvider).forget(id);
      await _s.deletePdf(id);
    }
  }
}
