import 'dart:async';

import 'package:flutter/services.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../security/url_validator.dart';

/// Incoming shared text/URL or file payload from the OS Share Sheet.
///
/// Redacts [text], [detectedUrl], and [filePaths] in [toString] to prevent
/// sensitive data leaks.
final class SharedPayload {
  final String text;
  final String? detectedUrl;
  final List<String> filePaths;
  final DateTime receivedAt;

  const SharedPayload({
    this.text = '',
    this.detectedUrl,
    this.filePaths = const [],
    required this.receivedAt,
  });

  bool get hasText => text.trim().isNotEmpty;
  bool get hasFiles => filePaths.isNotEmpty;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SharedPayload) return false;
    if (other.text != text ||
        other.detectedUrl != detectedUrl ||
        other.receivedAt != receivedAt ||
        other.filePaths.length != filePaths.length) {
      return false;
    }
    for (var i = 0; i < filePaths.length; i++) {
      if (other.filePaths[i] != filePaths[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(text, detectedUrl, Object.hashAll(filePaths), receivedAt);

  @override
  String toString() =>
      'SharedPayload(textLength: ${text.length}, hasUrl: ${detectedUrl != null}, fileCount: ${filePaths.length})';
}

/// Platform abstraction for Android Share Sheet incoming text/URL intents.
abstract interface class ShareIntentService {
  Stream<SharedPayload> get sharedPayloadStream;
  Future<SharedPayload?> getInitialSharedPayload();
  Future<void> reset();
  Future<void> dispose();
}

/// No-op implementation used on Windows desktop and deterministic tests.
final class NoopShareIntentService implements ShareIntentService {
  const NoopShareIntentService();

  @override
  Stream<SharedPayload> get sharedPayloadStream => const Stream.empty();

  @override
  Future<SharedPayload?> getInitialSharedPayload() async => null;

  @override
  Future<void> reset() async {}

  @override
  Future<void> dispose() async {}
}

/// Android Share Sheet adapter backed by `receive_sharing_intent`.
final class AndroidShareIntentService implements ShareIntentService {
  final ReceiveSharingIntent _plugin;
  final DateTime Function() _now;
  final StreamController<SharedPayload> _controller =
      StreamController<SharedPayload>.broadcast();
  StreamSubscription<List<SharedMediaFile>>? _subscription;
  Future<SharedPayload?>? _initialPayloadFuture;

  AndroidShareIntentService({
    ReceiveSharingIntent? plugin,
    this._now = DateTime.now,
  }) : _plugin = plugin ?? ReceiveSharingIntent.instance {
    try {
      _subscription = _plugin.getMediaStream().listen(
        (files) {
          final payload = _extractPayload(files);
          if (payload != null && !_controller.isClosed) {
            _controller.add(payload);
            unawaited(reset());
          }
        },
        onError: (_) {
          // Ignore malformed external intents safely.
        },
      );
    } on MissingPluginException {
      // Ignore on unsupported runners.
    } on PlatformException {
      // Ignore platform channel errors safely.
    }
  }

  @override
  Stream<SharedPayload> get sharedPayloadStream => _controller.stream;

  @override
  Future<SharedPayload?> getInitialSharedPayload() =>
      _initialPayloadFuture ??= _loadInitialPayload();

  Future<SharedPayload?> _loadInitialPayload() async {
    try {
      final files = await _plugin.getInitialMedia();
      final payload = _extractPayload(files);
      if (payload != null) {
        await reset();
      }
      return payload;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  SharedPayload? _extractPayload(List<SharedMediaFile> files) {
    var sharedText = '';
    String? detectedUrl;
    final sharedFilePaths = <String>[];

    for (final file in files) {
      if (file.type == SharedMediaType.text ||
          file.type == SharedMediaType.url) {
        final rawText = file.path.trim().isNotEmpty
            ? file.path.trim()
            : (file.message?.trim() ?? '');
        if (rawText.isNotEmpty && sharedText.isEmpty) {
          sharedText = rawText;
          detectedUrl = UrlValidator.extractFirstHttpUrl(rawText)?.toString();
        }
      } else {
        final path = file.path.trim();
        if (path.isNotEmpty) {
          sharedFilePaths.add(path);
        }
      }
    }

    if (sharedText.isEmpty && sharedFilePaths.isEmpty) {
      return null;
    }

    return SharedPayload(
      text: sharedText,
      detectedUrl: detectedUrl,
      filePaths: List<String>.unmodifiable(sharedFilePaths),
      receivedAt: _now(),
    );
  }

  @override
  Future<void> reset() async {
    try {
      await _plugin.reset();
    } on MissingPluginException {
      // No-op.
    } on PlatformException {
      // No-op.
    }
  }

  @override
  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}
