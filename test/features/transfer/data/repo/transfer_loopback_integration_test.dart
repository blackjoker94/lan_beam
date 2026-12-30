import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/network/file_transfer_server_bridge.dart';
import 'package:lan_beam/core/network/network_interface_helper.dart';
import 'package:lan_beam/core/network/peer_message_transport.dart';
import 'package:lan_beam/core/platform/file_transfer_platform_service.dart';
import 'package:lan_beam/core/platform/share_intent_service.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';
import 'package:lan_beam/core/protocol/wire_envelope.dart';
import 'package:lan_beam/core/security/certificate_service.dart';
import 'package:lan_beam/features/pairing/data/datasource/pairing_http_client_datasource.dart';
import 'package:lan_beam/features/pairing/data/datasource/trusted_device_local_datasource.dart';
import 'package:lan_beam/features/pairing/data/repo/pairing_repo_impl.dart';
import 'package:lan_beam/features/pairing/data/repo/stored_peer_connection_provider.dart';
import 'package:lan_beam/features/pairing/domain/entity/pairing_session.dart';
import 'package:lan_beam/features/pairing/domain/entity/peer_session_status.dart';
import 'package:lan_beam/features/pairing/domain/entity/trusted_device.dart';
import 'package:lan_beam/features/transfer/data/datasource/transfer_prefs_datasource.dart';
import 'package:lan_beam/features/transfer/data/repo/transfer_repo_impl.dart';
import 'package:lan_beam/features/transfer/domain/entity/incoming_transfer_offer.dart';
import 'package:lan_beam/features/transfer/domain/entity/transfer_item.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';

import '../../../../helpers/in_memory_secure_store.dart';

final class _LoopbackNetworkHelper implements NetworkInterfaceHelper {
  const _LoopbackNetworkHelper();

  @override
  Future<List<NetworkInterfaceEndpoint>> getActiveIpv4Endpoints() async =>
      const [];

  @override
  Future<List<String>> getLocalIpv4Addresses() async => const ['127.0.0.1'];

  @override
  Future<String?> getPrimaryMacAddress() async => 'AA:BB:CC:DD:EE:03';
}

final class _MemoryTransferPrefs implements TransferPrefsDataSource {
  String? dir;

  @override
  Future<String?> loadDownloadDirectory() async => dir;

  @override
  Future<void> saveDownloadDirectory(String path) async {
    dir = path;
  }
}

final class _TestPlatformService implements FileTransferPlatformService {
  final String defaultDir;
  const _TestPlatformService(this.defaultDir);

  @override
  Future<String> getDefaultDownloadDirectory() async => defaultDir;

  @override
  Future<List<PickedFileItem>> inspectFilePaths(List<String> paths) async {
    final out = <PickedFileItem>[];
    for (final path in paths) {
      final file = File(path);
      if (!file.existsSync()) continue;
      final size = await file.length();
      out.add(
        PickedFileItem(
          path: path,
          name: p.basename(path),
          sizeBytes: size,
          mimeType: 'application/octet-stream',
        ),
      );
    }
    return out;
  }

  @override
  Future<bool> openFile(String filePath) async => true;

  @override
  Future<String?> pickDownloadDirectory() async => defaultDir;

  @override
  Future<List<PickedFileItem>> pickFiles() async => const [];

  @override
  Future<List<PickedFileItem>> pickFolderFiles() async => const [];

  @override
  Future<bool> showInFolder(String filePath) async => true;
}

final class _TransferNode {
  final Directory tempDir;
  final PairingRepoImpl pairingRepo;
  final LanPeerMessageTransport transport;
  final FileTransferServerBridge bridge;
  final TransferRepoImpl transferRepo;
  final CertificateService certService;

  const _TransferNode({
    required this.tempDir,
    required this.pairingRepo,
    required this.transport,
    required this.bridge,
    required this.transferRepo,
    required this.certService,
  });

