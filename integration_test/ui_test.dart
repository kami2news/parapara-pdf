// 本物の画面で、重い本を触る
import 'dart:io';
import 'dart:ui';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:parapara_pdf/main.dart' as app;
import 'package:parapara_pdf/src/export.dart';
import 'package:parapara_pdf/src/library.dart';
import 'package:parapara_pdf/src/models.dart';
import 'package:parapara_pdf/src/ui/page_face.dart';
import 'package:parapara_pdf/src/ui/shelf.dart';

void say(String s) => print('VERIFY $s いま ${ProcessInfo.currentRss >> 20} MB 最大 ${ProcessInfo.maxRss >> 20} MB');

void main() {
  final b = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  b.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('ui', (t) async {
    Future<void> wait(int ms) => t.pump(Duration(milliseconds: ms));
    await app.main();
    await wait(3000);
    final box = ProviderScope.containerOf(t.element(find.byType(ShelfScreen)));
    final lib = box.read(libraryProvider.notifier);
    final f = File('${Directory.systemTemp.path}/in.pdf');
    final c = await (await HttpClient().getUrl(Uri.parse('http://10.0.2.2:8000/scan.pdf'))).close();
    await c.pipe(f.openWrite());
    await lib.importPdf('ほかの本', await f.readAsBytes());
    await lib.importPdf('スキャンの本', await f.readAsBytes());
    await wait(4000);
    say('本棚 画面 ${t.view.physicalSize.width.round()}×${t.view.physicalSize.height.round()}');
    Doc doc() => lib.state.docs.values.firstWhere((d) => d.title == 'スキャンの本');
    await t.tap(find.descendant(of: find.byType(LastOpened), matching: find.text('スキャンの本')));
    await wait(4000);
    say('開いた');
    final size = t.view.physicalSize / t.view.devicePixelRatio;
    for (var i = 0; i < 40; i++) {
      await t.tapAt(Offset(size.width * .9, size.height * .4));
      await wait(450);
    }
    await wait(2500);
    say('40 回めくった ${doc().last + 1} ページ');
    expect(doc().last, 40);
    // 払ってめくる
    await t.flingFrom(Offset(size.width * .8, size.height * .4), Offset(-size.width * .5, 0), 1500);
    await wait(2000);
    expect(doc().last, 41);
    // 線を引く
    await t.tap(find.text('書く'));
    await wait(800);
    Rect face() => t.getRect(find.byWidgetPredicate((w) => w is PageFace && w.sharp && w.page.id == doc().pages[41].id));
    final m = face().center;
    await t.dragFrom(m - const Offset(60, 0), const Offset(120, 0));
    await wait(800);
    expect(doc().pages[41].ink.length, 1);
    await t.tap(find.text('消しゴム'));
    await wait(800);
    // 2 本の指で広げる
    final w0 = face().width;
    final a = await t.startGesture(m, pointer: 21);
    await wait(60);
    final d = await t.startGesture(m + const Offset(40, 40), pointer: 22);
    for (var i = 0; i < 12; i++) {
      await a.moveBy(const Offset(-6, -6));
      await d.moveBy(const Offset(6, 6));
      await wait(16);
    }
    await a.up();
    await d.up();
    await wait(3000);
    expect(doc().pages[41].ink.length, 1, reason: '拡大で線が消えない');
    expect(face().width, greaterThan(w0 * 1.5));
    say('拡大した ${(face().width / w0).toStringAsFixed(1)} 倍');
    await t.tapAt(face().center);
    await wait(800);
    say('消しゴムの後の線 ${doc().pages[41].ink.length} 本');
    final w = Stopwatch()..start();
    final o = await exportPdfFile(box.read(rendererProvider), doc().pages, 'x.pdf');
    say('書き出した ${await o.length() >> 20} MB ${w.elapsedMilliseconds} ms');
    // 裏に回って戻る
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await Future<void>.delayed(const Duration(seconds: 1));
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await wait(2500);
    say('裏から戻った');
    await t.tap(find.text('ペン'));
    await wait(500);
    await t.tap(find.text('このペンを登録'));
    await wait(500);
    print('VERIFY SHOT');
    for (var i = 0; i < 12; i++) {
      await wait(1000);
    }
    say('終わり');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
