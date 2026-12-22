import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../account.dart';
import '../google_button.dart';
import '../server.dart';
import 'common.dart';

String bytesLabel(int b) {
  const mb = 1 << 20, gb = 1 << 30;
  if (b >= gb) return '${(b / gb).toStringAsFixed(b % gb == 0 ? 0 : 1)}\u00a0GB';
  if (b >= mb) return '${(b / mb).round()}\u00a0MB';
  return b == 0 ? '0\u00a0MB' : '1\u00a0MB 未満';
}

String yenLabel(int y) => '${'$y'.replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',')}\u00a0円';

/// 設定の「アカウントと同期」
class AccountGroup extends ConsumerStatefulWidget {
  const AccountGroup({super.key});
  @override
  ConsumerState<AccountGroup> createState() => _AccountGroupState();
}

class _AccountGroupState extends ConsumerState<AccountGroup> {
  Account get _acc => ref.read(accountProvider.notifier);
  late final AppLifecycleListener _life;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    // 支払いの画面から戻ったら、プランを読み直す
    _life = AppLifecycleListener(onResume: () => _acc.refreshUsage());
    unawaited(_start());
  }

  Future<void> _start() async {
    // ビルドの途中で状態を変えないよう、1 拍おく
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    await _acc.prepare();
    if (mounted) setState(() => _ready = true);
    await _acc.refreshUsage();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _pay({String? plan}) async {
    final u = await busy(context, '支払いの画面を開いています', () => _acc.payUrl(plan: plan), failed: '支払いの画面を開けませんでした。通信を確かめて、もう一度押してください。');
    if (u != null) await launchUrl(Uri.parse(u), webOnlyWindowName: '_self');
  }

  Future<void> _leave(bool delete) async {
    if (!delete) {
      await _acc.logout();
      if (mounted) toast(context, 'ログアウトしました。この端末の書類は残っています。');
      return;
    }
    final ok = await confirm(context,
        title: '「${ref.read(accountProvider).email}」のアカウントを削除しますか？',
        body: 'サーバーの書類と書き込みが消え、有料プランはその場で終わります。この端末の書類は残ります。元に戻せません。',
        action: 'アカウントを削除');
    if (!ok || !mounted) return;
    final done = await busy(context, 'アカウントを削除しています', () async {
      await _acc.deleteAccount();
      return true;
    }, failed: '削除できませんでした。アカウントはそのまま残っています。もう一度試してください。');
    if (done != null && mounted) toast(context, 'アカウントを削除しました');
  }

  @override
  Widget build(BuildContext context) {
    final a = ref.watch(accountProvider);
    final u = a.usage;
    final login = _ready ? googleButton(_acc.ask) : const SizedBox(height: Km1Space.target);
    return Km1SettingGroup(title: 'アカウントと同期', children: [
      if (a.message != null) Km1Alert(status: Km1AlertStatus.danger, title: 'つながりませんでした', body: a.message),
      if (a.phase == SyncPhase.full)
        const Km1Alert(
          status: Km1AlertStatus.warning,
          title: '保存容量がいっぱいです',
          body: '入りきらない書類は、この端末にだけあります。使わない書類を削除するか、容量の大きいプランに変えると、同期を再開します。',
        ),
      if (!a.on)
        Km1SettingRow(
            title: '端末どうしで同期する', description: 'Google アカウントでログインすると、書類・書き込み・付箋をどの端末でも開けます。', control: login)
      else ...[
        if (a.phase == SyncPhase.needsLogin)
          Km1SettingRow(title: a.email!, description: 'ログインの期限が切れました。ログインし直すと、同期を再開します。', control: login)
        else
          Km1SettingRow(
            title: a.email!,
            description: a.phase == SyncPhase.running
                ? '同期しています。画面を閉じずにお待ちください。'
                : a.last == null
                    ? 'まだ同期していません。'
                    : '最後の同期は ${timeLabel(a.last!)}',
            control: OutlinedButton.icon(
                onPressed: _acc.sync, icon: const Km1BIcon(Km1BIconName.sync, inherit: true), label: const Text('いま同期')),
          ),
        if (u != null) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Km1Space.md),
            child: Km1Meter(
              label: '使っている容量',
              value: u.used.toDouble(),
              max: u.quota.toDouble(),
              valueText: '${bytesLabel(u.used)} / ${bytesLabel(u.quota)}',
            ),
          ),
          ..._plans(u),
        ],
        Km1SettingRow(
            title: 'ログアウト',
            description: 'この端末の書類は残ります。',
            control: OutlinedButton(onPressed: () => _leave(false), child: const Text('ログアウト'))),
        if (a.phase != SyncPhase.needsLogin)
          Km1SettingRow(
              title: 'アカウントを削除',
              description: 'サーバーの書類と、有料プランの契約を消します。',
              control: OutlinedButton(onPressed: () => _leave(true), child: const Text('アカウントを削除'))),
      ],
    ]);
  }

  List<Widget> _plans(Usage u) {
    final p = ref.watch(plansProvider).value;
    if (p == null) return const [];
    return [
      for (final x in p.list)
        Km1SettingRow(
          title: '${x.name}　${bytesLabel(x.bytes)}',
          description: x.yen == 0
              ? '無料'
              : '月額 ${yenLabel(x.yen)}（税込）${u.trial && p.trialDays > 0 ? '。最初の ${p.trialDays}\u00a0日は無料で、終わると自動で支払いが始まります' : ''}',
          control: x.id == u.plan
              ? const Km1Badge('利用中', appearance: Km1BadgeAppearance.success)
              // スマホのアプリの中では売らない（アプリストアの課金の決まりがあるため）
              : x.yen > 0 && p.canPay && kIsWeb
                  ? OutlinedButton(onPressed: () => _pay(plan: x.id), child: Text(u.plan == 'free' ? '申し込む' : '変更する'))
                  : const SizedBox.shrink(),
        ),
      if (u.plan != 'free' && kIsWeb)
        Km1SettingRow(
            title: '支払いと解約',
            description: '支払い方法の変更、領収書、解約。解約しても、終わりの日までは使えます。',
            control: OutlinedButton(onPressed: _pay, child: const Text('支払いの画面を開く'))),
    ];
  }
}
