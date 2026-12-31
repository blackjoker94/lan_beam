import 'dart:async';

import 'package:flutter/services.dart';

/// Commands emitted from Android's Foreground Bridge service, lock-screen
/// `MediaSession`, hardware volume rocker, or Quick Settings tiles.
sealed class BackgroundBridgeCommand {
  const BackgroundBridgeCommand();
}

final class BridgeMediaPlayPauseCommand extends BackgroundBridgeCommand {
  const BridgeMediaPlayPauseCommand();
}

final class BridgeMediaSeekBackCommand extends BackgroundBridgeCommand {
  const BridgeMediaSeekBackCommand();
}

final class BridgeMediaSeekForwardCommand extends BackgroundBridgeCommand {
  const BridgeMediaSeekForwardCommand();
}

final class BridgeMediaMuteToggleCommand extends BackgroundBridgeCommand {
  const BridgeMediaMuteToggleCommand();
}

final class BridgeVolumeSetCommand extends BackgroundBridgeCommand {
  final int volumePercent;
  const BridgeVolumeSetCommand(this.volumePercent);
}

final class BridgeVolumeStepCommand extends BackgroundBridgeCommand {
  final int deltaPercent;
  const BridgeVolumeStepCommand(this.deltaPercent);
}

final class BridgeTogglePrivateListenCommand extends BackgroundBridgeCommand {
  const BridgeTogglePrivateListenCommand();
}

final class BridgeStopPrivateListenCommand extends BackgroundBridgeCommand {
  const BridgeStopPrivateListenCommand();
}

final class BridgeWakeScreenCommand extends BackgroundBridgeCommand {
  const BridgeWakeScreenCommand();
}

final class BridgeWakePcOrScreenCommand extends BackgroundBridgeCommand {
  const BridgeWakePcOrScreenCommand();
}

final class BridgeBeamClipboardCommand extends BackgroundBridgeCommand {
  const BridgeBeamClipboardCommand();
}

final class BridgeStopServiceCommand extends BackgroundBridgeCommand {
  const BridgeStopServiceCommand();
}

final class BridgeRefreshPermissionsCommand extends BackgroundBridgeCommand {
  const BridgeRefreshPermissionsCommand();
}

/// Platform abstraction for Android Always-On Foreground Bridge, lock-screen
/// `MediaSession`, Quick Settings tiles, and wake haptic pulse.
abstract interface class BackgroundBridgeService {
  Stream<BackgroundBridgeCommand> get commandsStream;
  Future<bool> getNotificationPermission();
  Future<bool> requestNotificationPermission();
  Future<bool> startOrUpdateBridge({
    required String activePcName,
    required bool isPcOnline,
    required String playerName,
    required String playerTitle,
    required int volumePercent,
    required bool isMuted,
    required bool isPrivateListening,
    required bool lockScreenMediaEnabled,
    required bool volumeRockerControlsPc,
  });
  Future<void> syncRuntimeState({
    required String activePcName,
    required bool isPcOnline,
    required String playerName,
    required String playerTitle,
    required int volumePercent,
    required bool isMuted,
    required bool isPrivateListening,
    required bool lockScreenMediaEnabled,
    required bool volumeRockerControlsPc,
  });
  Future<void> stopBridge();
  Future<bool> isBridgeRunning();
  Future<bool> moveToBackground();
  Future<void> triggerWakeVibrate();
  Future<void> openBatteryOptimizationSettings();
  Future<void> dispose();
}

