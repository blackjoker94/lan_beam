import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/peer_message_transport.dart';
import '../../../../core/platform/continuity_platform_service.dart';
import '../../../../core/platform/media_control_service.dart';
import '../../../../core/platform/system_clipboard_service.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/protocol/wire_envelope.dart';
import '../../../../core/security/otp_extractor.dart';
import '../../domain/entity/continuity_models.dart';
import '../../domain/repo/continuity_repo.dart';
import '../datasource/continuity_prefs_datasource.dart';

/// Concrete [ContinuityRepo] implementing Call Auto-Pause, memory-only OTP
/// mirroring/auto-copy, and silent-override Find My Phone locator ringing.
final class ContinuityRepoImpl implements ContinuityRepo {
  final PeerMessageTransport _transport;
  final ContinuityPlatformService _platformService;
  final MediaControlService _mediaService;
  final SystemClipboardService _clipboardService;
  final ContinuityPrefsDataSource _prefsDataSource;
  final bool isServerMode;
  final DateTime Function() _now;
  final Uuid _uuid;

  ContinuitySettings _settings = const ContinuitySettings();
  ContinuityStatus _status = const ContinuityStatus();
  final List<MirroredNotification> _notifications = [];

  final StreamController<ContinuitySettings> _settingsController =
      StreamController<ContinuitySettings>.broadcast();
  final StreamController<ContinuityStatus> _statusController =
      StreamController<ContinuityStatus>.broadcast();
  final StreamController<List<MirroredNotification>> _notificationsController =
      StreamController<List<MirroredNotification>>.broadcast();

  StreamSubscription<IncomingPeerEnvelope>? _incomingSub;
  StreamSubscription<LocalContinuityEvent>? _localSub;
  String? _pausedByCallPeerId;
  bool _initialized = false;
  bool _disposed = false;

  ContinuityRepoImpl({
    required this._transport,
    required this._platformService,
    required this._mediaService,
    required this._clipboardService,
    required this._prefsDataSource,
    required this.isServerMode,
    this._now = DateTime.now,
    this._uuid = const Uuid(),
  });

  @override
  Stream<ContinuitySettings> get settingsStream => _settingsController.stream;

  @override
  Stream<ContinuityStatus> get statusStream => _statusController.stream;

  @override
  Stream<List<MirroredNotification>> get notificationsStream =>
      _notificationsController.stream;

  @override
  ContinuitySettings get currentSettings => _settings;

  @override
  ContinuityStatus get currentStatus => _status;

  @override
  List<MirroredNotification> get currentNotifications =>
      List<MirroredNotification>.unmodifiable(_notifications);

