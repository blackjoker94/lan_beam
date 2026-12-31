import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import '../protocol/protocol_constants.dart';
import 'input_hotkey_router.dart';
import 'windows_input_helpers.dart';

/// Platform abstraction for low-latency PC mouse, scroll, keyboard, and
/// movie hotkey injection.
abstract interface class InputControlService {
  Future<void> movePointerRelative({required int dx, required int dy});
  Future<void> pointerClick({
    required PointerButton button,
    required PointerClickAction action,
  });
  Future<void> scroll({required int dx, required int dy});
  Future<void> typeText(String text);
  Future<void> pressSpecialKey(SpecialKey key);
  Future<void> triggerMovieHotkey(MovieHotkey hotkey);
}

/// No-op implementation used on Android and non-Windows runners.
final class NoopInputControlService implements InputControlService {
  const NoopInputControlService();

  @override
  Future<void> movePointerRelative({required int dx, required int dy}) async {}

  @override
  Future<void> pointerClick({
    required PointerButton button,
    required PointerClickAction action,
  }) async {}

  @override
  Future<void> scroll({required int dx, required int dy}) async {}

  @override
  Future<void> typeText(String text) async {}

  @override
  Future<void> pressSpecialKey(SpecialKey key) async {}

  @override
  Future<void> triggerMovieHotkey(MovieHotkey hotkey) async {}
}

/// Windows implementation backed by `win32` v6 `SendInput` and `PostMessage`.
final class WindowsInputControlService implements InputControlService {
  static const int _hwndBroadcast = 0xFFFF;
  static const int _wheelDelta = 120;

  @override
  Future<void> movePointerRelative({required int dx, required int dy}) async {
    if (!Platform.isWindows) return;
    final clampedX = InputHotkeyRouter.clampDelta(dx);
    final clampedY = InputHotkeyRouter.clampDelta(dy);
    if (clampedX == 0 && clampedY == 0) return;

    using((arena) {
      final input = arena<INPUT>();
      input.ref.type = INPUT_MOUSE;
      input.ref.mi
        ..dx = clampedX
        ..dy = clampedY
        ..mouseData = 0
        ..dwFlags = MOUSEEVENTF_MOVE
        ..time = 0
        ..dwExtraInfo = 0;
      SendInput(1, input, sizeOf<INPUT>());
    });
  }

  @override
  Future<void> pointerClick({
    required PointerButton button,
    required PointerClickAction action,
  }) async {
    if (!Platform.isWindows) return;

    final (downFlag, upFlag) = switch (button) {
      PointerButton.left => (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP),
      PointerButton.right => (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP),
      PointerButton.middle => (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP),
    };

    switch (action) {
      case PointerClickAction.down:
        _sendMouseFlags([downFlag]);
      case PointerClickAction.up:
        _sendMouseFlags([upFlag]);
      case PointerClickAction.click:
        _sendMouseFlags([downFlag, upFlag]);
      case PointerClickAction.doubleClick:
        _sendMouseFlags([downFlag, upFlag, downFlag, upFlag]);
    }
  }

  @override
  Future<void> scroll({required int dx, required int dy}) async {
    if (!Platform.isWindows) return;
    final clampedX = InputHotkeyRouter.clampDelta(dx);
    final clampedY = InputHotkeyRouter.clampDelta(dy);
    if (clampedX == 0 && clampedY == 0) return;

    using((arena) {
      final count = (clampedY != 0 ? 1 : 0) + (clampedX != 0 ? 1 : 0);
      final inputs = arena<INPUT>(count);
      var idx = 0;
      if (clampedY != 0) {
        inputs[idx].type = INPUT_MOUSE;
        inputs[idx].mi
          ..dx = 0
          ..dy = 0
          ..mouseData = (clampedY * _wheelDelta).toUnsigned(32)
          ..dwFlags = MOUSEEVENTF_WHEEL
          ..time = 0
          ..dwExtraInfo = 0;
        idx++;
      }
      if (clampedX != 0) {
        inputs[idx].type = INPUT_MOUSE;
        inputs[idx].mi
          ..dx = 0
          ..dy = 0
          ..mouseData = (clampedX * _wheelDelta).toUnsigned(32)
          ..dwFlags = MOUSEEVENTF_HWHEEL
          ..time = 0
          ..dwExtraInfo = 0;
      }
      SendInput(count, inputs, sizeOf<INPUT>());
    });
  }

