import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/platform/input_hotkey_router.dart';
import 'package:lan_beam/core/platform/media_player_router.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';

void main() {
  group('InputHotkeyRouter pointer math', () {
    test('clamps deltas to protocol bounds', () {
      expect(
        InputHotkeyRouter.clampDelta(9999),
        ProtocolConstants.maxPointerDelta,
      );
      expect(
        InputHotkeyRouter.clampDelta(-9999),
        -ProtocolConstants.maxPointerDelta,
      );
      expect(InputHotkeyRouter.clampDelta(12.6), 13);
    });

    test('scales pointer delta with sensitivity and velocity acceleration', () {
      final slow = InputHotkeyRouter.scalePointerDelta(
        dx: 2,
        dy: 0,
        sensitivity: 1.5,
      );
      final fast = InputHotkeyRouter.scalePointerDelta(
        dx: 30,
        dy: 0,
        sensitivity: 1.5,
      );
      expect(slow.dx, greaterThan(0));
      expect(fast.dx, greaterThan(slow.dx * 15));
    });
  });

  group('InputHotkeyRouter.mapSpecialKeyToVk', () {
    test('maps special keys to Win32 virtual keys', () {
      expect(
        InputHotkeyRouter.mapSpecialKeyToVk(SpecialKey.enter),
        InputHotkeyRouter.vkReturn,
      );
      expect(
        InputHotkeyRouter.mapSpecialKeyToVk(SpecialKey.backspace),
        InputHotkeyRouter.vkBack,
      );
      expect(
        InputHotkeyRouter.mapSpecialKeyToVk(SpecialKey.escape),
        InputHotkeyRouter.vkEscape,
      );
      expect(
        InputHotkeyRouter.mapSpecialKeyToVk(SpecialKey.tab),
        InputHotkeyRouter.vkTab,
      );
      expect(
        InputHotkeyRouter.mapSpecialKeyToVk(SpecialKey.space),
        InputHotkeyRouter.vkSpace,
      );
    });
  });

  group('InputHotkeyRouter.planMovieHotkey', () {
    const pot = DetectedPlayerWindow(
      hwnd: 10,
      processName: 'PotPlayerMini64.exe',
      windowClass: 'PotPlayer64',
      title: 'Movie - PotPlayer',
      kind: MediaPlayerKind.potPlayer,
      isForeground: true,
    );
    const mpc = DetectedPlayerWindow(
      hwnd: 20,
      processName: 'mpc-hc64.exe',
      windowClass: 'MediaPlayerClassicW',
      title: 'Film.mkv',
      kind: MediaPlayerKind.mpc,
      isForeground: true,
    );
    const vlc = DetectedPlayerWindow(
      hwnd: 30,
      processName: 'vlc.exe',
      windowClass: 'Qt5QWindowIcon',
      title: 'Show - VLC media player',
      kind: MediaPlayerKind.vlc,
      isForeground: true,
    );
    const mpv = DetectedPlayerWindow(
      hwnd: 40,
      processName: 'mpv.exe',
      windowClass: 'mpv',
      title: 'Anime.mkv',
      kind: MediaPlayerKind.mpv,
      isForeground: true,
    );
    const browser = DetectedPlayerWindow(
      hwnd: 50,
      processName: 'brave.exe',
      windowClass: 'Chrome_WidgetWin_1',
      title: 'YouTube - Brave',
      kind: MediaPlayerKind.browser,
      isForeground: true,
    );

    test('screenOff returns MonitorPowerOffPlan regardless of player', () {
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.screenOff,
          activePlayer: pot,
        ),
        const MonitorPowerOffPlan(),
      );
    });

    test('screenWake returns MonitorWakePlan regardless of player', () {
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.screenWake,
          activePlayer: pot,
        ),
        const MonitorWakePlan(),
      );
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.screenWake,
          activePlayer: null,
        ),
        const MonitorWakePlan(),
      );
    });

    test('fullscreen maps per detected player', () {
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.fullscreen,
          activePlayer: pot,
        ),
        const HotkeyKeyChordPlan(
          targetHwnd: 10,
          virtualKey: InputHotkeyRouter.vkReturn,
        ),
      );
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.fullscreen,
          activePlayer: mpc,
        ),
        const HotkeyKeyChordPlan(
          targetHwnd: 20,
          virtualKey: InputHotkeyRouter.vkReturn,
          modifierKeys: [InputHotkeyRouter.vkMenu],
        ),
      );
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.fullscreen,
          activePlayer: browser,
        ),
        const HotkeyKeyChordPlan(
          targetHwnd: 50,
          virtualKey: InputHotkeyRouter.vkKeyF,
        ),
      );
    });

    test('subtitles and audioTrack map per detected player', () {
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.subtitles,
          activePlayer: pot,
        ),
        const HotkeyKeyChordPlan(
          targetHwnd: 10,
          virtualKey: InputHotkeyRouter.vkKeyL,
        ),
      );
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.subtitles,
          activePlayer: browser,
        ),
        const HotkeyKeyChordPlan(
          targetHwnd: 50,
          virtualKey: InputHotkeyRouter.vkKeyC,
        ),
      );
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.audioTrack,
          activePlayer: vlc,
        ),
        const HotkeyKeyChordPlan(
          targetHwnd: 30,
          virtualKey: InputHotkeyRouter.vkKeyB,
        ),
      );
      expect(
        InputHotkeyRouter.planMovieHotkey(
          hotkey: MovieHotkey.audioTrack,
          activePlayer: mpv,
        ),
        const HotkeyKeyChordPlan(
          targetHwnd: 40,
          virtualKey: InputHotkeyRouter.vkKey3,
          modifierKeys: [InputHotkeyRouter.vkShift],
        ),
      );
    });
  });
}
