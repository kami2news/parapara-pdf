import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:km1/km1.dart';
import 'package:km1/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parapara_pdf/src/account.dart';
import 'package:parapara_pdf/src/library.dart';
import 'package:parapara_pdf/src/server.dart';
import 'package:parapara_pdf/src/models.dart';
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

  Future<void> shelf(WidgetTester t, Size size) async {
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
    await t.pump(const Duration(seconds: 1));
  }

  testWidgets('広い画面は、左のメニューでフォルダーと設定を切り替える', (t) async {
    await shelf(t, const Size(1280, 800));
    expect(find.byType(DocCover), findsNWidgets(3));
    await t.tap(find.descendant(of: find.byType(ShelfMenu), matching: find.text('気象学')));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(DocCover), findsOneWidget);
    await t.tap(find.text('設定'));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(SettingsPage), findsOneWidget);
    await t.tap(find.text('すべて'));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(DocCover), findsNWidgets(3));
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('狭い画面は、歯車から設定に入り、端末の戻るで本棚に戻る', (t) async {
    await shelf(t, const Size(320, 640));
    expect(t.takeException(), isNull);
    expect(find.byType(ShelfMenu), findsNothing);
    expect(t.getSize(find.text('本棚')).width, greaterThan(30));
    await t.tap(find.byTooltip('設定'));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(SettingsPage), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(DocCover), findsWidgets);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });
}
