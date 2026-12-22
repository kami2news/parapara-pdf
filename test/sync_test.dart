import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parapara_pdf/src/account.dart';
import 'package:parapara_pdf/src/library.dart';
import 'package:parapara_pdf/src/memo_pdf.dart';
import 'package:parapara_pdf/src/models.dart';
import 'package:parapara_pdf/src/server.dart';
import 'package:parapara_pdf/src/sync.dart';
import 'package:pdfrx/pdfrx.dart';

class FakeRemote implements Remote {
  final doc = <String, (RemoteDoc, String)>{};
  final pdf = <String, (DateTime, Uint8List)>{};
  int? putsLeft;
  int limit = 1 << 40;
  bool expired = false;
  void Function()? onPut;

  void _put(int size) {
    final n = putsLeft;
    if (n != null) {
      if (n <= 0) throw http.ClientException('切れた');
      putsLeft = n - 1;
    }
    if (pdf.values.fold(0, (n, e) => n + e.$2.length) + size > limit) throw QuotaFull();
  }

  @override
  Future<Usage> usage() async => const Usage(email: 'a@example.com', plan: 'free', used: 1, quota: 2, trial: true);
  @override
  Future<Map<String, RemoteDoc>> docs() async => expired ? throw AuthExpired() : {for (final e in doc.entries) e.key: e.value.$1};
  @override
  Future<Map<String, DateTime>> pdfs() async => {for (final e in pdf.entries) e.key: e.value.$1};
  @override
  Future<Map<String, Object?>?> getDoc(String id) async => (jsonDecode(doc[id]!.$2) as Map).cast();
  @override
  Future<bool> putDoc(String id, Map<String, Object?>? d, {required int base, required int mod}) async {
    _put(0);
    if ((doc[id]?.$1.mod ?? 0) != base) return false;
    doc[id] = (RemoteDoc(mod, deleted: d == null), jsonEncode(d));
    onPut?.call();
    return true;
  }

  @override
  Future<Uint8List?> getPdf(String id) async => pdf[id]?.$2;
  @override
  Future<void> putPdf(String id, Uint8List b) async {
    _put(b.length);
    pdf[id] = (DateTime.now(), b);
    onPut?.call();
  }

  @override
  Future<void> deletePdf(String id) async => pdf.remove(id);
  @override
  Future<void> deleteData() async {
    doc.clear();
    pdf.clear();
  }
}

/// 端末 1 台
class Device {
  Device(this.remote) {
    box = ProviderContainer(overrides: [storageProvider.overrideWithValue(store)]);
  }
  final Remote remote;
  final store = MemoryStorage();
  late final ProviderContainer box;
  Library get lib => box.read(libraryProvider.notifier);
  Future<SyncResult> sync() => SyncEngine(lib, store, remote).run();
  Future<Doc> make(String title) async => lib.addDoc(title, await lib.memo(MemoKind.blank, 300, 400));
  void ink(String id, int color) {
    final d = lib[id]!;
    lib.put(d.copyWith(pages: [
      d.pages[0].copyWith(ink: [Stroke(tool: InkTool.pen, color: color, width: 2, points: const [Offset(1, 1), Offset(9, 9)])]),
      ...d.pages.skip(1)
    ]));
  }

  List<String> get titles => [for (final d in lib.docs.values) d.title]..sort();
}

