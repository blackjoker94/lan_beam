import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/security/certificate_service.dart';
import '../../../../core/security/hmac_verifier.dart';
import '../model/pair_complete_response_dto.dart';
import '../model/server_info_dto.dart';

/// Thrown when a peer's TLS DER certificate SHA-256 fingerprint does not match
/// the expected or self-reported fingerprint.
final class TlsPinMismatchException implements Exception {
  final String message;
  const TlsPinMismatchException([
    this.message =
        'TLS certificate fingerprint mismatch. Pairing was blocked for security.',
  ]);
}

/// Thrown for non-2xx HTTP responses during pairing or unpairing.
final class PairingHttpException implements Exception {
  final int statusCode;
  final String message;
  final int? remainingAttempts;

  const PairingHttpException({
    required this.statusCode,
    required this.message,
    this.remainingAttempts,
  });
}

/// Successful multi-IP `/api/v1/info` probe result including winning host.
final class ResolvedServerInfo {
  final String host;
  final ServerInfoDto info;
  final String observedCertFp;

  const ResolvedServerInfo({
    required this.host,
    required this.info,
    required this.observedCertFp,
  });
}

/// Low-level pinned-TLS HTTPS client used during pairing and unpair calls.
final class PairingHttpClientDataSource {
  final CertificateService _certificateService;

  const PairingHttpClientDataSource(this._certificateService);

  /// Fetches `GET /api/v1/info`.
  ///
  /// When [expectedCertFp] is supplied (QR flow), the TLS connection is
  /// strictly pinned before any bytes are read. When omitted (manual IP+PIN
  /// flow), the observed certificate SHA-256 is captured and strictly compared
  /// against the JSON body's `certFp`.
  Future<ResolvedServerInfo> fetchServerInfo({
    required String host,
    required int port,
    String? expectedCertFp,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    String? observedFp;
    final client = expectedCertFp != null
        ? _certificateService.createPinnedHttpClient(
            expectedCertFp,
            connectionTimeout: timeout,
          )
        : _certificateService.createCertCapturingHttpClient(
            (fp) => observedFp = fp,
            connectionTimeout: timeout,
          );

    try {
      final uri = Uri(
        scheme: 'https',
        host: host,
        port: port,
        path: ProtocolConstants.routeInfo,
      );
      final request = await client.getUrl(uri).timeout(timeout);
      final response = await request.close().timeout(timeout);
      final rawBody = await utf8.decodeStream(response).timeout(timeout);

      if (response.statusCode != 200) {
        throw PairingHttpException(
          statusCode: response.statusCode,
          message: 'Server returned HTTP ${response.statusCode}.',
        );
      }

      final json = jsonDecode(rawBody);
      if (json is! Map<String, dynamic>) {
        throw const FormatException('Invalid /api/v1/info JSON response.');
      }
      final info = ServerInfoDto.fromJson(json);

      final actualFp = expectedCertFp?.toLowerCase() ?? observedFp ?? '';
      if (!ProtocolConstants.sha256HexRegex.hasMatch(actualFp) ||
          !HmacVerifier.constantTimeEquals(actualFp, info.certFp)) {
        throw const TlsPinMismatchException();
      }

      return ResolvedServerInfo(
        host: host,
        info: info,
        observedCertFp: actualFp,
      );
    } on HandshakeException {
      throw const TlsPinMismatchException();
    } finally {
      client.close(force: true);
    }
  }

  /// Races `GET /api/v1/info` across all IPv4 addresses advertised in a QR URI
  /// and resolves as soon as the first reachable adapter responds cleanly.
  Future<ResolvedServerInfo> raceServerInfo({
    required List<String> hosts,
    required int port,
    required String expectedCertFp,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (hosts.isEmpty) {
      throw const SocketException('No candidate IP addresses provided.');
    }

    final completer = Completer<ResolvedServerInfo>();
    var remaining = hosts.length;
    Object? lastError;

    for (final host in hosts) {
      unawaited(
        fetchServerInfo(
              host: host,
              port: port,
              expectedCertFp: expectedCertFp,
              timeout: timeout,
            )
            .then((resolved) {
              if (!completer.isCompleted) {
                completer.complete(resolved);
              }
            })
            .catchError((Object err) {
              lastError = err;
              remaining--;
              if (remaining == 0 && !completer.isCompleted) {
                completer.completeError(
                  lastError ??
                      const SocketException('No candidate PC IP was reachable.'),
                );
              }
            }),
      );
    }

    return completer.future;
  }

  /// Submits `POST /api/v1/pair/complete` over a strictly pinned TLS client.
  Future<PairCompleteResponseDto> completePairing({
    required String host,
    required int port,
    required String pinnedServerCertFp,
    required String clientDeviceId,
    required String clientDeviceName,
    required String clientPlatform,
    required String clientCertFp,
    required int clientHttpsPort,
    required String hmacProof,
    List<String> capabilities = ProtocolConstants.supportedCapabilities,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final client = _certificateService.createPinnedHttpClient(
      pinnedServerCertFp,
      connectionTimeout: timeout,
    );

    try {
      final uri = Uri(
        scheme: 'https',
        host: host,
        port: port,
        path: ProtocolConstants.routePairComplete,
      );
      final request = await client.postUrl(uri).timeout(timeout);
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({
          'clientDeviceId': clientDeviceId,
          'clientDeviceName': clientDeviceName,
          'clientPlatform': clientPlatform,
          'clientCertFp': clientCertFp.toLowerCase(),
          'clientHttpsPort': clientHttpsPort,
          'hmacProof': hmacProof,
          'capabilities': capabilities,
        }),
      );

      final response = await request.close().timeout(timeout);
      final rawBody = await utf8.decodeStream(response).timeout(timeout);
      final json = jsonDecode(rawBody);
      final map = json is Map<String, dynamic> ? json : <String, dynamic>{};

      if (response.statusCode != 200) {
        final message =
            map['error'] as String? ?? 'Pairing failed (${response.statusCode}).';
        final remaining = map['remainingAttempts'] as int?;
        throw PairingHttpException(
          statusCode: response.statusCode,
          message: message,
          remainingAttempts: remaining,
        );
      }

      final dto = PairCompleteResponseDto.fromJson(map);
      if (!HmacVerifier.constantTimeEquals(
            dto.serverCertFp,
            pinnedServerCertFp.toLowerCase(),
          ) ||
          dto.authToken.isEmpty) {
        throw const TlsPinMismatchException();
      }
      return dto;
    } on HandshakeException {
      throw const TlsPinMismatchException();
    } finally {
      client.close(force: true);
    }
  }

  /// Best-effort authenticated `POST /api/v1/unpair` notification.
  Future<void> sendUnpair({
    required String host,
    required int port,
    required String pinnedServerCertFp,
    required String localDeviceId,
    required String authToken,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final client = _certificateService.createPinnedHttpClient(
      pinnedServerCertFp,
      connectionTimeout: timeout,
    );
    try {
      final uri = Uri(
        scheme: 'https',
        host: host,
        port: port,
        path: ProtocolConstants.routeUnpair,
      );
      final request = await client.postUrl(uri).timeout(timeout);
      request.headers.set(ProtocolConstants.headerDeviceId, localDeviceId);
      request.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}$authToken',
      );
      final response = await request.close().timeout(timeout);
      await response.drain<void>();
    } catch (_) {
      // Unpair remains effective locally even if the peer is offline.
    } finally {
      client.close(force: true);
    }
  }
}
