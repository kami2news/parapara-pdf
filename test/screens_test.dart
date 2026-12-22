import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:km1/km1.dart';
import 'package:km1/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parapara_pdf/src/account.dart';
import 'package:parapara_pdf/src/library.dart';
import 'package:parapara_pdf/src/server.dart';
import 'package:parapara_pdf/src/ui/settings.dart';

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
    child: Km1Shell(
      appName: 'ぱらぱらPDF',
      destinations: const [
        Km1ShellDestination(icon: Km1BIconName.book, label: '本棚'),
        Km1ShellDestination(icon: Km1BIconName.settings, label: '設定', atEnd: true),
      ],
      selectedIndex: 1,
      onSelect: (_) {},
      body: const SettingsPage(),
    ),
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
}
