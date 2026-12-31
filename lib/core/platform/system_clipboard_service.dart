import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../protocol/protocol_constants.dart';

/// Lossless PNG image payload read from the OS clipboard.
final class ClipboardImagePayload {
  final Uint8List pngBytes;
  final int width;
  final int height;

  const ClipboardImagePayload({
    required this.pngBytes,
    required this.width,
    required this.height,
  });
}

/// Platform abstraction for reading and writing plain-text and PNG image OS clipboard data.
abstract interface class SystemClipboardService {
  /// Validates a PNG signature + `IHDR` chunk and returns `(width, height)`, or `null`.
  static (int width, int height)? inspectPngDimensions(Uint8List bytes) {
    const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    if (bytes.length < 24) return null;
    for (var i = 0; i < sig.length; i++) {
      if (bytes[i] != sig[i]) return null;
    }
    if (bytes[12] != 0x49 ||
        bytes[13] != 0x48 ||
        bytes[14] != 0x44 ||
        bytes[15] != 0x52) {
      return null;
    }
    final bd = ByteData.sublistView(bytes);
    final width = bd.getUint32(16, Endian.big);
    final height = bd.getUint32(20, Endian.big);
    if (width <= 0 || height <= 0) return null;
    return (width, height);
  }

  Future<String?> readText();
  Future<void> writeText(String text);
  Future<ClipboardImagePayload?> readImagePng() async => null;
  Future<void> writeImagePng(Uint8List pngBytes) async {}
  Future<ClipboardImagePayload?> pickImageAsPng() async => null;
}

/// Default Flutter implementation backed by [Clipboard] and Android `FileProvider` channel.
final class FlutterSystemClipboardService implements SystemClipboardService {
  static const MethodChannel _imageChannel = MethodChannel(
    'dev.lanbeam.lan_beam/clipboard',
  );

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

  @override
  Future<ClipboardImagePayload?> readImagePng() async {
    try {
      final res = await _imageChannel.invokeMapMethod<String, dynamic>(
        'readClipboardImage',
      );
      if (res == null) return null;
      final png = res['png'];
      if (png is! Uint8List || png.isEmpty) return null;
      return ClipboardImagePayload(
        pngBytes: png,
        width: (res['width'] as num?)?.toInt() ?? 0,
        height: (res['height'] as num?)?.toInt() ?? 0,
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> writeImagePng(Uint8List pngBytes) async {
    try {
      final ok = await _imageChannel.invokeMethod<bool>('writeClipboardImage', {
        'png': pngBytes,
      });
      if (ok == false) {
        throw PlatformException(
          code: 'CLIPBOARD_WRITE_FAILED',
          message: 'Unable to copy image to clipboard.',
        );
      }
    } on MissingPluginException {
      // Ignore on desktop/test platforms without the Android channel.
    }
  }

  @override
  Future<ClipboardImagePayload?> pickImageAsPng() async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    if (files.isEmpty) return null;
    final path = files.first.path;
    if (path == null || path.trim().isEmpty) return null;
    final bytes = await File(path).readAsBytes();
    if (bytes.isEmpty) return null;

    final dims = SystemClipboardService.inspectPngDimensions(bytes);
    if (dims != null &&
        bytes.length <= ProtocolConstants.maxClipboardImageBytes) {
      return ClipboardImagePayload(
        pngBytes: bytes,
        width: dims.$1,
        height: dims.$2,
      );
    }

    try {
      final res = await _imageChannel.invokeMapMethod<String, dynamic>(
        'normalizeImageToPng',
        {'bytes': bytes},
      );
      if (res == null) return null;
      final png = res['png'];
      if (png is! Uint8List || png.isEmpty) return null;
      return ClipboardImagePayload(
        pngBytes: png,
        width: (res['width'] as num?)?.toInt() ?? 0,
        height: (res['height'] as num?)?.toInt() ?? 0,
      );
    } on MissingPluginException {
      return null;
    }
  }
}