  Future<void> dispose() async {
    await transferRepo.dispose();
    await bridge.dispose();
    await pairingRepo.dispose();
    await transport.dispose();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  }
}

Future<_TransferNode> _createNode({
  required String name,
  required String platform,
  required bool startServer,
  required bool autoAccept,
}) async {
  final tempDir = await Directory.systemTemp.createTemp('lanbeam_t3_${name}_');
  final downloadDir = Directory(p.join(tempDir.path, 'downloads'));
  await downloadDir.create(recursive: true);

  final store = InMemorySecureKeyValueStore();
  final certService = CertificateService(store);
  final localDs = TrustedDeviceLocalDataSource(store);
  final httpDs = PairingHttpClientDataSource(certService);
  final transport = LanPeerMessageTransport();
  final bridge = FileTransferServerBridge();

  final pairingRepo = PairingRepoImpl(
    certificateService: certService,
    localDataSource: localDs,
    httpClientDataSource: httpDs,
    networkHelper: const _LoopbackNetworkHelper(),
    messageTransport: transport,
    fileTransferBridge: bridge,
    startServer: startServer,
    enableDiscovery: false,
    serverPort: 0,
    serverBindAddress: InternetAddress.loopbackIPv4,
    deviceNameOverride: name,
    platformOverride: platform,
    wsPingInterval: const Duration(milliseconds: 80),
    wsPongTimeout: const Duration(seconds: 2),
    reconnectBackoff: const [Duration(milliseconds: 100)],
  );
  final init = await pairingRepo.initialize();
  expect(init, isA<ApiSuccess>());

  final transferRepo = TransferRepoImpl(
    transport: transport,
    connectionProvider: StoredPeerConnectionProvider(localDs, certService),
    serverBridge: bridge,
    certificateService: certService,
    platformService: _TestPlatformService(downloadDir.path),
    shareIntentService: const NoopShareIntentService(),
    prefsDataSource: _MemoryTransferPrefs(),
    autoAcceptIncoming: autoAccept,
    isServerMode: startServer,
  );
  await transferRepo.initialize();

  return _TransferNode(
    tempDir: tempDir,
    pairingRepo: pairingRepo,
    transport: transport,
    bridge: bridge,
    transferRepo: transferRepo,
    certService: certService,
  );
}

Future<void> _waitForOnline(
  PairingRepoImpl repo,
  bool Function(List<PeerSessionState>) predicate,
) async {
  final cur = await repo.getPeerSessions();
  if (cur case ApiSuccess(:final data) when predicate(data)) return;
  final c = Completer<void>();
  late StreamSubscription<List<PeerSessionState>> sub;
  sub = repo.peerSessionsStream.listen((list) {
    if (predicate(list) && !c.isCompleted) c.complete();
  });
  try {
    await c.future.timeout(const Duration(seconds: 5));
  } finally {
    await sub.cancel();
  }
}

Future<List<TransferItem>> _waitForTransfers(
  TransferRepoImpl repo,
  bool Function(List<TransferItem>) predicate,
) async {
  if (predicate(repo.currentTransfers)) return repo.currentTransfers;
  final c = Completer<List<TransferItem>>();
  late StreamSubscription<List<TransferItem>> sub;
  sub = repo.transfersStream.listen((list) {
    if (predicate(list) && !c.isCompleted) c.complete(list);
  });
  try {
    return await c.future.timeout(const Duration(seconds: 5));
  } finally {
    await sub.cancel();
  }
}

Future<List<IncomingTransferOffer>> _waitForOffers(
  TransferRepoImpl repo,
  bool Function(List<IncomingTransferOffer>) predicate,
) async {
  if (predicate(repo.currentIncomingOffers)) return repo.currentIncomingOffers;
  final c = Completer<List<IncomingTransferOffer>>();
  late StreamSubscription<List<IncomingTransferOffer>> sub;
  sub = repo.incomingOffersStream.listen((list) {
    if (predicate(list) && !c.isCompleted) c.complete(list);
  });
  try {
    return await c.future.timeout(const Duration(seconds: 5));
  } finally {
    await sub.cancel();
  }
}

