import 'package:flutter/widgets.dart';
import 'package:google_sign_in_web/web_only.dart' as web;

/// Web では、Google が用意したボタンを使う決まりになっている
Widget googleButton(VoidCallback onPressed) => web.renderButton(
    configuration: web.GSIButtonConfiguration(text: web.GSIButtonText.signinWith, shape: web.GSIButtonShape.rectangular, locale: 'ja'));
