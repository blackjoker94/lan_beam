import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/network/file_transfer_server_bridge.dart';
import 'package:lan_beam/core/network/peer_connection_provider.dart';
import 'package:lan_beam/core/network/peer_message_transport.dart';
import 'package:lan_beam/core/platform/file_transfer_platform_service.dart';
import 'package:lan_beam/core/platform/share_intent_service.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';
import 'package:lan_beam/core/protocol/wire_envelope.dart';
import 'package:lan_beam/core/security/certificate_service.dart';
import 'package:lan_beam/features/transfer/data/datasource/transfer_prefs_datasource.dart';
import 'package:lan_beam/features/transfer/data/repo/transfer_repo_impl.dart';
import 'package:lan_beam/features/transfer/domain/entity/incoming_transfer_offer.dart';
import 'package:lan_beam/features/transfer/domain/entity/shared_files_draft.dart';
import 'package:lan_beam/features/transfer/domain/entity/transfer_item.dart';
import 'package:lan_beam/features/transfer/domain/repo/transfer_repo.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_cubit.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_state.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/in_memory_secure_store.dart';

class _MockTransferRepo extends Mock implements TransferRepo {}

void main() {
  late _MockTransferRepo repo;
  late StreamController<List<TransferItem>> transfersCtrl;
  late StreamController<List<IncomingTransferOffer>> offersCtrl;
  late StreamController<String> dirCtrl;
  late StreamController<SharedFilesDraft> shareCtrl;

  final pausedItem = TransferItem(
    batchId: 'b1',
    fileId: 'f1',
    fileName: 'photo.jpg',
    relativePath: 'album/day1/photo.jpg',
    sizeBytes: 4096,
    bytesTransferred: 1024,
    speedBps: 0,
    mimeType: 'image/jpeg',
    direction: TransferDirection.outgoing,
    status: TransferStatus.paused,
    resumable: true,
    peerDeviceId: 'pc-1',
    peerDeviceName: 'Gaming-PC',
    startedAt: DateTime(2026, 12, 31),
  );

  setUp(() {
    repo = _MockTransferRepo();
    transfersCtrl = StreamController<List<TransferItem>>.broadcast();
    offersCtrl = StreamController<List<IncomingTransferOffer>>.broadcast();
    dirCtrl = StreamController<String>.broadcast();
    shareCtrl = StreamController<SharedFilesDraft>.broadcast();

    when(() => repo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.transfersStream).thenAnswer((_) => transfersCtrl.stream);
    when(() => repo.incomingOffersStream).thenAnswer((_) => offersCtrl.stream);
    when(() => repo.downloadDirectoryStream).thenAnswer((_) => dirCtrl.stream);
    when(() => repo.incomingSharedFilesStream)
        .thenAnswer((_) => shareCtrl.stream);
    when(() => repo.currentTransfers).thenReturn([pausedItem]);
    when(() => repo.currentIncomingOffers).thenReturn(const []);
    when(() => repo.currentDownloadDirectory).thenReturn('/downloads');
    when(() => repo.pickAndSendFolder(targetPeerIds: ['pc-1']))
        .thenAnswer((_) async => const ApiSuccess(3));
    when(
      () => repo.resumeTransfer(
        batchId: 'b1',
        peerDeviceId: 'pc-1',
        fileId: 'f1',
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await transfersCtrl.close();
    await offersCtrl.close();
    await dirCtrl.close();
    await shareCtrl.close();
  });

  test('pickAndSendFolder and resumeTransfer delegate cleanly and preserve state', () async {
    final cubit = TransferCubit(repo);
    await cubit.initialize();

    final loaded = cubit.state as TransferLoaded;
    expect(loaded.transfers.single.relativePath, 'album/day1/photo.jpg');
    expect(loaded.transfers.single.status, TransferStatus.paused);
    expect(loaded.transfers.single.resumable, isTrue);

    await cubit.pickAndSendFolder(targetPeerIds: ['pc-1']);
    verify(() => repo.pickAndSendFolder(targetPeerIds: ['pc-1'])).called(1);
    expect(
      (cubit.state as TransferLoaded).actionSuccessMessage,
      'Started 3 file transfers.',
    );

    await cubit.resumeTransfer(
      batchId: 'b1',
      peerDeviceId: 'pc-1',
      fileId: 'f1',
    );
    verify(
      () => repo.resumeTransfer(
        batchId: 'b1',
        peerDeviceId: 'pc-1',
        fileId: 'f1',
      ),
    ).called(1);
    await cubit.close();
  });

  test('TransferRepoImpl.clearCompleted preserves paused items and cancelTransfer deletes paused .lanbeam.part', () async {
    final tempDir = await Directory.systemTemp.createTemp('lanbeam_resume_fix_');
    addTearDown(() async {
      if (tempDir.existsSync()) await tempDir.delete(recursive: true);
    });

    final certs = CertificateService(InMemorySecureKeyValueStore());
    final material = await certs.getOrCreateIdentity();
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      certs.createServerSecurityContext(material),
    );
    addTearDown(() => server.close(force: true));
    final payload = List<int>.generate(4096, (i) => i % 251);
    server.listen((req) async {
      final socket = await req.response.detachSocket(writeHeaders: false);
      socket.add(
        'HTTP/1.1 200 OK\r\n'
        'Content-Type: application/octet-stream\r\n'
        'Content-Length: ${payload.length}\r\n'
        '\r\n'
            .codeUnits,
      );
      socket.add(payload.sublist(0, 1024));
      await socket.flush();
      socket.destroy();
    });

    final transport = _FakeTransport();
    final bridge = FileTransferServerBridge();
    final conn = _FakeConnProvider(server.port, material.certFingerprint);
    final platform = _FakePlatform(tempDir.path);
    final prefs = _FakePrefs(tempDir.path);
    final repoImpl = TransferRepoImpl(
      transport: transport,
      connectionProvider: conn,
      certificateService: certs,
      serverBridge: bridge,
      platformService: platform,
      prefsDataSource: prefs,
      shareIntentService: _FakeShareIntentService(),
      isServerMode: false,
      autoAcceptIncoming: false,
    );
    await repoImpl.initialize();

    transport.incomingCtrl.add(
      IncomingPeerEnvelope(
        peerDeviceId: 'pc-1',
        envelope: WireEnvelope(
          id: 'offer-1',
          type: ProtocolConstants.eventTransferOffer,
          ts: DateTime.now().millisecondsSinceEpoch,
          payload: {
            'batchId': 'b-pause',
            'direction': 'download',
            'files': [
              {
                'transferId': 'f-pause',
                'fileName': 'clip.bin',
                'relativePath': 'sub/clip.bin',
                'sizeBytes': payload.length,
                'mimeType': 'application/octet-stream',
                'downloadTicket': 'ticket-1',
              },
            ],
          },
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await repoImpl.acceptIncomingOffer('b-pause');

    for (var i = 0; i < 40; i++) {
      final items = repoImpl.currentTransfers;
      if (items.isNotEmpty && items.first.status == TransferStatus.paused) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }

    expect(repoImpl.currentTransfers.single.status, TransferStatus.paused);
    expect(repoImpl.currentTransfers.single.relativePath, 'sub/clip.bin');
    final partFile = File(
      '${tempDir.path}${Platform.pathSeparator}sub${Platform.pathSeparator}clip.bin.lanbeam.part',
    );
    expect(partFile.existsSync(), isTrue);

    repoImpl.clearCompleted();
    expect(repoImpl.currentTransfers, hasLength(1));
    expect(repoImpl.currentTransfers.single.status, TransferStatus.paused);

    await repoImpl.cancelTransfer(
      batchId: 'b-pause',
      peerDeviceId: 'pc-1',
      fileId: 'f-pause',
    );
    expect(partFile.existsSync(), isFalse);
    await repoImpl.dispose();
  });
}

final class _FakeTransport implements PeerMessageTransport {
  final incomingCtrl = StreamController<IncomingPeerEnvelope>.broadcast();
  @override
  Stream<IncomingPeerEnvelope> get incomingEnvelopes => incomingCtrl.stream;
  @override
  Set<String> get onlinePeerIds => const {'pc-1'};
  @override
  String? get activeTargetPeerId => 'pc-1';
  @override
  String get localDeviceId => 'phone-1';
  @override
  String get localDeviceName => 'Phone';
  @override
  String? resolvePeerName(String deviceId) => 'PC';
  @override
  bool sendToPeer(String peerDeviceId, WireEnvelope envelope) => true;
  @override
  int broadcastToOnlinePeers(WireEnvelope envelope) => 1;
}

final class _FakeConnProvider implements PeerConnectionProvider {
  final int port;
  final String fp;
  _FakeConnProvider(this.port, this.fp);
  @override
  Future<String> getLocalDeviceId() async => 'phone-1';
  @override
  Future<PeerHttpsEndpoint?> resolveEndpoint(String peerDeviceId) async =>
      PeerHttpsEndpoint(
        deviceId: 'pc-1',
        deviceName: 'PC',
        host: '127.0.0.1',
        port: port,
        certFingerprint: fp,
        authToken: 'tok',
      );
}

final class _FakePlatform implements FileTransferPlatformService {
  final String dir;
  _FakePlatform(this.dir);
  @override
  Future<String> getDefaultDownloadDirectory() async => dir;
  @override
  Future<List<PickedFileItem>> inspectFilePaths(List<String> paths) async =>
      const [];
  @override
  Future<bool> openFile(String filePath) async => true;
  @override
  Future<String?> pickDownloadDirectory() async => dir;
  @override
  Future<List<PickedFileItem>> pickFiles() async => const [];
  @override
  Future<List<PickedFileItem>> pickFolderFiles() async => const [];
  @override
  Future<bool> showInFolder(String filePath) async => true;
}

final class _FakePrefs implements TransferPrefsDataSource {
  final String dir;
  _FakePrefs(this.dir);
  @override
  Future<String?> loadDownloadDirectory() async => dir;
  @override
  Future<void> saveDownloadDirectory(String directoryPath) async {}
}

final class _FakeShareIntentService implements ShareIntentService {
  final _ctrl = StreamController<SharedPayload>.broadcast();
  @override
  Stream<SharedPayload> get sharedPayloadStream => _ctrl.stream;
  @override
  Future<SharedPayload?> getInitialSharedPayload() async => null;
  @override
  Future<void> reset() async {}
  @override
  Future<void> dispose() => _ctrl.close();
}
