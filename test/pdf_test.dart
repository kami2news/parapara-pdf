import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parapara_pdf/src/backup.dart';
import 'package:parapara_pdf/src/export.dart';
import 'package:parapara_pdf/src/library.dart';
import 'package:parapara_pdf/src/memo_pdf.dart';
import 'package:parapara_pdf/src/models.dart';
import 'package:parapara_pdf/src/render.dart';
import 'package:parapara_pdf/src/sample.dart';
import 'package:pdf/pdf.dart' show PdfPageFormat;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';

/// 向きと切り抜きの違うページ。左上に字を置く
Future<Uint8List> rotated() async {
  final base = pw.Document();
  base.addPage(pw.Page(
      pageFormat: const PdfPageFormat(300, 400), build: (_) => pw.Align(alignment: pw.Alignment.topLeft, child: pw.Text('TOPLEFT'))));
  final d = await PdfDocument.openData(await base.save(), sourceName: 'r');
  final o = await PdfDocument.createNew(sourceName: 'r2');
  o.pages = [for (final r in PdfPageRotation.values) d.pages[0].rotatedTo(r)];
  return o.encodePdf();
}

/// PDF をファイルとして置く端末のまね
class FileStorage extends MemoryStorage {
  FileStorage(this.dir);
  final Directory dir;
  int reads = 0;
  File _f(String id) => File('${dir.path}/$id.pdf');
  @override
  bool get files => true;
  @override
  Future<void> putPdf(String id, Uint8List bytes) => _f(id).writeAsBytes(bytes);
  @override
  Future<Uint8List?> getPdf(String id) {
    reads++;
    return _f(id).readAsBytes();
  }

