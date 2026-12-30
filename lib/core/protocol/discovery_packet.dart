import 'dart:convert';

import 'package:collection/collection.dart';

import 'protocol_constants.dart';

enum DiscoveryPacketType {
  request('DISCOVER_REQ'),
  response('DISCOVER_RES');

  final String wireValue;
  const DiscoveryPacketType(this.wireValue);

  static DiscoveryPacketType? tryParse(String value) {
    for (final item in values) {
      if (item.wireValue == value) return item;
    }
    return null;
  }
}

/// Compact UDP discovery beacon / probe packet (`<= 1024 bytes`).
final class DiscoveryPacket {
  final String proto;
  final DiscoveryPacketType type;
  final String deviceId;
  final String deviceName;
  final String platform;
  final int httpsPort;
  final String certFp;
  final List<String> capabilities;
  final String? macAddress;
  final int ts;

  const DiscoveryPacket({
    this.proto = ProtocolConstants.protocolVersion,
    required this.type,
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.httpsPort,
    required this.certFp,
    this.capabilities = ProtocolConstants.supportedCapabilities,
    this.macAddress,
    required this.ts,
  });

  static const ListEquality<String> _listEq = ListEquality<String>();

  Map<String, Object?> toJson() => {
    'proto': proto,
    'type': type.wireValue,
    'deviceId': deviceId,
    'deviceName': deviceName,
    'platform': platform,
    'httpsPort': httpsPort,
    'certFp': certFp.toLowerCase(),
    'capabilities': capabilities,
    if (macAddress != null && macAddress!.trim().isNotEmpty)
      'macAddress': macAddress,
    'ts': ts,
  };

  /// Encodes packet to UTF-8 bytes and rejects payloads exceeding 1024 bytes.
  List<int> encode() {
    if (proto != ProtocolConstants.protocolVersion) {
      throw const FormatException('Unsupported discovery protocol version.');
    }
    if (deviceId.trim().isEmpty || deviceName.trim().isEmpty) {
      throw const FormatException('Discovery deviceId/deviceName required.');
    }
    if (!ProtocolConstants.isValidPort(httpsPort)) {
      throw const FormatException('Discovery httpsPort is out of range.');
    }
    if (type == DiscoveryPacketType.response &&
        !ProtocolConstants.sha256HexRegex.hasMatch(certFp.toLowerCase())) {
      throw const FormatException(
        'DISCOVER_RES requires a 64-char lowercase hex SHA-256 certFp.',
      );
    }

    final bytes = utf8.encode(jsonEncode(toJson()));
    if (bytes.length > ProtocolConstants.maxDiscoveryPacketBytes) {
      throw const FormatException(
        'Discovery packet exceeds maximum 1024-byte limit.',
      );
    }
    return bytes;
  }

  /// Decodes and validates raw UDP datagram bytes.
  factory DiscoveryPacket.decode(List<int> bytes) {
    if (bytes.isEmpty ||
        bytes.length > ProtocolConstants.maxDiscoveryPacketBytes) {
      throw const FormatException(
        'Discovery packet length must be between 1 and 1024 bytes.',
      );
    }

    final raw = utf8.decode(bytes);
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Discovery packet JSON must be an object.');
    }

    final proto = decoded['proto'];
    if (proto != ProtocolConstants.protocolVersion) {
      throw const FormatException('Unsupported discovery protocol version.');
    }

    final rawType = decoded['type'];
    final type = rawType is String
        ? DiscoveryPacketType.tryParse(rawType)
        : null;
    if (type == null) {
      throw const FormatException('Unknown discovery packet type.');
    }

    final deviceId = decoded['deviceId'];
    final deviceName = decoded['deviceName'];
    final platform = decoded['platform'];
    final httpsPort = decoded['httpsPort'];
    final certFp = decoded['certFp'];
    final ts = decoded['ts'];
    final rawCapabilities = decoded['capabilities'];
    final macAddress = decoded['macAddress'];

    if (deviceId is! String || deviceId.trim().isEmpty) {
      throw const FormatException('Discovery missing deviceId.');
    }
    if (deviceName is! String || deviceName.trim().isEmpty) {
      throw const FormatException('Discovery missing deviceName.');
    }
    if (platform is! String || platform.trim().isEmpty) {
      throw const FormatException('Discovery missing platform.');
    }
    if (httpsPort is! int || !ProtocolConstants.isValidPort(httpsPort)) {
      throw const FormatException('Discovery invalid httpsPort.');
    }
    if (certFp is! String) {
      throw const FormatException('Discovery missing certFp.');
    }
    final normalizedFp = certFp.toLowerCase();
    if (type == DiscoveryPacketType.response &&
        !ProtocolConstants.sha256HexRegex.hasMatch(normalizedFp)) {
      throw const FormatException(
        'DISCOVER_RES certFp must be 64 lowercase hex characters.',
      );
    }
    if (ts is! int) {
      throw const FormatException('Discovery missing integer ts.');
    }

    final capabilities = rawCapabilities is List
        ? rawCapabilities.whereType<String>().toList(growable: false)
        : const <String>[];

    return DiscoveryPacket(
      proto: proto as String,
      type: type,
      deviceId: deviceId,
      deviceName: deviceName,
      platform: platform,
      httpsPort: httpsPort,
      certFp: normalizedFp,
      capabilities: capabilities,
      macAddress: macAddress is String && macAddress.trim().isNotEmpty
          ? macAddress.trim()
          : null,
      ts: ts,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscoveryPacket &&
          other.proto == proto &&
          other.type == type &&
          other.deviceId == deviceId &&
          other.deviceName == deviceName &&
          other.platform == platform &&
          other.httpsPort == httpsPort &&
          other.certFp == certFp &&
          _listEq.equals(other.capabilities, capabilities) &&
          other.macAddress == macAddress &&
          other.ts == ts;

  @override
  int get hashCode => Object.hash(
    proto,
    type,
    deviceId,
    deviceName,
    platform,
    httpsPort,
    certFp,
    _listEq.hash(capabilities),
    macAddress,
    ts,
  );
}
