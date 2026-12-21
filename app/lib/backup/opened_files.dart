import 'dart:io';

import 'package:flutter/services.dart';

/// A `.sousbro` file another app opened or sent to SousBro (Kotlin: OpenedFiles.kt). The file
/// arrives as a one-use token in the `/open-file` link; [copy] fetches it into app storage.
class OpenedFiles {
  const OpenedFiles([this._ch = const MethodChannel('sousbro/opened')]);
  final MethodChannel _ch;

  /// Copies the file for [token] to [dest] (size-capped on the Kotlin side) and returns its
  /// display name, if the sending app gave one. Throws [OpenedFileException] in words for people.
  Future<String?> copy(String token, File dest) async {
    try {
      final r = await _ch.invokeMapMethod<String, Object?>('copy', {'token': token, 'dest': dest.path});
      return r?['name'] as String?;
    } on PlatformException catch (e) {
      throw OpenedFileException(e.message ?? "SousBro couldn't read this file.");
    } on MissingPluginException {
      throw const OpenedFileException("SousBro couldn't read this file.");
    }
  }
}

class OpenedFileException implements Exception {
  const OpenedFileException(this.message);
  final String message;
}
