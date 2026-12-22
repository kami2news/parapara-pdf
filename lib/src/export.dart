import 'dart:typed_data';

import 'package:km1/km1.dart';
import 'package:pdfrx/pdfrx.dart';

import 'models.dart';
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

/// 書き込みと付箋を入れた 1 つの PDF にする。
Future<Uint8List> exportPdf(PageRenderer r, List<PageRef> pages) async {
  // 書類が使っている PDF を全部開いたまま、ページを並べて写す
  Future<Uint8List> open(List<String> rest, Map<String, PdfDocument> opened) {
    if (rest.isNotEmpty) {
      return r.withDoc(rest.first, (d) => open(rest.sublist(1), {...opened, rest.first: d}));
    }
    return () async {
      final out = await PdfDocument.createNew(sourceName: 'export-${newId()}');
      try {
        out.pages = [for (final p in pages) opened[p.src]!.pages[p.index]];
        return await out.encodePdf();
      } finally {
        await out.dispose();
      }
    }();
  }

  final plain = await open({for (final p in pages) p.src}.toList(), {});
  return PdfOverlay.apply(plain, pages, noteRgb: (c) => noteColors[c % noteColors.length].$1.toARGB32());
}

/// ファイル名に使えない字を除く
String safeName(String s) {
  final t = s.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').trim();
  return t.isEmpty ? '書類' : t;
}
