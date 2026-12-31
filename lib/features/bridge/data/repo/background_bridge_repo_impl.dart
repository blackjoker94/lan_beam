import 'dart:async';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/platform/background_bridge_service.dart';
import '../../../capture/domain/repo/capture_repo.dart';
import '../../../clipboard/domain/entity/beam_target.dart';
import '../../../clipboard/domain/repo/clipboard_repo.dart';
import '../../../hud/domain/repo/hud_repo.dart';
import '../../../input/domain/entity/trackpad_input_models.dart';
import '../../../input/domain/repo/input_repo.dart';
import '../../../pairing/domain/entity/peer_session_status.dart';
import '../../../pairing/domain/repo/pairing_repo.dart';
import '../../../remote/domain/entity/media_command.dart';
import '../../../remote/domain/entity/media_remote_state.dart';
import '../../../remote/domain/repo/remote_repo.dart';
import '../../domain/entity/background_bridge_models.dart';
import '../../domain/repo/background_bridge_repo.dart';
import '../datasource/background_bridge_prefs_datasource.dart';

/// Concrete [BackgroundBridgeRepo] synchronizing the Android Foreground Service,
/// lock-screen `MediaSession`, hardware volume rocker, Quick Settings tiles,
/// and tactile Wake PC Screen action across existing feature repositories.
final class BackgroundBridgeRepoImpl implements BackgroundBridgeRepo {
  final BackgroundBridgeService _bridgeService;
  final BackgroundBridgePrefsDataSource _prefs;
  final PairingRepo _pairingRepo;
  final RemoteRepo _remoteRepo;
  final CaptureRepo _captureRepo;
  final InputRepo _inputRepo;
  final ClipboardRepo _clipboardRepo;
  final HudRepo _hudRepo;
  final bool isAndroidMode;
  final Duration coldStartConnectTimeout;

  BackgroundBridgeSettings _settings = const BackgroundBridgeSettings();
  BackgroundBridgeStatus _status = const BackgroundBridgeStatus();

  final StreamController<BackgroundBridgeSettings> _settingsCtrl =
      StreamController<BackgroundBridgeSettings>.broadcast();
  final StreamController<BackgroundBridgeStatus> _statusCtrl =
      StreamController<BackgroundBridgeStatus>.broadcast();

  StreamSubscription<List<PeerSessionState>>? _sessionsSub;
  StreamSubscription<String?>? _activeTargetSub;
  StreamSubscription<Map<String, RemoteMediaSnapshot>>? _mediaSub;
  StreamSubscription<bool>? _pcAudioSub;
  StreamSubscription<BackgroundBridgeCommand>? _commandsSub;

  List<PeerSessionState> _sessions = const [];
  String? _activeTargetId;
  Map<String, RemoteMediaSnapshot> _mediaByDevice = const {};
  bool _isPrivateListening = false;
  int? _optimisticVolume;
  bool _hasSeenPeerStreamEmission = false;
  bool _hasSyncedNativeOnce = false;
  bool _initialized = false;
  bool _disposed = false;

  BackgroundBridgeRepoImpl({
    required this._bridgeService,
    required this._prefs,
    required this._pairingRepo,
    required this._remoteRepo,
    required this._captureRepo,
    required this._inputRepo,
    required this._clipboardRepo,
    required this._hudRepo,
    required this.isAndroidMode,
    this.coldStartConnectTimeout = Duration.zero,
  });

  @override
  Stream<BackgroundBridgeSettings> get settingsStream => _settingsCtrl.stream;

  @override
  Stream<BackgroundBridgeStatus> get statusStream => _statusCtrl.stream;

  @override
  BackgroundBridgeSettings get currentSettings => _settings;

  @override
  BackgroundBridgeStatus get currentStatus => _status;

