
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:km1/km1.dart';
import 'package:material_ui/material_ui.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../account.dart';
import '../export.dart';
import '../library.dart';
import '../models.dart';
import '../out_file.dart';

/// 指で使う端末か（ブラウザで開いているときも含む）
bool get isTouchOs => defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;

/// スマホ・タブレットのアプリか
bool get isPhone => !kIsWeb && isTouchOs;

void toast(BuildContext context, String message, {SnackBarAction? action}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), action: action));
}

/// 時間のかかる処理の間、何をしているかを出す
Future<T?> busy<T>(BuildContext context, String label, Future<T> Function() run, {required String failed}) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(canPop: false, child: AlertDialog(content: Km1Progress(label: label))),
  );
  nav.push(route);
  // 進み具合の表示が先に描かれるようにする
  await Future<void>.delayed(const Duration(milliseconds: 50));
  try {
    return await run();
  } catch (e, st) {
    debugPrint('$label: $e\n$st');
    if (context.mounted) toast(context, failed);
    return null;
  } finally {
    nav.removeRoute(route);
  }
}

Future<bool> confirm(BuildContext context, {required String title, required String body, required String action}) async {
  final c = context.km1;
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            OutlinedButton(autofocus: true, onPressed: () => Navigator.pop(context, false), child: const Text('キャンセル')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;
}

/// 1 行の入力。[check] がエラー文を返す間は閉じない。
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  required String action,
  String initial = '',
  String? hint,
  bool secret = false,
  TextInputType? keyboard,
  String? Function(String)? check,
}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _AskText(title, label, action, initial, hint, secret, keyboard, check),
    );

class _AskText extends StatefulWidget {
  const _AskText(this.title, this.label, this.action, this.initial, this.hint, this.secret, this.keyboard, this.check);
  final String title, label, action, initial;
  final String? hint;
  final bool secret;
  final TextInputType? keyboard;
  final String? Function(String)? check;
  @override
  State<_AskText> createState() => _AskTextState();
}

class _AskTextState extends State<_AskText> {
  late final _t = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);
  String? _error;

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  void _submit() {
    final v = widget.secret ? _t.text : _t.text.trim();
    final e = widget.check?.call(v);
    if (e != null) {
      setState(() => _error = e);
    } else {
      Navigator.pop(context, v);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: Km1Field(
          label: widget.label,
          hint: widget.hint,
          error: _error,
          child: TextField(
            controller: _t,
            autofocus: true,
            obscureText: widget.secret,
            keyboardType: widget.keyboard,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(error: _error == null ? null : const SizedBox.shrink()),
          ),
        ),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('キャンセル')),
          FilledButton(onPressed: _submit, child: Text(widget.action)),
        ],
      );
}

/// 下から出す選択肢の一覧。選ぶと閉じて値を返す。
class Choice<T> {
  const Choice(this.value, this.label, this.icon, {this.description});
  final T value;
  final String label;
  final Km1BIconName icon;
  final String? description;
}

Future<T?> choose<T>(BuildContext context, String title, List<Choice<T>> items) => showKm1BottomSheet<T>(
      context: context,
      title: title,
      builder: (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final i in items)
          Km1ListItem(
            title: i.label,
            description: i.description,
            leading: Km1BIcon(i.icon),
            onTap: () => Navigator.pop(ctx, i.value),
          ),
      ]),
    );

AskPassword passwordAsker(BuildContext context, String name) => (again) => askText(
      context,
      title: '「$name」はパスワードで保護されています',
      label: 'パスワード',
      hint: again ? 'パスワードが違います。もう一度入力してください。' : 'この端末には、パスワードを外して保存します。',
      action: '開く',
      secret: true,
    );

/// 選んだ PDF。中身は使うときに 1 冊ずつ読む（まとめてメモリに載せない）
typedef PdfFile = (String, Future<Uint8List> Function());

