import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

import 'cloud_config.dart';
import 'library.dart';
import 'server.dart';
import 'sync.dart';

/// 外とのつなぎ目。テストで差し替える。
abstract class Cloud {
  bool get available;

  /// Google でログインが済むたびに、本人の証明（ID トークン）が流れる
  Stream<String> get logins;

  /// ログインの用意をする（Web のボタンを出す前に要る）
  Future<void> prepare();

  /// スマホのアプリで、Google の窓を出す
  Future<void> ask();
  Future<void> forget();
  Future<(String, String)> exchange(String idToken);
  Future<Plans> plans();
  Remote remote(String session);
}

class RealCloud implements Cloud {
  Future<void>? _ready;

  @override
  bool get available => cloudReady;

  @override
  Future<void> prepare() => _ready ??= GoogleSignIn.instance
      .initialize(clientId: kIsWeb ? googleWebClientId : null, serverClientId: kIsWeb ? null : googleWebClientId);

  @override
  Stream<String> get logins => GoogleSignIn.instance.authenticationEvents
      .map((e) => e is GoogleSignInAuthenticationEventSignIn ? e.user.authentication.idToken : null)
      .where((t) => t != null)
      .cast<String>();

  @override
  Future<void> ask() async {
    await prepare();
    await GoogleSignIn.instance.authenticate();
  }

  @override
  Future<void> forget() => GoogleSignIn.instance.signOut();
  @override
  Future<(String, String)> exchange(String idToken) => ServerApi.login(apiBase, idToken);
  @override
  Future<Plans> plans() => ServerApi.plans(apiBase);
  @override
  Remote remote(String session) => ServerApi(apiBase, session);
}

enum SyncPhase { off, idle, running, needsLogin, full, failed }

class AccountState {
  const AccountState({this.email, this.phase = SyncPhase.off, this.last, this.message, this.conflicts = 0, this.usage});
  final String? email;
  final SyncPhase phase;
  final DateTime? last;
  final String? message;

  /// 両方で変わっていて、2 つに分けた書類の数（前回の同期で）
  final int conflicts;
  final Usage? usage;
  bool get on => email != null;
}

final cloudProvider = Provider<Cloud>((_) => RealCloud());
final accountProvider = NotifierProvider<Account, AccountState>(Account.new);
final plansProvider = FutureProvider<Plans>((ref) => ref.watch(cloudProvider).plans());

class Account extends Notifier<AccountState> {
  Timer? _soon;
  bool _again = false;
  String _session = '';
  StreamSubscription<String>? _logins;
  Library get _lib => ref.read(libraryProvider.notifier);
  Storage get _store => ref.read(storageProvider);
  Cloud get _cloud => ref.read(cloudProvider);

  @override
  AccountState build() {
    ref.onDispose(() {
      _soon?.cancel();
      _logins?.cancel();
    });
    final s = ref.read(storageProvider).loadSettings();
    // 直したら、少し待ってからまとめて同期する
    ref.listen(libraryProvider.select((s) => s.docs), (_, _) => _later());
    _session = s['session'] ?? '';
    final email = s['account'] ?? '';
    if (email.isEmpty) return const AccountState();
    final at = int.tryParse(s['syncedAt'] ?? '');
    return AccountState(
        email: email,
        phase: _session.isEmpty ? SyncPhase.needsLogin : SyncPhase.idle,
        last: at == null ? null : DateTime.fromMillisecondsSinceEpoch(at));
  }

