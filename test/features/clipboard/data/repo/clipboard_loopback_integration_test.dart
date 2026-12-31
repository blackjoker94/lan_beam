import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/network/network_interface_helper.dart';
import 'package:lan_beam/core/network/peer_message_transport.dart';
import 'package:lan_beam/core/platform/external_url_launcher_service.dart';
import 'package:lan_beam/core/platform/share_intent_service.dart';
import 'package:lan_beam/core/platform/system_clipboard_service.dart';
import 'package:lan_beam/core/security/certificate_service.dart';
import 'package:lan_beam/features/clipboard/data/datasource/auto_sync_prefs_datasource.dart';
import 'package:lan_beam/features/clipboard/data/repo/clipboard_repo_impl.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_item.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_target.dart';
import 'package:lan_beam/features/pairing/data/datasource/pairing_http_client_datasource.dart';
import 'package:lan_beam/features/pairing/data/datasource/trusted_device_local_datasource.dart';
import 'package:lan_beam/features/pairing/data/repo/pairing_repo_impl.dart';
import 'package:lan_beam/features/pairing/domain/entity/pairing_session.dart';
import 'package:lan_beam/features/pairing/domain/entity/peer_session_status.dart';
import 'package:lan_beam/features/pairing/domain/entity/trusted_device.dart';

import '../../../../helpers/in_memory_secure_store.dart';

final class _LoopbackNetworkHelper implements NetworkInterfaceHelper {
  const _LoopbackNetworkHelper();

  @override
  Future<List<NetworkInterfaceEndpoint>> getActiveIpv4Endpoints() async =>
      const [];

  @override
  Future<List<String>> getLocalIpv4Addresses() async => const ['127.0.0.1'];

  @override
  Future<String?> getPrimaryMacAddress() async => 'AA:BB:CC:DD:EE:02';
}

final class _FakeClipboard implements SystemClipboardService {
  String? text;

  @override
  Future<String?> readText() async => text;

  @override
  Future<void> writeText(String value) async {
    text = value;
  }

  @override
  Future<ClipboardImagePayload?> readImagePng() async => null;

  @override
  Future<void> writeImagePng(Uint8List pngBytes) async {}

  @override
  Future<ClipboardImagePayload?> pickImageAsPng() async => null;
}

final class _FakeUrlLauncher implements ExternalUrlLauncherService {
  final List<Uri> opened = [];

  @override
  Future<bool> openExternalUrl(Uri uri) async {
    opened.add(uri);
    return true;
  }
}

final class _MemoryPrefs implements AutoSyncPrefsDataSource {
  Set<String> enabled = {};

  @override
  Future<Set<String>> loadEnabledPeerIds() async => Set<String>.from(enabled);

  @override
  Future<void> saveEnabledPeerIds(Set<String> peerIds) async {
    enabled = Set<String>.from(peerIds);
  }
}

final class _ClipNode {
  final PairingRepoImpl pairingRepo;
  final LanPeerMessageTransport transport;
  final ClipboardRepoImpl clipboardRepo;
  final _FakeClipboard clipboard;
  final _FakeUrlLauncher launcher;

  const _ClipNode({
    required this.pairingRepo,
    required this.transport,
    required this.clipboardRepo,
    required this.clipboard,
    required this.launcher,
  });

  Future<void> dispose() async {
    await clipboardRepo.dispose();
    await pairingRepo.dispose();
    await transport.dispose();
  }
}

