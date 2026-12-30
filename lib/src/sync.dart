import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'library.dart';
import 'models.dart';
import 'server.dart';

class SyncResult {
  int up = 0, down = 0, removed = 0, conflicts = 0, waiting = 0;
}

/// 本棚と同期先を同じにする。
///
/// 決まり:
/// - 書類ごとに「前回そろえたときの版」（base）を覚え、どちらが変わったかを見分ける。
/// - 両方で中身が変わっていたら、どちらも残す（この端末の分を別の書類にする）。
/// - 消すのは「消した」という印があるときだけ。同期先にないだけでは消さない。
/// - 消した書類が、もう片方で直されていたら、直した方を残す。
class SyncEngine {
  SyncEngine(this.lib, this.store, this.remote);
  final Library lib;
  final Storage store;
  final Remote remote;

  static bool samePages(Doc a, Doc b) => 
      a.pages.length == b.pages.length && a.pages.indexed.every((e) => e.$2.encode() == b.pages[e.$1].encode());

  Future<SyncResult> run() => lib.holdSweep(_run);

  Future<SyncResult> _run() async {
    final res = SyncResult();
    // 書類の一覧を先に取る。後から上がった PDF を見落としても、次の回で足りる
    final docs = await remote.docs(), pdfs = await remote.pdfs();

    Future<void> upload(Doc d) async {
      // 書類の記録より先に PDF を上げる。途中で切れても「中身のない書類」を作らない
      for (final src in {for (final p in d.pages) p.src}) {
        if (pdfs.containsKey(src)) continue;
        final b = await store.getPdf(src);
        if (b == null) throw StateError('保存した PDF が見つかりません: $src');
        await remote.putPdf(src, b);
        pdfs[src] = DateTime.now();
      }
      // 一覧を取った後に、ほかの端末が変えていたら書かれない。次の回に回す
      if (!await remote.putDoc(d.id, d.toJson(), base: docs[d.id]?.mod ?? 0, mod: d.mod)) {
        res.waiting++;
        return;
      }
      await lib.setBase(d.id, d.mod);
      res.up++;
    }

    Future<Doc?> download(String id) async {
      final j = await remote.getDoc(id);
      if (j == null) return null;
      final d = Doc.fromJson(j);
      final have = (await store.pdfIds()).toSet();
      for (final src in {for (final p in d.pages) p.src}) {
        if (have.contains(src)) continue;
        final b = await remote.getPdf(src);
        if (b == null) return null; // PDF がまだ届いていない
        await store.putPdf(src, b);
      }
      return d;
    }

    for (final id in {...lib.docs.keys, ...docs.keys, ...lib.deleted}) {
      final r = docs[id], base = lib.base(id), here = lib[id];
      final gone = r?.deleted ?? false;
      final remoteNew = r != null && r.mod != base;

      if (here == null) {
        if (r == null || gone) {
          await lib.forgetBase(id);
        } else if (lib.deleted.contains(id) && !remoteNew) {
          // この端末で消した。印を残して、ほかの端末にも伝える
          if (!await remote.putDoc(id, null, base: r.mod, mod: math.max(DateTime.now().millisecondsSinceEpoch, r.mod + 1))) {
            res.waiting++;
            continue;
          }
          await lib.forgetBase(id);
          res.removed++;
        } else {
          final d = await download(id);
          // 取っている間に、この端末で同じ書類ができていたら触らない
          if (d == null || lib[id] != null) {
            res.waiting++;
            continue;
          }
          // 取っている間に変わっていても、次の回で気づけるよう、中身の版を覚える
          await lib.applyRemote(d, d.mod);
          res.down++;
        }
        continue;
      }

      final localNew = here.mod != base;
      // 同期先にないときは、前に上げた物でも上げ直す（消えたのは印のある物だけ、と考える）
      if (r != null && !remoteNew && !localNew) continue;
      if (r == null || (!remoteNew && localNew) || (gone && localNew)) {
        await upload(here);
        continue;
      }
      // ここから下は、同期先の方が新しいか、両方が変わっている。
      // 開いている書類は、読んでいる人の手元で変えない
      if (lib.openId == id) {
        res.waiting++;
        continue;
      }
      if (gone) {
        await lib.removeByRemote(id);
        res.removed++;
        continue;
      }
      final d = await download(id);
      final now = lib[id];
      if (d == null || now == null || now.mod != here.mod || lib.openId == id) {
        res.waiting++;
        continue;
      }
      if (localNew && samePages(here, d)) {
        // 中身は同じで、名前や開いたページだけが違う。後で変えた方にする
        if (here.mod > d.mod) {
          await upload(here);
        } else {
          await lib.applyRemote(d, d.mod);
        }
        continue;
      }
      if (localNew) {
        final copy = lib.addDoc('${here.title}（この端末の版）', here.pages, folder: here.folder);
        res.conflicts++;
        await lib.applyRemote(d, d.mod);
        await upload(copy);
      } else {
        await lib.applyRemote(d, d.mod);
      }
      res.down++;
    }

    await _tidy(res, pdfs);
    return res;
  }

  /// どの書類からも使われなくなった PDF を、同期先から消す
  Future<void> _tidy(SyncResult res, Map<String, DateTime> pdfs) async {
    // 後回しにした書類があるときは、使っている PDF を全部は知らないので消さない
    if (res.waiting > 0) return;
    final used = {for (final d in lib.docs.values) for (final p in d.pages) p.src};
    // ほかの端末がいま上げている途中かもしれないので、1 日たった物だけ
    final old = DateTime.now().subtract(const Duration(days: 1));
    for (final e in pdfs.entries) {
      if (used.contains(e.key) || e.value.isAfter(old)) continue;
      try {
        await remote.deletePdf(e.key);
      } catch (err) {
        debugPrint('同期先の片付け: $err');
        return;
      }
    }
  }
}
