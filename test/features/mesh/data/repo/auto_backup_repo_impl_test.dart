import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/network/peer_message_transport.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';
import 'package:lan_beam/core/protocol/wire_envelope.dart';
import 'package:lan_beam/features/mesh/data/datasource/auto_backup_prefs_datasource.dart';
import 'package:lan_beam/features/mesh/data/datasource/backup_file_scanner.dart';
import 'package:lan_beam/features/mesh/data/repo/auto_backup_repo_impl.dart';
import 'package:lan_beam/features/mesh/domain/entity/auto_backup_models.dart';
import 'package:lan_beam/features/transfer/domain/repo/transfer_repo.dart';
import 'package:mocktail/mocktail.dart';

class _MockTransferRepo extends Mock implements TransferRepo {}

class _FakeTransport implements PeerMessageTransport {
  final StreamController<IncomingPeerEnvelope> _incoming =
      StreamController<IncomingPeerEnvelope>.broadcast();
  final List<WireEnvelope> sent = [];
  Set<String> online = {'pc-1'};
  void Function(WireEnvelope env)? onSend;

  @override
  Stream<IncomingPeerEnvelope> get incomingEnvelopes => _incoming.stream;

  @override
  Set<String> get onlinePeerIds => online;

  @override
  String? get activeTargetPeerId => 'pc-1';

  @override
  String get localDeviceId => 'phone-1';

  @override
  String get localDeviceName => 'Pixel-8';

  @override
  String? resolvePeerName(String deviceId) => 'Gaming-PC';

  @override
  bool sendToPeer(String deviceId, WireEnvelope envelope) {
    sent.add(envelope);
    onSend?.call(envelope);
    return true;
  }

  @override
  int broadcastToOnlinePeers(WireEnvelope envelope) {
    sent.add(envelope);
    onSend?.call(envelope);
    return online.length;
  }

  void pushIncoming(String peerId, WireEnvelope env) {
    _incoming.add(IncomingPeerEnvelope(peerDeviceId: peerId, envelope: env));
  }

  Future<void> close() => _incoming.close();
}

class _FakeScanner implements BackupFileScanner {
  List<BackupCandidateFile> files = const [];

  @override
  Future<List<BackupCandidateFile>> scanFolders(List<String> folders) async =>
      files;
}

void main() {
  late _FakeTransport transport;
  late _MockTransferRepo transferRepo;
  late InMemoryAutoBackupPrefsDataSource prefs;
  late _FakeScanner scanner;
  late AutoBackupRepoImpl repo;

  setUp(() async {
    transport = _FakeTransport();
    transferRepo = _MockTransferRepo();
    prefs = InMemoryAutoBackupPrefsDataSource();
    scanner = _FakeScanner();
    repo = AutoBackupRepoImpl(
      transport: transport,
      transferRepo: transferRepo,
      prefs: prefs,
      scanner: scanner,
    );
    await repo.initialize();
  });

  tearDown(() async {
    await repo.dispose();
    await transport.close();
  });

  test('saves, toggles, persists, and removes backup rules', () async {
    const rule = AutoBackupRule(
      id: 'rule-1',
      label: 'DCIM/Screenshots',
      localFolders: ['/sdcard/DCIM'],
      targetDeviceId: 'pc-1',
      targetDeviceName: 'Gaming-PC',
    );
    final saved = await repo.saveRule(rule);
    expect(saved, isA<ApiSuccess<AutoBackupRule>>());
    expect(repo.currentRules, hasLength(1));

    await repo.toggleRule('rule-1', false);
    expect(repo.currentRules.first.enabled, isFalse);

    await repo.removeRule('rule-1');
    expect(repo.currentRules, isEmpty);
  });

  test('uploads only missing files tagged with backupRuleId', () async {
    const rule = AutoBackupRule(
      id: 'rule-1',
      label: 'DCIM/Screenshots',
      localFolders: ['/sdcard/DCIM'],
      targetDeviceId: 'pc-1',
      targetDeviceName: 'Gaming-PC',
    );
    await repo.saveRule(rule);

    scanner.files = const [
      BackupCandidateFile(
        fullPath: '/sdcard/DCIM/old.jpg',
        relativePath: 'old.jpg',
        fileName: 'old.jpg',
        sizeBytes: 100,
        sha256: 'hash-old',
        modifiedAtMs: 1,
      ),
      BackupCandidateFile(
        fullPath: '/sdcard/DCIM/new.jpg',
        relativePath: 'new.jpg',
        fileName: 'new.jpg',
        sizeBytes: 200,
        sha256: 'hash-new',
        modifiedAtMs: 2,
      ),
    ];

    transport.onSend = (env) {
      if (env.type == ProtocolConstants.eventBackupManifestReq) {
        Future.microtask(() {
          transport.pushIncoming(
            'pc-1',
            WireEnvelope(
              id: 'res-1',
              type: ProtocolConstants.eventBackupManifestRes,
              ts: 100,
              payload: const {
                'ruleId': 'rule-1',
                'accepted': true,
                'missingPaths': ['new.jpg'],
                'alreadyBackedUpCount': 1,
                'destinationLabel': 'D:\\Photos',
              },
            ),
          );
        });
      }
    };

    when(
      () => transferRepo.sendFilePaths(
        filePaths: const ['/sdcard/DCIM/new.jpg'],
        targetPeerIds: const ['pc-1'],
        backupRuleId: 'rule-1',
      ),
    ).thenAnswer((_) async => const ApiSuccess(1));

    final result = await repo.runBackupNow('rule-1');
    expect(result, isA<ApiSuccess<AutoBackupStatus>>());
    final status = (result as ApiSuccess<AutoBackupStatus>).data;
    expect(status.kind, AutoBackupStatusKind.completed);
    expect(status.backedUpCount, 1);
    expect(status.skippedCount, 1);

    verify(
      () => transferRepo.sendFilePaths(
        filePaths: const ['/sdcard/DCIM/new.jpg'],
        targetPeerIds: const ['pc-1'],
        backupRuleId: 'rule-1',
      ),
    ).called(1);
  });

  test('reports rejected status when PC has no enabled inbox rule', () async {
    const rule = AutoBackupRule(
      id: 'rule-2',
      label: 'Screenshots',
      localFolders: ['/sdcard/Pictures'],
      targetDeviceId: 'pc-1',
      targetDeviceName: 'Gaming-PC',
    );
    await repo.saveRule(rule);
    scanner.files = const [
      BackupCandidateFile(
        fullPath: '/sdcard/Pictures/s.png',
        relativePath: 's.png',
        fileName: 's.png',
        sizeBytes: 50,
        sha256: 'hash-s',
        modifiedAtMs: 1,
      ),
    ];

    transport.onSend = (env) {
      if (env.type == ProtocolConstants.eventBackupManifestReq) {
        Future.microtask(() {
          transport.pushIncoming(
            'pc-1',
            WireEnvelope(
              id: 'res-2',
              type: ProtocolConstants.eventBackupManifestRes,
              ts: 100,
              payload: const {
                'ruleId': 'rule-2',
                'accepted': false,
                'missingPaths': <String>[],
                'alreadyBackedUpCount': 0,
                'reason': 'No rule on PC.',
              },
            ),
          );
        });
      }
    };

    final result = await repo.runBackupNow('rule-2');
    expect(result, isA<ApiSuccess<AutoBackupStatus>>());
    expect(
      (result as ApiSuccess<AutoBackupStatus>).data.kind,
      AutoBackupStatusKind.rejected,
    );
  });
}
