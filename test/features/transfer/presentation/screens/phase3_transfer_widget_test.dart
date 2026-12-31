import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/platform/tray_window_service.dart';
import 'package:lan_beam/core/theme/app_theme.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_cubit.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_state.dart';
import 'package:lan_beam/features/pairing/domain/entity/discovered_peer.dart';
import 'package:lan_beam/features/pairing/domain/entity/local_device_info.dart';
import 'package:lan_beam/features/pairing/domain/entity/pairing_session.dart';
import 'package:lan_beam/features/pairing/domain/entity/peer_session_status.dart';
import 'package:lan_beam/features/pairing/domain/entity/trusted_device.dart';
import 'package:lan_beam/features/pairing/domain/repo/pairing_repo.dart';
import 'package:lan_beam/features/pairing/presentation/cubit/pairing_cubit.dart';
import 'package:lan_beam/features/pairing/presentation/cubit/session_pool_cubit.dart';
import 'package:lan_beam/features/pairing/presentation/screens/android_companion_screen.dart';
import 'package:lan_beam/features/pairing/presentation/screens/windows_hub_screen.dart';
import 'package:lan_beam/features/bridge/domain/entity/background_bridge_models.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_cubit.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_state.dart';
import 'package:lan_beam/features/continuity/presentation/cubit/continuity_cubit.dart';
import 'package:lan_beam/features/continuity/presentation/cubit/continuity_state.dart';
import 'package:lan_beam/features/hud/presentation/cubit/hud_cubit.dart';
import 'package:lan_beam/features/hud/presentation/cubit/hud_state.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_cubit.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_state.dart';
import 'package:lan_beam/features/remote/presentation/cubit/remote_cubit.dart';
import 'package:lan_beam/features/remote/presentation/cubit/remote_state.dart';
import 'package:lan_beam/features/transfer/domain/entity/incoming_transfer_offer.dart';
import 'package:lan_beam/features/transfer/domain/entity/shared_files_draft.dart';
import 'package:lan_beam/features/transfer/domain/entity/transfer_item.dart';
import 'package:lan_beam/features/transfer/domain/repo/transfer_repo.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_cubit.dart';
import 'package:mocktail/mocktail.dart';

class MockPairingRepo extends Mock implements PairingRepo {}

class MockClipboardCubit extends Mock implements ClipboardCubit {}

class MockTransferRepo extends Mock implements TransferRepo {}

class MockRemoteCubit extends Mock implements RemoteCubit {}

class MockInputCubit extends Mock implements InputCubit {}

class MockHudCubit extends Mock implements HudCubit {}

class MockContinuityCubit extends Mock implements ContinuityCubit {}

class MockBackgroundBridgeCubit extends Mock implements BackgroundBridgeCubit {}

