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
}
