import 'dart:convert';

import 'package:crypto/crypto.dart';

/// SHA-256 echo-loop suppression cache for bidirectional clipboard auto-sync.
///
/// Tracks hashes recently received from remote peers or already sent outbound
/// so writing an incoming value to the local OS clipboard never triggers an
/// infinite ping-pong broadcast back across the LAN.
final class ClipboardLoopGuard {
  final Duration suppressionWindow;
  final DateTime Function() _now;

  final Map<String, DateTime> _recentRemoteHashes = {};
  final Map<String, DateTime> _recentOutboundHashes = {};
  String? _lastObservedLocalHash;

  ClipboardLoopGuard({
    this.suppressionWindow = const Duration(seconds: 15),
    this._now = DateTime.now,
  });

  /// Computes lowercase hexadecimal SHA-256 digest for UTF-8 [text].
  static String computeSha256(String text) {
    final digest = sha256.convert(utf8.encode(text));
    return digest.toString();
  }

  /// Records a payload hash received from a remote peer right before writing
  /// it to the local OS clipboard.
  void recordRemoteReceived(String hash) {
    final normalized = hash.toLowerCase();
    _recentRemoteHashes[normalized] = _now().add(suppressionWindow);
    _lastObservedLocalHash = normalized;
  }

  /// Records a payload hash just beamed outbound to avoid immediately
  /// re-sending it on the next poll tick.
  void recordOutboundSent(String hash) {
    final normalized = hash.toLowerCase();
    _recentOutboundHashes[normalized] = _now().add(suppressionWindow);
    _lastObservedLocalHash = normalized;
  }

  /// Records the hash currently sitting in the local OS clipboard (e.g., when
  /// enabling Auto-Sync so stale content is not blasted immediately).
  void markLocalObserved(String hash) {
    _lastObservedLocalHash = hash.toLowerCase();
  }

  /// Returns `true` when [hash] matches the last observed local clipboard or a
  /// recently received/sent hash still within [suppressionWindow].
  bool shouldSuppressAutoSync(String hash) {
    final normalized = hash.toLowerCase();
    _pruneExpired();

    if (_lastObservedLocalHash == normalized) {
      return true;
    }
    if (_recentRemoteHashes.containsKey(normalized)) {
      return true;
    }
    if (_recentOutboundHashes.containsKey(normalized)) {
      return true;
    }
    return false;
  }

  void _pruneExpired() {
    final now = _now();
    _recentRemoteHashes.removeWhere((_, expiresAt) => !now.isBefore(expiresAt));
    _recentOutboundHashes.removeWhere(
      (_, expiresAt) => !now.isBefore(expiresAt),
    );
  }
}