Future<_ClipNode> _createNode({
  required String name,
  required String platform,
  required bool startServer,
}) async {
  final store = InMemorySecureKeyValueStore();
  final certService = CertificateService(store);
  final localDs = TrustedDeviceLocalDataSource(store);
  final httpDs = PairingHttpClientDataSource(certService);
  final transport = LanPeerMessageTransport();
  final pairingRepo = PairingRepoImpl(
    certificateService: certService,
    localDataSource: localDs,
    httpClientDataSource: httpDs,
    networkHelper: const _LoopbackNetworkHelper(),
    messageTransport: transport,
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

  final clipboard = _FakeClipboard();
  final launcher = _FakeUrlLauncher();
  final clipboardRepo = ClipboardRepoImpl(
    transport: transport,
    clipboardService: clipboard,
    urlLauncher: launcher,
    shareIntentService: const NoopShareIntentService(),
    autoSyncPrefs: _MemoryPrefs(),
    autoSyncPollInterval: const Duration(hours: 1),
  );
  await clipboardRepo.initialize();

  return _ClipNode(
    pairingRepo: pairingRepo,
    transport: transport,
    clipboardRepo: clipboardRepo,
    clipboard: clipboard,
    launcher: launcher,
  );
}

Future<void> _waitForCondition(
  PairingRepoImpl repo,
  bool Function(List<PeerSessionState>) predicate,
) async {
  final current = await repo.getPeerSessions();
  if (current case ApiSuccess(:final data) when predicate(data)) return;

  final completer = Completer<void>();
  late StreamSubscription<List<PeerSessionState>> sub;
  sub = repo.peerSessionsStream.listen((list) {
    if (predicate(list) && !completer.isCompleted) {
      completer.complete();
    }
  });
  try {
    await completer.future.timeout(const Duration(seconds: 5));
  } finally {
    await sub.cancel();
  }
}

Future<void> _waitForHistory(
  ClipboardRepoImpl repo,
  bool Function(List<ClipboardBeamItem>) predicate,
) async {
  if (predicate(repo.currentHistory)) return;
  final completer = Completer<void>();
  late StreamSubscription<List<ClipboardBeamItem>> sub;
  sub = repo.historyStream.listen((list) {
    if (predicate(list) && !completer.isCompleted) {
      completer.complete();
    }
  });
  try {
    await completer.future.timeout(const Duration(seconds: 5));
  } finally {
    await sub.cancel();
  }
}

void main() {
  late _ClipNode pc1;
  late _ClipNode pc2;
  late _ClipNode phone;

  setUp(() async {
    pc1 = await _createNode(name: 'PC-1', platform: 'windows', startServer: true);
    pc2 = await _createNode(name: 'PC-2', platform: 'windows', startServer: true);
    phone = await _createNode(
      name: 'Phone',
      platform: 'android',
      startServer: false,
    );
  });

  tearDown(() async {
    await phone.dispose();
    await pc1.dispose();
    await pc2.dispose();
  });

  test('executes single-target push, multi-PC broadcast, pull, URL open, and echo suppression over pinned WSS', () async {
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

    await _waitForCondition(
      phone.pairingRepo,
      (list) => list.length == 2 && list.every((s) => s.isOnline),
    );
    await _waitForCondition(
      pc1.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );
    await _waitForCondition(
      pc2.pairingRepo,
      (list) => list.length == 1 && list.single.isOnline,
    );

    // 1. Single-target push reaches ONLY PC-1.
    final singlePush = await phone.clipboardRepo.pushClipboard(
      text: 'only-pc1',
      target: ActivePeerTarget(deviceIdOverride: d1.deviceId),
    );
    expect(singlePush, isA<ApiSuccess<ClipboardBeamItem>>());
    await _waitForHistory(
      pc1.clipboardRepo,
      (h) => h.any((e) => e.content == 'only-pc1'),
    );
    expect(pc1.clipboard.text, equals('only-pc1'));
    expect(pc2.clipboard.text, isNull);

    // 2. Broadcast push reaches BOTH PC-1 and PC-2 simultaneously.
    final broadcast = await phone.clipboardRepo.pushClipboard(
      text: 'all-pcs',
      target: const AllOnlinePeersTarget(),
    );
    expect(broadcast, isA<ApiSuccess<ClipboardBeamItem>>());
    await _waitForHistory(
      pc1.clipboardRepo,
      (h) => h.any((e) => e.content == 'all-pcs'),
    );
    await _waitForHistory(
      pc2.clipboardRepo,
      (h) => h.any((e) => e.content == 'all-pcs'),
    );
    expect(pc1.clipboard.text, equals('all-pcs'));
    expect(pc2.clipboard.text, equals('all-pcs'));

    // 3. Pull clipboard from PC-2 returns PC-2's current clipboard.
    pc2.clipboard.text = 'from-pc2-pull';
    final pulled = await phone.clipboardRepo.pullClipboard(
      peerDeviceId: d2.deviceId,
    );
    expect(pulled, isA<ApiSuccess<ClipboardBeamItem>>());
    expect(
      (pulled as ApiSuccess<ClipboardBeamItem>).data.content,
      equals('from-pc2-pull'),
    );
    expect(phone.clipboard.text, equals('from-pc2-pull'));

    // 4. URL push opens externally on PC-1.
    final urlRes = await phone.clipboardRepo.sendUrl(
      url: 'https://github.com/blackjoker94/lan_beam',
      target: ActivePeerTarget(deviceIdOverride: d1.deviceId),
    );
    expect(urlRes, isA<ApiSuccess<ClipboardBeamItem>>());
    await _waitForHistory(
      pc1.clipboardRepo,
      (h) => h.any((e) => e.kind == BeamItemKind.url),
    );
    expect(
      pc1.launcher.opened,
      equals([Uri.parse('https://github.com/blackjoker94/lan_beam')]),
    );

    // 5. Bidirectional PC-1 -> Phone push does NOT echo back when Auto-Sync polls.
    await phone.clipboardRepo.setAutoSyncForPeer(
      peerDeviceId: d1.deviceId,
      enabled: true,
    );
    final beforeCountOnPc1 = pc1.clipboardRepo.currentHistory.length;
    await pc1.clipboardRepo.pushClipboard(
      text: 'pc1-to-phone-no-echo',
      target: const AllOnlinePeersTarget(),
    );
    await _waitForHistory(
      phone.clipboardRepo,
      (h) => h.any((e) => e.content == 'pc1-to-phone-no-echo'),
    );
    expect(phone.clipboard.text, equals('pc1-to-phone-no-echo'));
    await phone.clipboardRepo.pollClipboardForAutoSync();
    await pumpEventQueue();
    // Outgoing push added 1 item on PC-1, no extra incoming echo should arrive.
    expect(
      pc1.clipboardRepo.currentHistory.length,
      equals(beforeCountOnPc1 + 1),
    );
  });
}
