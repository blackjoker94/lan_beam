import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/network/network_interface_helper.dart';
import 'package:lan_beam/core/network/wol_service.dart';

final class _FakeNetworkHelper implements NetworkInterfaceHelper {
  const _FakeNetworkHelper();

  @override
  Future<List<NetworkInterfaceEndpoint>> getActiveIpv4Endpoints() async =>
      const [];

  @override
  Future<List<String>> getLocalIpv4Addresses() async => const ['127.0.0.1'];

  @override
  Future<String?> getPrimaryMacAddress() async => 'A4:BB:6D:11:22:33';
}

void main() {
  group('WolMagicPacket', () {
    test('normalizes valid MAC formats to uppercase colon-separated', () {
      expect(
        WolMagicPacket.normalizeMac('a4-bb-6d-11-22-33'),
        'A4:BB:6D:11:22:33',
      );
      expect(
        WolMagicPacket.normalizeMac('a4bb6d112233'),
        'A4:BB:6D:11:22:33',
      );
      expect(
        WolMagicPacket.normalizeMac('  A4:bb:6D:11:22:33  '),
        'A4:BB:6D:11:22:33',
      );
    });

    test('rejects invalid, all-zero, and broadcast MAC addresses', () {
      expect(WolMagicPacket.normalizeMac(''), isNull);
      expect(WolMagicPacket.normalizeMac('00:00:00:00:00:00'), isNull);
      expect(WolMagicPacket.normalizeMac('FF:FF:FF:FF:FF:FF'), isNull);
      expect(WolMagicPacket.normalizeMac('ZZ:11:22:33:44:55'), isNull);
      expect(WolMagicPacket.normalizeMac('11:22:33'), isNull);
    });

    test('builds exact 102-byte magic packet payload', () {
      final packet = WolMagicPacket.buildMagicPacket('A4:BB:6D:11:22:33');
      expect(packet, isNotNull);
      expect(packet!.length, 102);
      expect(packet.sublist(0, 6), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]);
      for (var rep = 0; rep < 16; rep++) {
        expect(
          packet.sublist(6 + rep * 6, 12 + rep * 6),
          [0xA4, 0xBB, 0x6D, 0x11, 0x22, 0x33],
        );
      }
    });
  });

  group('UdpWolService loopback', () {
    test('transmits exact 102-byte magic packet over UDP', () async {
      final receiver = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final received = <List<int>>[];
      final sub = receiver.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = receiver.receive();
          if (dg != null) received.add(dg.data);
        }
      });

      try {
        const service = UdpWolService(_FakeNetworkHelper());
        final count = await service.sendMagicPacket(
          macAddress: 'A4:BB:6D:11:22:33',
          port: receiver.port,
          targetAddressesOverride: const ['127.0.0.1'],
        );
        expect(count, 1);

        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(received.length, 1);
        expect(received.first.length, 102);
        expect(
          received.first,
          WolMagicPacket.buildMagicPacket('A4:BB:6D:11:22:33'),
        );
      } finally {
        await sub.cancel();
        receiver.close();
      }
    });
  });
}
