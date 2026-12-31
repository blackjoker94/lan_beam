import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/core/network/peer_message_transport.dart';
import 'package:lan_beam/core/platform/external_url_launcher_service.dart';
import 'package:lan_beam/core/platform/share_intent_service.dart';
import 'package:lan_beam/core/platform/system_clipboard_service.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';
import 'package:lan_beam/core/protocol/wire_envelope.dart';
import 'package:lan_beam/features/clipboard/data/datasource/auto_sync_prefs_datasource.dart';
import 'package:lan_beam/features/clipboard/data/datasource/clipboard_loop_guard.dart';
import 'package:lan_beam/features/clipboard/data/repo/clipboard_repo_impl.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_item.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_target.dart';
import 'package:lan_beam/features/clipboard/domain/entity/shared_beam_draft.dart';

final class _FakeTransport implements PeerMessageTransport {
  final StreamController<IncomingPeerEnvelope> incomingCtrl =
      StreamController<IncomingPeerEnvelope>.broadcast();
  final List<(String peerId, WireEnvelope envelope)> sent = [];
  Set<String> online = {'pc-1', 'pc-2'};
  String? activeTarget = 'pc-1';
  Map<String, String> names = {'pc-1': 'Gaming-PC', 'pc-2': 'Work-Laptop'};

  @override
  Stream<IncomingPeerEnvelope> get incomingEnvelopes => incomingCtrl.stream;

  @override
  Set<String> get onlinePeerIds => online;

  @override
  String? get activeTargetPeerId => activeTarget;

  @override
  String get localDeviceId => 'phone-1';

  @override
  String get localDeviceName => 'Pixel 9 Pro';

  @override
  String? resolvePeerName(String peerDeviceId) => names[peerDeviceId];

  @override
  bool sendToPeer(String peerDeviceId, WireEnvelope envelope) {
    if (!online.contains(peerDeviceId)) return false;
    sent.add((peerDeviceId, envelope));
    return true;
  }

  @override
  int broadcastToOnlinePeers(WireEnvelope envelope) {
    var count = 0;
    for (final id in online) {
      if (sendToPeer(id, envelope)) count++;
    }
    return count;
  }

  Future<void> dispose() => incomingCtrl.close();
}

final class _FakeClipboardService implements SystemClipboardService {
  String? text;
  final List<String> writes = [];

  @override
  Future<String?> readText() async => text;

  @override
  Future<void> writeText(String value) async {
    text = value;
    writes.add(value);
  }

  @override
  Future<ClipboardImagePayload?> readImagePng() async => null;

  @override
  Future<void> writeImagePng(Uint8List pngBytes) async {}

  @override
  Future<ClipboardImagePayload?> pickImageAsPng() async => null;
}

final class _FakeUrlLauncher implements ExternalUrlLauncherService {
  final List<Uri> launched = [];

  @override
  Future<bool> openExternalUrl(Uri uri) async {
    launched.add(uri);
    return true;
  }
}

final class _FakeShareIntentService implements ShareIntentService {
  final StreamController<SharedPayload> ctrl =
      StreamController<SharedPayload>.broadcast();
  SharedPayload? initial;
  int resetCount = 0;

  @override
  Stream<SharedPayload> get sharedPayloadStream => ctrl.stream;

  @override
  Future<SharedPayload?> getInitialSharedPayload() async => initial;

  @override
  Future<void> reset() async {
    resetCount++;
    initial = null;
  }

  @override
  Future<void> dispose() => ctrl.close();
}

final class _InMemoryAutoSyncPrefs implements AutoSyncPrefsDataSource {
  Set<String> saved = {};
  Object? throwOnSave;
  Completer<void>? saveGate;
  Completer<void>? loadGate;

  @override
  Future<Set<String>> loadEnabledPeerIds() async {
    final gate = loadGate;
    if (gate != null) await gate.future;
    return Set<String>.from(saved);
  }

  @override
  Future<void> saveEnabledPeerIds(Set<String> peerIds) async {
    final gate = saveGate;
    if (gate != null) await gate.future;
    final err = throwOnSave;
    if (err != null) throw err;
    saved = Set<String>.from(peerIds);
  }
}

