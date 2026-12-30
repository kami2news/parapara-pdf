import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:km1/km1.dart';
import 'package:km1/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parapara_pdf/src/account.dart';
import 'package:parapara_pdf/src/library.dart';
import 'package:parapara_pdf/src/server.dart';
import 'package:parapara_pdf/src/models.dart';
import 'package:parapara_pdf/src/ui/page_strip.dart';
import 'package:parapara_pdf/src/ui/page_face.dart';
import 'package:parapara_pdf/src/ui/reader.dart';
import 'package:parapara_pdf/src/ui/settings.dart';
import 'package:parapara_pdf/src/ui/shelf.dart';

class _Cloud implements Cloud {
  _Cloud(this.used);
  final int used;
  @override
  bool get available => true;
  @override
  Stream<String> get logins => const Stream.empty();
  @override
  Future<void> prepare() async {}
  @override
  Future<void> ask() async {}
  @override
  Future<void> forget() async {}
  @override
  Future<(String, String)> exchange(String t) => throw UnimplementedError();
  @override
  Future<Plans> plans() async => const Plans(
      [PlanInfo('free', 'フリー', 1 << 30, 0), PlanInfo('basic', 'ベーシック', 15 << 30, 480), PlanInfo('premium', 'プレミアム', 100 << 30, 1480)],
      trialDays: 90,
      canPay: true);
  @override
  Remote remote(String session) => _Remote(used);
}

