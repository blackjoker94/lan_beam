import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/pairing/domain/entity/peer_session_status.dart';
import 'package:lan_beam/features/pairing/domain/entity/trusted_device.dart';
import 'package:lan_beam/features/pairing/domain/repo/pairing_repo.dart';
import 'package:lan_beam/features/pairing/presentation/cubit/session_pool_cubit.dart';
import 'package:lan_beam/features/pairing/presentation/cubit/session_pool_state.dart';
import 'package:mocktail/mocktail.dart';

class MockPairingRepo extends Mock implements PairingRepo {}

void main() {
  late MockPairingRepo repo;
  late StreamController<List<PeerSessionState>> sessionsController;
  late StreamController<String?> targetController;
  late SessionPoolCubit cubit;

  final pc1 = TrustedDevice(
    deviceId: 'pc-1',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    lastKnownHost: '192.168.1.15',
    lastKnownPort: 45821,
    capabilities: const ['pairing.v1'],
    pairedAt: DateTime(2026, 12, 29),
  );
  final pc2 = TrustedDevice(
    deviceId: 'pc-2',
    deviceName: 'Work-Laptop',
    platform: 'windows',
    certFingerprint: 'b' * 64,
    lastKnownHost: '192.168.1.22',
    lastKnownPort: 45821,
    capabilities: const ['pairing.v1'],
    pairedAt: DateTime(2026, 12, 29),
  );

  final session1 = PeerSessionState(
    device: pc1,
    status: PeerConnectionStatus.connected,
    latencyMs: 4,
    isActiveTarget: true,
  );
  final session2 = PeerSessionState(
    device: pc2,
    status: PeerConnectionStatus.connected,
    latencyMs: 8,
    isActiveTarget: false,
  );

  setUp(() {
    repo = MockPairingRepo();
    sessionsController = StreamController<List<PeerSessionState>>.broadcast();
    targetController = StreamController<String?>.broadcast();

    when(() => repo.peerSessionsStream)
        .thenAnswer((_) => sessionsController.stream);
    when(() => repo.activeTargetDeviceIdStream)
        .thenAnswer((_) => targetController.stream);

    cubit = SessionPoolCubit(repo);
  });

  tearDown(() async {
    await cubit.close();
    await sessionsController.close();
    await targetController.close();
  });

  group('SessionPoolCubit', () {
    test('emits [Loading, Loaded] on startWatching and exposes onlineCount', () async {
      when(() => repo.getPeerSessions())
          .thenAnswer((_) async => ApiSuccess([session1, session2]));

      final expectation = expectLater(
        cubit.stream,
        emitsInOrder([
          const SessionPoolLoading(),
          SessionPoolLoaded(
            sessions: [session1, session2],
            activeTargetDeviceId: 'pc-1',
          ),
        ]),
      );

      await cubit.startWatching();
      await expectation;
      expect((cubit.state as SessionPoolLoaded).onlineCount, equals(2));
    });

    test('emits [Loading, Error] when initial load fails', () async {
      when(() => repo.getPeerSessions())
          .thenAnswer((_) async => const ApiFailure(StorageFailure('Corrupt store')));

      final expectation = expectLater(
        cubit.stream,
        emitsInOrder([
          const SessionPoolLoading(),
          const SessionPoolError('Corrupt store'),
        ]),
      );

      await cubit.startWatching();
      await expectation;
    });

    test('switches active target on selectActiveTarget', () async {
      when(() => repo.getPeerSessions())
          .thenAnswer((_) async => ApiSuccess([session1, session2]));
      when(() => repo.selectActiveTarget('pc-2'))
          .thenAnswer((_) async => const ApiSuccess(null));

      await cubit.startWatching();
      await cubit.selectActiveTarget('pc-2');

      final state = cubit.state as SessionPoolLoaded;
      expect(state.activeTargetDeviceId, equals('pc-2'));
      expect(state.activeSession?.device.deviceId, equals('pc-2'));
    });

    test('retains SessionPoolLoaded and surfaces actionError when unpair fails', () async {
      when(() => repo.getPeerSessions())
          .thenAnswer((_) async => ApiSuccess([session1]));
      when(() => repo.unpairDevice('pc-1'))
          .thenAnswer((_) async => const ApiFailure(StorageFailure('Delete failed')));

      await cubit.startWatching();
      await cubit.unpairDevice('pc-1');

      final state = cubit.state as SessionPoolLoaded;
      expect(state.sessions, equals([session1]));
      expect(state.busyDeviceId, isNull);
      expect(state.actionError, equals('Delete failed'));
    });

    test('does not emit after cubit is closed while startWatching is in flight', () async {
      final completer = Completer<ApiResult<List<PeerSessionState>>>();
      when(() => repo.getPeerSessions()).thenAnswer((_) => completer.future);

      final future = cubit.startWatching();
      await cubit.close();
      completer.complete(ApiSuccess([session1]));

      await expectLater(future, completes);
    });
  });
}