  void _later() {
    if (state.phase == SyncPhase.running) {
      _again = true;
      return;
    }
    if (!state.on || _session.isEmpty) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 20), sync);
  }

  void _show(SyncPhase p, {String? message, String? email, int conflicts = 0, DateTime? last, Usage? usage}) => state = AccountState(
      email: email ?? state.email,
      phase: p,
      message: message,
      last: last ?? state.last,
      conflicts: conflicts,
      usage: usage ?? state.usage);

  /// ログインのボタンを出す前に呼ぶ
  Future<void> prepare() async {
    _logins ??= _cloud.logins.listen(_login, onError: _loginFailed);
    try {
      await _cloud.prepare();
    } catch (e) {
      _loginFailed(e);
    }
  }

  Future<void> ask() async {
    try {
      await _cloud.ask();
    } catch (e) {
      _loginFailed(e);
    }
  }

  void _loginFailed(Object e) {
    if (e is GoogleSignInException && e.code == GoogleSignInExceptionCode.canceled) return;
    debugPrint('ログイン: $e');
    _show(state.on ? SyncPhase.needsLogin : SyncPhase.off, 
        message: e is NotInvited ? '同期は試験中です。いまは、登録した人だけが使えます。' : 'ログインできませんでした。通信を確かめて、もう一度試してください。');
  }

  Future<void> _login(String idToken) async {
    if (state.phase == SyncPhase.running) return;
    final before = state;
    _show(SyncPhase.running);
    try {
      final (session, email) = await _cloud.exchange(idToken);
      // 別の人でログインしたら、前の人との突き合わせの記録は使わない
      if (before.email != email) await _lib.resetBases();
      _session = session;
      await _store.saveSetting('session', session);
      await _store.saveSetting('account', email);
      state = AccountState(email: email, phase: SyncPhase.idle, last: before.email == email ? before.last : null);
    } catch (e) {
      state = before;
      _loginFailed(e);
      return;
    }
    await sync();
  }

  Future<void> sync() async {
    if (state.phase == SyncPhase.running) {
      _again = true;
      return;
    }
    if (!state.on || _session.isEmpty) return;
    _soon?.cancel();
    _show(SyncPhase.running);
    final remote = _cloud.remote(_session);
    try {
      await _lib.flush();
      final r = await SyncEngine(_lib, _store, remote).run();
      final now = DateTime.now();
      await _store.saveSetting('syncedAt', '${now.millisecondsSinceEpoch}');
      _show(SyncPhase.idle, conflicts: r.conflicts, last: now, usage: await remote.usage());
    } on AuthExpired {
      await _dropSession();
      _show(SyncPhase.needsLogin);
    } on QuotaFull {
      Usage? u;
      try {
        u = await remote.usage();
      } catch (_) {/* 量が出ないだけ */}
      _show(SyncPhase.full, usage: u);
    } on http.ClientException catch (e) {
      _failed(e);
    } on TimeoutException catch (e) {
      _failed(e);
    } catch (e, st) {
      debugPrint('同期: $e\n$st');
      _show(SyncPhase.failed, message: '同期の途中で止まりました。書類は端末に残っています。もう一度同期してください。');
    }
    if (_again) {
      _again = false;
      _later();
    }
  }

  void _failed(Object e) {
    debugPrint('同期: $e');
    _show(SyncPhase.failed, message: '通信できませんでした。書類は端末に残っています。つながる場所で、もう一度同期してください。');
  }

  Future<void> refreshUsage() async {
    if (_session.isEmpty || state.phase == SyncPhase.running) return;
    try {
      final u = await _cloud.remote(_session).usage();
      if (state.phase != SyncPhase.running) {
        _show(state.phase, message: state.message, conflicts: state.conflicts, usage: u);
      }
    } on AuthExpired {
      await _dropSession();
      _show(SyncPhase.needsLogin);
    } catch (e) {
      debugPrint('使用量: $e');
    }
  }

  /// 申し込み、または変更・解約の画面のアドレス
  Future<String> payUrl({String? plan}) async {
    final api = _cloud.remote(_session) as ServerApi;
    return plan == null ? api.portal() : api.checkout(plan);
  }

  Future<void> _dropSession() async {
    _session = '';
    await _store.saveSetting('session', '');
  }

  Future<void> _leave() async {
    _soon?.cancel();
    await _dropSession();
    await _store.saveSetting('account', '');
    await _lib.resetBases();
    try {
      await _cloud.forget();
    } catch (_) {/* もともとログインしていない */}
    state = const AccountState();
  }

  /// ログアウト。端末の本棚も、サーバーの書類も残る
  Future<void> logout() async {
    if (state.phase == SyncPhase.running) return;
    if (_session.isNotEmpty) {
      try {
        await (_cloud.remote(_session) as ServerApi).logout();
      } catch (e) {
        debugPrint('ログアウト: $e');
      }
    }
    await _leave();
  }

  /// 退会。サーバーの書類と契約を消す。端末の本棚は残る
  Future<void> deleteAccount() async {
    if (state.phase == SyncPhase.running) throw StateError('同期の途中です');
    await (_cloud.remote(_session) as ServerApi).deleteAccount();
    await _leave();
  }
}
