import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'library.dart';
import 'models.dart';

/// 本棚まるごとの控え（ZIP）。中は docs.json と、使っている PDF。
/// アプリがなくなっても PDF は ZIP から取り出せる。
Future<Uint8List> makeBackup(Storage s, Iterable<Doc> docs) async {
  final a = Archive();
  final json = utf8.encode(jsonEncode({'format': 'parapara-pdf', 'version': 1, 'docs': [for (final d in docs) d.toJson()]}));
  a.addFile(ArchiveFile.bytes('docs.json', json));
  for (final src in {for (final d in docs) for (final p in d.pages) p.src}) {
    final b = await s.getPdf(src);
    // PDF はすでに圧縮されているので、そのまま入れる
    if (b != null) a.addFile(ArchiveFile.bytes('pdf/$src.pdf', b)..compression = CompressionType.none);
  }
  return ZipEncoder().encodeBytes(a);
}

/// 控えを本棚に足す。同じ書類がすでにあれば、控えの方を別の書類として足す。戻り値は足した数。
Future<int> restoreBackup(Library lib, Storage s, Uint8List zip) async {
  final a = ZipDecoder().decodeBytes(zip);
  final meta = a.findFile('docs.json');
  if (meta == null) throw const FormatException('docs.json がありません');
  final j = jsonDecode(utf8.decode(meta.readBytes()!)) as Map;
  if (j['format'] != 'parapara-pdf') throw const FormatException('このアプリの控えではありません');
  final docs = [for (final d in j['docs'] as List) Doc.fromJson((d as Map).cast())];
  final need = {for (final d in docs) for (final p in d.pages) p.src};
  final have = (await s.pdfIds()).toSet();
  final got = <String>{};
  for (final src in need) {
    if (have.contains(src)) {
      got.add(src);
      continue;
    }
    final b = a.findFile('pdf/$src.pdf')?.readBytes();
    if (b == null) continue;
    await s.putPdf(src, b);
    got.add(src);
  }
  var n = 0;
  for (final d in docs) {
    if (!d.pages.every((p) => got.contains(p.src))) continue;
    lib.put(lib[d.id] == null && !lib.deleted.contains(d.id) ? d : d.copyWith(id: newId(), title: '${d.title}（控え）'), now: true);
    n++;
  }
  return n;
}
