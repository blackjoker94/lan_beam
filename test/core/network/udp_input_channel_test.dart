import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/network/udp_input_channel.dart';

void main() {
  group('UdpInputPacket', () {
    test('signs, serializes, parses, and verifies valid packet', () {
      final packet = UdpInputPacket.signed(
        senderDeviceId: 'phone-1',
        sessionId: 'sid-abc',
        authToken: 'secret-token-123',
        seq: 1,
        kind: UdpInputKind.move,
        dx: 14,
        dy: -8,
      );

      final parsed = UdpInputPacket.tryParseBytes(packet.toBytes());
      expect(parsed, isNotNull);
      expect(parsed!.dx, 14);
      expect(parsed.dy, -8);
      expect(parsed.verifyMac('secret-token-123'), isTrue);
      expect(parsed.verifyMac('wrong-token'), isFalse);
    });

    test('rejects malformed or oversized datagrams', () {
      expect(UdpInputPacket.tryParseBytes([]), isNull);
      expect(UdpInputPacket.tryParseBytes(List<int>.filled(600, 65)), isNull);
      expect(
        UdpInputPacket.tryParseBytes('{"p":"wrong","seq":1}'.codeUnits),
        isNull,
      );
    });

    test('rejects out-of-range dx/dy deltas before HMAC verification', () {
      final validMac = UdpInputPacket.signed(
        senderDeviceId: 'phone-1',
        sessionId: 'sid-abc',
        authToken: 'secret-token-123',
        seq: 1,
        kind: UdpInputKind.move,
        dx: 500,
        dy: 0,
      ).mac;
      final tampered =
          '{"p":"lanbeam/1","d":"phone-1","sid":"sid-abc","seq":1,"t":"m","dx":99999,"dy":0,"mac":"$validMac"}';
      expect(UdpInputPacket.tryParseBytes(tampered.codeUnits), isNull);
    });
  });

  group('UdpInputChannel loopback', () {
    Future<void> waitForCount(
      List<IncomingUdpInputEvent> received,
      int expected, {
      Duration timeout = const Duration(seconds: 2),
    }) async {
      final deadline = DateTime.now().add(timeout);
      while (received.length < expected && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test(
      'drops packets from offline peers and after revokePeerSession',
      () async {
        final server = UdpInputChannel();
        final client = UdpInputChannel();
        final received = <IncomingUdpInputEvent>[];
        final sub = server.incomingEvents.listen(received.add);
        var isOnline = false;

        try {
          final port = await server.startListening(
            bindAddress: InternetAddress.loopbackIPv4,
            port: 0,
            isPeerOnline: (id) => id == 'phone-1' && isOnline,
          );
          expect(port, isNotNull);

          server.registerPeerSession(
            peerDeviceId: 'phone-1',
            sessionId: 'sid-2',
            authToken: 'good-token',
          );

          // Offline peer must be dropped.
          await client.sendSignedPacket(
            host: '127.0.0.1',
            port: port!,
            senderDeviceId: 'phone-1',
            sessionId: 'sid-2',
            authToken: 'good-token',
            seq: 1,
            kind: UdpInputKind.move,
            dx: 3,
            dy: 3,
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));

          isOnline = true;
          // Online peer accepted.
          await client.sendSignedPacket(
            host: '127.0.0.1',
            port: port,
            senderDeviceId: 'phone-1',
            sessionId: 'sid-2',
            authToken: 'good-token',
            seq: 2,
            kind: UdpInputKind.move,
            dx: 7,
            dy: -2,
          );
          await waitForCount(received, 1);

          // Revoked peer must be dropped.
          server.revokePeerSession('phone-1');
          await client.sendSignedPacket(
            host: '127.0.0.1',
            port: port,
            senderDeviceId: 'phone-1',
            sessionId: 'sid-2',
            authToken: 'good-token',
            seq: 3,
            kind: UdpInputKind.move,
            dx: 9,
            dy: 9,
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));

          expect(received.length, 1);
          expect(received.first.seq, 2);
          expect(received.first.dx, 7);
        } finally {
          await sub.cancel();
          await client.dispose();
          await server.dispose();
        }
      },
    );
    test(
      'accepts valid HMAC packets, rejects replays and wrong HMAC',
      () async {
        final server = UdpInputChannel();
        final client = UdpInputChannel();
        final received = <IncomingUdpInputEvent>[];
        final sub = server.incomingEvents.listen(received.add);

        try {
          final port = await server.startListening(
            bindAddress: InternetAddress.loopbackIPv4,
            port: 0,
            isPeerOnline: (id) => id == 'phone-1',
          );
          expect(port, isNotNull);

          server.registerPeerSession(
            peerDeviceId: 'phone-1',
            sessionId: 'sid-1',
            authToken: 'good-token',
          );

          // Wrong HMAC must be silently dropped.
          await client.sendSignedPacket(
            host: '127.0.0.1',
            port: port!,
            senderDeviceId: 'phone-1',
            sessionId: 'sid-1',
            authToken: 'bad-token',
            seq: 1,
            kind: UdpInputKind.move,
            dx: 5,
            dy: 5,
          );

          // Valid packet #2 must arrive before replay is sent.
          await client.sendSignedPacket(
            host: '127.0.0.1',
            port: port,
            senderDeviceId: 'phone-1',
            sessionId: 'sid-1',
            authToken: 'good-token',
            seq: 2,
            kind: UdpInputKind.move,
            dx: 10,
            dy: -4,
          );
          await waitForCount(received, 1);

          // Replay of seq #2 must be dropped.
          await client.sendSignedPacket(
            host: '127.0.0.1',
            port: port,
            senderDeviceId: 'phone-1',
            sessionId: 'sid-1',
            authToken: 'good-token',
            seq: 2,
            kind: UdpInputKind.scroll,
            dx: 0,
            dy: 3,
          );

          // Valid packet #3 must arrive.
          await client.sendSignedPacket(
            host: '127.0.0.1',
            port: port,
            senderDeviceId: 'phone-1',
            sessionId: 'sid-1',
            authToken: 'good-token',
            seq: 3,
            kind: UdpInputKind.scroll,
            dx: 0,
            dy: 2,
          );

          await waitForCount(received, 2);
          await Future<void>.delayed(const Duration(milliseconds: 40));

          expect(received.length, 2);
          expect(received[0].seq, 2);
          expect(received[0].kind, UdpInputKind.move);
          expect(received[0].dx, 10);
          expect(received[0].dy, -4);
          expect(received[1].seq, 3);
          expect(received[1].kind, UdpInputKind.scroll);
          expect(received[1].dy, 2);
        } finally {
          await sub.cancel();
          await client.dispose();
          await server.dispose();
        }
      },
    );
  });
}
