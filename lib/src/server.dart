import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// ログインの期限が切れた
class AuthExpired implements Exception {}

/// 保存容量がいっぱい
class QuotaFull implements Exception {}

/// 同期先にある書類の印
class RemoteDoc {
  const RemoteDoc(this.mod, {this.deleted = false});
  final int mod;
  final bool deleted;
}

class Usage {
  const Usage({required this.email, required this.plan, required this.used, required this.quota, required this.trial});
  final String email;
  final String plan;
  final int used;
  final int quota;

  /// 無料で試せる期間が残っているか
  final bool trial;
}

class PlanInfo {
  const PlanInfo(this.id, this.name, this.bytes, this.yen);
  final String id;
  final String name;
  final int bytes;
  final int yen;
}

class Plans {
  const Plans(this.list, {required this.trialDays, required this.canPay});
  final List<PlanInfo> list;
  final int trialDays;
  final bool canPay;
}

/// 同期先。テストではメモリだけの物に差し替える。
abstract class Remote {
  Future<Usage> usage();
  Future<Map<String, RemoteDoc>> docs();

  /// PDF の番号と、置いた時刻
  Future<Map<String, DateTime>> pdfs();
  Future<Map<String, Object?>?> getDoc(String id);

  /// 同期先が [base] の版のままのときだけ書く。変わっていたら false
  Future<bool> putDoc(String id, Map<String, Object?>? doc, {required int base, required int mod});
  Future<Uint8List?> getPdf(String id);
  Future<void> putPdf(String id, Uint8List bytes);
  Future<void> deletePdf(String id);
  Future<void> deleteData();
}

/// 試験中で、登録した人だけが使える
class NotInvited implements Exception {}

class ServerApi implements Remote {
  ServerApi(this.base, this.session, {http.Client? client}) : _http = client ?? http.Client();
  final String base;
  final String session;
  final http.Client _http;

  static const _wait = Duration(seconds: 60);

  Future<http.Response> _send(String method, String path, [Object? body]) async {
    for (var k = 0;; k++) {
      final q = http.Request(method, Uri.parse('$base$path'));
      if (session.isNotEmpty) q.headers['Authorization'] = 'Bearer $session';
      if (body != null) {
        q.headers['Content-Type'] = 'application/json';
        q.bodyBytes = utf8.encode(jsonEncode(body));
      }
      final r = await http.Response.fromStream(await _http.send(q).timeout(_wait));
      if (r.statusCode == 401) throw AuthExpired();
      if (r.statusCode == 402) throw QuotaFull();
      if (r.statusCode < 500 || k >= 2) return r;
      await Future<void>.delayed(Duration(seconds: 1 << k));
    }
  }

  static Map<String, Object?> _json(http.Response r) => (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast();

  static http.Response _ok(http.Response r) {
    if (r.statusCode >= 300) throw http.ClientException('サーバー ${r.statusCode}', r.request?.url);
    return r;
  }

  /// Google の証明をサーバーに渡して、このアプリのログインにかえる
  static Future<(String, String)> login(String base, String idToken, {http.Client? client}) async {
    final r = await ServerApi(base, '', client: client)._send('POST', '/v1/login', {'idToken': idToken});
    if (r.statusCode == 403) throw NotInvited();
    final j = _json(_ok(r));
    return (j['session']! as String, j['email']! as String);
  }

  static Future<Plans> plans(String base, {http.Client? client}) async {
    final j = _json(_ok(await ServerApi(base, '', client: client)._send('GET', '/v1/plans')));
    return Plans([
      for (final p in (j['plans']! as List).cast<Map>())
        PlanInfo(p['id'] as String, p['name'] as String, p['bytes'] as int, p['yen'] as int)
    ], trialDays: j['trialDays']! as int, canPay: j['canPay'] == true);
  }

  Future<void> logout() async => _ok(await _send('POST', '/v1/logout'));
  Future<void> deleteAccount() async => _ok(await _send('DELETE', '/v1/me'));

  /// 申し込みの画面（Stripe）のアドレス
  Future<String> checkout(String plan) async => _json(_ok(await _send('POST', '/v1/checkout', {'plan': plan})))['url']! as String;

  /// 変更・解約の画面（Stripe）のアドレス
  Future<String> portal() async => _json(_ok(await _send('POST', '/v1/portal')))['url']! as String;

  @override
  Future<Usage> usage() async {
    final j = _json(_ok(await _send('GET', '/v1/me')));
    return Usage(
        email: j['email']! as String,
        plan: j['plan']! as String,
        used: j['used']! as int,
        quota: j['quota']! as int,
        trial: j['trial'] == true);
  }

  @override
  Future<Map<String, RemoteDoc>> docs() async => {
        for (final d in (_json(_ok(await _send('GET', '/v1/docs')))['docs']! as List).cast<Map>())
          d['id'] as String: RemoteDoc(d['mod'] as int, deleted: d['deleted'] == true)
      };

  @override
  Future<Map<String, DateTime>> pdfs() async => {
        for (final d in (_json(_ok(await _send('GET', '/v1/pdfs')))['pdfs']! as List).cast<Map>())
          d['id'] as String: DateTime.parse(d['created'] as String)
      };

  @override
  Future<Map<String, Object?>?> getDoc(String id) async {
    final r = await _send('GET', '/v1/docs/$id');
    return r.statusCode == 404 ? null : (_json(_ok(r))['doc']! as Map).cast();
  }

  @override
  Future<bool> putDoc(String id, Map<String, Object?>? doc, {required int base, required int mod}) async {
    final r = await _send('PUT', '/v1/docs/$id', {'base': base, 'mod': mod, if (doc == null) 'deleted': true else 'doc': doc});
    if (r.statusCode == 409) return false;
    _ok(r);
    return true;
  }

  @override
  Future<Uint8List?> getPdf(String id) async {
    final r = await _send('GET', '/v1/pdfs/$id');
    if (r.statusCode == 404) return null;
    // 置き場へは期限つきのアドレスで直に取りに行く。ログインの印は渡さない
    final f = await _http.get(Uri.parse(_json(_ok(r))['url']! as String)).timeout(const Duration(minutes: 10));
    return _ok(f).bodyBytes;
  }

  @override
  Future<void> putPdf(String id, Uint8List bytes) async {
    final j = _json(_ok(await _send('POST', '/v1/pdfs/$id', {'size': bytes.length})));
    if (j['ready'] == true) return;
    _ok(await _http
        .put(Uri.parse(j['url']! as String), headers: {'Content-Type': 'application/pdf'}, body: bytes)
        .timeout(const Duration(minutes: 30)));
    _ok(await _send('POST', '/v1/pdfs/$id/done'));
  }

  @override
  Future<void> deletePdf(String id) async => _ok(await _send('DELETE', '/v1/pdfs/$id'));
  @override
  Future<void> deleteData() async => _ok(await _send('DELETE', '/v1/data'));
}