class FakeCloud implements Cloud {
  FakeCloud(this.r);
  final FakeRemote r;
  final events = StreamController<String>.broadcast();
  String email = 'a@example.com';
  @override
  bool get available => true;
  @override
  Stream<String> get logins => events.stream;
  @override
  Future<void> prepare() async {}
  @override
  Future<void> ask() async => events.add('id');
  @override
  Future<void> forget() async {}
  @override
  Future<(String, String)> exchange(String t) async => ('s', email);
  @override
  Future<Plans> plans() async => const Plans([], trialDays: 0, canPay: false);
  @override
  Remote remote(String session) => r;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => Directory.systemTemp.path);
    await pdfrxFlutterInitialize();
  });
  late FakeRemote cloud;
  late Device a, b;
  setUp(() {
    cloud = FakeRemote();
    a = Device(cloud);
    b = Device(cloud);
  });

  test('片方で作った書類が、PDF ごともう片方に届く。2 回目は何もしない', () async {
    final d = await a.make('気象学');
    await a.sync();
    expect((await b.sync()).down, 1);
    expect(b.titles, ['気象学']);
    expect(b.store.pdfs[d.pages[0].src], a.store.pdfs[d.pages[0].src]);
    final r = await b.sync();
    expect((r.up, r.down, r.removed, r.conflicts, r.waiting), (0, 0, 0, 0, 0));
  });

  test('片方で書いた分だけが、もう片方に入る', () async {
    final d = await a.make('A');
    await a.sync();
    await b.sync();
    b.ink(d.id, 1);
    await b.sync();
    await a.sync();
    expect(a.lib[d.id]!.pages[0].ink.single.color, 1);
    expect(a.lib.docs.length, 1);
  });

  test('両方で書いたら、どちらの書き込みも残る', () async {
    final d = await a.make('A');
    await a.sync();
    await b.sync();
    a.ink(d.id, 1);
    b.ink(d.id, 2);
    await a.sync();
    expect((await b.sync()).conflicts, 1);
    await a.sync();
    for (final x in [a, b]) {
      expect(x.titles, ['A', 'A（この端末の版）']);
      expect({for (final e in x.lib.docs.values) e.pages[0].ink.single.color}, {1, 2});
    }
  });

  test('両方で開いたページだけが違うときは、分けずに新しい方にする', () async {
    final d = await a.make('A');
    await a.sync();
    await b.sync();
    a.lib.put(a.lib[d.id]!.copyWith(title: 'A2'));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    b.lib.put(b.lib[d.id]!.copyWith(title: 'A3'));
    await a.sync();
    await b.sync();
    await a.sync();
    expect([a.titles, b.titles], [['A3'], ['A3']]);
  });

  test('消すと、もう片方からも消える。直した方があれば残る', () async {
    final x = await a.make('消す'), y = await a.make('直す');
    await a.sync();
    await b.sync();
    await a.lib.remove(x.id);
    await a.lib.remove(y.id);
    b.ink(y.id, 3);
    await b.sync();
    await a.sync();
    await b.sync();
    expect([a.titles, b.titles], [['直す'], ['直す']]);
    expect(a.lib[y.id]!.pages[0].ink.single.color, 3);
    expect(cloud.doc[x.id]!.$1.deleted, isTrue);
  });

  test('先に消した印が届いていても、手元で直した書類は残る', () async {
    final x = await a.make('X');
    await a.sync();
    await b.sync();
    b.ink(x.id, 3);
    await a.lib.remove(x.id);
    await a.sync();
    await b.sync();
    await a.sync();
    expect([a.titles, b.titles], [['X'], ['X']]);
  });

  test('同期先が空になっても、手元の書類は消えずに上げ直す', () async {
    await a.make('A');
    await a.sync();
    await cloud.deleteData();
    await a.sync();
    expect(a.titles, ['A']);
    expect((cloud.doc.length, cloud.pdf.length), (1, 1));
  });

  test('途中で切れても、やり直せばそろう', () async {
    await a.make('A');
    await a.make('B');
    cloud.putsLeft = 1; // PDF を 1 つ上げた所で切れる
    await expectLater(a.sync(), throwsA(isA<http.ClientException>()));
    expect((await b.sync()).down, 0, reason: '半端な書類は届かない');
    cloud.putsLeft = null;
    await a.sync();
    await b.sync();
    expect(b.titles, ['A', 'B']);
    expect(cloud.pdf.length, 2);
  });

  test('開いている書類は同期が書き換えない。閉じた後に入る', () async {
    final d = await a.make('A');
    await a.sync();
    await b.sync();
    a.ink(d.id, 1);
    await a.sync();
    b.lib.openId = d.id;
    expect((await b.sync()).waiting, 1);
    expect(b.lib[d.id]!.pages[0].ink, isEmpty);
    b.lib.openId = null;
    await b.sync();
    expect(b.lib[d.id]!.pages[0].ink, isNotEmpty);
  });

  test('上げている間に書いた分は、次の同期で上がる', () async {
    final d = await a.make('A');
    var once = true;
    cloud.onPut = () {
      if (once) a.ink(d.id, 5);
      once = false;
    };
    await a.sync();
    await a.sync();
    await b.sync();
    expect(b.lib[d.id]!.pages[0].ink.single.color, 5);
  });

  test('どの書類からも使われない PDF は、1 日たってから同期先からも消える', () async {
    final x = await a.make('X');
    await a.make('Y');
    await a.sync();
    await a.lib.remove(x.id);
    await a.sync();
    expect(cloud.pdf.length, 2, reason: '上げたばかりの物は残す');
    final src = x.pages[0].src;
    cloud.pdf[src] = (DateTime.now().subtract(const Duration(days: 2)), cloud.pdf[src]!.$2);
    await a.sync();
    expect(cloud.pdf.containsKey(src), isFalse);
    expect(cloud.pdf.length, 1);
  });

  group('アカウント', () {
    late FakeCloud c;
    late MemoryStorage store;
    late ProviderContainer box;
    Account acc() => box.read(accountProvider.notifier);
    AccountState st() => box.read(accountProvider);
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 30));
    setUp(() async {
      c = FakeCloud(cloud);
      store = MemoryStorage();
      box = ProviderContainer(overrides: [storageProvider.overrideWithValue(store), cloudProvider.overrideWithValue(c)]);
      final lib = box.read(libraryProvider.notifier);
      lib.addDoc('A', await lib.memo(MemoKind.blank, 300, 400));
      await acc().prepare();
    });
    tearDown(() => box.dispose());

    test('ログインするまで何も送らず、ログインすると同期する', () async {
      await acc().sync();
      expect(cloud.doc, isEmpty);
      await acc().ask();
      await settle();
      expect((st().email, st().phase, st().usage?.quota), ('a@example.com', SyncPhase.idle, 2));
      expect(cloud.doc.length, 1);
    });

    test('期限が切れたら知らせ、ログインし直すと続きから', () async {
      await acc().ask();
      await settle();
      cloud.expired = true;
      await acc().sync();
      expect(st().phase, SyncPhase.needsLogin);
      cloud.expired = false;
      await acc().ask();
      await settle();
      expect(st().phase, SyncPhase.idle);
    });

    test('容量がいっぱいなら止まり、端末の書類は残る', () async {
      cloud.limit = 1;
      await acc().ask();
      await settle();
      expect(st().phase, SyncPhase.full);
      expect(box.read(libraryProvider).docs.length, 1);
    });

    test('別の人でログインしても、消した印で相手の書類を消さない', () async {
      await acc().ask();
      await settle();
      final id = box.read(libraryProvider).docs.keys.single;
      await box.read(libraryProvider.notifier).remove(id);
      c.email = 'b@example.com';
      await acc().ask();
      await settle();
      expect(cloud.doc[id]!.$1.deleted, isFalse);
    });
  });

  // 本物のサーバーを相手にした通し。server/ で E2E_ADDR=127.0.0.1:8099 go test -run TestServe を動かしておく
  final base = Platform.environment['E2E_BASE'];
  test('本物のサーバーで、2 台がそろう', skip: base == null ? 'E2E_BASE がないので飛ばします' : false, () async {
    HttpOverrides.global = null;
    final name = 'ok-${newId()}';
    Future<ServerApi> login() async => ServerApi(base!, (await ServerApi.login(base, name)).$1);
    final x = Device(await login()), y = Device(await login());
    final d = await x.make('気象学');
    await x.sync();
    expect((await y.sync()).down, 1);
    expect(y.store.pdfs[d.pages[0].src], x.store.pdfs[d.pages[0].src]);
    x.ink(d.id, 1);
    y.ink(d.id, 2);
    await x.sync();
    expect((await y.sync()).conflicts, 1);
    await x.sync();
    expect([x.titles, y.titles], [['気象学', '気象学（この端末の版）'], ['気象学', '気象学（この端末の版）']]);
    await x.lib.remove(d.id);
    await x.sync();
    await y.sync();
    expect(y.titles, ['気象学（この端末の版）']);
    final u = await x.remote.usage();
    expect((u.plan, u.used > 0, u.quota), ('free', true, 1 << 30));
    expect((await ServerApi.plans(base!)).list.map((p) => (p.yen, p.bytes >> 30)), [(0, 1), (480, 15), (1480, 100)]);
    await (x.remote as ServerApi).deleteAccount();
    await expectLater(y.remote.docs(), throwsA(isA<AuthExpired>()));
  });
}
