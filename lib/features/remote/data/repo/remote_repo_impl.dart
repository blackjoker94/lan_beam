import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/peer_message_transport.dart';
import '../../../../core/platform/media_control_service.dart';
import '../../../../core/platform/power_control_service.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/protocol/wire_envelope.dart';
import '../../domain/entity/media_command.dart';
import '../../domain/entity/media_remote_state.dart';
import '../../domain/entity/power_timer_state.dart';
import '../../domain/repo/remote_repo.dart';

/// Concrete [RemoteRepo] bridging [PeerMessageTransport], [MediaControlService],
/// and [PowerTimerService].
///
/// In server mode (Windows PC), executes commands locally and broadcasts
/// authoritative `media.state` / `power.tick` updates to connected phones.
/// In client mode (Android), targets the explicitly selected PC strictly.
final class RemoteRepoImpl implements RemoteRepo {
  static const String localKey = 'local';

  final PeerMessageTransport _transport;
  final MediaControlService _mediaService;
  final PowerTimerService _powerTimerService;
  final bool isServerMode;
  final Duration statePollInterval;
  final DateTime Function() _now;
  final Uuid _uuid;

  final Map<String, RemoteMediaSnapshot> _mediaStates = {};
  final Map<String, PowerTimerSnapshot> _powerTimers = {};

  final StreamController<Map<String, RemoteMediaSnapshot>> _mediaController =
      StreamController<Map<String, RemoteMediaSnapshot>>.broadcast();
  final StreamController<Map<String, PowerTimerSnapshot>> _powerController =
      StreamController<Map<String, PowerTimerSnapshot>>.broadcast();

  StreamSubscription<IncomingPeerEnvelope>? _incomingSub;
  StreamSubscription<PowerTimerTick>? _powerTickSub;
  Timer? _pollTimer;
  bool _initialized = false;
  bool _disposed = false;
  bool _isPolling = false;

  RemoteRepoImpl({
    required this._transport,
    required this._mediaService,
    required this._powerTimerService,
    required this.isServerMode,
    this.statePollInterval = const Duration(seconds: 2),
    this._now = DateTime.now,
    this._uuid = const Uuid(),
  });

  @override
  Stream<Map<String, RemoteMediaSnapshot>> get mediaStatesStream =>
      _mediaController.stream;

  @override
  Stream<Map<String, PowerTimerSnapshot>> get powerTimersStream =>
      _powerController.stream;

  @override
  Map<String, RemoteMediaSnapshot> get currentMediaStates =>
      Map<String, RemoteMediaSnapshot>.unmodifiable(_mediaStates);

  @override
  Map<String, PowerTimerSnapshot> get currentPowerTimers =>
      Map<String, PowerTimerSnapshot>.unmodifiable(_powerTimers);

