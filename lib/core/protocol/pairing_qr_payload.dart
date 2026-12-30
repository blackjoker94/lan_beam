import 'package:collection/collection.dart';

import 'protocol_constants.dart';

/// Multi-IP QR pairing URI payload:
/// `lanbeam://pair?v=1&id=...&name=...&ips=...&port=...&fp=...&nonce=...&pin=...`
final class PairingQrPayload {
  final String version;
  final String deviceId;
  final String deviceName;
  final List<String> ips;
  final int port;
  final String certFp;
  final String nonce;
  final String pin;

  const PairingQrPayload({
    this.version = ProtocolConstants.qrVersion,
    required this.deviceId,
    required this.deviceName,
    required this.ips,
    required this.port,
    required this.certFp,
    required this.nonce,
    required this.pin,
  });

  static const ListEquality<String> _listEq = ListEquality<String>();

  /// Encodes this payload as a `lanbeam://pair` URI string.
  String toUri() {
    final normalizedFp = certFp.toLowerCase();
    final validIps = ips.where(ProtocolConstants.isValidIpv4).toList();
    if (validIps.isEmpty) {
      throw const FormatException('QR payload requires at least one valid IP.');
    }
    if (!ProtocolConstants.isValidPort(port)) {
      throw const FormatException('QR payload port is out of range.');
    }
    if (!ProtocolConstants.sha256HexRegex.hasMatch(normalizedFp)) {
      throw const FormatException('QR payload certFp must be 64 hex chars.');
    }
    if (!ProtocolConstants.pinRegex.hasMatch(pin)) {
      throw const FormatException('QR payload PIN must be exactly 6 digits.');
    }
    if (nonce.trim().isEmpty || deviceId.trim().isEmpty) {
      throw const FormatException('QR payload id and nonce are required.');
    }

    final uri = Uri(
      scheme: ProtocolConstants.qrScheme,
      host: ProtocolConstants.qrHost,
      queryParameters: {
        'v': version,
        'id': deviceId,
        'name': deviceName,
        'ips': validIps.join(','),
        'port': '$port',
        'fp': normalizedFp,
        'nonce': nonce,
        'pin': pin,
      },
    );
    return uri.toString();
  }

  /// Parses and strictly validates a scanned QR URI string.
  factory PairingQrPayload.parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > ProtocolConstants.maxQrUriLength) {
      throw const FormatException('QR URI is empty or exceeds maximum length.');
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.scheme != ProtocolConstants.qrScheme ||
        uri.host != ProtocolConstants.qrHost) {
      throw const FormatException('QR code is not a valid LanBeam pairing URI.');
    }

    final params = uri.queryParameters;
    final version = params['v'] ?? '';
    if (version != ProtocolConstants.qrVersion) {
      throw FormatException('Unsupported pairing QR version: $version');
    }

    final deviceId = (params['id'] ?? '').trim();
    final deviceName = (params['name'] ?? '').trim();
    final ipsRaw = (params['ips'] ?? '').trim();
    final portRaw = (params['port'] ?? '').trim();
    final certFp = (params['fp'] ?? '').trim().toLowerCase();
    final nonce = (params['nonce'] ?? '').trim();
    final pin = (params['pin'] ?? '').trim();

    if (deviceId.isEmpty) {
      throw const FormatException('QR code missing device id.');
    }
    if (deviceName.isEmpty) {
      throw const FormatException('QR code missing device name.');
    }

    final ips = ipsRaw
        .split(',')
        .map((ip) => ip.trim())
        .where((ip) => ip.isNotEmpty)
        .toList(growable: false);
    if (ips.isEmpty || ips.any((ip) => !ProtocolConstants.isValidIpv4(ip))) {
      throw const FormatException('QR code contains invalid IPv4 addresses.');
    }

    final port = int.tryParse(portRaw);
    if (port == null || !ProtocolConstants.isValidPort(port)) {
      throw const FormatException('QR code contains an invalid port.');
    }

    if (!ProtocolConstants.sha256HexRegex.hasMatch(certFp)) {
      throw const FormatException(
        'QR code certificate fingerprint is invalid.',
      );
    }

    if (nonce.isEmpty) {
      throw const FormatException('QR code missing pairing nonce.');
    }

    if (!ProtocolConstants.pinRegex.hasMatch(pin)) {
      throw const FormatException('QR code PIN must be 6 digits.');
    }

    return PairingQrPayload(
      version: version,
      deviceId: deviceId,
      deviceName: deviceName,
      ips: List<String>.unmodifiable(ips),
      port: port,
      certFp: certFp,
      nonce: nonce,
      pin: pin,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PairingQrPayload &&
          other.version == version &&
          other.deviceId == deviceId &&
          other.deviceName == deviceName &&
          _listEq.equals(other.ips, ips) &&
          other.port == port &&
          other.certFp == certFp &&
          other.nonce == nonce &&
          other.pin == pin;

  @override
  int get hashCode => Object.hash(
    version,
    deviceId,
    deviceName,
    _listEq.hash(ips),
    port,
    certFp,
    nonce,
    pin,
  );

  @override
  String toString() =>
      'PairingQrPayload(id: $deviceId, name: $deviceName, ips: $ips, port: $port, pin: [REDACTED])';
}