/// Production Android implementation backed by `MainActivity.kt` channels.
final class MethodChannelBackgroundBridgeService
    implements BackgroundBridgeService {
  static const MethodChannel _method = MethodChannel(
    'dev.lanbeam.lan_beam/bridge',
  );
  static const EventChannel _events = EventChannel(
    'dev.lanbeam.lan_beam/bridge_events',
  );

  Stream<BackgroundBridgeCommand>? _cachedStream;

  @override
  Stream<BackgroundBridgeCommand> get commandsStream {
    return _cachedStream ??= _events
        .receiveBroadcastStream()
        .map(_parseCommand)
        .where((cmd) => cmd != null)
        .cast<BackgroundBridgeCommand>();
  }

  static BackgroundBridgeCommand? _parseCommand(dynamic raw) {
    if (raw is! Map) return null;
    final action = raw['action'] as String?;
    return switch (action) {
      'media_play_pause' => const BridgeMediaPlayPauseCommand(),
      'media_seek_back' => const BridgeMediaSeekBackCommand(),
      'media_seek_forward' => const BridgeMediaSeekForwardCommand(),
      'media_mute_toggle' => const BridgeMediaMuteToggleCommand(),
      'volume_set' => BridgeVolumeSetCommand(
        ((raw['volumePercent'] as num?)?.round() ?? 50).clamp(0, 100),
      ),
      'volume_step' => BridgeVolumeStepCommand(
        (raw['delta'] as num?)?.round() ?? 5,
      ),
      'toggle_private_listen' => const BridgeTogglePrivateListenCommand(),
      'stop_private_listening' => const BridgeStopPrivateListenCommand(),
      'wake_screen' => const BridgeWakeScreenCommand(),
      'wake_pc_or_screen' => const BridgeWakePcOrScreenCommand(),
      'beam_clipboard' => const BridgeBeamClipboardCommand(),
      'stop_service' => const BridgeStopServiceCommand(),
      'refresh_permissions' => const BridgeRefreshPermissionsCommand(),
      _ => null,
    };
  }

  @override
  Future<bool> getNotificationPermission() async {
    try {
      return await _method.invokeMethod<bool>('getNotificationPermission') ??
          true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return true;
    }
  }

  @override
  Future<bool> requestNotificationPermission() async {
    try {
      return await _method.invokeMethod<bool>(
            'requestNotificationPermission',
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return true;
    }
  }

  @override
  Future<bool> startOrUpdateBridge({
    required String activePcName,
    required bool isPcOnline,
    required String playerName,
    required String playerTitle,
    required int volumePercent,
    required bool isMuted,
    required bool isPrivateListening,
    required bool lockScreenMediaEnabled,
    required bool volumeRockerControlsPc,
  }) async {
    try {
      return await _method.invokeMethod<bool>('startOrUpdateBridge', {
            'activePcName': activePcName,
            'isPcOnline': isPcOnline,
            'playerName': playerName,
            'playerTitle': playerTitle,
            'volumePercent': volumePercent.clamp(0, 100),
            'isMuted': isMuted,
            'isPrivateListening': isPrivateListening,
            'lockScreenMediaEnabled': lockScreenMediaEnabled,
            'volumeRockerControlsPc': volumeRockerControlsPc,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> syncRuntimeState({
    required String activePcName,
    required bool isPcOnline,
    required String playerName,
    required String playerTitle,
    required int volumePercent,
    required bool isMuted,
    required bool isPrivateListening,
    required bool lockScreenMediaEnabled,
    required bool volumeRockerControlsPc,
  }) async {
    try {
      await _method.invokeMethod<bool>('syncRuntimeState', {
        'activePcName': activePcName,
        'isPcOnline': isPcOnline,
        'playerName': playerName,
        'playerTitle': playerTitle,
        'volumePercent': volumePercent.clamp(0, 100),
        'isMuted': isMuted,
        'isPrivateListening': isPrivateListening,
        'lockScreenMediaEnabled': lockScreenMediaEnabled,
        'volumeRockerControlsPc': volumeRockerControlsPc,
      });
    } on PlatformException {
      // Ignore sync errors when detaching.
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    }
  }

  @override
  Future<void> stopBridge() async {
    try {
      await _method.invokeMethod<bool>('stopBridge');
    } on PlatformException {
      // Ignore shutdown errors.
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    }
  }

  @override
  Future<bool> isBridgeRunning() async {
    try {
      return await _method.invokeMethod<bool>('isBridgeRunning') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> moveToBackground() async {
    try {
      return await _method.invokeMethod<bool>('moveToBackground') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> triggerWakeVibrate() async {
    try {
      await _method.invokeMethod<bool>('vibrateWakePulse');
    } on PlatformException {
      // Ignore devices without vibrator hardware.
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    }
  }

  @override
  Future<void> openBatteryOptimizationSettings() async {
    try {
      await _method.invokeMethod<bool>('openBatteryOptimizationSettings');
    } on PlatformException {
      // Ignore if OEM hides the screen.
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    }
  }

  @override
  Future<void> dispose() async {}
}

/// Safe no-op implementation for desktop platforms and unit tests.
final class NoopBackgroundBridgeService implements BackgroundBridgeService {
  const NoopBackgroundBridgeService();

  @override
  Stream<BackgroundBridgeCommand> get commandsStream => const Stream.empty();

  @override
  Future<bool> getNotificationPermission() async => true;

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> startOrUpdateBridge({
    required String activePcName,
    required bool isPcOnline,
    required String playerName,
    required String playerTitle,
    required int volumePercent,
    required bool isMuted,
    required bool isPrivateListening,
    required bool lockScreenMediaEnabled,
    required bool volumeRockerControlsPc,
  }) async => false;

  @override
  Future<void> syncRuntimeState({
    required String activePcName,
    required bool isPcOnline,
    required String playerName,
    required String playerTitle,
    required int volumePercent,
    required bool isMuted,
    required bool isPrivateListening,
    required bool lockScreenMediaEnabled,
    required bool volumeRockerControlsPc,
  }) async {}

  @override
  Future<void> stopBridge() async {}

  @override
  Future<bool> isBridgeRunning() async => false;

  @override
  Future<bool> moveToBackground() async => false;

  @override
  Future<void> triggerWakeVibrate() async {}

  @override
  Future<void> openBatteryOptimizationSettings() async {}

  @override
  Future<void> dispose() async {}
}
