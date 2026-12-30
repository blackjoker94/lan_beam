import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/security/hmac_verifier.dart';

void main() {
  const pin = '482917';
  const nonce = 'test-nonce-xyz-12345';
  final clientFp = 'a' * 64;
  final serverFp = 'b' * 64;
  const clientId = 'client-device-1';

  group('HmacVerifier', () {
    test('verifies a valid pairing HMAC proof', () {
      final proof = HmacVerifier.computePairingProof(
        pin: pin,
        nonce: nonce,
        clientCertFp: clientFp,
        serverCertFp: serverFp,
        clientDeviceId: clientId,
      );

      expect(
        HmacVerifier.verifyPairingProof(
          providedProof: proof,
          pin: pin,
          nonce: nonce,
          clientCertFp: clientFp,
          serverCertFp: serverFp,
          clientDeviceId: clientId,
        ),
        isTrue,
      );
    });

    test('rejects proof when PIN is incorrect', () {
      final proof = HmacVerifier.computePairingProof(
        pin: '000000',
        nonce: nonce,
        clientCertFp: clientFp,
        serverCertFp: serverFp,
        clientDeviceId: clientId,
      );

      expect(
        HmacVerifier.verifyPairingProof(
          providedProof: proof,
          pin: pin,
          nonce: nonce,
          clientCertFp: clientFp,
          serverCertFp: serverFp,
          clientDeviceId: clientId,
        ),
        isFalse,
      );
    });

    test('rejects proof when nonce does not match', () {
      final proof = HmacVerifier.computePairingProof(
        pin: pin,
        nonce: 'stale-nonce',
        clientCertFp: clientFp,
        serverCertFp: serverFp,
        clientDeviceId: clientId,
      );

      expect(
        HmacVerifier.verifyPairingProof(
          providedProof: proof,
          pin: pin,
          nonce: nonce,
          clientCertFp: clientFp,
          serverCertFp: serverFp,
          clientDeviceId: clientId,
        ),
        isFalse,
      );
    });

    test('rejects proof on MITM server certificate fingerprint mismatch', () {
      final attackerServerFp = 'f' * 64;
      final proof = HmacVerifier.computePairingProof(
        pin: pin,
        nonce: nonce,
        clientCertFp: clientFp,
        serverCertFp: attackerServerFp,
        clientDeviceId: clientId,
      );

      expect(
        HmacVerifier.verifyPairingProof(
          providedProof: proof,
          pin: pin,
          nonce: nonce,
          clientCertFp: clientFp,
          serverCertFp: serverFp,
          clientDeviceId: clientId,
        ),
        isFalse,
      );
    });

    test('rejects proof on client certificate fingerprint mismatch', () {
      final spoofedClientFp = 'c' * 64;
      final proof = HmacVerifier.computePairingProof(
        pin: pin,
        nonce: nonce,
        clientCertFp: spoofedClientFp,
        serverCertFp: serverFp,
        clientDeviceId: clientId,
      );

      expect(
        HmacVerifier.verifyPairingProof(
          providedProof: proof,
          pin: pin,
          nonce: nonce,
          clientCertFp: clientFp,
          serverCertFp: serverFp,
          clientDeviceId: clientId,
        ),
        isFalse,
      );
    });

    test('constantTimeEquals handles equal, unequal, different lengths, and empty strings', () {
      expect(HmacVerifier.constantTimeEquals('secret', 'secret'), isTrue);
      expect(HmacVerifier.constantTimeEquals('secret', 'secreT'), isFalse);
      expect(HmacVerifier.constantTimeEquals('short', 'longer-token'), isFalse);
      expect(HmacVerifier.constantTimeEquals('', ''), isTrue);
      expect(HmacVerifier.constantTimeEquals('', 'a'), isFalse);
    });

    test('generates 6-digit PINs and unique high-entropy auth tokens', () {
      final pin1 = HmacVerifier.generatePin();
      expect(RegExp(r'^\d{6}$').hasMatch(pin1), isTrue);

      final token1 = HmacVerifier.generateAuthToken();
      final token2 = HmacVerifier.generateAuthToken();
      expect(token1.length, greaterThanOrEqualTo(43));
      expect(token1, isNot(equals(token2)));
    });
  });
}
