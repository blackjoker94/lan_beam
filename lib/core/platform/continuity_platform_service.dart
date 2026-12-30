import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

enum CallLifecycleState {
  idle('idle'),
  ringing('ringing'),
  offhook('offhook');

  final String wireValue;
  const CallLifecycleState(this.wireValue);

  static CallLifecycleState? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }
}

/// Pure-Dart permission readiness snapshot for Android Smart Continuity.
final class ContinuityPermissionsStatus {
  final bool phoneStateGranted;
  final bool notificationAccessGranted;

  const ContinuityPermissionsStatus({
    this.phoneStateGranted = false,
    this.notificationAccessGranted = false,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContinuityPermissionsStatus &&
          other.phoneStateGranted == phoneStateGranted &&
          other.notificationAccessGranted == notificationAccessGranted;

  @override
  int get hashCode => Object.hash(phoneStateGranted, notificationAccessGranted);
}

/// Streamed native continuity events emitted on Android.
sealed class LocalContinuityEvent {
  const LocalContinuityEvent();
}

final class LocalCallStateEvent extends LocalContinuityEvent {
  final CallLifecycleState state;

  const LocalCallStateEvent(this.state);
}

final class LocalNotificationEvent extends LocalContinuityEvent {
  final String appName;
  final String title;
  final String body;
  final int timestampMs;

  const LocalNotificationEvent({
    required this.appName,
    required this.title,
    required this.body,
    required this.timestampMs,
  });
}

final class LocalLocatorStateEvent extends LocalContinuityEvent {
  final bool isRinging;

  const LocalLocatorStateEvent(this.isRinging);
}

/// Platform abstraction for Android call state, notification listener, and
/// silent-override Find My Phone locator ringing.
abstract interface class ContinuityPlatformService {
  Stream<LocalContinuityEvent> get events;
  Future<ContinuityPermissionsStatus> getPermissionsStatus();
  Future<bool> requestPhoneStatePermission();
  Future<bool> openNotificationAccessSettings();
  Future<bool> startLocatorRing({required int durationSec});
  Future<bool> stopLocatorRing();
  Future<void> dispose();
}

/// No-op implementation used on Windows and non-Android tests.
final class NoopContinuityPlatformService implements ContinuityPlatformService {
  const NoopContinuityPlatformService();

  @override
  Stream<LocalContinuityEvent> get events => const Stream.empty();

  @override
  Future<ContinuityPermissionsStatus> getPermissionsStatus() async =>
      const ContinuityPermissionsStatus();

  @override
  Future<bool> requestPhoneStatePermission() async => false;

  @override
  Future<bool> openNotificationAccessSettings() async => false;

  @override
  Future<bool> startLocatorRing({required int durationSec}) async => false;

  @override
  Future<bool> stopLocatorRing() async => false;

  @override
  Future<void> dispose() async {}
}

/// Android implementation backed by `MethodChannel` + `EventChannel`.
final class AndroidContinuityPlatformService
    implements ContinuityPlatformService {
  static const MethodChannel _methodChannel = MethodChannel(
    'dev.lanbeam.lan_beam/continuity',
  );
  static const EventChannel _eventChannel = EventChannel(
    'dev.lanbeam.lan_beam/continuity_events',
  );

  final StreamController<LocalContinuityEvent> _eventController =
      StreamController<LocalContinuityEvent>.broadcast();
  StreamSubscription<dynamic>? _nativeSub;
  bool _disposed = false;

  AndroidContinuityPlatformService() {
    if (Platform.isAndroid) {
      _nativeSub = _eventChannel.receiveBroadcastStream().listen(
        _handleNativeEvent,
        onError: (_) {},
      );
    }
  }

  void _handleNativeEvent(dynamic raw) {
    if (_disposed || raw is! Map) return;
    final type = raw['type'];
    switch (type) {
      case 'call_state':
        final callState = CallLifecycleState.tryParse(raw['state'] as String?);
        if (callState != null && !_eventController.isClosed) {
          _eventController.add(LocalCallStateEvent(callState));
        }
      case 'notification':
        final payload = raw['payload'];
        if (payload is! Map) return;
        final appName = payload['appName'] as String? ?? '';
        final title = payload['title'] as String? ?? '';
        final body = payload['body'] as String? ?? '';
        final ts = payload['timestampMs'];
        if (!_eventController.isClosed) {
          _eventController.add(
            LocalNotificationEvent(
              appName: appName,
              title: title,
              body: body,
              timestampMs: ts is num ? ts.round() : DateTime.now().millisecondsSinceEpoch,
            ),
          );
        }
      case 'locator_state':
        if (!_eventController.isClosed) {
          _eventController.add(LocalLocatorStateEvent(raw['ringing'] == true));
        }
      default:
        break;
    }
  }

  @override
  Stream<LocalContinuityEvent> get events => _eventController.stream;

  @override
  Future<ContinuityPermissionsStatus> getPermissionsStatus() async {
    if (!Platform.isAndroid) return const ContinuityPermissionsStatus();
    try {
      final result = await _methodChannel.invokeMapMethod<String, dynamic>(
        'getPermissionsStatus',
      );
      if (result == null) return const ContinuityPermissionsStatus();
      return ContinuityPermissionsStatus(
        phoneStateGranted: result['phoneStateGranted'] == true,
        notificationAccessGranted: result['notificationAccessGranted'] == true,
      );
    } catch (_) {
      return const ContinuityPermissionsStatus();
    }
  }

  @override
  Future<bool> requestPhoneStatePermission() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _methodChannel.invokeMethod<bool>(
            'requestPhoneStatePermission',
          ) ==
          true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openNotificationAccessSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _methodChannel.invokeMethod<bool>(
            'openNotificationAccessSettings',
          ) ==
          true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> startLocatorRing({required int durationSec}) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _methodChannel.invokeMethod<bool>(
            'startLocatorRing',
            {'durationSec': durationSec.clamp(1, 60)},
          ) ==
          true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> stopLocatorRing() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _methodChannel.invokeMethod<bool>('stopLocatorRing') == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _nativeSub?.cancel();
    _nativeSub = null;
    if (!_eventController.isClosed) {
      await _eventController.close();
    }
  }
}
