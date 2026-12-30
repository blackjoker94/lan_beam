import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/platform/media_player_router.dart';

void main() {
  group('MediaPlayerRouter.classifyPlayer', () {
    test('classifies PotPlayer by process name or window class', () {
      expect(
        MediaPlayerRouter.classifyPlayer(
          processName: 'PotPlayerMini64.exe',
          windowClass: 'PotPlayer64',
          title: 'Movie.mkv - PotPlayer',
        ),
        MediaPlayerKind.potPlayer,
      );
      expect(
        MediaPlayerRouter.classifyPlayer(
          processName: 'custom.exe',
          windowClass: 'PotPlayer',
          title: 'Clip',
        ),
        MediaPlayerKind.potPlayer,
      );
    });

    test('classifies MPC-HC and MPC-BE', () {
      expect(
        MediaPlayerRouter.classifyPlayer(
          processName: 'mpc-hc64.exe',
          windowClass: 'MediaPlayerClassicW',
          title: 'Show.mkv',
        ),
        MediaPlayerKind.mpc,
      );
      expect(
        MediaPlayerRouter.classifyPlayer(
          processName: 'mpc-be64.exe',
          windowClass: 'Other',
          title: 'Show.mkv',
        ),
        MediaPlayerKind.mpc,
      );
    });

    test('classifies VLC, MPV, Spotify, and browsers', () {
      expect(
        MediaPlayerRouter.classifyPlayer(
          processName: 'vlc.exe',
          windowClass: 'Qt5QWindowIcon',
          title: 'Concert - VLC media player',
        ),
        MediaPlayerKind.vlc,
      );
      expect(
        MediaPlayerRouter.classifyPlayer(
          processName: 'mpv.exe',
          windowClass: 'mpv',
          title: 'Anime.mkv',
        ),
        MediaPlayerKind.mpv,
      );
      expect(
        MediaPlayerRouter.classifyPlayer(
          processName: 'Spotify.exe',
          windowClass: 'Chrome_WidgetWin_0',
          title: 'Track Name',
        ),
        MediaPlayerKind.spotify,
      );
      expect(
        MediaPlayerRouter.classifyPlayer(
          processName: 'chrome.exe',
          windowClass: 'Chrome_WidgetWin_1',
          title: 'YouTube - Google Chrome',
        ),
        MediaPlayerKind.browser,
      );
    });

    test('returns unknown for unrelated apps', () {
      expect(
        MediaPlayerRouter.classifyPlayer(
          processName: 'explorer.exe',
          windowClass: 'CabinetWClass',
          title: 'Downloads',
        ),
        MediaPlayerKind.unknown,
      );
    });
  });

  group('MediaPlayerRouter.selectBestPlayer', () {
    test('prefers foreground player over background higher-priority player', () {
      const bgPot = DetectedPlayerWindow(
        hwnd: 100,
        processName: 'PotPlayerMini64.exe',
        windowClass: 'PotPlayer64',
        title: 'Movie - PotPlayer',
        kind: MediaPlayerKind.potPlayer,
        isForeground: false,
      );
      const fgVlc = DetectedPlayerWindow(
        hwnd: 200,
        processName: 'vlc.exe',
        windowClass: 'Qt5QWindowIcon',
        title: 'Video - VLC media player',
        kind: MediaPlayerKind.vlc,
        isForeground: true,
      );

      expect(MediaPlayerRouter.selectBestPlayer([bgPot, fgVlc]), same(fgVlc));
    });

    test('prefers browser tab with media title hint over generic browser tab', () {
      const genericTab = DetectedPlayerWindow(
        hwnd: 1,
        processName: 'chrome.exe',
        windowClass: 'Chrome_WidgetWin_1',
        title: 'Docs - Google Chrome',
        kind: MediaPlayerKind.browser,
        isForeground: false,
      );
      const ytTab = DetectedPlayerWindow(
        hwnd: 2,
        processName: 'chrome.exe',
        windowClass: 'Chrome_WidgetWin_1',
        title: 'Lofi Beats - YouTube - Google Chrome',
        kind: MediaPlayerKind.browser,
        isForeground: false,
      );

      expect(MediaPlayerRouter.selectBestPlayer([genericTab, ytTab]), same(ytTab));
    });
  });

  group('MediaPlayerRouter.cleanWindowTitle', () {
    test('strips known trailing player and browser suffixes', () {
      expect(
        MediaPlayerRouter.cleanWindowTitle(
          'Blade Runner 2049 - PotPlayer',
          MediaPlayerKind.potPlayer,
        ),
        'Blade Runner 2049',
      );
      expect(
        MediaPlayerRouter.cleanWindowTitle(
          'Flutter Tutorial - YouTube - Google Chrome',
          MediaPlayerKind.browser,
        ),
        'Flutter Tutorial - YouTube',
      );
    });
  });

  group('MediaPlayerRouter.planCommand', () {
    const potWindow = DetectedPlayerWindow(
      hwnd: 42,
      processName: 'PotPlayerMini64.exe',
      windowClass: 'PotPlayer64',
      title: 'Blade Runner - PotPlayer',
      kind: MediaPlayerKind.potPlayer,
      isForeground: false,
    );
    const mpcWindow = DetectedPlayerWindow(
      hwnd: 99,
      processName: 'mpc-hc64.exe',
      windowClass: 'MediaPlayerClassicW',
      title: 'Dune.mkv',
      kind: MediaPlayerKind.mpc,
      isForeground: false,
    );
    const browserWindow = DetectedPlayerWindow(
      hwnd: 77,
      processName: 'chrome.exe',
      windowClass: 'Chrome_WidgetWin_1',
      title: 'YouTube - Google Chrome',
      kind: MediaPlayerKind.browser,
      isForeground: true,
    );

    test('maps Tier 1 transport actions to global media virtual keys', () {
      expect(
        MediaPlayerRouter.planCommand(action: 'play_pause'),
        const GlobalMediaKeyPlan(MediaPlayerRouter.vkMediaPlayPause),
      );
      expect(
        MediaPlayerRouter.planCommand(action: 'next'),
        const GlobalMediaKeyPlan(MediaPlayerRouter.vkMediaNextTrack),
      );
      expect(
        MediaPlayerRouter.planCommand(action: 'prev'),
        const GlobalMediaKeyPlan(MediaPlayerRouter.vkMediaPrevTrack),
      );
    });

    test('maps Tier 2 seek actions to background WM_COMMAND for PotPlayer and MPC', () {
      expect(
        MediaPlayerRouter.planCommand(
          action: 'seek_back',
          activePlayer: potWindow,
        ),
        const WindowCommandPlan(
          hwnd: 42,
          commandId: MediaPlayerRouter.potSeekBackShort,
        ),
      );
      expect(
        MediaPlayerRouter.planCommand(
          action: 'seek_forward_long',
          activePlayer: potWindow,
        ),
        const WindowCommandPlan(
          hwnd: 42,
          commandId: MediaPlayerRouter.potSeekForwardLong,
        ),
      );
      expect(
        MediaPlayerRouter.planCommand(
          action: 'seek_back_long',
          activePlayer: mpcWindow,
        ),
        const WindowCommandPlan(
          hwnd: 99,
          commandId: MediaPlayerRouter.mpcSeekBackLarge,
        ),
      );
    });

    test('maps Tier 2 seek actions to targeted key chords for browser and VLC', () {
      expect(
        MediaPlayerRouter.planCommand(
          action: 'seek_back_long',
          activePlayer: browserWindow,
        ),
        const WindowKeyChordPlan(
          targetHwnd: 77,
          virtualKey: MediaPlayerRouter.vkKeyJ,
        ),
      );
      expect(
        MediaPlayerRouter.planCommand(
          action: 'seek_forward',
          activePlayer: const DetectedPlayerWindow(
            hwnd: 12,
            processName: 'vlc.exe',
            windowClass: 'Qt5QWindowIcon',
            title: 'Movie - VLC media player',
            kind: MediaPlayerKind.vlc,
            isForeground: true,
          ),
        ),
        const WindowKeyChordPlan(
          targetHwnd: 12,
          virtualKey: MediaPlayerRouter.vkRight,
          modifierKeys: [MediaPlayerRouter.vkShift],
        ),
      );
    });

    test('clamps Tier 3 volume_set to 0..100 and maps mute_toggle', () {
      expect(
        MediaPlayerRouter.planCommand(action: 'volume_set', value: 140),
        const VolumeSetPlan(100),
      );
      expect(
        MediaPlayerRouter.planCommand(action: 'volume_set', value: -5),
        const VolumeSetPlan(0),
      );
      expect(
        MediaPlayerRouter.planCommand(action: 'mute_toggle'),
        const MuteTogglePlan(),
      );
    });

    test('returns null for unknown action', () {
      expect(MediaPlayerRouter.planCommand(action: 'invalid_action'), isNull);
    });
  });
}
