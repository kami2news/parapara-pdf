// 画面を通さず、開く・描く・書き出すだけを、改善前の版と同じ手順で比べる
import 'dart:io';
import 'dart:ui';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:parapara_pdf/src/export.dart';
import 'package:parapara_pdf/src/library.dart';
import 'package:parapara_pdf/src/models.dart';
import 'package:pdfrx/pdfrx.dart';

Future<File> fetch(String name) async {
  final f = File('${Directory.systemTemp.path}/$name');
  final c = await (await HttpClient().getUrl(Uri.parse('http://10.0.2.2:8000/scan.pdf'))).close();
  await c.pipe(f.openWrite());
  return f;
}

void say(String s) => print('VERIFY $s いま ${ProcessInfo.currentRss >> 20} MB 最大 ${ProcessInfo.maxRss >> 20} MB');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('engine', (t) async {
    await t.runAsync(() async {
      await pdfrxFlutterInitialize();
      final box = ProviderContainer(overrides: [storageProvider.overrideWithValue(await HiveStorage.open())]);
      final lib = box.read(libraryProvider.notifier);
      final r = box.read(rendererProvider);
      say('起動');
      final f = await fetch('in.pdf');
      final docs = <Doc>[];
      for (var i = 0; i < 3; i++) {
        docs.add(await lib.importPdf('本 $i', await f.readAsBytes()));
        say('${i + 1} 冊目を取り込んだ');
      }
      for (final (i, d) in docs.indexed) {
        for (var p = 0; p < 6; p++) {
          final w = Stopwatch()..start();
          (await r.image(d.pages[p], 1536))?.dispose();
          if (p == 5) say('${i + 1} 冊目を 6 ページ描いた（最後の 1 枚 ${w.elapsedMilliseconds} ms）');
        }
      }
      const line = Stroke(tool: InkTool.pen, color: 0xffd13438, width: 3, points: [Offset(20, 30), Offset(200, 60)]);
      final w = Stopwatch()..start();
      final out = await EXPORT(r, [docs[0].pages[0].copyWith(ink: [line]), ...docs[0].pages.skip(1)]EXTRA);
      say('書き出した ${out.runtimeType} ${w.elapsedMilliseconds} ms');
    });
  }, timeout: const Timeout(Duration(minutes: 15)));
}
