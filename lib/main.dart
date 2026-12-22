import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'src/library.dart';
import 'src/ui/shelf.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['Noto Sans JP'], await rootBundle.loadString('assets/fonts/OFL.txt'));
  });
  await pdfrxFlutterInitialize();
  final storage = await HiveStorage.open();
  runApp(ProviderScope(overrides: [storageProvider.overrideWithValue(storage)], child: const ParaparaApp()));
}

class ParaparaApp extends ConsumerWidget {
  const ParaparaApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = ref.watch(libraryProvider.select((s) => s.appearance));
    return MaterialApp(
      title: 'ぱらぱらPDF',
      debugShowCheckedModeBanner: false,
      theme: Km1Theme.light(),
      darkTheme: Km1Theme.dark(),
      themeMode: switch (a) {
        Appearance.system => ThemeMode.system,
        Appearance.light => ThemeMode.light,
        Appearance.dark => ThemeMode.dark,
      },
      locale: const Locale('ja'),
      supportedLocales: const [Locale('ja')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const ShelfScreen(),
    );
  }
}
