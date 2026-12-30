import 'dart:io';
import 'dart:typed_data';

import '../protocol/protocol_constants.dart';
import 'network_interface_helper.dart';

/// Pure-Dart Wake-on-LAN magic packet validator and builder.
abstract final class WolMagicPacket {
  static final RegExp _hex12Regex = RegExp(r'^[0-9A-Fa-f]{12}$');

  /// Validates and normalizes [raw] to uppercase `AA:BB:CC:DD:EE:FF`, rejecting
  /// empty, malformed, all-zero, and broadcast (`FF:FF:FF:FF:FF:FF`) addresses.
  static String? normalizeMac(String raw) {
    final cleaned = raw.trim().replaceAll(':', '').replaceAll('-', '');
    if (!_hex12Regex.hasMatch(cleaned)) return null;
    final upper = cleaned.toUpperCase();
    if (upper == '000000000000' || upper == 'FFFFFFFFFFFF') return null;

    final buffer = StringBuffer();
    for (var i = 0; i < 12; i += 2) {
      if (i > 0) buffer.write(':');
      buffer.write(upper.substring(i, i + 2));
    }
    return buffer.toString();
  }

  /// Parses a MAC string into 6 raw bytes, or `null` if invalid.
  static Uint8List? parseMacBytes(String raw) {
    final normalized = normalizeMac(raw);
    if (normalized == null) return null;
    final hex = normalized.replaceAll(':', '');
    final bytes = Uint8List(6);
    for (var i = 0; i < 6; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return bytes;
  }

  /// Builds a standard 102-byte WoL magic packet (`6 × 0xFF` + `16 × MAC`).
  static Uint8List? buildMagicPacket(String raw) {
    final mac = parseMacBytes(raw);
    if (mac == null) return null;
    final packet = Uint8List(102);
    for (var i = 0; i < 6; i++) {
      packet[i] = 0xFF;
    }
    for (var rep = 0; rep < 16; rep++) {
      packet.setRange(6 + rep * 6, 12 + rep * 6, mac);
    }
    return packet;
  }
}

/// Platform/network abstraction for broadcasting Wake-on-LAN magic packets.
abstract interface class WolService {
  Future<int> sendMagicPacket({
    required String macAddress,
    String? lastKnownHost,
    int port = ProtocolConstants.wolUdpPort,
    List<String>? targetAddressesOverride,
  });
}

/// Pure-Dart UDP Wake-on-LAN sender broadcasting across all active IPv4
/// subnets, global broadcast, and the derived `/24` of `lastKnownHost`.
final class UdpWolService implements WolService {
  final NetworkInterfaceHelper _networkHelper;

  const UdpWolService(this._networkHelper);

  @override
  Future<int> sendMagicPacket({
    required String macAddress,
    String? lastKnownHost,
    int port = ProtocolConstants.wolUdpPort,
    List<String>? targetAddressesOverride,
  }) async {
    final packet = WolMagicPacket.buildMagicPacket(macAddress);
    if (packet == null) {
      throw ArgumentError.value(macAddress, 'macAddress', 'Invalid MAC address.');
    }
    if (!ProtocolConstants.isValidPort(port)) {
      throw ArgumentError.value(port, 'port', 'Invalid UDP port.');
    }

    final targets = <String>{};
    if (targetAddressesOverride != null) {
      for (final addr in targetAddressesOverride) {
        if (addr.trim().isNotEmpty) targets.add(addr.trim());
      }
    } else {
      targets.add('255.255.255.255');
      final endpoints = await _networkHelper.getActiveIpv4Endpoints();
      for (final ep in endpoints) {
        if (ep.broadcastAddress.isNotEmpty) {
          targets.add(ep.broadcastAddress);
        }
      }
      if (lastKnownHost != null && ProtocolConstants.isValidIpv4(lastKnownHost)) {
        final parts = lastKnownHost.trim().split('.');
        targets.add('${parts[0]}.${parts[1]}.${parts[2]}.255');
      }
    }

    final bindLoopbackOnly =
        targets.isNotEmpty &&
        targets.every((t) {
          final parsed = InternetAddress.tryParse(t);
          return parsed != null && parsed.isLoopback;
        });

    final socket = await RawDatagramSocket.bind(
      bindLoopbackOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
      0,
      reuseAddress: true,
    );
    try {
      socket.broadcastEnabled = true;
      var sentCount = 0;
      for (final host in targets) {
        final address = InternetAddress.tryParse(host);
        if (address == null) continue;
        if (socket.send(packet, address, port) == packet.length) {
          sentCount++;
        }
      }
      return sentCount;
    } finally {
      socket.close();
    }
  }
}