  @override
  Future<ApiResult<void>> initialize() async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Continuity service disposed.'));
    }
    if (_initialized) return const ApiSuccess(null);

    try {
      _settings = await _prefsDataSource.loadSettings();
      if (_disposed) {
        return const ApiFailure(
          PlatformFailure('Continuity service disposed.'),
        );
      }

      if (!isServerMode) {
        final perms = await _platformService.getPermissionsStatus();
        if (_disposed) {
          return const ApiFailure(
            PlatformFailure('Continuity service disposed.'),
          );
        }
        _status = _status.copyWith(
          phoneStatePermissionGranted: perms.phoneStateGranted,
          notificationAccessGranted: perms.notificationAccessGranted,
        );
      }

      await _incomingSub?.cancel();
      _incomingSub = _transport.incomingEnvelopes.listen(_handleIncomingWss);

      await _localSub?.cancel();
      if (!isServerMode) {
        _localSub = _platformService.events.listen(_handleLocalEvent);
      }

      _emitSettings();
      _emitStatus();
      _emitNotifications();
      _initialized = true;
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Failed to initialize Smart Continuity: $e'),
      );
    }
  }

  @override
  Future<ApiResult<void>> updateSettings(ContinuitySettings settings) async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Continuity service disposed.'));
    }
    final previous = _settings;
    _settings = settings;
    _emitSettings();
    try {
      await _prefsDataSource.saveSettings(settings);
      return const ApiSuccess(null);
    } catch (e) {
      _settings = previous;
      _emitSettings();
      return ApiFailure(PlatformFailure('Could not save settings: $e'));
    }
  }

  @override
  Future<ApiResult<void>> ringPhone({
    required String targetDeviceId,
    int durationSec = ProtocolConstants.defaultLocatorRingDurationSec,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a paired phone first.'));
    }
    final safeDuration = durationSec.clamp(
      1,
      ProtocolConstants.maxLocatorRingDurationSec,
    );
    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventLocatorRing,
        ts: _now().millisecondsSinceEpoch,
        payload: {'action': 'start', 'durationSec': safeDuration},
      ),
    );
    if (!sent) {
      return const ApiFailure(
        NetworkFailure('Selected phone is not currently connected.'),
      );
    }
    _status = _status.copyWith(
      isPhoneRinging: true,
      ringingPeerDeviceId: () => trimmed,
    );
    _emitStatus();
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> stopPhoneRing({String? targetDeviceId}) async {
    if (!isServerMode) {
      await _platformService.stopLocatorRing();
      _status = _status.copyWith(
        isPhoneRinging: false,
        ringingPeerDeviceId: () => null,
      );
      _emitStatus();
      _broadcastLocatorState(false);
      return const ApiSuccess(null);
    }

    final target = targetDeviceId ?? _status.ringingPeerDeviceId;
    if (target != null && target.trim().isNotEmpty) {
      _transport.sendToPeer(
        target.trim(),
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventLocatorRing,
          ts: _now().millisecondsSinceEpoch,
          payload: const {'action': 'stop'},
        ),
      );
    }
    _status = _status.copyWith(
      isPhoneRinging: false,
      ringingPeerDeviceId: () => null,
    );
    _emitStatus();
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> copyOtpToClipboard(String otpCode) async {
    final cleaned = otpCode.replaceAll(RegExp(r'[\s-]'), '');
    if (!OtpExtractor.isValidRawCode(cleaned)) {
      return const ApiFailure(ValidationFailure('Invalid OTP code.'));
    }
    try {
      await _clipboardService.writeText(cleaned);
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(PlatformFailure('Could not copy OTP: $e'));
    }
  }

  @override
  void clearNotifications() {
    _notifications.clear();
    _emitNotifications();
  }

  @override
  Future<ApiResult<void>> refreshPermissions() async {
    if (isServerMode) return const ApiSuccess(null);
    final perms = await _platformService.getPermissionsStatus();
    if (_disposed) return const ApiSuccess(null);
    _status = _status.copyWith(
      phoneStatePermissionGranted: perms.phoneStateGranted,
      notificationAccessGranted: perms.notificationAccessGranted,
    );
    _emitStatus();
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> requestPhoneStatePermission() async {
    if (isServerMode) return const ApiSuccess(null);
    await _platformService.requestPhoneStatePermission();
    return refreshPermissions();
  }

  @override
  Future<ApiResult<void>> openNotificationAccessSettings() async {
    if (isServerMode) return const ApiSuccess(null);
    await _platformService.openNotificationAccessSettings();
    return const ApiSuccess(null);
  }

  void _handleLocalEvent(LocalContinuityEvent event) {
    if (_disposed || isServerMode) return;
    switch (event) {
      case LocalCallStateEvent(:final state):
        if (!_settings.autoPauseOnCall) return;
        final mapped = PhoneCallState.tryParse(state.wireValue);
        if (mapped == null) return;
        _status = _status.copyWith(activeCallState: mapped);
        _emitStatus();
        if (_transport.onlinePeerIds.isNotEmpty) {
          _transport.broadcastToOnlinePeers(
            WireEnvelope(
              id: _uuid.v4(),
              type: ProtocolConstants.eventCallState,
              ts: _now().millisecondsSinceEpoch,
              payload: {
                'state': mapped.wireValue,
                'deviceName': _transport.localDeviceName,
              },
            ),
          );
        }
      case LocalNotificationEvent(
        :final appName,
        :final title,
        :final body,
        :final timestampMs,
      ):
        if (!_settings.mirrorNotifications) return;
        if (_transport.onlinePeerIds.isEmpty) return;
        final cappedBody =
            body.length > ProtocolConstants.maxMirroredNotificationLength
            ? body.substring(0, ProtocolConstants.maxMirroredNotificationLength)
            : body;
        final extracted = OtpExtractor.extract('$title $cappedBody');
        _transport.broadcastToOnlinePeers(
          WireEnvelope(
            id: _uuid.v4(),
            type: ProtocolConstants.eventNotificationMirror,
            ts: timestampMs,
            payload: {
              'appName': appName,
              'title': title,
              'body': cappedBody,
              'otpCode': ?extracted?.rawCode,
              'formattedOtp': ?extracted?.formattedCode,
              'deviceName': _transport.localDeviceName,
            },
          ),
        );
      case LocalLocatorStateEvent(:final isRinging):
        _status = _status.copyWith(
          isPhoneRinging: isRinging,
          ringingPeerDeviceId: () => isRinging ? 'local' : null,
        );
        _emitStatus();
        _broadcastLocatorState(isRinging);
    }
  }

  void _handleIncomingWss(IncomingPeerEnvelope incoming) {
    if (_disposed) return;
    final payload = incoming.envelope.payload;

    switch (incoming.envelope.type) {
      case ProtocolConstants.eventCallState:
        if (isServerMode) {
          unawaited(_handleIncomingCallState(incoming.peerDeviceId, payload));
        }
      case ProtocolConstants.eventNotificationMirror:
        if (isServerMode) {
          unawaited(
            _handleIncomingNotification(
              incoming.peerDeviceId,
              incoming.envelope.id,
              incoming.envelope.ts,
              payload,
            ),
          );
        }
      case ProtocolConstants.eventLocatorRing:
        if (!isServerMode) {
          unawaited(_handleIncomingLocatorRing(payload));
        }
      case ProtocolConstants.eventLocatorState:
        if (isServerMode) {
          final isRinging = payload['ringing'] == true;
          _status = _status.copyWith(
            isPhoneRinging: isRinging,
            ringingPeerDeviceId: () =>
                isRinging ? incoming.peerDeviceId : null,
          );
          _emitStatus();
        }
      case ProtocolConstants.eventSessionUnpair:
        if (_pausedByCallPeerId == incoming.peerDeviceId) {
          _pausedByCallPeerId = null;
          _status = _status.copyWith(
            activeCallState: PhoneCallState.idle,
            activeCallPeerName: () => null,
            pausedByCall: false,
          );
          _emitStatus();
        }
        if (_status.ringingPeerDeviceId == incoming.peerDeviceId) {
          _status = _status.copyWith(
            isPhoneRinging: false,
            ringingPeerDeviceId: () => null,
          );
          _emitStatus();
        }
      default:
        break;
    }
  }

  Future<void> _handleIncomingCallState(
    String peerDeviceId,
    Map<String, dynamic> payload,
  ) async {
    final nextState = PhoneCallState.tryParse(payload['state'] as String?);
    if (nextState == null) return;
    final peerName =
        _transport.resolvePeerName(peerDeviceId) ??
        (payload['deviceName'] as String?) ??
        'Phone';

    if (nextState == PhoneCallState.ringing ||
        nextState == PhoneCallState.offhook) {
      var didPause = _status.pausedByCall;
      if (_settings.autoPauseOnCall && _pausedByCallPeerId == null) {
        _pausedByCallPeerId = peerDeviceId;
        didPause = true;
        try {
          await _mediaService.executeCommand(action: 'play_pause');
        } catch (_) {}
      }
      if (_disposed) return;
      _status = _status.copyWith(
        activeCallState: nextState,
        activeCallPeerName: () => peerName,
        pausedByCall: didPause,
      );
      _emitStatus();
      return;
    }

    // Call returned to idle.
    final shouldResume =
        _pausedByCallPeerId == peerDeviceId && _settings.autoResumeAfterCall;
    if (_pausedByCallPeerId == peerDeviceId) {
      _pausedByCallPeerId = null;
    }
    if (shouldResume) {
      try {
        await _mediaService.executeCommand(action: 'play_pause');
      } catch (_) {}
    }
    if (_disposed) return;
    _status = _status.copyWith(
      activeCallState: PhoneCallState.idle,
      activeCallPeerName: () => null,
      pausedByCall: false,
    );
    _emitStatus();
  }

  Future<void> _handleIncomingNotification(
    String peerDeviceId,
    String id,
    int tsMs,
    Map<String, dynamic> payload,
  ) async {
    final rawApp = payload['appName'];
    final rawTitle = payload['title'];
    final rawBody = payload['body'];
    final appName = rawApp is String ? rawApp.trim() : 'Phone';
    final title = rawTitle is String ? rawTitle.trim() : '';
    final fullBody = rawBody is String ? rawBody.trim() : '';
    final body =
        fullBody.runes.length > ProtocolConstants.maxMirroredNotificationLength
        ? String.fromCharCodes(
            fullBody.runes.take(
              ProtocolConstants.maxMirroredNotificationLength,
            ),
          )
        : fullBody;
    if (title.isEmpty && body.isEmpty) return;

    final providedOtp = payload['otpCode'];
    String? rawOtp;
    String? formattedOtp;
    if (providedOtp is String && OtpExtractor.isValidRawCode(providedOtp)) {
      rawOtp = providedOtp.trim();
      formattedOtp = OtpExtractor.formatCode(rawOtp);
    } else {
      final extracted = OtpExtractor.extract('$title $body');
      rawOtp = extracted?.rawCode;
      formattedOtp = extracted?.formattedCode;
    }

    final peerName =
        _transport.resolvePeerName(peerDeviceId) ??
        (payload['deviceName'] as String?) ??
        'Phone';

    final entry = MirroredNotification(
      id: id,
      peerDeviceId: peerDeviceId,
      peerDeviceName: peerName,
      appName: appName.isEmpty ? 'Phone' : appName,
      title: title,
      body: body,
      otpCode: rawOtp,
      formattedOtp: formattedOtp,
      receivedAt: DateTime.fromMillisecondsSinceEpoch(tsMs),
    );

    _notifications.insert(0, entry);
    if (_notifications.length > ProtocolConstants.maxMirroredOtpHistory) {
      _notifications.removeRange(
        ProtocolConstants.maxMirroredOtpHistory,
        _notifications.length,
      );
    }
    _emitNotifications();

    if (rawOtp != null && _settings.autoCopyOtp) {
      try {
        await _clipboardService.writeText(rawOtp);
      } catch (_) {}
    }
  }

  Future<void> _handleIncomingLocatorRing(Map<String, dynamic> payload) async {
    final action = payload['action'];
    if (action == 'stop') {
      await _platformService.stopLocatorRing();
      return;
    }
    if (action == 'start') {
      final rawDuration = payload['durationSec'];
      final duration = rawDuration is int
          ? rawDuration.clamp(1, ProtocolConstants.maxLocatorRingDurationSec)
          : ProtocolConstants.defaultLocatorRingDurationSec;
      await _platformService.startLocatorRing(durationSec: duration);
    }
  }

  void _broadcastLocatorState(bool isRinging) {
    if (_transport.onlinePeerIds.isEmpty) return;
    _transport.broadcastToOnlinePeers(
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventLocatorState,
        ts: _now().millisecondsSinceEpoch,
        payload: {'ringing': isRinging},
      ),
    );
  }

  void _emitSettings() {
    if (!_disposed && !_settingsController.isClosed) {
      _settingsController.add(_settings);
    }
  }

  void _emitStatus() {
    if (!_disposed && !_statusController.isClosed) {
      _statusController.add(_status);
    }
  }

  void _emitNotifications() {
    if (!_disposed && !_notificationsController.isClosed) {
      _notificationsController.add(currentNotifications);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _incomingSub?.cancel();
    await _localSub?.cancel();
    _incomingSub = null;
    _localSub = null;
    await _platformService.dispose();
    _notifications.clear();
    if (!_settingsController.isClosed) await _settingsController.close();
    if (!_statusController.isClosed) await _statusController.close();
    if (!_notificationsController.isClosed) {
      await _notificationsController.close();
    }
  }
}