void main() {
  late _TransferNode pc1;
  late _TransferNode pc2;
  late _TransferNode phone;

  setUp(() async {
    pc1 = await _createNode(
      name: 'PC1',
      platform: 'windows',
      startServer: true,
      autoAccept: true,
    );
    pc2 = await _createNode(
      name: 'PC2',
      platform: 'windows',
      startServer: true,
      autoAccept: true,
    );
    phone = await _createNode(
      name: 'Phone',
      platform: 'android',
      startServer: false,
      autoAccept: true,
    );
  });

  tearDown(() async {
    await phone.dispose();
    await pc1.dispose();
    await pc2.dispose();
  });

  test('returns 401 Unauthorized on unauthenticated upload and download routes', () async {
    final fp = pc1.pairingRepo.serverForTesting!.identity.certFingerprint;
    final client = CertificateService(InMemorySecureKeyValueStore())
        .createPinnedHttpClient(fp);
    addTearDown(() => client.close(force: true));

    final uploadReq = await client.postUrl(
      Uri(
        scheme: 'https',
        host: '127.0.0.1',
        port: pc1.pairingRepo.boundServerPort,
        path: ProtocolConstants.routeFilesUpload,
        queryParameters: {'batchId': 'b1', 'fileId': 'f1'},
      ),
    );
    final uploadRes = await uploadReq.close();
    await uploadRes.drain<void>();
    expect(uploadRes.statusCode, equals(HttpStatus.unauthorized));

    final dlReq = await client.getUrl(
      Uri(
        scheme: 'https',
        host: '127.0.0.1',
        port: pc1.pairingRepo.boundServerPort,
        path: '${ProtocolConstants.routeFilesDownloadPrefix}fake-ticket',
      ),
    );
    final dlRes = await dlReq.close();
    await dlRes.drain<void>();
    expect(dlRes.statusCode, equals(HttpStatus.unauthorized));
  });

  test('streams parallel Phone -> PC1 & PC2 uploads, suffixes collisions, sends PC1 -> Phone single-use ticket, and rejects ticket replay (410)', () async {
    final s1 =
        (await pc1.pairingRepo.openPairingSession()
                as ApiSuccess<PairingSession>)
            .data;
    final s2 =
        (await pc2.pairingRepo.openPairingSession()
                as ApiSuccess<PairingSession>)
            .data;

    final d1 =
        (await phone.pairingRepo.pairManually(
                  host: '127.0.0.1',
                  port: pc1.pairingRepo.boundServerPort,
                  pin: s1.pin,
                )
                as ApiSuccess<TrustedDevice>)
            .data;
    final d2 =
        (await phone.pairingRepo.pairManually(
                  host: '127.0.0.1',
                  port: pc2.pairingRepo.boundServerPort,
                  pin: s2.pin,
                )
                as ApiSuccess<TrustedDevice>)
            .data;

    await _waitForOnline(
      phone.pairingRepo,
      (list) => list.length == 2 && list.every((s) => s.isOnline),
    );
    await _waitForOnline(
      pc1.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );
    await _waitForOnline(
      pc2.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );

    // Create deterministic 384 KB binary payload (multiple stream chunks).
    final payloadBytes = List<int>.generate(384 * 1024, (i) => i % 251);
    final expectedSha = sha256.convert(payloadBytes).toString().toLowerCase();
    final srcFile = File(p.join(phone.tempDir.path, 'sample.bin'));
    await srcFile.writeAsBytes(payloadBytes);

    // 1. Parallel Phone -> PC-1 & PC-2 streaming upload.
    final sendRes = await phone.transferRepo.sendFilePaths(
      filePaths: [srcFile.path],
      targetPeerIds: [d1.deviceId, d2.deviceId],
    );
    expect(sendRes, equals(const ApiSuccess(2)));

    final pc1Done = await _waitForTransfers(
      pc1.transferRepo,
      (l) => l.any((t) => t.status == TransferStatus.completed),
    );
    final pc2Done = await _waitForTransfers(
      pc2.transferRepo,
      (l) => l.any((t) => t.status == TransferStatus.completed),
    );

    final pc1Item = pc1Done.firstWhere((t) => t.status == TransferStatus.completed);
    final pc2Item = pc2Done.firstWhere((t) => t.status == TransferStatus.completed);
    expect(pc1Item.sha256Hex, equals(expectedSha));
    expect(pc2Item.sha256Hex, equals(expectedSha));
    expect(await File(pc1Item.savedPath!).readAsBytes(), equals(payloadBytes));
    expect(await File(pc2Item.savedPath!).readAsBytes(), equals(payloadBytes));

    // 2. Sending the same filename again produces collision-safe `sample (1).bin`.
    await phone.transferRepo.sendFilePaths(
      filePaths: [srcFile.path],
      targetPeerIds: [d1.deviceId],
    );
    final pc1Second = await _waitForTransfers(
      pc1.transferRepo,
      (l) => l.where((t) => t.status == TransferStatus.completed).length == 2,
    );
    expect(pc1Second.any((t) => t.fileName == 'sample (1).bin'), isTrue);

    // 3. No leftover `.lanbeam.part` files on either PC.
    for (final node in [pc1, pc2]) {
      final entries = Directory(node.transferRepo.currentDownloadDirectory)
          .listSync()
          .where((e) => e.path.endsWith(ProtocolConstants.transferPartSuffix))
          .toList();
      expect(entries, isEmpty);
    }

    // 4. Bidirectional PC-1 -> Phone single-use ticketed download.
    final pc1SrcFile = File(p.join(pc1.tempDir.path, 'from_pc.bin'));
    await pc1SrcFile.writeAsBytes(payloadBytes);
    final phoneId = (await phone.certService.getOrCreateIdentity()).deviceId;

    await pc1.transferRepo.sendFilePaths(
      filePaths: [pc1SrcFile.path],
      targetPeerIds: [phoneId],
    );
    final phoneDone = await _waitForTransfers(
      phone.transferRepo,
      (l) =>
          l.any(
            (t) =>
                t.direction == TransferDirection.incoming &&
                t.status == TransferStatus.completed,
          ),
    );
    final downloaded = phoneDone.firstWhere(
      (t) => t.direction == TransferDirection.incoming,
    );
    expect(downloaded.sha256Hex, equals(expectedSha));
    expect(await File(downloaded.savedPath!).readAsBytes(), equals(payloadBytes));

    // 5. Direct replay of a consumed ticket returns 410 Gone.
    final fp = pc1.pairingRepo.serverForTesting!.identity.certFingerprint;
    final storedPc1 = await TrustedDeviceLocalDataSource(
      InMemorySecureKeyValueStore(),
    ).getById(d1.deviceId);
    expect(storedPc1, isNull); // Sanity check isolated store.

    const replayTicket = 'single-use-test-ticket';
    pc1.bridge.registerDownloadTicket(
      ticket: replayTicket,
      batchId: 'b-replay',
      fileId: 'f-replay',
      allowedDeviceId: phoneId,
      localFilePath: pc1SrcFile.path,
      fileName: 'from_pc.bin',
      sizeBytes: payloadBytes.length,
    );
    final phoneEndpoint = await StoredPeerConnectionProvider(
      TrustedDeviceLocalDataSource(InMemorySecureKeyValueStore()),
      phone.certService,
    ).resolveEndpoint(d1.deviceId);
    expect(phoneEndpoint, isNull);

    // Fetch PC-1 auth token directly from server pairing storage isn't exposed,
    // so verify single-use consumption directly via bridge.handleDownload.
    final firstRes = await pc1.bridge.handleDownload(
      phoneId,
      replayTicket,
      // Using a minimal GET Request via shelf is deterministic:
      _dummyGetRequest(replayTicket),
    );
    expect(firstRes.statusCode, equals(HttpStatus.ok));
    await firstRes.read().drain<void>();

    final replayRes = await pc1.bridge.handleDownload(
      phoneId,
      replayTicket,
      _dummyGetRequest(replayTicket),
    );
    expect(replayRes.statusCode, equals(HttpStatus.gone));
    expect(fp.length, equals(64));
  });

  test('neutralizes malicious traversal and reserved filename (CON.txt) inside downloadRoot', () async {
    final safeRoot = pc1.transferRepo.currentDownloadDirectory;
    const bytes = [1, 2, 3, 4, 5, 6, 7, 8];

    pc1.bridge.authorizeUpload(
      batchId: 'b-evil',
      fileId: 'f-evil',
      allowedDeviceId: 'phone-x',
      fileName: '../../Windows/System32/CON.txt',
      expectedSizeBytes: bytes.length,
      downloadRoot: safeRoot,
    );

    final res = await pc1.bridge.handleUpload(
      'phone-x',
      _dummyUploadRequest('b-evil', 'f-evil', bytes),
    );
    expect(res.statusCode, equals(HttpStatus.ok));

    final savedFile = File(p.join(safeRoot, '_CON.txt'));
    expect(savedFile.existsSync(), isTrue);
    expect(p.isWithin(p.normalize(safeRoot), savedFile.path), isTrue);
    expect(await savedFile.readAsBytes(), equals(bytes));
  });

  test('mid-stream cancellation aborts upload and deletes .lanbeam.part file', () async {
    final safeRoot = pc1.transferRepo.currentDownloadDirectory;
    final chunkController = StreamController<List<int>>();

    pc1.bridge.authorizeUpload(
      batchId: 'b-cancel',
      fileId: 'f-cancel',
      allowedDeviceId: 'phone-c',
      fileName: 'big_movie.mkv',
      expectedSizeBytes: 1024 * 1024,
      downloadRoot: safeRoot,
    );

    final uploadFuture = pc1.bridge.handleUpload(
      'phone-c',
      _dummyStreamUploadRequest('b-cancel', 'f-cancel', 1024 * 1024, chunkController.stream),
    );

    chunkController.add(List<int>.filled(4096, 42));
    await pumpEventQueue();

    final partPath = p.join(
      safeRoot,
      'big_movie.mkv${ProtocolConstants.transferPartSuffix}',
    );
    expect(File(partPath).existsSync(), isTrue);

    await pc1.bridge.cancelTransfer(batchId: 'b-cancel', fileId: 'f-cancel');
    unawaited(chunkController.close());

    final res = await uploadFuture;
    expect(res.statusCode, equals(499));
    expect(File(partPath).existsSync(), isFalse);
  });

  test('manual-accept mode emits incoming offer and transfers only after acceptIncomingOffer()', () async {
    final manualPc = await _createNode(
      name: 'ManualPC',
      platform: 'windows',
      startServer: true,
      autoAccept: false,
    );
    addTearDown(manualPc.dispose);

    final session =
        (await manualPc.pairingRepo.openPairingSession()
                as ApiSuccess<PairingSession>)
            .data;
    final manualDevice =
        (await phone.pairingRepo.pairManually(
                  host: '127.0.0.1',
                  port: manualPc.pairingRepo.boundServerPort,
                  pin: session.pin,
                )
                as ApiSuccess<TrustedDevice>)
            .data;

    await _waitForOnline(
      manualPc.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );
    await _waitForOnline(
      phone.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );

    final file = File(p.join(phone.tempDir.path, 'manual.txt'));
    await file.writeAsString('manual accept ok');

    final sendFuture = phone.transferRepo.sendFilePaths(
      filePaths: [file.path],
      targetPeerIds: [manualDevice.deviceId],
    );

    final offers = await _waitForOffers(
      manualPc.transferRepo,
      (list) => list.length == 1,
    );
    expect(offers.single.files.single.name, equals('manual.txt'));

    final acceptRes = await manualPc.transferRepo.acceptIncomingOffer(
      offers.single.batchId,
    );
    expect(acceptRes, isA<ApiSuccess<void>>());

    final sendRes = await sendFuture;
    expect(sendRes, equals(const ApiSuccess(1)));

    final completed = await _waitForTransfers(
      manualPc.transferRepo,
      (l) => l.any((t) => t.status == TransferStatus.completed),
    );
    expect(
      await File(completed.first.savedPath!).readAsString(),
      equals('manual accept ok'),
    );
  });

  test('accepts canonical Rust transfer.offer schema without direction field and downloads file', () async {
    final session =
        (await pc1.pairingRepo.openPairingSession()
                as ApiSuccess<PairingSession>)
            .data;
    final pc1Device =
        (await phone.pairingRepo.pairManually(
                  host: '127.0.0.1',
                  port: pc1.pairingRepo.boundServerPort,
                  pin: session.pin,
                )
                as ApiSuccess<TrustedDevice>)
            .data;
    await _waitForOnline(
      pc1.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );
    await _waitForOnline(
      phone.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );

    final phoneId = (await phone.certService.getOrCreateIdentity()).deviceId;
    final payloadBytes = List<int>.generate(1024, (i) => i % 127);
    final srcFile = File(p.join(pc1.tempDir.path, 'rust_offer.bin'));
    await srcFile.writeAsBytes(payloadBytes);

    pc1.bridge.registerDownloadTicket(
      ticket: 'rust-ticket-1',
      batchId: 'rust-batch-1',
      fileId: 'rust-tx-1',
      allowedDeviceId: phoneId,
      localFilePath: srcFile.path,
      fileName: 'rust_offer.bin',
      sizeBytes: payloadBytes.length,
    );

    // Send canonical Rust lanbeam/1 transfer.offer (no "direction", uses transferId/fileName/downloadTicket).
    pc1.transport.sendToPeer(
      phoneId,
      WireEnvelope(
        id: 'env-rust-offer-1',
        type: ProtocolConstants.eventTransferOffer,
        ts: DateTime.now().millisecondsSinceEpoch,
        payload: {
          'batchId': 'rust-batch-1',
          'files': [
            {
              'transferId': 'rust-tx-1',
              'fileName': 'rust_offer.bin',
              'sizeBytes': payloadBytes.length,
              'mimeType': 'application/octet-stream',
              'downloadTicket': 'rust-ticket-1',
            },
          ],
        },
      ),
    );

    final phoneDone = await _waitForTransfers(
      phone.transferRepo,
      (l) =>
          l.any(
            (t) =>
                t.fileId == 'rust-tx-1' &&
                t.status == TransferStatus.completed,
          ),
    );
    final item = phoneDone.firstWhere((t) => t.fileId == 'rust-tx-1');
    expect(item.fileName, equals('rust_offer.bin'));
    expect(await File(item.savedPath!).readAsBytes(), equals(payloadBytes));
    expect(pc1Device.deviceId, isNotEmpty);
  });

  test('cancels pending upload when peer replies transfer.accept with accepted: false', () async {
    final manualPc = await _createNode(
      name: 'DeclinePC',
      platform: 'windows',
      startServer: true,
      autoAccept: false,
    );
    addTearDown(manualPc.dispose);

    final session =
        (await manualPc.pairingRepo.openPairingSession()
                as ApiSuccess<PairingSession>)
            .data;
    final manualDevice =
        (await phone.pairingRepo.pairManually(
                  host: '127.0.0.1',
                  port: manualPc.pairingRepo.boundServerPort,
                  pin: session.pin,
                )
                as ApiSuccess<TrustedDevice>)
            .data;
    await _waitForOnline(
      manualPc.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );
    await _waitForOnline(
      phone.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );

    final phoneId = (await phone.certService.getOrCreateIdentity()).deviceId;
    final file = File(p.join(phone.tempDir.path, 'declined.txt'));
    await file.writeAsString('should not upload');

    final sendFuture = phone.transferRepo.sendFilePaths(
      filePaths: [file.path],
      targetPeerIds: [manualDevice.deviceId],
    );

    final offers = await _waitForOffers(
      manualPc.transferRepo,
      (list) => list.length == 1,
    );
    manualPc.transport.sendToPeer(
      phoneId,
      WireEnvelope(
        id: 'env-decline-1',
        type: ProtocolConstants.eventTransferAccept,
        ts: DateTime.now().millisecondsSinceEpoch,
        payload: {
          'batchId': offers.single.batchId,
          'accepted': false,
          'transferIds': const <String>[],
        },
      ),
    );

    await sendFuture;
    final cancelled = await _waitForTransfers(
      phone.transferRepo,
      (l) =>
          l.any(
            (t) =>
                t.batchId == offers.single.batchId &&
                t.status == TransferStatus.cancelled,
          ),
    );
    expect(cancelled.first.status, equals(TransferStatus.cancelled));
  });

  test('cancels pending transfer when peer sends transfer.cancel with transferId only', () async {
    final manualPc = await _createNode(
      name: 'CancelPC',
      platform: 'windows',
      startServer: true,
      autoAccept: false,
    );
    addTearDown(manualPc.dispose);

    final session =
        (await manualPc.pairingRepo.openPairingSession()
                as ApiSuccess<PairingSession>)
            .data;
    final manualDevice =
        (await phone.pairingRepo.pairManually(
                  host: '127.0.0.1',
                  port: manualPc.pairingRepo.boundServerPort,
                  pin: session.pin,
                )
                as ApiSuccess<TrustedDevice>)
            .data;
    await _waitForOnline(
      manualPc.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );
    await _waitForOnline(
      phone.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );

    final phoneId = (await phone.certService.getOrCreateIdentity()).deviceId;
    final file = File(p.join(phone.tempDir.path, 'cancel_by_tid.txt'));
    await file.writeAsString('cancel me');

    final sendFuture = phone.transferRepo.sendFilePaths(
      filePaths: [file.path],
      targetPeerIds: [manualDevice.deviceId],
    );

    final offers = await _waitForOffers(
      manualPc.transferRepo,
      (list) => list.length == 1,
    );
    final txId = offers.single.files.single.fileId;
    manualPc.transport.sendToPeer(
      phoneId,
      WireEnvelope(
        id: 'env-cancel-tid-1',
        type: ProtocolConstants.eventTransferCancel,
        ts: DateTime.now().millisecondsSinceEpoch,
        payload: {'transferId': txId, 'reason': 'Cancelled by user'},
      ),
    );

    await sendFuture;
    final cancelled = await _waitForTransfers(
      phone.transferRepo,
      (l) =>
          l.any(
            (t) => t.fileId == txId && t.status == TransferStatus.cancelled,
          ),
    );
    expect(cancelled.first.status, equals(TransferStatus.cancelled));
  });
}

// Lightweight shelf Request builders for direct bridge edge-case testing.
Request _dummyGetRequest(String ticket) => Request(
  'GET',
  Uri.parse('https://127.0.0.1/api/v1/files/download/$ticket'),
);

Request _dummyUploadRequest(String batchId, String fileId, List<int> bytes) =>
    Request(
      'POST',
      Uri.parse(
        'https://127.0.0.1/api/v1/files/upload?batchId=$batchId&fileId=$fileId',
      ),
      body: bytes,
      headers: {'content-length': '${bytes.length}'},
    );

Request _dummyStreamUploadRequest(
  String batchId,
  String fileId,
  int totalBytes,
  Stream<List<int>> stream,
) => Request(
  'POST',
  Uri.parse(
    'https://127.0.0.1/api/v1/files/upload?batchId=$batchId&fileId=$fileId',
  ),
  body: stream,
  headers: {'content-length': '$totalBytes'},
);
