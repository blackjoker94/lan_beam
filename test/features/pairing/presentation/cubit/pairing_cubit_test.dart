import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/pairing/domain/entity/discovered_peer.dart';
import 'package:lan_beam/features/pairing/domain/entity/local_device_info.dart';
import 'package:lan_beam/features/pairing/domain/entity/pairing_session.dart';
import 'package:lan_beam/features/pairing/domain/entity/trusted_device.dart';
import 'package:lan_beam/features/pairing/domain/repo/pairing_repo.dart';
import 'package:lan_beam/features/pairing/presentation/cubit/pairing_cubit.dart';
import 'package:lan_beam/features/pairing/presentation/cubit/pairing_state.dart';
import 'package:mocktail/mocktail.dart';

class MockPairingRepo extends Mock implements PairingRepo {}

void main() {
  late MockPairingRepo repo;
  late StreamController<List<DiscoveredPeer>> peersController;
  late StreamController<PairingSession?> sessionController;
  late PairingCubit cubit;

  final localInfo = LocalDeviceInfo(
    deviceId: 'local-1',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    localIpv4s: const ['192.168.1.15'],
    httpsPort: 45821,
    isServerListening: true,
    capabilities: const ['pairing.v1'],
  );

  final samplePeer = DiscoveredPeer(
    deviceId: 'peer-1',
    deviceName: 'Work-Laptop',
    platform: 'windows',
    host: '192.168.1.22',
    httpsPort: 45821,
    certFingerprint: 'b' * 64,
    capabilities: const ['pairing.v1'],
    isPaired: false,
    lastSeenAt: DateTime(2026, 12, 29),
  );

  final sampleSession = PairingSession(
    qrUri:
        'lanbeam://pair?v=1&id=local-1&name=Gaming-PC&ips=192.168.1.15&port=45821&fp=${'a' * 64}&nonce=n1&pin=482917',
    pin: '482917',
    nonce: 'n1',
    expiresAt: DateTime(2026, 12, 29, 16),
    failedAttempts: 0,
    maxAttempts: 5,
    isLocked: false,
  );

  final sampleTrusted = TrustedDevice(
    deviceId: 'pc-1',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    lastKnownHost: '192.168.1.15',
    lastKnownPort: 45821,
    capabilities: const ['pairing.v1'],
    pairedAt: DateTime(2026, 12, 29),
  );

  setUp(() {
    repo = MockPairingRepo();
    peersController = StreamController<List<DiscoveredPeer>>.broadcast();
    sessionController = StreamController<PairingSession?>.broadcast();

    when(() => repo.discoveredPeersStream)
        .thenAnswer((_) => peersController.stream);
    when(() => repo.activePairingSessionStream)
        .thenAnswer((_) => sessionController.stream);

    cubit = PairingCubit(repo);
  });

  tearDown(() async {
    await cubit.close();
    await peersController.close();
    await sessionController.close();
  });

  group('PairingCubit', () {
    test('emits [Loading, Loaded] on successful initialize and opens host session', () async {
      when(() => repo.initialize()).thenAnswer((_) async => ApiSuccess(localInfo));
      when(() => repo.openPairingSession())
          .thenAnswer((_) async => ApiSuccess(sampleSession));

      final expectation = expectLater(
        cubit.stream,
        emitsInOrder([
          const PairingLoading(),
          PairingLoaded(localInfo: localInfo),
          PairingLoaded(localInfo: localInfo, activeSession: sampleSession),
        ]),
      );

      await cubit.initialize(openHostPairingSession: true);
      await expectation;
    });

    test('emits [Loading, Error] when initialize fails', () async {
      when(() => repo.initialize())
          .thenAnswer((_) async => const ApiFailure(NetworkFailure('Port busy')));

      final expectation = expectLater(
        cubit.stream,
        emitsInOrder([
          const PairingLoading(),
          const PairingError('Port busy'),
        ]),
      );

      await cubit.initialize();
      await expectation;
    });

    test('updates discoveredPeers when stream emits', () async {
      when(() => repo.initialize()).thenAnswer((_) async => ApiSuccess(localInfo));
      await cubit.initialize();

      final expectation = expectLater(
        cubit.stream,
        emits(PairingLoaded(localInfo: localInfo, discoveredPeers: [samplePeer])),
      );

      peersController.add([samplePeer]);
      await expectation;
    });

    test('short-circuits invalid manual IP, port, and PIN without calling repo', () async {
      when(() => repo.initialize()).thenAnswer((_) async => ApiSuccess(localInfo));
      await cubit.initialize();

      await cubit.pairManually(host: 'not-an-ip', portText: '45821', pin: '123456');
      expect((cubit.state as PairingLoaded).actionError, isNotNull);

      await cubit.pairManually(host: '192.168.1.15', portText: '99999', pin: '123456');
      expect((cubit.state as PairingLoaded).actionError, contains('port'));

      await cubit.pairManually(host: '192.168.1.15', portText: '45821', pin: '12');
      expect((cubit.state as PairingLoaded).actionError, contains('6-digit'));

      verifyNever(
        () => repo.pairManually(
          host: any(named: 'host'),
          port: any(named: 'port'),
          pin: any(named: 'pin'),
        ),
      );
    });

    test('short-circuits invalid QR URI without calling repo', () async {
      when(() => repo.initialize()).thenAnswer((_) async => ApiSuccess(localInfo));
      await cubit.initialize();

      await cubit.pairWithQrUri('https://evil.example/pair');
      expect((cubit.state as PairingLoaded).actionError, isNotNull);
      verifyNever(() => repo.pairWithQrUri(any()));
    });

    test('retains PairingLoaded and sets actionError when pairing fails', () async {
      when(() => repo.initialize()).thenAnswer((_) async => ApiSuccess(localInfo));
      when(
        () => repo.pairManually(
          host: '192.168.1.15',
          port: 45821,
          pin: '111111',
        ),
      ).thenAnswer((_) async => const ApiFailure(AuthFailure('Wrong PIN')));

      await cubit.initialize();
      await cubit.pairManually(
        host: '192.168.1.15',
        portText: '45821',
        pin: '111111',
      );

      final state = cubit.state as PairingLoaded;
      expect(state.localInfo, equals(localInfo));
      expect(state.isPairingInProgress, isFalse);
      expect(state.actionError, equals('Wrong PIN'));
    });

    test('emits success message when manual pairing succeeds', () async {
      when(() => repo.initialize()).thenAnswer((_) async => ApiSuccess(localInfo));
      when(
        () => repo.pairManually(
          host: '192.168.1.15',
          port: 45821,
          pin: '482917',
        ),
      ).thenAnswer((_) async => ApiSuccess(sampleTrusted));

      await cubit.initialize();
      await cubit.pairManually(
        host: '192.168.1.15',
        portText: '45821',
        pin: '482917',
      );

      final state = cubit.state as PairingLoaded;
      expect(state.isPairingInProgress, isFalse);
      expect(state.actionSuccessMessage, equals('Paired with Gaming-PC.'));
    });

    test('does not emit after cubit is closed while initialize is in flight', () async {
      final completer = Completer<ApiResult<LocalDeviceInfo>>();
      when(() => repo.initialize()).thenAnswer((_) => completer.future);

      final future = cubit.initialize();
      await cubit.close();
      completer.complete(ApiSuccess(localInfo));

      await expectLater(future, completes);
    });
  });
}