  @override
  Future<ApiResult<void>> initialize() async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Remote service disposed.'));
    }
    if (_initialized) return const ApiSuccess(null);

    try {
      await _incomingSub?.cancel();
      _incomingSub = _transport.incomingEnvelopes.listen(_handleIncoming);

      if (isServerMode) {
        final localState = await _mediaService.readMediaState();
        if (_disposed) {
          return const ApiFailure(PlatformFailure('Remote service disposed.'));
        }
        _setLocalMediaState(_mapMediaState(localState));

        await _powerTickSub?.cancel();
        _powerTickSub = _powerTimerService.tickStream.listen((tick) {
          final snap = _mapPowerTick(tick);
          _setLocalPowerTimer(snap);
          _broadcastPowerTick(snap);
        });
        _setLocalPowerTimer(_mapPowerTick(_powerTimerService.currentTick));

        _pollTimer?.cancel();
        _pollTimer = Timer.periodic(statePollInterval, (_) {
          unawaited(_pollLocalMediaIfObserved());
        });
      }

      _initialized = true;
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Failed to initialize remote control: $e'),
      );
    }
  }

  @override
  Future<ApiResult<void>> requestRemoteState({
    required String targetDeviceId,
  }) async {
    if (_isLocalTarget(targetDeviceId)) {
      final state = await _mediaService.readMediaState();
      if (_disposed) return const ApiSuccess(null);
      _setLocalMediaState(_mapMediaState(state));
      _setLocalPowerTimer(_mapPowerTick(_powerTimerService.currentTick));
      return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      targetDeviceId,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventMediaStateReq,
        ts: _now().millisecondsSinceEpoch,
      ),
    );
    if (!sent) {
      return const ApiFailure(
        NetworkFailure('Selected PC is not currently connected.'),
      );
    }
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> sendMediaCommand({
    required String targetDeviceId,
    required MediaAction action,
    int? volumePercent,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC to control.'));
    }

    final clampedVolume = action == MediaAction.volumeSet
        ? (volumePercent ?? 0).clamp(0, 100)
        : null;

    if (_isLocalTarget(trimmed)) {
      try {
        final updated = await _mediaService.executeCommand(
          action: action.wireValue,
          value: clampedVolume,
        );
        if (_disposed) return const ApiSuccess(null);
        final snap = _mapMediaState(updated);
        _setLocalMediaState(snap);
        _broadcastMediaState(snap);
        return const ApiSuccess(null);
      } catch (e) {
        return ApiFailure(PlatformFailure('Media command failed: $e'));
      }
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventMediaCommand,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'action': action.wireValue,
          'value': ?clampedVolume,
        },
      ),
    );
    if (!sent) {
      return const ApiFailure(
        NetworkFailure('Selected PC is not currently connected.'),
      );
    }

    // Optimistically reflect volume changes smoothly while dragging slider.
    if (action == MediaAction.volumeSet && clampedVolume != null) {
      final prev = _mediaStates[trimmed] ?? const RemoteMediaSnapshot();
      _mediaStates[trimmed] = prev.copyWith(
        volumePercent: clampedVolume,
        isMuted: clampedVolume == 0 ? prev.isMuted : false,
      );
      _emitMedia();
    }
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> schedulePowerTimer({
    required String targetDeviceId,
    required PowerMode mode,
    required int durationSec,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a target PC first.'));
    }
    if (durationSec < 1 ||
        durationSec > ProtocolConstants.maxPowerTimerSeconds) {
      return const ApiFailure(
        ValidationFailure('Timer duration must be between 1 and 1440 minutes.'),
      );
    }

    if (_isLocalTarget(trimmed)) {
      _powerTimerService.schedule(
        mode: mode == PowerMode.sleep
            ? SystemPowerMode.sleep
            : SystemPowerMode.shutdown,
        durationSec: durationSec,
      );
      return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventPowerSchedule,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'mode': mode.wireValue,
          'durationSec': durationSec,
        },
      ),
    );
    if (!sent) {
      return const ApiFailure(
        NetworkFailure('Selected PC is not currently connected.'),
      );
    }
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> cancelPowerTimer({
    required String targetDeviceId,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a target PC first.'));
    }

    if (_isLocalTarget(trimmed)) {
      _powerTimerService.cancel();
      return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventPowerCancel,
        ts: _now().millisecondsSinceEpoch,
      ),
    );
    if (!sent) {
      return const ApiFailure(
        NetworkFailure('Selected PC is not currently connected.'),
      );
    }
    return const ApiSuccess(null);
  }

  bool _isLocalTarget(String targetDeviceId) =>
      isServerMode &&
      (targetDeviceId == localKey ||
          targetDeviceId == _transport.localDeviceId);

  void _handleIncoming(IncomingPeerEnvelope incoming) {
    if (_disposed) return;
    switch (incoming.envelope.type) {
      case ProtocolConstants.eventMediaCommand:
        if (isServerMode) {
          unawaited(_handleIncomingMediaCommand(incoming));
        }
      case ProtocolConstants.eventMediaStateReq:
        if (isServerMode) {
          unawaited(_handleIncomingStateReq(incoming.peerDeviceId));
        }
      case ProtocolConstants.eventMediaState:
        _handleIncomingMediaState(incoming);
      case ProtocolConstants.eventPowerSchedule:
        if (isServerMode) {
          _handleIncomingPowerSchedule(incoming);
        }
      case ProtocolConstants.eventPowerCancel:
        if (isServerMode) {
          _powerTimerService.cancel();
        }
      case ProtocolConstants.eventPowerTick:
        _handleIncomingPowerTick(incoming);
      default:
        break;
    }
  }

  Future<void> _handleIncomingMediaCommand(
    IncomingPeerEnvelope incoming,
  ) async {
    final payload = incoming.envelope.payload;
    final action = MediaAction.tryParse(payload['action'] as String?);
    if (action == null) return;

    final rawValue = payload['value'];
    final int? value = rawValue is num
        ? rawValue.round().clamp(0, 100)
        : null;

    try {
      final updated = await _mediaService.executeCommand(
        action: action.wireValue,
        value: value,
      );
      if (_disposed) return;
      final snap = _mapMediaState(updated);
      _setLocalMediaState(snap);
      _broadcastMediaState(snap);
    } catch (_) {
      // Best-effort execution; never crash the WSS listener.
    }
  }

  Future<void> _handleIncomingStateReq(String peerDeviceId) async {
    final state = await _mediaService.readMediaState();
    if (_disposed) return;
    final snap = _mapMediaState(state);
    _setLocalMediaState(snap);
    _transport.sendToPeer(peerDeviceId, _buildMediaStateEnvelope(snap));
    _transport.sendToPeer(
      peerDeviceId,
      _buildPowerTickEnvelope(_mapPowerTick(_powerTimerService.currentTick)),
    );
  }

  void _handleIncomingMediaState(IncomingPeerEnvelope incoming) {
    final payload = incoming.envelope.payload;
    final rawVol = payload['volumePercent'];
    final rawMuted = payload['isMuted'];
    final rawName = payload['activePlayerName'];
    final rawTitle = payload['activePlayerTitle'];
    final rawKind = payload['playerKind'];

    _mediaStates[incoming.peerDeviceId] = RemoteMediaSnapshot(
      volumePercent: rawVol is num ? rawVol.round().clamp(0, 100) : 0,
      isMuted: rawMuted == true,
      activePlayerName: rawName is String && rawName.trim().isNotEmpty
          ? rawName.trim()
          : 'System Audio',
      activePlayerTitle: rawTitle is String ? rawTitle : '',
      playerKind: rawKind is String ? rawKind : 'unknown',
    );
    _emitMedia();
  }

  void _handleIncomingPowerSchedule(IncomingPeerEnvelope incoming) {
    final payload = incoming.envelope.payload;
    final mode = SystemPowerMode.tryParse(payload['mode'] as String?);
    final duration = payload['durationSec'];
    if (mode == null ||
        duration is! int ||
        duration < 1 ||
        duration > ProtocolConstants.maxPowerTimerSeconds) {
      return;
    }
    _powerTimerService.schedule(mode: mode, durationSec: duration);
  }

  void _handleIncomingPowerTick(IncomingPeerEnvelope incoming) {
    final payload = incoming.envelope.payload;
    final active = payload['active'] == true;
    final mode = PowerMode.tryParse(payload['mode'] as String?);
    final remaining = payload['remainingSec'];
    final endsAtMs = payload['endsAtMs'];

    _powerTimers[incoming.peerDeviceId] = PowerTimerSnapshot(
      active: active && mode != null,
      mode: active ? mode : null,
      remainingSec: remaining is int && remaining > 0 ? remaining : 0,
      endsAtMs: endsAtMs is int ? endsAtMs : null,
    );
    _emitPower();
  }

  Future<void> _pollLocalMediaIfObserved() async {
    if (_disposed || _isPolling || !isServerMode) return;
    if (_transport.onlinePeerIds.isEmpty) return;

    _isPolling = true;
    try {
      final local = await _mediaService.readMediaState();
      if (_disposed) return;
      final snap = _mapMediaState(local);
      if (_mediaStates[localKey] != snap) {
        _setLocalMediaState(snap);
        _broadcastMediaState(snap);
      }
    } catch (_) {
      // Ignore transient OS polling errors.
    } finally {
      _isPolling = false;
    }
  }

  RemoteMediaSnapshot _mapMediaState(LocalMediaState state) =>
      RemoteMediaSnapshot(
        volumePercent: state.volumePercent,
        isMuted: state.isMuted,
        activePlayerName: state.activePlayerName,
        activePlayerTitle: state.activePlayerTitle,
        playerKind: state.playerKind.name,
      );

  PowerTimerSnapshot _mapPowerTick(PowerTimerTick tick) => PowerTimerSnapshot(
    active: tick.active,
    mode: tick.mode == SystemPowerMode.sleep
        ? PowerMode.sleep
        : tick.mode == SystemPowerMode.shutdown
        ? PowerMode.shutdown
        : null,
    remainingSec: tick.remainingSec,
    endsAtMs: tick.endsAtMs,
  );

  void _setLocalMediaState(RemoteMediaSnapshot snap) {
    _mediaStates[localKey] = snap;
    final selfId = _transport.localDeviceId;
    if (selfId.isNotEmpty) {
      _mediaStates[selfId] = snap;
    }
    _emitMedia();
  }

  void _setLocalPowerTimer(PowerTimerSnapshot snap) {
    _powerTimers[localKey] = snap;
    final selfId = _transport.localDeviceId;
    if (selfId.isNotEmpty) {
      _powerTimers[selfId] = snap;
    }
    _emitPower();
  }

  WireEnvelope _buildMediaStateEnvelope(RemoteMediaSnapshot snap) =>
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventMediaState,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'volumePercent': snap.volumePercent,
          'isMuted': snap.isMuted,
          'activePlayerName': snap.activePlayerName,
          'activePlayerTitle': snap.activePlayerTitle,
          'playerKind': snap.playerKind,
        },
      );

  WireEnvelope _buildPowerTickEnvelope(PowerTimerSnapshot snap) => WireEnvelope(
    id: _uuid.v4(),
    type: ProtocolConstants.eventPowerTick,
    ts: _now().millisecondsSinceEpoch,
    payload: {
      'active': snap.active,
      'mode': ?snap.mode?.wireValue,
      'remainingSec': snap.remainingSec,
      'endsAtMs': ?snap.endsAtMs,
    },
  );

  void _broadcastMediaState(RemoteMediaSnapshot snap) {
    if (_transport.onlinePeerIds.isEmpty) return;
    _transport.broadcastToOnlinePeers(_buildMediaStateEnvelope(snap));
  }

  void _broadcastPowerTick(PowerTimerSnapshot snap) {
    if (_transport.onlinePeerIds.isEmpty) return;
    _transport.broadcastToOnlinePeers(_buildPowerTickEnvelope(snap));
  }

  void _emitMedia() {
    if (!_disposed && !_mediaController.isClosed) {
      _mediaController.add(currentMediaStates);
    }
  }

  void _emitPower() {
    if (!_disposed && !_powerController.isClosed) {
      _powerController.add(currentPowerTimers);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    await _incomingSub?.cancel();
    await _powerTickSub?.cancel();
    _incomingSub = null;
    _powerTickSub = null;
    await _powerTimerService.dispose();
    _mediaStates.clear();
    _powerTimers.clear();
    if (!_mediaController.isClosed) await _mediaController.close();
    if (!_powerController.isClosed) await _powerController.close();
  }
}