class _Remote implements Remote {
  _Remote(this.used);
  final int used;
  @override
  Future<Usage> usage() async => Usage(email: 'hanako@example.com', plan: 'free', used: used, quota: 1 << 30, trial: true);
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

Widget _screen({bool login = false}) {
  final s = MemoryStorage();
  if (login) s.settings.addAll({'session': 's', 'account': 'hanako@example.com', 'syncedAt': '${DateTime(2026, 12, 22, 9, 5).millisecondsSinceEpoch}'});
  return ProviderScope(
    overrides: [storageProvider.overrideWithValue(s), cloudProvider.overrideWithValue(_Cloud(640 << 20))],
    child: const Scaffold(body: SettingsPage()),
  );
}

void main() {
  km1SetUpFonts();
  km1ScreenTests('settings_out', () => _screen());
  km1ScreenTests('settings_in', () => _screen(login: true), check: (t, size, dark) async {
    // プランは使用量の後に届く
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('ベーシック'), findsOneWidget);
    expect(find.text('利用中'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  Future<void> shelf(WidgetTester t, Size size, {int many = 0}) async {
    t.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final store = MemoryStorage();
    await t.pumpWidget(ProviderScope(
      overrides: [storageProvider.overrideWithValue(store), cloudProvider.overrideWithValue(_Cloud(0))],
      child: MaterialApp(theme: Km1Theme.light(), home: const ShelfScreen()),
    ));
    final lib = ProviderScope.containerOf(t.element(find.byType(ShelfScreen))).read(libraryProvider.notifier);
    for (final (n, f) in [('天気図', '気象学'), ('岩石', '地学'), ('家計', '')]) {
      lib.addDoc(n, [PageRef(id: n, src: 'x', index: 0, width: 595, height: 842)], folder: f);
    }
    for (var k = 0; k < many; k++) {
      lib.addDoc('気象 $k', [PageRef(id: 'm$k', src: 'x', index: 0, width: 595, height: 842)], folder: '気象学');
    }
    await t.pump(const Duration(seconds: 1));
  }

  testWidgets('起動したら本棚から始まり、直前に開いていた本を上に出す', (t) async {
    await shelf(t, const Size(1280, 800));
    expect(t.takeException(), isNull);
    expect(find.byType(ReaderScreen), findsNothing);
    expect(find.descendant(of: find.byType(LastOpened), matching: find.text('家計')), findsOneWidget);
    // 候補に出した本も、いつもの段から消えない
    expect(find.byType(DocCover), findsNWidgets(3));
    for (final f in ['気象学', '地学', 'フォルダーなし']) {
      expect(find.text(f), findsOneWidget);
    }
    await t.enterText(find.byType(TextField), '岩');
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(DocCover), findsOneWidget);
    expect(find.byType(LastOpened), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('1 段に入りきらないフォルダーは「すべて見る」で広がる', (t) async {
    await shelf(t, const Size(320, 640), many: 6);
    expect(t.takeException(), isNull);
    final n = find.byType(DocCover, skipOffstage: false).evaluate().length;
    await t.tap(find.text('すべて見る'));
    await t.pump(const Duration(seconds: 1));
    expect(t.takeException(), isNull);
    expect(find.byType(DocCover, skipOffstage: false).evaluate().length, greaterThan(n));
    expect(find.text('1\u00a0段に戻す'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('設定から、端末の戻るで本棚に戻る', (t) async {
    await shelf(t, const Size(1280, 800));
    await t.tap(find.byTooltip('設定'));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(SettingsPage), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(DocCover), findsWidgets);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  for (final rtl in [false, true]) {
    testWidgets('ページの並びをなぞると送られ、押すと飛ぶ（${rtl ? '右から左' : '左から右'}）', (t) async {
      var at = 10, ends = 0;
      final pages = [for (var i = 0; i < 40; i++) PageRef(id: '$i', src: 'x', index: i, width: 595, height: 842)];
      await t.pumpWidget(ProviderScope(
        overrides: [storageProvider.overrideWithValue(MemoryStorage())],
        child: MaterialApp(
          theme: Km1Theme.light(),
          home: Scaffold(
            body: Center(
              child: Consumer(
                builder: (_, ref, _) => StatefulBuilder(
                  builder: (_, set) => PageStrip(
                    pages: pages,
                    current: at,
                    shown: {at},
                    rtl: rtl,
                    renderer: ref.watch(rendererProvider),
                    onScrub: (p) => set(() => at = p),
                    onEnd: () => ends++,
                  ),
                ),
              ),
            ),
          ),
        ),
      ));
      await t.pump(const Duration(seconds: 1));
      expect(t.getCenter(find.text('11')).dx, closeTo(400, 1));
      await t.tap(find.text('13'));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      expect(at, 12);
      expect(ends, 1);
      expect(t.getCenter(find.text('13')).dx, closeTo(400, 1));
      await t.drag(find.byType(PageStrip), Offset(rtl ? 200 : -200, 0));
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      expect(at, greaterThan(13));
      expect(ends, 2);
      expect(t.getCenter(find.text('${at + 1}')).dx, closeTo(400, 1));
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    });
  }

  Future<Library> reader(WidgetTester t) async {
    await shelf(t, const Size(1280, 800));
    final lib = ProviderScope.containerOf(t.element(find.byType(ShelfScreen))).read(libraryProvider.notifier);
    lib.addDoc('長い本', [for (var i = 0; i < 40; i++) PageRef(id: 'n$i', src: 'x', index: i, width: 595, height: 842)]);
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.descendant(of: find.byType(LastOpened), matching: find.text('長い本')));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(ReaderScreen), findsOneWidget);
    return lib;
  }

  Future<void> away(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  }

  testWidgets('続けて押した分だけ、めくれる', (t) async {
    await reader(t);
    for (var k = 0; k < 5; k++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump(const Duration(milliseconds: 60));
    }
    for (var k = 0; k < 60; k++) {
      await t.pump(const Duration(milliseconds: 30));
    }
    // 見開き。表紙は 1 枚なので、5 回めくると 10 ページ目が左に来る
    expect(find.text('10 / 40'), findsOneWidget);
    await away(t);
  });

  testWidgets('真ん中を押すとページだけになり、もう一度押すか Esc で戻る', (t) async {
    await reader(t);
    expect(find.byType(PageStrip), findsOneWidget);
    await t.tapAt(const Offset(640, 350));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(PageStrip), findsNothing);
    expect(find.text('書く'), findsNothing);
    await t.tapAt(const Offset(640, 350));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(PageStrip), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(PageStrip), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(PageStrip), findsOneWidget);
    expect(find.byType(ReaderScreen), findsOneWidget);
    await away(t);
  });

  testWidgets('ペンの色は、別の書類を開いても、起動し直しても残る', (t) async {
    final lib = await reader(t);
    await t.tap(find.text('書く'));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.byWidgetPredicate((w) => w is Swatch && w.name == '赤'));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.byTooltip('本棚に戻る'));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('岩石').last);
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('書く'));
    await t.pump(const Duration(seconds: 1));
    expect(t.widgetList<Swatch>(find.byType(Swatch)).singleWhere((s) => s.selected).name, '赤');
    expect(lib.state.tools.penColor, 1);
    expect(Tools.decode(lib.state.tools.encode()).penColor, 1);
    expect(Tools.decode('壊れた記録').penColor, 0);
    await away(t);
  });

  /// 1 ページ目に線を 1 本引いた本を開き、消しゴムにする。線の画面での場所を返す
  Future<(Library, Offset)> erasing(WidgetTester t) async {
    final lib = await reader(t);
    final d = lib.state.docs.values.firstWhere((d) => d.title == '長い本');
    const line = Stroke(tool: InkTool.pen, color: 0xff000000, width: 2, points: [Offset(100, 200), Offset(400, 200)]);
    lib.put(d.copyWith(pages: [d.pages[0].copyWith(ink: [line]), ...d.pages.skip(1)]));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('書く'));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('消しゴム'));
    await t.pump(const Duration(seconds: 1));
    final box = t.getRect(find.byWidgetPredicate((w) => w is PageFace && w.sharp && w.page.id == 'n0'));
    return (lib, box.topLeft + Offset(250, 200) * (box.width / 595));
  }

  int lines(Library lib) => lib.state.docs.values.firstWhere((d) => d.title == '長い本').pages[0].ink.length;

  testWidgets('2 本の指で拡大し始めたら、消しゴムが触れた線は消えない', (t) async {
    final (lib, at) = await erasing(t);
    final a = await t.startGesture(at, pointer: 11);
    await t.pump(const Duration(milliseconds: 50));
    expect(lines(lib), 0);
    final b = await t.startGesture(at + const Offset(60, 60), pointer: 12);
    await t.pump(const Duration(milliseconds: 50));
    expect(lines(lib), 1, reason: '拡大のつもりなので戻る');
    await a.moveBy(const Offset(-20, 0));
    await b.moveBy(const Offset(20, 0));
    await a.up();
    await b.up();
    await t.pump(const Duration(seconds: 1));
    expect(lines(lib), 1);
    // 1 本の指なら消え、元に戻せる
    await t.tapAt(at);
    await t.pump(const Duration(seconds: 1));
    expect(lines(lib), 0);
    await t.tap(find.text('元に戻す'));
    await t.pump(const Duration(seconds: 1));
    expect(lines(lib), 1);
    await away(t);
  });

  testWidgets('消している途中で別の指が触れても、消した分は残り、元に戻せる', (t) async {
    final (lib, at) = await erasing(t);
    final a = await t.startGesture(at, pointer: 11);
    final b = await t.createGesture(pointer: 12);
    await b.down(at + const Offset(60, 60), timeStamp: const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 50));
    expect(lines(lib), 0);
    await a.up();
    await b.up();
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('元に戻す'));
    await t.pump(const Duration(seconds: 1));
    expect(lines(lib), 1);
    await away(t);
  });

  testWidgets('消しゴムの太さで、離れた線に届くかが変わる', (t) async {
    final (lib, at) = await erasing(t);
    await t.tapAt(at + const Offset(0, 15));
    await t.pump(const Duration(seconds: 1));
    expect(lines(lib), 1, reason: 'ふつうは届かない');
    await t.tap(find.text('太い'));
    await t.pump(const Duration(seconds: 1));
    await t.tapAt(at + const Offset(0, 15));
    await t.pump(const Duration(seconds: 1));
    expect(lines(lib), 0);
    await away(t);
  });

  testWidgets('ペンを登録すると、1 回で道具・色・太さが切り替わる', (t) async {
    final lib = await reader(t);
    await t.tap(find.text('書く'));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.byWidgetPredicate((w) => w is Swatch && w.name == '赤'));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('このペンを登録'));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('マーカー'));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('このペンを登録'));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(PenChip), findsNWidgets(2));
    await t.tap(find.byWidgetPredicate((w) => w is Swatch && w.name == '桃'));
    await t.tap(find.text('消しゴム'));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.byWidgetPredicate((w) => w is PenChip && !w.pen.marker));
    await t.pump(const Duration(seconds: 1));
    expect(t.widgetList<Swatch>(find.byType(Swatch)).singleWhere((s) => s.selected).name, '赤');
    final again = Tools.decode(lib.state.tools.encode());
    expect(again.saved, lib.state.tools.saved);
    await t.tap(find.text('登録を外す'));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(PenChip), findsOneWidget);
    // 前の版の記録も読める
    expect((Tools.decode('1,0,2,1,3').penColor, Tools.decode('1,0,2,1,3').eraserWidth, Tools.decode('1,0,2,1,3').saved.length), (1, 1, 0));
    await away(t);
  });
}
