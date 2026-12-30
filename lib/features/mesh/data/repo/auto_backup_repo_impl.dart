import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/peer_message_transport.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/protocol/wire_envelope.dart';
import '../../../transfer/domain/repo/transfer_repo.dart';
import '../../domain/entity/auto_backup_models.dart';
import '../../domain/repo/auto_backup_repo.dart';
import '../datasource/auto_backup_prefs_datasource.dart';
import '../datasource/backup_file_scanner.dart';

/// Concrete [AutoBackupRepo] driving incremental SHA-256 manifest negotiation
/// (`backup.manifest_req` → `backup.manifest_res`) and streaming missing files
/// via [TransferRepo.sendFilePaths] with `backupRuleId`.
final class AutoBackupRepoImpl implements AutoBackupRepo {
  static const Duration _manifestTimeout = Duration(seconds: 10);

  final PeerMessageTransport _transport;
  final TransferRepo _transferRepo;
  final AutoBackupPrefsDataSource _prefs;
  final BackupFileScanner _scanner;
  final DateTime Function() _now;
  final Uuid _uuid;

  List<AutoBackupRule> _rules = [];
  AutoBackupStatus _status = const AutoBackupStatus();
  bool _initialized = false;
  bool _disposed = false;

  StreamSubscription<IncomingPeerEnvelope>? _incomingSub;
  final Map<String, Completer<Map<String, Object?>>> _pendingManifests = {};

  final StreamController<List<AutoBackupRule>> _rulesController =
      StreamController<List<AutoBackupRule>>.broadcast();
  final StreamController<AutoBackupStatus> _statusController =
      StreamController<AutoBackupStatus>.broadcast();

  AutoBackupRepoImpl({
    required this._transport,
    required this._transferRepo,
    required this._prefs,
    required this._scanner,
    this._now = DateTime.now,
    this._uuid = const Uuid(),
  });

  @override
  Stream<List<AutoBackupRule>> get rulesStream => _rulesController.stream;

  @override
  Stream<AutoBackupStatus> get statusStream => _statusController.stream;

  @override
  List<AutoBackupRule> get currentRules => List.unmodifiable(_rules);

  @override
  AutoBackupStatus get currentStatus => _status;