void main() {
  late MockPairingRepo pairingRepo;
  late MockClipboardCubit clipboardCubit;
  late MockTransferRepo transferRepo;
  late MockRemoteCubit remoteCubit;
  late MockInputCubit inputCubit;
  late MockHudCubit hudCubit;
  late MockContinuityCubit continuityCubit;
  late MockBackgroundBridgeCubit bridgeCubit;
  late StreamController<List<DiscoveredPeer>> peersCtrl;
  late StreamController<PairingSession?> sessionCtrl;
  late StreamController<List<PeerSessionState>> poolCtrl;
  late StreamController<String?> targetCtrl;
  late StreamController<List<TransferItem>> transfersCtrl;
  late StreamController<List<IncomingTransferOffer>> offersCtrl;
  late StreamController<String> dirCtrl;
  late StreamController<SharedFilesDraft> shareCtrl;

  final localInfo = LocalDeviceInfo(
    deviceId: 'pc-local',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    localIpv4s: const ['192.168.1.15'],
    httpsPort: 45821,
    isServerListening: true,
    capabilities: const ['pairing.v1', 'clipboard.v1', 'url.v1', 'transfer.v1'],
  );

  final activePairing = PairingSession(
    qrUri:
        'lanbeam://pair?v=1&id=pc-local&name=Gaming-PC&ips=192.168.1.15&port=45821&fp=${'a' * 64}&nonce=n1&pin=482917',
    pin: '482917',
    nonce: 'n1',
    expiresAt: DateTime.now().add(const Duration(minutes: 2)),
    failedAttempts: 0,
    maxAttempts: 5,
    isLocked: false,
  );

  final peer1 = PeerSessionState(
    device: TrustedDevice(
      deviceId: 'phone-1',
      deviceName: 'Pixel 9 Pro',
      platform: 'android',
      certFingerprint: 'b' * 64,
      lastKnownHost: '192.168.1.22',
      lastKnownPort: 45821,
      capabilities: const ['pairing.v1', 'clipboard.v1', 'url.v1', 'transfer.v1'],
      pairedAt: DateTime(2026, 12, 29),
    ),
    status: PeerConnectionStatus.connected,
    latencyMs: 4,
    isActiveTarget: true,
  );

  final activeTransfer = TransferItem(
    batchId: 'b1',
    fileId: 'f1',
    fileName: 'build-release-v1.0.4-arm64.apk',
    sizeBytes: 142 * 1024 * 1024,
    bytesTransferred: 97 * 1024 * 1024,
    speedBps: 94.2 * 1024 * 1024,
    mimeType: 'application/vnd.android.package-archive',
    direction: TransferDirection.outgoing,
    status: TransferStatus.transferring,
    peerDeviceId: 'phone-1',
    peerDeviceName: 'Pixel 9 Pro',
    startedAt: DateTime.now(),
  );

  final completedApk = TransferItem(
    batchId: 'b2',
    fileId: 'f2',
    fileName: 'lanbeam-v1.0.apk',
    sizeBytes: 24 * 1024 * 1024,
    bytesTransferred: 24 * 1024 * 1024,
    speedBps: 80 * 1024 * 1024,
    mimeType: 'application/vnd.android.package-archive',
    direction: TransferDirection.incoming,
    status: TransferStatus.completed,
    peerDeviceId: 'pc-1',
    peerDeviceName: 'Gaming-PC',
    savedPath: '/storage/emulated/0/Download/LanBeam/lanbeam-v1.0.apk',
    sha256Hex: 'c' * 64,
    startedAt: DateTime.now(),
    completedAt: DateTime.now(),
  );

  final incomingOffer = IncomingTransferOffer(
    batchId: 'off-1',
    peerDeviceId: 'phone-1',
    peerDeviceName: 'Pixel 9 Pro',
    transportMode: 'upload',
    files: const [
      OfferedFileMeta(
        fileId: 'f9',
        name: 'IMG_20261229.jpg',
        sizeBytes: 4 * 1024 * 1024,
        mimeType: 'image/jpeg',
      ),
    ],
    receivedAt: DateTime.now(),
  );

  setUp(() {
    pairingRepo = MockPairingRepo();
    clipboardCubit = MockClipboardCubit();
    transferRepo = MockTransferRepo();
    remoteCubit = MockRemoteCubit();
    when(() => remoteCubit.state).thenReturn(const RemoteLoaded());
    when(() => remoteCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => remoteCubit.close()).thenAnswer((_) async {});
    inputCubit = MockInputCubit();
    when(() => inputCubit.state).thenReturn(const InputLoaded());
    when(() => inputCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => inputCubit.close()).thenAnswer((_) async {});
    hudCubit = MockHudCubit();
    when(() => hudCubit.state).thenReturn(const HudLoaded());
    when(() => hudCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => hudCubit.close()).thenAnswer((_) async {});
    continuityCubit = MockContinuityCubit();
    when(() => continuityCubit.state).thenReturn(const ContinuityLoaded());
    when(() => continuityCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => continuityCubit.close()).thenAnswer((_) async {});
    bridgeCubit = MockBackgroundBridgeCubit();
    when(() => bridgeCubit.state).thenReturn(
      const BackgroundBridgeLoaded(
        settings: BackgroundBridgeSettings(),
        status: BackgroundBridgeStatus(),
      ),
    );
    when(() => bridgeCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => bridgeCubit.close()).thenAnswer((_) async {});
    peersCtrl = StreamController<List<DiscoveredPeer>>.broadcast();
    sessionCtrl = StreamController<PairingSession?>.broadcast();
    poolCtrl = StreamController<List<PeerSessionState>>.broadcast();
    targetCtrl = StreamController<String?>.broadcast();
    transfersCtrl = StreamController<List<TransferItem>>.broadcast();
    offersCtrl = StreamController<List<IncomingTransferOffer>>.broadcast();
    dirCtrl = StreamController<String>.broadcast();
    shareCtrl = StreamController<SharedFilesDraft>.broadcast();

    when(() => pairingRepo.discoveredPeersStream)
        .thenAnswer((_) => peersCtrl.stream);
    when(() => pairingRepo.activePairingSessionStream)
        .thenAnswer((_) => sessionCtrl.stream);
    when(() => pairingRepo.peerSessionsStream)
        .thenAnswer((_) => poolCtrl.stream);
    when(() => pairingRepo.activeTargetDeviceIdStream)
        .thenAnswer((_) => targetCtrl.stream);
    when(() => pairingRepo.initialize())
        .thenAnswer((_) async => ApiSuccess(localInfo));
    when(() => pairingRepo.openPairingSession())
        .thenAnswer((_) async => ApiSuccess(activePairing));
    when(() => pairingRepo.getPeerSessions())
        .thenAnswer((_) async => ApiSuccess([peer1]));

    when(() => clipboardCubit.state).thenReturn(const ClipboardLoaded());
    when(() => clipboardCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => clipboardCubit.close()).thenAnswer((_) async {});

    when(() => transferRepo.transfersStream)
        .thenAnswer((_) => transfersCtrl.stream);
    when(() => transferRepo.incomingOffersStream)
        .thenAnswer((_) => offersCtrl.stream);
    when(() => transferRepo.downloadDirectoryStream)
        .thenAnswer((_) => dirCtrl.stream);
    when(() => transferRepo.incomingSharedFilesStream)
        .thenAnswer((_) => shareCtrl.stream);
    when(() => transferRepo.currentTransfers)
        .thenReturn([activeTransfer, completedApk]);
    when(() => transferRepo.currentIncomingOffers)
        .thenReturn([incomingOffer]);
    when(() => transferRepo.currentDownloadDirectory)
        .thenReturn(r'C:\Users\Alex\Downloads\LanBeam');
    when(() => transferRepo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
    when(() => transferRepo.acceptIncomingOffer('off-1'))
        .thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await peersCtrl.close();
    await sessionCtrl.close();
    await poolCtrl.close();
    await targetCtrl.close();
    await transfersCtrl.close();
    await offersCtrl.close();
    await dirCtrl.close();
    await shareCtrl.close();
  });

  Widget buildApp(Widget home, {bool hostSession = true}) => MultiBlocProvider(
    providers: [
      BlocProvider(
        create: (_) =>
            PairingCubit(pairingRepo)
              ..initialize(openHostPairingSession: hostSession),
      ),
      BlocProvider(
        create: (_) => SessionPoolCubit(pairingRepo)..startWatching(),
      ),
      BlocProvider<ClipboardCubit>.value(value: clipboardCubit),
      BlocProvider(create: (_) => TransferCubit(transferRepo)..initialize()),
      BlocProvider<RemoteCubit>.value(value: remoteCubit),
      BlocProvider<InputCubit>.value(value: inputCubit),
      BlocProvider<HudCubit>.value(value: hudCubit),
      BlocProvider<ContinuityCubit>.value(value: continuityCubit),
      BlocProvider<BackgroundBridgeCubit>.value(value: bridgeCubit),
    ],
    child: MaterialApp(theme: AppTheme.darkTheme, home: home),
  );

  testWidgets('Windows Drop tab renders cleanly at 1440x900 with offer Accept/Decline and active progress', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildApp(WindowsHubScreen(trayWindowService: NoopTrayWindowService())),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('Drop'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('Streaming File Drop'), findsOneWidget);
    expect(find.text('Transfer Pipeline'), findsOneWidget);
    expect(find.text('Choose Files'), findsOneWidget);
    expect(find.text('Send Folder'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    expect(find.text('Change Folder'), findsOneWidget);

    await tester.tap(find.text('Accept'));
    await tester.pump();
    verify(() => transferRepo.acceptIncomingOffer('off-1')).called(1);
  });

  testWidgets('Windows Drop tab has zero overflow at 1060x900 and 1200x480', (
    tester,
  ) async {
    for (final size in const [Size(1060, 900), Size(1200, 480)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        buildApp(WindowsHubScreen(trayWindowService: NoopTrayWindowService())),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.text('Drop'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull, reason: 'Failed at $size');
    }
    addTearDown(() => tester.binding.setSurfaceSize(null));
  });

  testWidgets('Android Beam File Drop tab auto-switches on shared files and shows Install APK for completed APK', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildApp(const AndroidCompanionScreen(), hostSession: false),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    shareCtrl.add(
      SharedFilesDraft(
        filePaths: const ['/storage/photo.jpg'],
        receivedAt: DateTime.now(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('1 shared file ready'), findsOneWidget);
    expect(find.text('Pick Files'), findsOneWidget);
    expect(find.text('Pick Folder'), findsOneWidget);
    expect(find.text('Install APK'), findsOneWidget);
  });
}