Future<List<PdfFile>> pickPdfs() async {
  final f = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
  return [for (final x in f) (titleOf(x.name), x.readAsBytes)];
}

String titleOf(String file) => file.replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '');

Future<List<Uint8List>> pickPhotos({bool camera = false}) async {
  // 大きすぎる写真は、A4 に刷って足りる大きさまで縮める
  const side = 2600.0;
  final p = ImagePicker();
  final files = camera
      ? [?await p.pickImage(source: ImageSource.camera, maxWidth: side, maxHeight: side, imageQuality: 85)]
      : await p.pickMultiImage(maxWidth: side, maxHeight: side, imageQuality: 85);
  return [for (final f in files) await f.readAsBytes()];
}

enum Out { share, print }

/// 書き込みを入れた PDF を作って、渡すか印刷する
Future<void> output(BuildContext context, WidgetRef ref, Doc d, Out way, {List<PageRef>? pages}) async {
  final list = pages ?? d.pages;
  final name = '${safeName(d.title)}.pdf';
  final r = ref.read(rendererProvider);
  final made = await busy<Object>(context, '${list.length}\u00a0ページの PDF を作っています',
      () async => OutFile.supported ? await exportPdfFile(r, list, name) : await exportPdf(r, list),
      failed: 'PDF を作れませんでした。元の書類はそのまま残っています。');
  if (made == null || !context.mounted) return;
  try {
    if (way == Out.print) {
      final bytes = made is OutFile ? await made.bytes() : made as Uint8List;
      await Printing.layoutPdf(onLayout: (_) => bytes, name: name, dynamicLayout: false);
    } else if (made is OutFile) {
      await _saveFile(context, name, made);
    } else {
      await saveOut(context, name, made as Uint8List, 'application/pdf');
    }
  } catch (e) {
    debugPrint('出力: $e');
    if (context.mounted) toast(context, way == Out.print ? '印刷の画面を開けませんでした。書き出してから印刷してください。' : '保存できませんでした。空き容量を確かめてください。');
  }
}

/// 作ったファイルを、読み込まずに渡す
Future<void> _saveFile(BuildContext context, String name, OutFile f) async {
  const mime = 'application/pdf';
  if (isPhone) return _share(context, XFile(f.path, name: name, mimeType: mime), name);
  if (!FilePicker.supportsSaveFileFromStream) {
    final b = await f.bytes();
    return context.mounted ? saveOut(context, name, b, mime) : null;
  }
  final uri = await FilePicker.saveFileFromStream(fileName: name, data: f.stream(), mimeType: mime);
  if (context.mounted && uri != null) toast(context, '「$name」を保存しました');
}

Future<void> _share(BuildContext context, XFile f, String name) async {
  final box = context.findRenderObject() as RenderBox?;
  await SharePlus.instance.share(ShareParams(
    files: [f],
    fileNameOverrides: [name],
    sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
  ));
}

/// スマホは共有の画面、PC と Web はファイルに保存
Future<void> saveOut(BuildContext context, String name, Uint8List bytes, String mime) async {
  if (isPhone) return _share(context, XFile.fromData(bytes, name: name, mimeType: mime), name);
  final uri = await FilePicker.saveFile(fileName: name, bytes: bytes, mimeType: mime);
  if (context.mounted && (uri != null || kIsWeb)) toast(context, '「$name」を保存しました');
}

/// 「12/2（水）」。今年でなければ年も出す
String dateLabel(DateTime d) {
  final day = '${d.month}/${d.day}（${'月火水木金土日'[d.weekday - 1]}）';
  return d.year == DateTime.now().year ? day : '${d.year}/$day';
}

String syncedText(AccountState a) => a.conflicts == 0
    ? '同期しました'
    : '同期しました。両方の端末で変わっていた ${a.conflicts}\u00a0冊は「（この端末の版）」として分けて残しました。';

String timeLabel(DateTime d) => '${dateLabel(d)}${d.hour}:${'${d.minute}'.padLeft(2, '0')}';
