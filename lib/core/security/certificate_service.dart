import 'dart:convert';
import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'hmac_verifier.dart';
import 'secure_key_value_store.dart';

/// Persisted device cryptographic identity material.
/// Redacts private key material in [toString].
final class DeviceIdentityMaterial {
  final String deviceId;
  final String certificatePem;
  final String privateKeyPem;
  final String certFingerprint;

  const DeviceIdentityMaterial({
    required this.deviceId,
    required this.certificatePem,
    required this.privateKeyPem,
    required this.certFingerprint,
  });

  @override
  String toString() =>
      'DeviceIdentityMaterial(deviceId: $deviceId, fp: ${certFingerprint.substring(0, 8)}..., key: [REDACTED])';
}

/// Manages self-signed X.509 ECDSA P-256 identity certificates, SHA-256
/// fingerprinting, and strictly pinned TLS `HttpClient` instances.
final class CertificateService {
  static const String _keyDeviceId = 'lanbeam.identity.device_id';
  static const String _keyCertPem = 'lanbeam.identity.cert_pem';
  static const String _keyPrivateKeyPem = 'lanbeam.identity.private_key_pem';

  final SecureKeyValueStore _store;
  final Uuid _uuid;
  DeviceIdentityMaterial? _cachedIdentity;

  CertificateService(this._store, {this._uuid = const Uuid()});

  /// Loads the persisted identity or generates and stores a new ECDSA P-256
  /// self-signed certificate.
  Future<DeviceIdentityMaterial> getOrCreateIdentity() async {
    final cached = _cachedIdentity;
    if (cached != null) return cached;

    final existingId = await _store.read(_keyDeviceId);
    final existingCert = await _store.read(_keyCertPem);
    final existingKey = await _store.read(_keyPrivateKeyPem);

    if (existingId != null &&
        existingId.isNotEmpty &&
        existingCert != null &&
        existingCert.isNotEmpty &&
        existingKey != null &&
        existingKey.isNotEmpty) {
      final fp = fingerprintFromPem(existingCert);
      final material = DeviceIdentityMaterial(
        deviceId: existingId,
        certificatePem: existingCert,
        privateKeyPem: existingKey,
        certFingerprint: fp,
      );
      _cachedIdentity = material;
      return material;
    }

    final material = _generateIdentity();
    await _store.write(_keyDeviceId, material.deviceId);
    await _store.write(_keyCertPem, material.certificatePem);
    await _store.write(_keyPrivateKeyPem, material.privateKeyPem);
    _cachedIdentity = material;
    return material;
  }

  DeviceIdentityMaterial _generateIdentity() {
    final deviceId = _uuid.v4();
    final keyPair = CryptoUtils.generateEcKeyPair(curve: 'prime256v1');
    final privateKey = keyPair.privateKey as ECPrivateKey;
    final publicKey = keyPair.publicKey as ECPublicKey;

    final dn = {
      'CN': 'lanbeam-$deviceId',
      'O': 'LanBeam',
    };

    final csrPem = X509Utils.generateEccCsrPem(dn, privateKey, publicKey);
    final certPem = X509Utils.generateSelfSignedCertificate(
      privateKey,
      csrPem,
      3650,
      sans: const ['DNS:localhost', 'IP:127.0.0.1'],
    );
    final keyPem = CryptoUtils.encodeEcPrivateKeyToPem(privateKey);
    final certFp = fingerprintFromPem(certPem);

    return DeviceIdentityMaterial(
      deviceId: deviceId,
      certificatePem: certPem,
      privateKeyPem: keyPem,
      certFingerprint: certFp,
    );
  }

  /// Creates an isolated TLS server [SecurityContext] for `HttpServer.bindSecure`.
  SecurityContext createServerSecurityContext(DeviceIdentityMaterial identity) {
    final context = SecurityContext(withTrustedRoots: false);
    context.useCertificateChainBytes(utf8.encode(identity.certificatePem));
    context.usePrivateKeyBytes(utf8.encode(identity.privateKeyPem));
    return context;
  }

  /// Creates an [HttpClient] that strictly pins the peer's DER certificate
  /// SHA-256 fingerprint using constant-time comparison.
  HttpClient createPinnedHttpClient(
    String expectedCertFp, {
    Duration connectionTimeout = const Duration(seconds: 6),
  }) {
    final normalizedExpected = expectedCertFp.trim().toLowerCase();
    final client = HttpClient(
      context: SecurityContext(withTrustedRoots: false),
    );
    client.connectionTimeout = connectionTimeout;
    client.badCertificateCallback = (cert, host, port) {
      final actualFp = fingerprintFromDer(cert.der);
      return HmacVerifier.constantTimeEquals(actualFp, normalizedExpected);
    };
    return client;
  }

  /// Creates an [HttpClient] strictly for the initial Manual IP+PIN
  /// `GET /api/v1/info` probe. Captures the observed server certificate SHA-256
  /// fingerprint so the caller verifies it matches the JSON payload before
  /// sending any pairing proof over a strictly pinned client.
  HttpClient createCertCapturingHttpClient(
    void Function(String observedFp) onCertObserved, {
    Duration connectionTimeout = const Duration(seconds: 6),
  }) {
    final client = HttpClient(
      context: SecurityContext(withTrustedRoots: false),
    );
    client.connectionTimeout = connectionTimeout;
    client.badCertificateCallback = (cert, host, port) {
      final actualFp = fingerprintFromDer(cert.der);
      onCertObserved(actualFp);
      return true;
    };
    return client;
  }

  /// Computes the lowercase 64-character SHA-256 hex digest of a DER certificate.
  static String fingerprintFromDer(List<int> derBytes) =>
      sha256.convert(derBytes).toString().toLowerCase();

  /// Computes the lowercase 64-character SHA-256 hex digest of a PEM certificate.
  static String fingerprintFromPem(String pem) {
    final lines = const LineSplitter()
        .convert(pem)
        .map((line) => line.trim())
        .where(
          (line) =>
              line.isNotEmpty &&
              !line.startsWith('-----BEGIN') &&
              !line.startsWith('-----END'),
        )
        .join();
    final derBytes = base64Decode(lines);
    return fingerprintFromDer(derBytes);
  }
}
