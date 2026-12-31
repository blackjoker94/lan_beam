import 'dart:math' as math;

import '../protocol/protocol_constants.dart';
import 'media_player_router.dart';

enum PointerButton {
  left('left'),
  right('right'),
  middle('middle');

  final String wireValue;
  const PointerButton(this.wireValue);

  static PointerButton? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }
}

enum PointerClickAction {
  click('click'),
  doubleClick('double_click'),
  down('down'),
  up('up');

  final String wireValue;
  const PointerClickAction(this.wireValue);

  static PointerClickAction? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }
}

enum SpecialKey {
  enter('enter'),
  backspace('backspace'),
  tab('tab'),
  escape('escape'),
  space('space'),
  up('up'),
  down('down'),
  left('left'),
  right('right'),
  delete('delete'),
  home('home'),
  end('end');

  final String wireValue;
  const SpecialKey(this.wireValue);

  static SpecialKey? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }
}

enum MovieHotkey {
  fullscreen('fullscreen'),
  subtitles('subtitles'),
  audioTrack('audio_track'),
  screenOff('screen_off'),
  screenWake('screen_wake');

  final String wireValue;
  const MovieHotkey(this.wireValue);

  static MovieHotkey? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }
}

/// Pure-Dart dispatch plan for Phase 5 movie hotkeys and monitor power control.
sealed class HotkeyDispatchPlan {
  const HotkeyDispatchPlan();
}

final class HotkeyKeyChordPlan extends HotkeyDispatchPlan {
  final int? targetHwnd;
  final int virtualKey;
  final List<int> modifierKeys;

  const HotkeyKeyChordPlan({
    required this.targetHwnd,
    required this.virtualKey,
    this.modifierKeys = const [],
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! HotkeyKeyChordPlan) return false;
    if (other.targetHwnd != targetHwnd ||
        other.virtualKey != virtualKey ||
        other.modifierKeys.length != modifierKeys.length) {
      return false;
    }
    for (var i = 0; i < modifierKeys.length; i++) {
      if (other.modifierKeys[i] != modifierKeys[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(targetHwnd, virtualKey, Object.hashAll(modifierKeys));
}

final class MonitorPowerOffPlan extends HotkeyDispatchPlan {
  const MonitorPowerOffPlan();

  @override
  bool operator ==(Object other) => other is MonitorPowerOffPlan;

  @override
  int get hashCode => runtimeType.hashCode;
}

final class MonitorWakePlan extends HotkeyDispatchPlan {
  const MonitorWakePlan();

  @override
  bool operator ==(Object other) => other is MonitorWakePlan;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// Pure-Dart router for pointer scaling, special keys, and player-aware
/// movie hotkeys (zero Flutter and zero Win32 imports).
abstract final class InputHotkeyRouter {
  static const int vkReturn = 0x0D;
  static const int vkBack = 0x08;
  static const int vkTab = 0x09;
  static const int vkEscape = 0x1B;
  static const int vkSpace = 0x20;
  static const int vkLeft = 0x25;
  static const int vkUp = 0x26;
  static const int vkRight = 0x27;
  static const int vkDown = 0x28;
  static const int vkDelete = 0x2E;
  static const int vkHome = 0x24;
  static const int vkEnd = 0x23;
  static const int vkShift = 0x10;
  static const int vkMenu = 0x12; // Alt

  static const int vkKeyA = 0x41;
  static const int vkKeyB = 0x42;
  static const int vkKeyC = 0x43;
  static const int vkKeyF = 0x46;
  static const int vkKeyJ = 0x4A;
  static const int vkKeyL = 0x4C;
  static const int vkKeyS = 0x53;
  static const int vkKeyV = 0x56;
  static const int vkKey3 = 0x33;

  /// Clamps a relative pointer or scroll delta to protocol bounds.
  static int clampDelta(num value) => value
      .round()
      .clamp(
        -ProtocolConstants.maxPointerDelta,
        ProtocolConstants.maxPointerDelta,
      );

  /// Applies subtle velocity-based pointer acceleration scaled by [sensitivity].
  static ({int dx, int dy}) scalePointerDelta({
    required double dx,
    required double dy,
    required double sensitivity,
  }) {
    final safeSens = sensitivity.clamp(0.5, 3.5);
    final speed = math.sqrt(dx * dx + dy * dy);
    final accel = 1.0 + (speed / 28.0).clamp(0.0, 0.85);
    final factor = safeSens * accel;
    return (dx: clampDelta(dx * factor), dy: clampDelta(dy * factor));
  }

  /// Maps a [SpecialKey] to its Win32 virtual-key code.
  static int mapSpecialKeyToVk(SpecialKey key) => switch (key) {
    SpecialKey.enter => vkReturn,
    SpecialKey.backspace => vkBack,
    SpecialKey.tab => vkTab,
    SpecialKey.escape => vkEscape,
    SpecialKey.space => vkSpace,
    SpecialKey.up => vkUp,
    SpecialKey.down => vkDown,
    SpecialKey.left => vkLeft,
    SpecialKey.right => vkRight,
    SpecialKey.delete => vkDelete,
    SpecialKey.home => vkHome,
    SpecialKey.end => vkEnd,
  };

  /// Computes the player-aware [HotkeyDispatchPlan] for [hotkey].
  static HotkeyDispatchPlan planMovieHotkey({
    required MovieHotkey hotkey,
    DetectedPlayerWindow? activePlayer,
  }) {
    if (hotkey == MovieHotkey.screenOff) {
      return const MonitorPowerOffPlan();
    }
    if (hotkey == MovieHotkey.screenWake) {
      return const MonitorWakePlan();
    }

    final kind = activePlayer?.kind ?? MediaPlayerKind.unknown;
    final hwnd = activePlayer?.hwnd;

    return switch (hotkey) {
      MovieHotkey.fullscreen => switch (kind) {
        MediaPlayerKind.potPlayer => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkReturn,
        ),
        MediaPlayerKind.mpc => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkReturn,
          modifierKeys: const [vkMenu],
        ),
        _ => HotkeyKeyChordPlan(targetHwnd: hwnd, virtualKey: vkKeyF),
      },
      MovieHotkey.subtitles => switch (kind) {
        MediaPlayerKind.potPlayer => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkKeyL,
        ),
        MediaPlayerKind.mpc => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkKeyS,
        ),
        MediaPlayerKind.vlc => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkKeyV,
        ),
        MediaPlayerKind.mpv => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkKeyJ,
        ),
        MediaPlayerKind.browser => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkKeyC,
        ),
        _ => HotkeyKeyChordPlan(targetHwnd: hwnd, virtualKey: vkKeyV),
      },
      MovieHotkey.audioTrack => switch (kind) {
        MediaPlayerKind.potPlayer => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkKeyA,
          modifierKeys: const [vkMenu],
        ),
        MediaPlayerKind.mpc => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkKeyA,
        ),
        MediaPlayerKind.vlc => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkKeyB,
        ),
        MediaPlayerKind.mpv => HotkeyKeyChordPlan(
          targetHwnd: hwnd,
          virtualKey: vkKey3,
          modifierKeys: const [vkShift],
        ),
        _ => HotkeyKeyChordPlan(targetHwnd: hwnd, virtualKey: vkKeyA),
      },
      MovieHotkey.screenOff => const MonitorPowerOffPlan(),
      MovieHotkey.screenWake => const MonitorWakePlan(),
    };
  }
}