  @override
  Future<ApiResult<void>> initialize() async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Auto-Backup service disposed.'));
    }
    if (_initialized) return const ApiSuccess(null);

    try {
      _rules = List.of(await _prefs.loadRules());
      if (_disposed) {
        return const ApiFailure(
          PlatformFailure('Auto-Backup service disposed.'),
        );
      }
      await _incomingSub?.cancel();
      _incomingSub = _transport.incomingEnvelopes.listen(_handleIncoming);
      _initialized = true;
      _emitRules();
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(PlatformFailure('Failed to load backup rules: $e'));
    }
  }

  @override
  Future<ApiResult<AutoBackupRule>> saveRule(AutoBackupRule rule) async {
    if (rule.targetDeviceId.trim().isEmpty || rule.localFolders.isEmpty) {
      return const ApiFailure(
        ValidationFailure('Select a target PC and at least one folder.'),
      );
    }
    final normalized = rule.id.isEmpty ? rule.copyWith(id: _uuid.v4()) : rule;
    final idx = _rules.indexWhere((r) => r.id == normalized.id);
    if (idx >= 0) {
      _rules[idx] = normalized;
    } else {
      if (_rules.length >= ProtocolConstants.maxSyncRules) {
        return const ApiFailure(
          ValidationFailure('Maximum number of backup rules reached.'),
        );
      }
      _rules.add(normalized);
    }
    await _prefs.saveRules(_rules);
    _emitRules();
    return ApiSuccess(normalized);
  }

  @override
  Future<ApiResult<AutoBackupRule>> toggleRule(
    String ruleId,
    bool enabled,
  ) async {
    final idx = _rules.indexWhere((r) => r.id == ruleId);
    if (idx < 0) {
      return const ApiFailure(ValidationFailure('Backup rule not found.'));
    }
    final updated = _rules[idx].copyWith(enabled: enabled);
    _rules[idx] = updated;
    await _prefs.saveRules(_rules);
    _emitRules();
    return ApiSuccess(updated);
  }

  @override
  Future<ApiResult<void>> removeRule(String ruleId) async {
    _rules.removeWhere((r) => r.id == ruleId);
    await _prefs.saveRules(_rules);
    _emitRules();
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<AutoBackupStatus>> runBackupNow(String ruleId) async {
    final idx = _rules.indexWhere((r) => r.id == ruleId);
    if (idx < 0) {
      return const ApiFailure(ValidationFailure('Backup rule not found.'));
    }
    final rule = _rules[idx];
    if (!_transport.onlinePeerIds.contains(rule.targetDeviceId)) {
      const err = NetworkFailure('Target PC is offline.');
      _emitStatus(
        AutoBackupStatus(
          kind: AutoBackupStatusKind.error,
          ruleId: rule.id,
          message: err.message,
        ),
      );
      return const ApiFailure(err);
    }

    _emitStatus(
      AutoBackupStatus(
        kind: AutoBackupStatusKind.scanning,
        ruleId: rule.id,
        message: 'Scanning ${rule.label}…',
      ),
    );

    final candidates = await _scanner.scanFolders(rule.localFolders);
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Auto-Backup service disposed.'));
    }
    if (candidates.isEmpty) {
      final done = AutoBackupStatus(
        kind: AutoBackupStatusKind.completed,
        ruleId: rule.id,
        message: 'No files found in ${rule.label}.',
      );
      _emitStatus(done);
      return ApiSuccess(done);
    }

    final completer = Completer<Map<String, Object?>>();
    _pendingManifests[rule.id] = completer;
    final req = WireEnvelope(
      id: _uuid.v4(),
      type: ProtocolConstants.eventBackupManifestReq,
      ts: _now().millisecondsSinceEpoch,
      payload: {
        'ruleId': rule.id,
        'folderLabel': rule.label,
        'files': candidates
            .take(ProtocolConstants.maxBackupManifestFiles)
            .map((f) => f.toManifestJson())
            .toList(growable: false),
      },
    );

    final sent = _transport.sendToPeer(rule.targetDeviceId, req);
    if (!sent) {
      _pendingManifests.remove(rule.id);
      const err = NetworkFailure('Failed to send backup manifest to PC.');
      _emitStatus(
        AutoBackupStatus(
          kind: AutoBackupStatusKind.error,
          ruleId: rule.id,
          message: err.message,
        ),
      );
      return const ApiFailure(err);
    }

    Map<String, Object?> response;
    try {
      response = await completer.future.timeout(_manifestTimeout);
    } on TimeoutException {
      _pendingManifests.remove(rule.id);
      const err = NetworkFailure('Timed out waiting for PC backup response.');
      _emitStatus(
        AutoBackupStatus(
          kind: AutoBackupStatusKind.error,
          ruleId: rule.id,
          message: err.message,
        ),
      );
      return const ApiFailure(err);
    }

    final accepted = (response['accepted'] as bool?) ?? false;
    if (!accepted) {
      final reason =
          (response['reason'] as String?) ??
          'Enable an Auto-Backup inbox rule for this phone on the PC.';
      final rejected = AutoBackupStatus(
        kind: AutoBackupStatusKind.rejected,
        ruleId: rule.id,
        message: reason,
      );
      _emitStatus(rejected);
      return ApiSuccess(rejected);
    }

    final rawMissing = response['missingPaths'];
    final missingRel = rawMissing is List
        ? rawMissing.whereType<String>().toSet()
        : <String>{};
    final skippedCount =
        (response['alreadyBackedUpCount'] as num?)?.toInt() ?? 0;

    final missingFullPaths = candidates
        .where((c) => missingRel.contains(c.relativePath))
        .map((c) => c.fullPath)
        .toList(growable: false);

    if (missingFullPaths.isEmpty) {
      final updated = rule.copyWith(
        skippedCount: skippedCount,
        lastSyncAt: _now(),
      );
      _rules[idx] = updated;
      await _prefs.saveRules(_rules);
      _emitRules();
      final status = AutoBackupStatus(
        kind: AutoBackupStatusKind.completed,
        ruleId: rule.id,
        backedUpCount: 0,
        skippedCount: skippedCount,
        message: 'Up to date ($skippedCount skipped).',
      );
      _emitStatus(status);
      _sendStatus(rule, 'completed', 0, skippedCount, status.message);
      return ApiSuccess(status);
    }

    _emitStatus(
      AutoBackupStatus(
        kind: AutoBackupStatusKind.syncing,
        ruleId: rule.id,
        backedUpCount: missingFullPaths.length,
        skippedCount: skippedCount,
        message: 'Backing up ${missingFullPaths.length} new file(s)…',
      ),
    );

    final rawMatchedRuleId = (response['matchedRuleId'] as String?)?.trim();
    final effectiveRuleId =
        (rawMatchedRuleId != null && rawMatchedRuleId.isNotEmpty)
        ? rawMatchedRuleId
        : rule.id;

    final sendResult = await _transferRepo.sendFilePaths(
      filePaths: missingFullPaths,
      targetPeerIds: [rule.targetDeviceId],
      backupRuleId: effectiveRuleId,
    );
    switch (sendResult) {
      case ApiFailure(:final failure):
        final status = AutoBackupStatus(
          kind: AutoBackupStatusKind.error,
          ruleId: rule.id,
          message: failure.message,
        );
        _emitStatus(status);
        _sendStatus(rule, 'error', 0, skippedCount, failure.message);
        return ApiFailure(failure);
      case ApiSuccess(:final data):
        final updated = rule.copyWith(
          backedUpCount: rule.backedUpCount + data,
          skippedCount: skippedCount,
          lastSyncAt: _now(),
        );
        _rules[idx] = updated;
        await _prefs.saveRules(_rules);
        _emitRules();
        final status = AutoBackupStatus(
          kind: AutoBackupStatusKind.completed,
          ruleId: rule.id,
          backedUpCount: data,
          skippedCount: skippedCount,
          message: 'Queued $data new · $skippedCount skipped',
        );
        _emitStatus(status);
        _sendStatus(rule, 'completed', data, skippedCount, status.message);
        return ApiSuccess(status);
    }
  }

  void _sendStatus(
    AutoBackupRule rule,
    String status,
    int backedUp,
    int skipped,
    String message,
  ) {
    final env = WireEnvelope(
      id: _uuid.v4(),
      type: ProtocolConstants.eventBackupStatus,
      ts: _now().millisecondsSinceEpoch,
      payload: {
        'ruleId': rule.id,
        'status': status,
        'backedUpCount': backedUp,
        'skippedCount': skipped,
        'pendingCount': 0,
        'lastSyncAtMs': _now().millisecondsSinceEpoch,
        'message': message,
      },
    );
    _transport.sendToPeer(rule.targetDeviceId, env);
  }

  void _handleIncoming(IncomingPeerEnvelope incoming) {
    if (incoming.envelope.type != ProtocolConstants.eventBackupManifestRes) {
      return;
    }
    final payload = incoming.envelope.payload;
    final ruleId = (payload['ruleId'] as String?)?.trim() ?? '';
    final completer = _pendingManifests.remove(ruleId);
    if (completer != null && !completer.isCompleted) {
      completer.complete(payload);
    }
  }

  void _emitRules() {
    if (!_disposed && !_rulesController.isClosed) {
      _rulesController.add(List.unmodifiable(_rules));
    }
  }

  void _emitStatus(AutoBackupStatus status) {
    _status = status;
    if (!_disposed && !_statusController.isClosed) {
      _statusController.add(status);
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _incomingSub?.cancel();
    for (final c in _pendingManifests.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('Disposed'));
      }
    }
    _pendingManifests.clear();
    await _rulesController.close();
    await _statusController.close();
  }
}