  @override
  Future<ApiResult<void>> initialize() async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Background bridge disposed.'));
    }
    if (_initialized) return const ApiSuccess(null);

    try {
      _settings = await _prefs.loadSettings();
      if (_disposed) {
        return const ApiFailure(PlatformFailure('Background bridge disposed.'));
      }

      final notifGranted = await _bridgeService.getNotificationPermission();
      final sessionsRes = await _pairingRepo.getPeerSessions();
      if (sessionsRes case ApiSuccess(:final data)) {
        _sessions = data;
        for (final s in data) {
          if (s.isActiveTarget) {
            _activeTargetId = s.device.deviceId;
            break;
          }
        }
      }
      _mediaByDevice = _remoteRepo.currentMediaStates;
      _isPrivateListening = _captureRepo.isPcAudioActive;

      _status = _status.copyWith(
        notificationPermissionGranted: notifGranted,
        isPrivateListening: _isPrivateListening,
      );

      await _sessionsSub?.cancel();
      _sessionsSub = _pairingRepo.peerSessionsStream.listen((sessions) {
        _hasSeenPeerStreamEmission = true;
        _sessions = sessions;
        unawaited(_syncNativeBridge());
      });

      await _activeTargetSub?.cancel();
      _activeTargetSub = _pairingRepo.activeTargetDeviceIdStream.listen((
        targetId,
      ) {
        _activeTargetId = targetId;
        _optimisticVolume = null;
        unawaited(_syncNativeBridge());
      });

      await _mediaSub?.cancel();
      _mediaSub = _remoteRepo.mediaStatesStream.listen((map) {
        _mediaByDevice = map;
        _optimisticVolume = null;
        unawaited(_syncNativeBridge());
      });

      await _pcAudioSub?.cancel();
      _pcAudioSub = _captureRepo.pcAudioActiveStream.listen((active) {
        _isPrivateListening = active;
        unawaited(_syncNativeBridge());
      });

      await _commandsSub?.cancel();
      _commandsSub = _bridgeService.commandsStream.listen((cmd) {
        unawaited(_handleCommand(cmd));
      });

      _initialized = true;
      _emitSettings();
      await _syncNativeBridge();
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Failed to initialize Background Bridge: $e'),
      );
    }
  }

  PeerSessionState? get _activeSession {
    if (_sessions.isEmpty) return null;
    if (_activeTargetId != null) {
      for (final s in _sessions) {
        if (s.device.deviceId == _activeTargetId) return s;
      }
    }
    return _sessions.first;
  }

  @override
  Future<ApiResult<void>> updateSettings(
    BackgroundBridgeSettings settings,
  ) async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Background bridge disposed.'));
    }
    final previous = _settings;
    _settings = settings;
    _emitSettings();
    try {
      await _prefs.saveSettings(settings);
      await _syncNativeBridge();
      return const ApiSuccess(null);
    } catch (e) {
      _settings = previous;
      _emitSettings();
      return ApiFailure(PlatformFailure('Could not save bridge settings: $e'));
    }
  }

  @override
  Future<ApiResult<bool>> requestNotificationPermission() async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Background bridge disposed.'));
    }
    try {
      final granted = await _bridgeService.requestNotificationPermission();
      _status = _status.copyWith(notificationPermissionGranted: granted);
      _emitStatus();
      if (granted) {
        await _syncNativeBridge();
      }
      return ApiSuccess(granted);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Could not request notification permission: $e'),
      );
    }
  }

  @override
  Future<ApiResult<void>> openBatteryOptimizationSettings() async {
    try {
      await _bridgeService.openBatteryOptimizationSettings();
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Could not open battery settings: $e'),
      );
    }
  }

  @override
  Future<ApiResult<bool>> moveToBackground() async {
    try {
      final moved = await _bridgeService.moveToBackground();
      return ApiSuccess(moved);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Could not move app to background: $e'),
      );
    }
  }

  @override
  Future<ApiResult<void>> wakePcScreenWithVibrate(String targetDeviceId) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC first.'));
    }
    await _bridgeService.triggerWakeVibrate();
    PeerSessionState? match;
    for (final s in _sessions) {
      if (s.device.deviceId == trimmed) {
        match = s;
        break;
      }
    }
    if (match != null &&
        !match.isOnline &&
        (match.device.macAddress?.isNotEmpty ?? false)) {
      final wolRes = await _hudRepo.wakeDevice(
        macAddress: match.device.macAddress!,
        lastKnownHost: match.device.lastKnownHost,
      );
      return switch (wolRes) {
        ApiSuccess() => () {
          _setLastAction('Sent WoL to ${match!.device.deviceName}');
          return const ApiSuccess<void>(null);
        }(),
        ApiFailure(:final failure) => ApiFailure<void>(failure),
      };
    }
    final result = await _inputRepo.sendMovieHotkey(
      targetDeviceId: trimmed,
      hotkey: InputMovieHotkey.screenWake,
    );
    if (result is ApiSuccess) {
      _setLastAction('Sent Wake Screen pulse');
    }
    return result;
  }

  Future<PeerSessionState?> _resolveSessionForCommand() async {
    final current = _activeSession;
    if (coldStartConnectTimeout <= Duration.zero) return current;
    if (current != null && current.isOnline) return current;
    if (_hasSeenPeerStreamEmission &&
        current != null &&
        current.status != PeerConnectionStatus.connecting) {
      return current;
    }

    final completer = Completer<void>();
    Timer? timer;
    StreamSubscription<List<PeerSessionState>>? sub;

    void finish() {
      if (!completer.isCompleted) completer.complete();
    }

    try {
      sub = _pairingRepo.peerSessionsStream.listen((sessions) {
        _hasSeenPeerStreamEmission = true;
        _sessions = sessions;
        final next = _activeSession;
        if (_disposed ||
            (next != null && next.isOnline) ||
            (next != null &&
                next.status != PeerConnectionStatus.connecting)) {
          finish();
        }
      });
      timer = Timer(coldStartConnectTimeout, finish);
      await completer.future;
    } finally {
      timer?.cancel();
      await sub?.cancel();
    }
    return _disposed ? null : _activeSession;
  }

  Future<void> _handleCommand(BackgroundBridgeCommand command) async {
    if (_disposed) return;

    switch (command) {
      case BridgeMediaPlayPauseCommand():
        final active = await _resolveSessionForCommand();
        if (_disposed) return;
        final targetId = active?.device.deviceId;
        if (targetId == null) return;
        await _remoteRepo.sendMediaCommand(
          targetDeviceId: targetId,
          action: MediaAction.playPause,
        );
        _setLastAction('Play/Pause');
      case BridgeMediaSeekBackCommand():
        final active = await _resolveSessionForCommand();
        if (_disposed) return;
        final targetId = active?.device.deviceId;
        if (targetId == null) return;
        await _remoteRepo.sendMediaCommand(
          targetDeviceId: targetId,
          action: MediaAction.seekBack,
        );
        _setLastAction('Seek -5s');
      case BridgeMediaSeekForwardCommand():
        final active = await _resolveSessionForCommand();
        if (_disposed) return;
        final targetId = active?.device.deviceId;
        if (targetId == null) return;
        await _remoteRepo.sendMediaCommand(
          targetDeviceId: targetId,
          action: MediaAction.seekForward,
        );
        _setLastAction('Seek +5s');
      case BridgeMediaMuteToggleCommand():
        final active = await _resolveSessionForCommand();
        if (_disposed) return;
        final targetId = active?.device.deviceId;
        if (targetId == null) return;
        await _remoteRepo.sendMediaCommand(
          targetDeviceId: targetId,
          action: MediaAction.muteToggle,
        );
        _setLastAction('Toggled Mute');
      case BridgeVolumeSetCommand(:final volumePercent):
        final active = await _resolveSessionForCommand();
        if (_disposed) return;
        final targetId = active?.device.deviceId;
        if (targetId == null) return;
        final clamped = volumePercent.clamp(0, 100);
        _optimisticVolume = clamped;
        await _remoteRepo.sendMediaCommand(
          targetDeviceId: targetId,
          action: MediaAction.volumeSet,
          volumePercent: clamped,
        );
        _setLastAction('Volume $clamped%');
        await _syncNativeBridge();
      case BridgeVolumeStepCommand(:final deltaPercent):
        final active = await _resolveSessionForCommand();
        if (_disposed) return;
        final targetId = active?.device.deviceId;
        if (targetId == null) return;
        final currentVol =
            _optimisticVolume ??
            _mediaByDevice[targetId]?.volumePercent ??
            50;
        final next = (currentVol + deltaPercent).clamp(0, 100);
        _optimisticVolume = next;
        await _remoteRepo.sendMediaCommand(
          targetDeviceId: targetId,
          action: MediaAction.volumeSet,
          volumePercent: next,
        );
        _setLastAction('Volume $next%');
        await _syncNativeBridge();
      case BridgeTogglePrivateListenCommand():
        if (_isPrivateListening) {
          await _captureRepo.stopPcAudioListen();
          _setLastAction('Private Listening stopped');
        } else {
          final active = await _resolveSessionForCommand();
          if (_disposed) return;
          final targetId = active?.device.deviceId;
          if (targetId != null && active?.isOnline == true) {
            await _captureRepo.startPcAudioListen(targetId);
            _setLastAction('Private Listening toggled');
          }
        }
      case BridgeStopPrivateListenCommand():
        await _captureRepo.stopPcAudioListen();
        _setLastAction('Private Listening stopped');
      case BridgeWakeScreenCommand():
        final active = await _resolveSessionForCommand();
        if (_disposed) return;
        final targetId = active?.device.deviceId;
        if (targetId == null) return;
        await wakePcScreenWithVibrate(targetId);
      case BridgeWakePcOrScreenCommand():
        final active = await _resolveSessionForCommand();
        if (_disposed || active == null) return;
        if (active.isOnline) {
          await _inputRepo.sendMovieHotkey(
            targetDeviceId: active.device.deviceId,
            hotkey: InputMovieHotkey.screenWake,
          );
          _setLastAction('Woke ${active.device.deviceName} screen');
        } else if (active.device.macAddress?.isNotEmpty ?? false) {
          await _hudRepo.wakeDevice(
            macAddress: active.device.macAddress!,
            lastKnownHost: active.device.lastKnownHost,
          );
          _setLastAction('Sent WoL to ${active.device.deviceName}');
        }
      case BridgeBeamClipboardCommand():
        final readRes = await _clipboardRepo.readLocalClipboard();
        final active = await _resolveSessionForCommand();
        if (_disposed) return;
        final targetId = active?.device.deviceId;
        if (targetId == null) return;
        if (readRes case ApiSuccess(:final data)
            when data != null && data.trim().isNotEmpty) {
          await _clipboardRepo.pushClipboard(
            text: data,
            target: ActivePeerTarget(deviceIdOverride: targetId),
          );
          _setLastAction('Beamed clipboard');
        } else {
          final imgRes = await _clipboardRepo.pushClipboardImage(
            target: ActivePeerTarget(deviceIdOverride: targetId),
          );
          if (imgRes is ApiSuccess) {
            _setLastAction('Beamed clipboard image');
          }
        }
      case BridgeStopServiceCommand():
        if (_isPrivateListening) {
          await _captureRepo.stopPcAudioListen();
          _isPrivateListening = false;
        }
        if (_settings.keepAliveEnabled) {
          await updateSettings(_settings.copyWith(keepAliveEnabled: false));
        } else {
          await _syncNativeBridge();
        }
        _setLastAction('Bridge stopped');
      case BridgeRefreshPermissionsCommand():
        final granted = await _bridgeService.getNotificationPermission();
        if (_disposed) return;
        if (granted != _status.notificationPermissionGranted) {
          _status = _status.copyWith(notificationPermissionGranted: granted);
          _emitStatus();
          if (granted) {
            await _syncNativeBridge();
          }
        }
    }
  }

  Future<void> _syncNativeBridge() async {
    if (_disposed) return;
    final active = _activeSession;
    final targetId = active?.device.deviceId;
    final pcName = active?.device.deviceName ?? 'LanBeam';
    final isOnline = active?.isOnline ?? false;
    final media = targetId != null ? _mediaByDevice[targetId] : null;
    final volume = _optimisticVolume ?? media?.volumePercent ?? 50;

    final shouldRun =
        isAndroidMode &&
        ((_settings.keepAliveEnabled && _sessions.isNotEmpty) ||
            _isPrivateListening);

    bool running = false;
    if (shouldRun) {
      running = await _bridgeService.startOrUpdateBridge(
        activePcName: pcName,
        isPcOnline: isOnline,
        playerName: media?.activePlayerName ?? 'PC Media',
        playerTitle: media?.activePlayerTitle ?? 'Ready',
        volumePercent: volume,
        isMuted: media?.isMuted ?? false,
        isPrivateListening: _isPrivateListening,
        lockScreenMediaEnabled: _settings.lockScreenRemoteEnabled,
        volumeRockerControlsPc: _settings.volumeRockerControlsPc,
      );
      _hasSyncedNativeOnce = true;
    } else if (isAndroidMode) {
      await _bridgeService.syncRuntimeState(
        activePcName: pcName,
        isPcOnline: isOnline,
        playerName: media?.activePlayerName ?? 'PC Media',
        playerTitle: media?.activePlayerTitle ?? 'Ready',
        volumePercent: volume,
        isMuted: media?.isMuted ?? false,
        isPrivateListening: _isPrivateListening,
        lockScreenMediaEnabled: _settings.lockScreenRemoteEnabled,
        volumeRockerControlsPc: _settings.volumeRockerControlsPc,
      );
      if (_status.isServiceRunning || !_hasSyncedNativeOnce) {
        await _bridgeService.stopBridge();
      }
      _hasSyncedNativeOnce = true;
      running = false;
    }

    _status = _status.copyWith(
      isServiceRunning: running,
      activePcName: pcName,
      isPcOnline: isOnline,
      isPrivateListening: _isPrivateListening,
    );
    _emitStatus();
  }

  void _setLastAction(String summary) {
    _status = _status.copyWith(lastActionSummary: summary);
    _emitStatus();
  }

  void _emitSettings() {
    if (!_settingsCtrl.isClosed) _settingsCtrl.add(_settings);
  }

  void _emitStatus() {
    if (!_statusCtrl.isClosed) _statusCtrl.add(_status);
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _sessionsSub?.cancel();
    await _activeTargetSub?.cancel();
    await _mediaSub?.cancel();
    await _pcAudioSub?.cancel();
    await _commandsSub?.cancel();
    await _settingsCtrl.close();
    await _statusCtrl.close();
  }
}
