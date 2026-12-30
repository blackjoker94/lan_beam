import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// CSPRNG generation, HMAC-SHA256 pairing proof, and constant-time comparison.
abstract final class HmacVerifier {
  static final Random _secureRandom = Random.secure();

  /// Generates a CSPRNG 6-digit zero-padded pairing PIN (e.g. `048291`).
  static String generatePin() {
    final value = _secureRandom.nextInt(1000000);
    return value.toString().padLeft(6, '0');
  }

  /// Generates a CSPRNG URL-safe base64 nonce without padding.
  static String generateNonce({int byteLength = 24}) {
    final bytes = List<int>.generate(
      byteLength,
      (_) => _secureRandom.nextInt(256),
      growable: false,
    );
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  /// Generates a CSPRNG 256-bit (32-byte) URL-safe bearer auth token.
  static String generateAuthToken({int byteLength = 32}) =>
      generateNonce(byteLength: byteLength);

  /// Computes HMAC-SHA256 proof binding PIN, nonce, both cert fingerprints,
  /// and client device ID to defeat active MITM and replay attacks.
  static String computePairingProof({
    required String pin,
    required String nonce,
    required String clientCertFp,
    required String serverCertFp,
    required String clientDeviceId,
  }) {
    final key = utf8.encode('$pin:$nonce');
    final message = utf8.encode(
      '${clientCertFp.toLowerCase()}|${serverCertFp.toLowerCase()}|$clientDeviceId',
    );
    final hmac = Hmac(sha256, key);
    return hmac.convert(message).toString();
  }

  /// Verifies a pairing HMAC proof in constant time.
  static bool verifyPairingProof({
    required String providedProof,
    required String pin,
    required String nonce,
    required String clientCertFp,
    required String serverCertFp,
    required String clientDeviceId,
  }) {
    if (providedProof.trim().isEmpty) return false;
    final expected = computePairingProof(
      pin: pin,
      nonce: nonce,
      clientCertFp: clientCertFp,
      serverCertFp: serverCertFp,
      clientDeviceId: clientDeviceId,
    );
    return constantTimeEquals(providedProof.toLowerCase(), expected);
  }

  /// Constant-time UTF-8 string comparison preventing timing side-channels.
  static bool constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    final maxLen = aBytes.length > bBytes.length ? aBytes.length : bBytes.length;

    var diff = aBytes.length ^ bBytes.length;
    for (var i = 0; i < maxLen; i++) {
      final ab = i < aBytes.length ? aBytes[i] : 0;
      final bb = i < bBytes.length ? bBytes[i] : 0;
      diff |= ab ^ bb;
    }
    return diff == 0;
  }
}