void main() {
  late _FakeTransport transport;
  late _FakeClipboardService clipboard;
  late _FakeUrlLauncher launcher;
  late _FakeShareIntentService shareIntent;
  late _InMemoryAutoSyncPrefs prefs;
  late ClipboardRepoImpl repo;

  setUp(() async {
    transport = _FakeTransport();
    clipboard = _FakeClipboardService();
    launcher = _FakeUrlLauncher();
    shareIntent = _FakeShareIntentService();
    prefs = _InMemoryAutoSyncPrefs();
    repo = ClipboardRepoImpl(
      transport: transport,
      clipboardService: clipboard,
      urlLauncher: launcher,
      shareIntentService: shareIntent,
      autoSyncPrefs: prefs,
      autoSyncPollInterval: const Duration(hours: 1),
      pullTimeout: const Duration(milliseconds: 80),
    );
    await repo.initialize();
  });

  tearDown(() async {
    await repo.dispose();
    await transport.dispose();
  });

  test('pushClipboard sends to single active target and records history', () async {
    final result = await repo.pushClipboard(
      text: 'hello pc',
      target: const ActivePeerTarget(),
    );

    expect(result, isA<ApiSuccess<ClipboardBeamItem>>());
    expect(transport.sent.length, equals(1));
    expect(transport.sent.single.$1, equals('pc-1'));
    expect(transport.sent.single.$2.type, equals(ProtocolConstants.eventClipboardPush));
    expect(repo.currentHistory.single.content, equals('hello pc'));
    expect(repo.currentHistory.single.toString(), isNot(contains('hello pc')));
  });

  test('pushClipboard broadcasts simultaneously to AllOnlinePeersTarget', () async {
    final result = await repo.pushClipboard(
      text: 'broadcast text',
      target: const AllOnlinePeersTarget(),
    );

    expect(result, isA<ApiSuccess<ClipboardBeamItem>>());
    final item = (result as ApiSuccess<ClipboardBeamItem>).data;
    expect(item.isBroadcast, isTrue);
    expect(item.recipientCount, equals(2));
    expect(transport.sent.map((e) => e.$1).toSet(), equals({'pc-1', 'pc-2'}));
  });

  test('pushClipboard rejects empty and oversized (> 64 KB) payloads', () async {
    final empty = await repo.pushClipboard(
      text: '   ',
      target: const ActivePeerTarget(),
    );
    expect(empty, isA<ApiFailure<ClipboardBeamItem>>());
    expect((empty as ApiFailure).failure, isA<ValidationFailure>());

    final huge = await repo.pushClipboard(
      text: 'x' * (ProtocolConstants.maxWsFrameBytes + 100),
      target: const ActivePeerTarget(),
    );
    expect(huge, isA<ApiFailure<ClipboardBeamItem>>());
    expect((huge as ApiFailure).failure, isA<ValidationFailure>());
    expect(transport.sent, isEmpty);
  });

  test('incoming clipboard.push updates local clipboard and suppresses Auto-Sync echo', () async {
    await repo.setAutoSyncForPeer(peerDeviceId: 'pc-1', enabled: true);

    const incomingText = 'beamed from gaming pc';
    final hash = ClipboardLoopGuard.computeSha256(incomingText);
    transport.incomingCtrl.add(
      IncomingPeerEnvelope(
        peerDeviceId: 'pc-1',
        envelope: WireEnvelope(
          id: 'env-1',
          type: ProtocolConstants.eventClipboardPush,
          ts: 100,
          payload: {'text': incomingText, 'sha256': hash, 'autoSync': true},
        ),
      ),
    );
    await pumpEventQueue();

    expect(clipboard.writes, equals([incomingText]));
    expect(repo.currentHistory.single.direction, equals(BeamDirection.incoming));

    // Poll Auto-Sync immediately: MUST NOT echo incomingText back to pc-1!
    await repo.pollClipboardForAutoSync();
    expect(transport.sent, isEmpty);

    // Distinct new copy SHOULD sync ONLY to pc-1 (not pc-2 where autoSync is off).
    clipboard.text = 'fresh phone copy';
    await repo.pollClipboardForAutoSync();
    expect(transport.sent.length, equals(1));
    expect(transport.sent.single.$1, equals('pc-1'));
    expect(transport.sent.single.$2.payload['text'], equals('fresh phone copy'));
  });

  test('incoming clipboard.push drops missing, empty, non-string, or tampered SHA-256 payload', () async {
    final badPayloads = <Map<String, Object?>>[
      {'text': 'missing hash', 'autoSync': false},
      {'text': 'empty hash', 'sha256': '', 'autoSync': false},
      {'text': 'non-string hash', 'sha256': 12345, 'autoSync': false},
      {'text': 'tampered hash', 'sha256': '0' * 64, 'autoSync': false},
    ];

    for (var i = 0; i < badPayloads.length; i++) {
      transport.incomingCtrl.add(
        IncomingPeerEnvelope(
          peerDeviceId: 'pc-1',
          envelope: WireEnvelope(
            id: 'env-bad-$i',
            type: ProtocolConstants.eventClipboardPush,
            ts: 100 + i,
            payload: badPayloads[i],
          ),
        ),
      );
    }
    await pumpEventQueue();

    expect(clipboard.writes, isEmpty);
    expect(repo.currentHistory, isEmpty);
  });

  test('pullClipboard fails with ValidationFailure when pull_res omits or empties sha256', () async {
    for (final badHash in <Object?>[null, '', 42]) {
      final pullFuture = repo.pullClipboard(peerDeviceId: 'pc-1');
      await pumpEventQueue();
      final reqId = transport.sent.last.$2.payload['requestId'] as String;

      transport.incomingCtrl.add(
        IncomingPeerEnvelope(
          peerDeviceId: 'pc-1',
          envelope: WireEnvelope(
            id: 'res-bad-$badHash',
            type: ProtocolConstants.eventClipboardPullRes,
            ts: 200,
            payload: {
              'requestId': reqId,
              'text': 'unverified text',
              'sha256': ?badHash,
              'empty': false,
            },
          ),
        ),
      );

      final result = await pullFuture;
      expect(result, isA<ApiFailure<ClipboardBeamItem>>());
      expect((result as ApiFailure).failure, isA<ValidationFailure>());
    }
    expect(clipboard.writes, isEmpty);
  });

  test('setAutoSyncForPeer rolls back in-memory state when saveEnabledPeerIds throws', () async {
    prefs.throwOnSave = StateError('disk full');

    final result = await repo.setAutoSyncForPeer(
      peerDeviceId: 'pc-1',
      enabled: true,
    );

    expect(result, isA<ApiFailure<void>>());
    expect((result as ApiFailure).failure, isA<StorageFailure>());
    expect(repo.currentAutoSyncPeerIds, isEmpty);

    clipboard.text = 'should not sync after failed save';
    await repo.pollClipboardForAutoSync();
    expect(transport.sent, isEmpty);
  });

  test('enabling Auto-Sync on a second online peer while first is offline primes hash and does not blast stale clipboard', () async {
    transport.online = {'pc-2'};
    await repo.setAutoSyncForPeer(peerDeviceId: 'pc-1', enabled: true);

    clipboard.text = 'stale secret copied while pc-1 offline';
    await repo.setAutoSyncForPeer(peerDeviceId: 'pc-2', enabled: true);

    await repo.pollClipboardForAutoSync();
    expect(transport.sent, isEmpty);

    clipboard.text = 'new text copied after pc-2 enabled';
    await repo.pollClipboardForAutoSync();
    expect(transport.sent.length, equals(1));
    expect(transport.sent.single.$1, equals('pc-2'));
    expect(
      transport.sent.single.$2.payload['text'],
      equals('new text copied after pc-2 enabled'),
    );
  });

  test('dispose during in-flight initialize and setAutoSyncForPeer prevents post-dispose mutations', () async {
    final initPrefs = _InMemoryAutoSyncPrefs()..loadGate = Completer<void>();
    final initRepo = ClipboardRepoImpl(
      transport: transport,
      clipboardService: clipboard,
      urlLauncher: launcher,
      shareIntentService: _FakeShareIntentService(),
      autoSyncPrefs: initPrefs,
      autoSyncPollInterval: const Duration(hours: 1),
    );

    final initFuture = initRepo.initialize();
    await initRepo.dispose();
    initPrefs.loadGate!.complete();

    final initResult = await initFuture;
    expect(initResult, isA<ApiFailure<void>>());
    expect(initRepo.currentAutoSyncPeerIds, isEmpty);

    final saveGate = Completer<void>();
    prefs.saveGate = saveGate;
    final saveFuture = repo.setAutoSyncForPeer(
      peerDeviceId: 'pc-1',
      enabled: true,
    );
    await repo.dispose();
    saveGate.complete();

    final saveResult = await saveFuture;
    expect(saveResult, isA<ApiFailure<void>>());
    expect(repo.currentAutoSyncPeerIds, isEmpty);
  });

  test('pullClipboard resolves matching pull_res and times out when unanswered', () async {
    final pullFuture = repo.pullClipboard(peerDeviceId: 'pc-1');
    await pumpEventQueue();

    expect(transport.sent.length, equals(1));
    final reqId = transport.sent.single.$2.payload['requestId'] as String;
    const remoteText = 'pulled text';

    transport.incomingCtrl.add(
      IncomingPeerEnvelope(
        peerDeviceId: 'pc-1',
        envelope: WireEnvelope(
          id: 'res-1',
          type: ProtocolConstants.eventClipboardPullRes,
          ts: 101,
          payload: {
            'requestId': reqId,
            'text': remoteText,
            'sha256': ClipboardLoopGuard.computeSha256(remoteText),
            'empty': false,
          },
        ),
      ),
    );

    final pulled = await pullFuture;
    expect(pulled, isA<ApiSuccess<ClipboardBeamItem>>());
    expect((pulled as ApiSuccess<ClipboardBeamItem>).data.content, equals(remoteText));
    expect(clipboard.text, equals(remoteText));

    final timedOut = await repo.pullClipboard(peerDeviceId: 'pc-1');
    expect(timedOut, isA<ApiFailure<ClipboardBeamItem>>());
    expect((timedOut as ApiFailure).failure, isA<NetworkFailure>());
  });

  test('incoming url.open launches valid https URL and blocks unsafe schemes', () async {
    transport.incomingCtrl.add(
      IncomingPeerEnvelope(
        peerDeviceId: 'pc-1',
        envelope: const WireEnvelope(
          id: 'url-bad',
          type: ProtocolConstants.eventUrlOpen,
          ts: 100,
          payload: {'url': 'file:///C:/Windows/System32/cmd.exe'},
        ),
      ),
    );
    transport.incomingCtrl.add(
      IncomingPeerEnvelope(
        peerDeviceId: 'pc-1',
        envelope: const WireEnvelope(
          id: 'url-bad-js',
          type: ProtocolConstants.eventUrlOpen,
          ts: 101,
          payload: {'url': 'javascript:alert(1)'},
        ),
      ),
    );
    await pumpEventQueue();

    expect(launcher.launched, isEmpty);
    expect(repo.currentHistory, isEmpty);

    transport.incomingCtrl.add(
      IncomingPeerEnvelope(
        peerDeviceId: 'pc-1',
        envelope: const WireEnvelope(
          id: 'url-ok',
          type: ProtocolConstants.eventUrlOpen,
          ts: 102,
          payload: {'url': 'https://example.com/movie'},
        ),
      ),
    );
    await pumpEventQueue();

    expect(launcher.launched, equals([Uri.parse('https://example.com/movie')]));
    expect(repo.currentHistory.single.kind, equals(BeamItemKind.url));
  });

  test('sendUrl rejects unsafe scheme without transmitting over transport', () async {
    final result = await repo.sendUrl(
      url: 'javascript:alert(1)',
      target: const ActivePeerTarget(),
    );
    expect(result, isA<ApiFailure<ClipboardBeamItem>>());
    expect((result as ApiFailure).failure, isA<ValidationFailure>());
    expect(transport.sent, isEmpty);
  });

  test('emits cold-start Android Share Sheet draft and resets native intent', () async {
    final coldShare = _FakeShareIntentService()
      ..initial = SharedPayload(
        text: 'Cold start https://youtu.be/cold123',
        detectedUrl: 'https://youtu.be/cold123',
        receivedAt: DateTime(2026, 12, 29),
      );
    final coldRepo = ClipboardRepoImpl(
      transport: transport,
      clipboardService: clipboard,
      urlLauncher: launcher,
      shareIntentService: coldShare,
      autoSyncPrefs: _InMemoryAutoSyncPrefs(),
      autoSyncPollInterval: const Duration(hours: 1),
    );
    addTearDown(coldRepo.dispose);

    final drafts = <SharedBeamDraft>[];
    final sub = coldRepo.incomingShareStream.listen(drafts.add);
    addTearDown(sub.cancel);

    await coldRepo.initialize();
    await pumpEventQueue();

    expect(drafts.length, equals(1));
    expect(drafts.single.detectedUrl, equals('https://youtu.be/cold123'));
    expect(coldShare.resetCount, equals(1));
  });

  test('emits warm-start Android Share Sheet draft from stream', () async {
    final drafts = <SharedBeamDraft>[];
    final sub = repo.incomingShareStream.listen(drafts.add);
    addTearDown(sub.cancel);

    shareIntent.ctrl.add(
      SharedPayload(
        text: 'Watch https://youtu.be/abc123',
        detectedUrl: 'https://youtu.be/abc123',
        receivedAt: DateTime(2026, 12, 29),
      ),
    );
    await pumpEventQueue();

    expect(drafts.length, equals(1));
    expect(drafts.single.detectedUrl, equals('https://youtu.be/abc123'));
  });
}
