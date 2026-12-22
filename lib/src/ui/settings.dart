import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';

import '../account.dart';
import '../backup.dart';
import '../library.dart';
import 'account_group.dart';
import 'common.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  Future<void> _backup(BuildContext context, WidgetRef ref) async {
    final lib = ref.read(libraryProvider.notifier);
    await lib.flush();
    final docs = ref.read(libraryProvider).docs.values;
    if (!context.mounted) return;
    if (docs.isEmpty) return toast(context, '本棚が空なので、控えに入れる書類がありません。');
    final z = await busy(context, '${docs.length}\u00a0冊の控えを作っています', () => makeBackup(ref.read(storageProvider), docs),
        failed: '控えを作れませんでした。空き容量を確かめてください。');
    if (z == null || !context.mounted) return;
    final n = DateTime.now();
    String t(int v) => '$v'.padLeft(2, '0');
    await saveOut(context, '本棚の控え_${n.year}-${t(n.month)}-${t(n.day)}.zip', z, 'application/zip');
  }

  Future<void> _restore(BuildContext context, WidgetRef ref) async {
    final f = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['zip']);
    if (f == null || !context.mounted) return;
    final n = await busy(context, '控えを読んでいます',
        () async => restoreBackup(ref.read(libraryProvider.notifier), ref.read(storageProvider), await f.readAsBytes()),
        failed: 'この ZIP は読めませんでした。このアプリで作った控えを選んでください。');
    if (n != null && context.mounted) toast(context, '$n\u00a0冊を本棚に戻しました');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(libraryProvider);
    final lib = ref.read(libraryProvider.notifier);
    final a = ref.watch(accountProvider);
    return Km1Page(title: '設定', children: [
      if (ref.watch(cloudProvider).available || a.on) const AccountGroup(),
      Km1SettingGroup(title: '読む・書く', children: [
        Km1SettingRow(
          title: 'ペンだけで書く',
          description: '指ではめくり、スタイラスペンでだけ書きます。手のひらが触れても線になりません。',
          switchValue: s.penOnly,
          onSwitch: lib.setPenOnly,
        ),
        Km1SettingRow(
          title: '画面の明るさ',
          description: 'ページの紙は、いつも白のままです。',
          control: Km1Segmented<Appearance>(
            label: '画面の明るさ',
            value: s.appearance,
            onChanged: lib.setAppearance,
            options: const [
              Km1SegmentOption(Appearance.system, '自動'),
              Km1SegmentOption(Appearance.light, 'ライト'),
              Km1SegmentOption(Appearance.dark, 'ダーク'),
            ],
          ),
        ),
      ]),
      Km1SettingGroup(title: '本棚の控え', children: [
        Km1SettingRow(
          title: '控えを作る',
          description: 'すべての書類と書き込みを 1\u00a0つの ZIP にします。ほかの端末に移すときにも使えます。',
          control: OutlinedButton.icon(
              onPressed: () => _backup(context, ref), icon: const Km1BIcon(Km1BIconName.download, inherit: true), label: const Text('控えを作る')),
        ),
        Km1SettingRow(
          title: '控えから戻す',
          description: 'いまの本棚は消さずに、控えの書類を足します。',
          control: OutlinedButton.icon(
              onPressed: () => _restore(context, ref), icon: const Km1BIcon(Km1BIconName.upload, inherit: true), label: const Text('ZIP を選ぶ')),
        ),
      ]),
      Km1SettingGroup(title: 'ほかのアプリから移す', children: [
        const Km1Alert(
          status: Km1AlertStatus.warning,
          title: 'Epson Pocket Document は 2027 年 2 月末で終了予定です',
          body: '解約より先に、元のアプリで書類を PDF に書き出してください。書き出した PDF は、本棚の「PDF を開く」でまとめて選べます。手書きは紙の絵の一部として残り、ここでは消せません。',
        ),
      ]),
      Km1SettingGroup(title: 'このアプリについて', children: [
        Km1SettingRow(
          title: 'ぱらぱらPDF 1.0.0',
          description: '個人が作ったアプリです。セイコーエプソン株式会社・エプソン販売株式会社とは関係ありません。ログインして同期を使うときだけ、書類をぱらぱらPDF のサーバーに送ります。',
          control: OutlinedButton(
              onPressed: () => showLicensePage(context: context, applicationName: 'ぱらぱらPDF', applicationVersion: '1.0.0'),
              child: const Text('ライセンスを見る')),
        ),
      ]),
    ]);
  }
}