  @override
  Future<void> typeText(String text) async {
    if (!Platform.isWindows || text.isEmpty) return;

    final normalized = text.replaceAll('\r\n', '\n');
    final bounded = normalized.length > ProtocolConstants.maxInputTextLength
        ? normalized.substring(0, ProtocolConstants.maxInputTextLength)
        : normalized;

    final units = bounded.codeUnits;
    if (units.isEmpty) return;

    final unicodeUpFlags = KEYBD_EVENT_FLAGS(
      (KEYEVENTF_UNICODE as int) | (KEYEVENTF_KEYUP as int),
    );

    using((arena) {
      final inputs = arena<INPUT>(units.length * 2);
      var idx = 0;

      for (final unit in units) {
        if (unit == 0x0A) {
          // Send newline as Enter virtual key.
          inputs[idx].type = INPUT_KEYBOARD;
          inputs[idx].ki
            ..wVk = .new(InputHotkeyRouter.vkReturn)
            ..wScan = 0
            ..dwFlags = .new(0)
            ..time = 0
            ..dwExtraInfo = 0;
          idx++;

          inputs[idx].type = INPUT_KEYBOARD;
          inputs[idx].ki
            ..wVk = .new(InputHotkeyRouter.vkReturn)
            ..wScan = 0
            ..dwFlags = KEYEVENTF_KEYUP
            ..time = 0
            ..dwExtraInfo = 0;
          idx++;
        } else {
          inputs[idx].type = INPUT_KEYBOARD;
          inputs[idx].ki
            ..wVk = .new(0)
            ..wScan = unit
            ..dwFlags = KEYEVENTF_UNICODE
            ..time = 0
            ..dwExtraInfo = 0;
          idx++;

          inputs[idx].type = INPUT_KEYBOARD;
          inputs[idx].ki
            ..wVk = .new(0)
            ..wScan = unit
            ..dwFlags = unicodeUpFlags
            ..time = 0
            ..dwExtraInfo = 0;
          idx++;
        }
      }

      SendInput(idx, inputs, sizeOf<INPUT>());
    });
  }

  @override
  Future<void> pressSpecialKey(SpecialKey key) async {
    if (!Platform.isWindows) return;
    sendWindowsKeyChord(InputHotkeyRouter.mapSpecialKeyToVk(key));
  }

  @override
  Future<void> triggerMovieHotkey(MovieHotkey hotkey) async {
    if (!Platform.isWindows) return;
    final activePlayer = detectWindowsBestPlayerWindow();
    final plan = InputHotkeyRouter.planMovieHotkey(
      hotkey: hotkey,
      activePlayer: activePlayer,
    );

    switch (plan) {
      case MonitorPowerOffPlan():
        PostMessage(
          HWND(Pointer<Void>.fromAddress(_hwndBroadcast)),
          WM_SYSCOMMAND,
          const WPARAM(SC_MONITORPOWER),
          const LPARAM(2),
        );
      case MonitorWakePlan():
        try {
          final setExecutionState = DynamicLibrary.open('kernel32.dll')
              .lookupFunction<
                Uint32 Function(Uint32),
                int Function(int)
              >('SetThreadExecutionState');
          setExecutionState(0x00000003); // ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED
        } catch (_) {
          // Non-fatal fallback; SC_MONITORPOWER + mouse jiggle still execute.
        }
        PostMessage(
          HWND(Pointer<Void>.fromAddress(_hwndBroadcast)),
          WM_SYSCOMMAND,
          const WPARAM(SC_MONITORPOWER),
          const LPARAM(-1),
        );
        using((arena) {
          final stepOut = arena<INPUT>(1);
          stepOut[0].type = INPUT_MOUSE;
          stepOut[0].mi
            ..dx = 1
            ..dy = 0
            ..mouseData = 0
            ..dwFlags = MOUSEEVENTF_MOVE
            ..time = 0
            ..dwExtraInfo = 0;
          SendInput(1, stepOut, sizeOf<INPUT>());

          final stepBack = arena<INPUT>(1);
          stepBack[0].type = INPUT_MOUSE;
          stepBack[0].mi
            ..dx = -1
            ..dy = 0
            ..mouseData = 0
            ..dwFlags = MOUSEEVENTF_MOVE
            ..time = 0
            ..dwExtraInfo = 0;
          SendInput(1, stepBack, sizeOf<INPUT>());
        });
      case HotkeyKeyChordPlan(
        :final targetHwnd,
        :final virtualKey,
        :final modifierKeys,
      ):
        if (targetHwnd != null) {
          SetForegroundWindow(HWND(Pointer<Void>.fromAddress(targetHwnd)));
        }
        sendWindowsKeyChord(virtualKey, modifiers: modifierKeys);
    }
  }

  void _sendMouseFlags(List<MOUSE_EVENT_FLAGS> flags) {
    using((arena) {
      final inputs = arena<INPUT>(flags.length);
      for (var i = 0; i < flags.length; i++) {
        inputs[i].type = INPUT_MOUSE;
        inputs[i].mi
          ..dx = 0
          ..dy = 0
          ..mouseData = 0
          ..dwFlags = flags[i]
          ..time = 0
          ..dwExtraInfo = 0;
      }
      SendInput(flags.length, inputs, sizeOf<INPUT>());
    });
  }
}
