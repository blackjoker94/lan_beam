import 'package:flutter/services.dart';

/// Platform abstraction for reading and writing plain-text OS clipboard data.
abstract interface class SystemClipboardService {
  Future<String?> readText();
  Future<void> writeText(String text);
}

/// Default Flutter implementation backed by [Clipboard].
final class FlutterSystemClipboardService implements SystemClipboardService {
  const FlutterSystemClipboardService();

  @override
  Future<String?> readText() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }

  @override
  Future<void> writeText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }
}
