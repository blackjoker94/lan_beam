import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import 'media_player_router.dart';

const int _processQueryLimitedInformation = 0x1000;

/// Dispatches a Win32 keyboard chord (`modifiers` held around `primaryKey`)
/// via `SendInput`.
void sendWindowsKeyChord(int primaryKey, {List<int> modifiers = const []}) {
  final total = (modifiers.length + 1) * 2;
  using((arena) {
    final inputs = arena<INPUT>(total);
    var idx = 0;

    for (final mod in modifiers) {
      inputs[idx].type = INPUT_KEYBOARD;
      inputs[idx].ki
        ..wVk = .new(mod)
        ..wScan = 0
        ..dwFlags = .new(0)
        ..time = 0
        ..dwExtraInfo = 0;
      idx++;
    }

    inputs[idx].type = INPUT_KEYBOARD;
    inputs[idx].ki
      ..wVk = .new(primaryKey)
      ..wScan = 0
      ..dwFlags = .new(0)
      ..time = 0
      ..dwExtraInfo = 0;
    idx++;

    inputs[idx].type = INPUT_KEYBOARD;
    inputs[idx].ki
      ..wVk = .new(primaryKey)
      ..wScan = 0
      ..dwFlags = KEYEVENTF_KEYUP
      ..time = 0
      ..dwExtraInfo = 0;
    idx++;

    for (var i = modifiers.length - 1; i >= 0; i--) {
      inputs[idx].type = INPUT_KEYBOARD;
      inputs[idx].ki
        ..wVk = .new(modifiers[i])
        ..wScan = 0
        ..dwFlags = KEYEVENTF_KEYUP
        ..time = 0
        ..dwExtraInfo = 0;
      idx++;
    }

    SendInput(total, inputs, sizeOf<INPUT>());
  });
}

/// Enumerates visible top-level windows and returns the highest-priority
/// media player or browser window using [MediaPlayerRouter.selectBestPlayer].
DetectedPlayerWindow? detectWindowsBestPlayerWindow() {
  final fgHwnd = GetForegroundWindow().address;
  final candidates = <DetectedPlayerWindow>[];

  int enumProc(Pointer hWndPtr, int lParam) {
    final hwnd = HWND(hWndPtr);
    if (!IsWindowVisible(hwnd)) return 1;

    final lenRes = GetWindowTextLength(hwnd);
    if (lenRes.value <= 0) return 1;

    using((arena) {
      final titleBuf = arena<Uint16>(lenRes.value + 1).cast<Utf16>();
      final copied = GetWindowText(
        hwnd,
        PWSTR(titleBuf),
        lenRes.value + 1,
      ).value;
      if (copied <= 0) return;
      final title = titleBuf.toDartString();

      final classBuf = arena<Uint16>(128).cast<Utf16>();
      final clsLen = GetClassName(hwnd, PWSTR(classBuf), 128).value;
      final windowClass = clsLen > 0 ? classBuf.toDartString() : '';

      final pidPtr = arena<Uint32>();
      GetWindowThreadProcessId(hwnd, pidPtr);
      final processName = _getProcessName(pidPtr.value, arena);

      final kind = MediaPlayerRouter.classifyPlayer(
        processName: processName,
        windowClass: windowClass,
        title: title,
      );
      if (kind != MediaPlayerKind.unknown) {
        candidates.add(
          DetectedPlayerWindow(
            hwnd: hwnd.address,
            processName: processName,
            windowClass: windowClass,
            title: title,
            kind: kind,
            isForeground: hwnd.address == fgHwnd,
          ),
        );
      }
    });
    return 1;
  }

  final callback =
      NativeCallable<Int32 Function(Pointer, IntPtr)>.isolateLocal(
        enumProc,
        exceptionalReturn: 1,
      );
  try {
    EnumWindows(callback.nativeFunction.cast(), const LPARAM(0));
  } finally {
    callback.close();
  }
  return MediaPlayerRouter.selectBestPlayer(candidates);
}

String _getProcessName(int pid, Arena arena) {
  if (pid == 0) return '';
  final openRes = OpenProcess(
    .new(_processQueryLimitedInformation),
    false,
    pid,
  );
  final handle = openRes.value;
  if (handle.address == 0) return '';
  try {
    final buf = arena<Uint16>(512).cast<Utf16>();
    final sizePtr = arena<Uint32>()..value = 512;
    final ok = QueryFullProcessImageName(
      handle,
      .new(0),
      PWSTR(buf),
      sizePtr,
    ).value;
    if (!ok) return '';
    return p.basename(buf.toDartString());
  } finally {
    CloseHandle(handle);
  }
}
