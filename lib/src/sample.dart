
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

const _pages = [
  ('めくる', ['左右に払うと、一枚ずつめくれます。', '画面の左右の端を押してもめくれます。', 'PCでは矢印キー・ホイール・タッチパッドでもめくれます。']),
  ('小口をなぞる', ['画面の下の帯は、本を横から見た「小口」です。', '端から端までが全部のページで、なぞるとぱらぱら送れます。', '付箋を貼ったページは、色の付いた札が上にはみ出します。']),
  ('書く', ['「書く」を押すと、ペン・マーカー・消しゴムが出ます。', '線の太さと色は、その場で変えられます。', 'まちがえたら「元に戻す」で何度でも戻せます。']),
  ('付箋を貼る', ['「付箋」を押してから、貼りたい場所を押します。', '付箋の色は五色です。教科ごと、締め切りごとに分けられます。', '一覧で「付箋だけ」にすると、貼ったページだけが並びます。']),
  ('メモを挟む', ['ページの間に、白紙・罫線・方眼を挟めます。', '写真や別のPDFも挟めます。', '挟んだページにも、同じように書き込めます。']),
  ('並べて探す', ['「一覧」で全部のページが並びます。', 'ページを選んで、移動・削除・別の書類への切り出しができます。', '「検索」は書類の中の文字を探し、見つけた所に色を付けます。']),
  ('映して指す', ['「映す」で画面いっぱいに一枚ずつ出します。', '指やマウスを動かすと、赤い点が付いてきます。', 'ゼミの発表や打ち合わせの資料に使えます。']),
  ('持ち出す', ['「書き出す」で、書き込みと付箋の入ったPDFになります。', '文字は画像にならないので、書き出した後も検索できます。', '設定の「控えを作る」で、本棚をまるごと一つのファイルにできます。']),
];

/// 操作の案内を兼ねた見本。画面の説明を読みながら、その場で試せる。
Future<Uint8List> samplePdf() async {
  final reg = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansJP-400.ttf'));
  final semi = pw.Font.ttf(await rootBundle.load('assets/fonts/NotoSansJP-600.ttf'));
  const navy = PdfColor.fromInt(0xff10218b), ink = PdfColor.fromInt(0xff242424);
  final doc = pw.Document(title: 'ぱらぱらPDF の使い方');
  final fmt = PdfPageFormat.a5;
  doc.addPage(pw.Page(
    pageFormat: fmt,
    margin: pw.EdgeInsets.zero,
    build: (_) => pw.Container(
      color: navy,
      width: double.infinity,
      height: double.infinity,
      padding: const pw.EdgeInsets.all(36),
      child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text('ぱらぱらPDF', style: pw.TextStyle(font: semi, fontSize: 40, color: PdfColors.white)),
        pw.SizedBox(height: 8),
        pw.Text('使い方　全 ${_pages.length} 項目', style: pw.TextStyle(font: reg, fontSize: 16, color: PdfColors.white)),
      ]),
    ),
  ));
  for (var i = 0; i < _pages.length; i++) {
    final (t, lines) = _pages[i];
    doc.addPage(pw.Page(
      pageFormat: fmt,
      margin: const pw.EdgeInsets.all(36),
      build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text('${i + 1}', style: pw.TextStyle(font: semi, fontSize: 40, color: navy)),
        pw.Text(t, style: pw.TextStyle(font: semi, fontSize: 28, color: ink)),
        pw.Container(height: 2, color: navy, margin: const pw.EdgeInsets.only(top: 8, bottom: 16)),
        for (final l in lines)
          pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 12),
              child: pw.Text(l, style: pw.TextStyle(font: reg, fontSize: 14, color: ink, lineSpacing: 6))),
      ]),
    ));
  }
  return doc.save();
}