  @override
  Future<String?> pdfPath(String id) async => _f(id).path;
  @override
  Future<void> deletePdf(String id) => _f(id).delete();
  @override
  Future<List<String>> pdfIds() async => [for (final f in dir.listSync()) f.uri.pathSegments.last.replaceAll('.pdf', '')];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer box;
  late MemoryStorage store;
  setUpAll(() async {
    // 一時フォルダーの場所を聞く口を、テスト用に差し替える
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => Directory.systemTemp.path);
    await pdfrxFlutterInitialize();
  });
  setUp(() {
    store = MemoryStorage();
    box = ProviderContainer(overrides: [storageProvider.overrideWithValue(store)]);
  });

  const line = Stroke(tool: InkTool.pen, color: 0xffd13438, width: 6, points: [Offset(20, 30), Offset(60, 30), Offset(100, 30), Offset(140, 30)]);

  test('手書きと付箋が、どの向きのページでも同じ場所に入る', () async {
    final lib = box.read(libraryProvider.notifier);
    final doc = await lib.importPdf('回転', await rotated());
    expect(doc.pages.length, 4);
    final pages = [
      for (final p in doc.pages) p.copyWith(ink: [line], notes: [const Note(id: 'n', at: Offset(200, 50), color: 1, text: 'あとで確認\n2 行目')])
    ];
    final out = await exportPdf(box.read(rendererProvider), pages);
    File('/tmp/out_rot.pdf').writeAsBytesSync(out);
    final d = await PdfDocument.openData(out, sourceName: 'out');
    expect(d.pages.length, 4);
    for (final p in d.pages) {
      // 書き出した PDF を描いて、線を引いた所が赤いことを確かめる
      final img = (await p.render(fullWidth: p.width, fullHeight: p.height, backgroundColor: 0xffffffff))!;
      List<int> at(int x, int y) => img.pixels.sublist((y * img.width + x) * 4, (y * img.width + x) * 4 + 3);
      expect(at(80, 30), [0x38, 0x34, 0xd1], reason: '${p.pageNumber} ページの線（BGR）');
      expect(at(80, 60), [255, 255, 255]);
      expect((await p.loadText())!.fullText, contains('TOPLEFT'), reason: '文字が残る');
    }
  });

  test('メモ・写真・日本語の書類を混ぜて書き出せる', () async {
    final lib = box.read(libraryProvider.notifier);
    final doc = await lib.importPdf('見本', await samplePdf());
    final memo = await lib.memo(MemoKind.grid, 420, 595);
    final ruled = await lib.memo(MemoKind.ruled, 420, 595);
    final pages = [doc.pages[0], ...memo, doc.pages[2].copyWith(ink: [line]), ...ruled];
    final out = await exportPdf(box.read(rendererProvider), pages);
    File('/tmp/out_mix.pdf').writeAsBytesSync(out);
    final d = await PdfDocument.openData(out, sourceName: 'mix');
    expect(d.pages.length, 4);
    expect((await d.pages[2].loadText())!.fullText, contains('並びをなぞる'));
  });

  test('控えを作って、空の本棚に戻せる', () async {
    final lib = box.read(libraryProvider.notifier);
    final doc = await lib.importPdf('気象学', await samplePdf());
    lib.put(doc.copyWith(folder: '授業', pages: [doc.pages[0].copyWith(ink: [line]), ...doc.pages.skip(1)]), now: true);
    final zip = await makeBackup(store, box.read(libraryProvider).docs.values);
    final other = MemoryStorage();
    final box2 = ProviderContainer(overrides: [storageProvider.overrideWithValue(other)]);
    expect(await restoreBackup(box2.read(libraryProvider.notifier), other, zip), 1);
    final back = box2.read(libraryProvider).docs.values.single;
    expect((back.title, back.folder, back.pages.length, back.pages[0].ink.single.points.length), ('気象学', '授業', 9, 4));
    expect(other.pdfs.length, 1);
  });

  test('保存した書類を読み直せて、使わない PDF だけが消える', () async {
    final lib = box.read(libraryProvider.notifier);
    final a = await lib.importPdf('A', await samplePdf());
    final b = lib.duplicate(a);
    await lib.importPdf('C', await rotated());
    await lib.remove(a.id);
    expect(store.pdfs.length, 2, reason: '写しが同じ PDF を使っている');
    await lib.remove(b.id);
    expect(store.pdfs.length, 1);
    final again = ProviderContainer(overrides: [storageProvider.overrideWithValue(store)]);
    expect(again.read(libraryProvider).docs.values.single.title, 'C');
  });

  test('ページの絵は、初めてでも、同時に頼んでも返ってくる', () async {
    final doc = await box.read(libraryProvider.notifier).importPdf('見本', await samplePdf());
    final r = box.read(rendererProvider);
    final a = await Future.wait([for (final p in doc.pages) r.image(p, 240), r.image(doc.pages[0], 240)])
        .timeout(const Duration(seconds: 20));
    expect(a.every((i) => i != null && i.width == 240), isTrue);
  });

  test('急ぐ絵を先に描き、要らなくなった絵は描かない', () async {
    final doc = await box.read(libraryProvider.notifier).importPdf('見本', await samplePdf());
    final r = box.read(rendererProvider);
    final order = <String>[];
    var gone = false;
    Future<void> ask(String n, int i, Rank k, [bool Function()? w]) async {
      final img = await r.image(doc.pages[i], 240, rank: k, wanted: w);
      order.add('$n${img == null ? 'なし' : ''}');
      img?.dispose();
    }

    // 1 枚目を描いている間に頼む
    final all = [
      ask('初め', 0, Rank.warm),
      ask('先回り', 1, Rank.warm),
      ask('前の並び', 2, Rank.small),
      ask('次の並び', 3, Rank.small),
      ask('消えた', 4, Rank.sharp, () => !gone),
      ask('いま', 5, Rank.now),
    ];
    gone = true;
    await Future.wait(all);
    expect(order.where((n) => !n.startsWith('消えた')), ['初め', 'いま', '次の並び', '前の並び', '先回り']);
    expect(order, contains('消えたなし'));
    expect(r.drawn, 5);
  });

  test('表紙は控えから出し、次からは PDF を開かない', () async {
    final doc = await box.read(libraryProvider.notifier).importPdf('見本', await samplePdf());
    (await box.read(rendererProvider).cover(doc.pages[0]))!.dispose();
    expect(store.covers.length, 1);
    final again = PageRenderer((_) => throw StateError('PDF を開いた'), loadCover: store.getCover);
    final i = (await again.cover(doc.pages[0]))!;
    expect(i.width, PageRenderer.coverWidth(doc.pages[0]));
    expect(again.drawn, 0);
    await box.read(libraryProvider.notifier).remove(doc.id);
    expect(store.covers, isEmpty);
  });

  test('ページごとに覚えた文字は、まとめて直した物と同じ', () async {
    final doc = await box.read(libraryProvider.notifier).importPdf('"見本"', await samplePdf());
    final d = doc.copyWith(pages: [doc.pages[0].copyWith(ink: [line]), ...doc.pages.skip(1)]);
    expect(jsonDecode(d.encode()), jsonDecode(jsonEncode(d.toJson())));
  });

  test('ファイルに置ける端末では、ファイルから直に開く', () async {
    final dir = Directory.systemTemp.createTempSync('parapara');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = FileStorage(dir);
    final b = ProviderContainer(overrides: [storageProvider.overrideWithValue(s)]);
    final lib = b.read(libraryProvider.notifier);
    final doc = await lib.importPdf('見本', await samplePdf());
    (await b.read(rendererProvider).image(doc.pages[0], 240))!.dispose();
    expect(s.reads, 0, reason: '中身をメモリに読み込んでいない');
    await expectLater(lib.importPdf('壊れた', Uint8List.fromList([1, 2, 3])), throwsA(anything));
    expect(dir.listSync().length, 1, reason: '開けなかった物を残さない');
    await lib.remove(doc.id);
    expect(dir.listSync(), isEmpty);
  });

  test('ファイルへの書き出しは、メモリでの書き出しと同じ中身になる', () async {
    final lib = box.read(libraryProvider.notifier);
    final r = box.read(rendererProvider);
    for (final (name, pdf) in [('回転', await rotated()), ('見本', await samplePdf())]) {
      final doc = await lib.importPdf(name, pdf);
      final ink = [for (final p in doc.pages) p.copyWith(ink: [line], notes: [const Note(id: 'n', at: Offset(200, 50), color: 1, text: 'あ')])];
      // そのままの本と、ページを並べ替えた本（作り方が違う）
      for (final pages in [ink, ink.reversed.toList()]) {
        final f = await exportPdfFile(r, pages, 'x.pdf');
        final d = await PdfDocument.openFile(f.path);
        final m = await PdfDocument.openData(await exportPdf(r, pages), sourceName: 'm');
        expect(d.pages.length, pages.length);
        for (var i = 0; i < pages.length; i++) {
          final a = (await d.pages[i].render(fullWidth: 300, fullHeight: 400, backgroundColor: 0xffffffff))!;
          final b = (await m.pages[i].render(fullWidth: 300, fullHeight: 400, backgroundColor: 0xffffffff))!;
          expect(a.pixels, b.pixels);
        }
        // 線を引いた所が赤い
        final p = d.pages[0];
        final img = (await p.render(fullWidth: p.width, fullHeight: p.height, backgroundColor: 0xffffffff))!;
        expect(img.pixels.sublist((30 * img.width + 80) * 4, (30 * img.width + 80) * 4 + 3), [0x38, 0x34, 0xd1]);
        await d.dispose();
        await m.dispose();
      }
    }
  });

  test('見開きの組み合わせ', () {
    expect(viewsOf(4, two: true, coverAlone: true), [[null, 0], [1, 2], [3, null]]);
    expect(viewsOf(4, two: true, coverAlone: false), [[0, 1], [2, 3]]);
    expect(viewsOf(2, two: false, coverAlone: true), [[0], [1]]);
  });

  test('壊れた記録があっても、ほかの書類は開ける', () async {
    final lib = box.read(libraryProvider.notifier);
    await lib.importPdf('A', await samplePdf());
    store.docs['x'] = '{壊れている';
    final again = ProviderContainer(overrides: [storageProvider.overrideWithValue(store)]);
    expect(again.read(libraryProvider).docs.length, 1);
  });
}
