import 'dart:typed_data';

import 'package:km1/km1.dart';
import 'package:pdfrx/pdfrx.dart';

import 'models.dart';
import 'out_file.dart';
import 'pdf_overlay.dart';
import 'render.dart';

/// 付箋の色。名前は読み上げと一覧にも使う。
const noteColors = [
  (Km1Category.marigold, '黄'),
  (Km1Category.red, '赤'),
  (Km1Category.blue, '青'),
  (Km1Category.green, '緑'),
  (Km1Category.berry, '紫'),
];

int _noteRgb(int c) => noteColors[c % noteColors.length].$1.toARGB32();

/// 並べ直した PDF を [use] に渡す。
///
/// ページを足しも減らしもしていない書類は、もとの PDF をそのまま渡す。
/// 並べ直すと PDFium が全ページの写しをメモリに作るので、大きい本ではそれだけで落ちうる。
Future<T> _arranged<T>(PageRenderer r, List<PageRef> pages, Future<T> Function(PdfDocument d) use, {bool whole = true}) {
  final srcs = {for (final p in pages) p.src}.toList();
  Future<T> open(int i, Map<String, PdfDocument> opened) async {
    if (i < srcs.length) return r.withDoc(srcs[i], (d) => open(i + 1, {...opened, srcs[i]: d}));
    final only = opened.values.first;
    if (whole && opened.length == 1 && only.pages.length == pages.length && pages.indexed.every((e) => e.$1 == e.$2.index)) return use(only);
    final out = await PdfDocument.createNew(sourceName: 'export-${newId()}');
    try {
      out.pages = [for (final p in pages) opened[p.src]!.pages[p.index]];
      return await use(out);
    } finally {
      await out.dispose();
    }
  }

  return open(0, const {});
}

/// 書き込みと付箋を入れた 1 つの PDF にする。
Future<Uint8List> exportPdf(PageRenderer r, List<PageRef> pages) async {
  Future<Uint8List> make(bool whole) async =>
      PdfOverlay.apply(await _arranged(r, pages, (d) => d.encodePdf(removeSecurity: true), whole: whole), pages, noteRgb: _noteRgb);
  try {
    return await make(true);
  } on FormatException {
    // もとの PDF の作りが変わっていて書き込めないときは、ページを並べ直した物に書く
    return make(false);
  }
}

/// [exportPdf] と同じ物を、メモリに載せずにファイルへ作る。
Future<OutFile> exportPdfFile(PageRenderer r, List<PageRef> pages, String name) async {
  final f = await OutFile.create(name);
  Future<void> make(bool whole) async {
    await f.clear();
    await _arranged(r, pages, (d) => d.saveTo((chunk, _) async {
          await f.add(chunk);
          return chunk.length;
        }, removeSecurity: true), whole: whole);
    await f.close();
    final tail = await f.look((b) => PdfOverlay.tail(b, pages, noteRgb: _noteRgb));
    if (tail.isNotEmpty) await f.add(tail);
    await f.close();
  }

  try {
    try {
      await make(true);
    } on FormatException {
      await make(false);
    }
    return f;
  } catch (_) {
    await f.clear();
    rethrow;
  }
}

/// ファイル名に使えない字を除く
String safeName(String s) {
  final t = s.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').trim();
  return t.isEmpty ? '書類' : t;
}
