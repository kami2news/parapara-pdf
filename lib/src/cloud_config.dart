import 'package:flutter/foundation.dart';

/// 同期サーバーのアドレスと、Google のログインに使う番号。どちらも秘密の値ではない。
/// ビルドのときに --dart-define で差し替えられる。空のうちは、同期の項目を画面に出さない。
const apiBase = String.fromEnvironment('API_BASE', defaultValue: 'https://parapara-pdf-production.up.railway.app');
const googleWebClientId = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID',
    defaultValue: '958873363230-b9pjjtlrsop6e6qhfl6mnkqgmca5ibuo.apps.googleusercontent.com');

bool get cloudReady =>
    apiBase.isNotEmpty &&
    googleWebClientId.isNotEmpty &&
    (kIsWeb || defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);
