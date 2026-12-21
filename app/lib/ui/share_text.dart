import 'package:flutter/services.dart';

/// Opens Android's share sheet with plain text (`ShareText.kt`, no plugin).
Future<void> shareText(String text, {String? subject}) =>
    const MethodChannel('sousbro/share').invokeMethod<void>('text', {'text': text, 'subject': ?subject});
