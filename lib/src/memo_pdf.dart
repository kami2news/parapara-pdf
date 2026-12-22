import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

enum MemoKind { blank, ruled, grid }

const _line = PdfColor.fromInt(0xffb8c4d0);

/// 挟み込むメモのページを 1 ページの PDF として作る。
Future<Uint8List> memoPdf(MemoKind kind, double w, double h) {
  final doc = pw.Document();
  doc.addPage(pw.Page(
    pageFormat: PdfPageFormat(w, h),
    build: (_) => pw.CustomPaint(
      size: PdfPoint(w, h),
      painter: (g, s) {
        const mm = PdfPageFormat.mm;
        g
          ..setStrokeColor(_line)
          ..setLineWidth(0.5);
        if (kind == MemoKind.ruled) {
          for (var y = h - 24 * mm; y > 12 * mm; y -= 8 * mm) {
            g.drawLine(12 * mm, y, w - 12 * mm, y);
          }
        } else if (kind == MemoKind.grid) {
          for (var x = (w % (5 * mm)) / 2; x <= w; x += 5 * mm) {
            g.drawLine(x, 0, x, h);
          }
          for (var y = (h % (5 * mm)) / 2; y <= h; y += 5 * mm) {
            g.drawLine(0, y, w, y);
          }
        }
        g.strokePath();
      },
    ),
  ));
  return doc.save();
}

/// 写真を 1 枚 1 ページにする。向きは A4 の縦横のうち写真に近い方。
Future<Uint8List> photosPdf(List<Uint8List> photos) {
  final doc = pw.Document();
  for (final b in photos) {
    final img = pw.MemoryImage(b);
    final land = (img.width ?? 1) > (img.height ?? 1);
    doc.addPage(pw.Page(
      pageFormat: land ? PdfPageFormat.a4.landscape : PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(4 * PdfPageFormat.mm),
      build: (_) => pw.Center(child: pw.Image(img, fit: pw.BoxFit.contain)),
    ));
  }
  return doc.save();
}
