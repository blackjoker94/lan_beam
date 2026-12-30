/// Supported media player families for LanBeam's 3-tier universal engine.
enum MediaPlayerKind {
  potPlayer('PotPlayer'),
  mpc('MPC-HC/BE'),
  vlc('VLC'),
  mpv('MPV'),
  kmPlayer('KMPlayer'),
  gomPlayer('GOM Player'),
  wmp('Media Player'),
  spotify('Spotify'),
  browser('Browser'),
  unknown('System Audio');

  final String displayName;
  const MediaPlayerKind(this.displayName);
}

/// Snapshot of a visible top-level media or browser window discovered on Windows.
final class DetectedPlayerWindow {
  final int hwnd;
  final String processName;
  final String windowClass;
  final String title;
  final MediaPlayerKind kind;
  final bool isForeground;

  const DetectedPlayerWindow({
    required this.hwnd,
    required this.processName,
    required this.windowClass,
    required this.title,
    required this.kind,
    required this.isForeground,
  });
}

/// Pure-Dart dispatch instruction produced by [MediaPlayerRouter].
sealed class MediaDispatchPlan {
  const MediaDispatchPlan();
}

/// Tier 1 global hardware media key (`VK_MEDIA_PLAY_PAUSE`, `NEXT`, `PREV`).
final class GlobalMediaKeyPlan extends MediaDispatchPlan {
  final int virtualKey;
  const GlobalMediaKeyPlan(this.virtualKey);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GlobalMediaKeyPlan && other.virtualKey == virtualKey;

  @override
  int get hashCode => virtualKey.hashCode;
}

/// Tier 2 direct background `WM_COMMAND` message (works unfocused).
final class WindowCommandPlan extends MediaDispatchPlan {
  final int hwnd;
  final int commandId;

  const WindowCommandPlan({
    required this.hwnd,
    required this.commandId,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WindowCommandPlan &&
          other.hwnd == hwnd &&
          other.commandId == commandId;

  @override
  int get hashCode => Object.hash(hwnd, commandId);
}

/// Tier 2 targeted key chord dispatched to a media player or browser window.
final class WindowKeyChordPlan extends MediaDispatchPlan {
  final int? targetHwnd;
  final int virtualKey;
  final List<int> modifierKeys;

  const WindowKeyChordPlan({
    required this.targetHwnd,
    required this.virtualKey,
    this.modifierKeys = const [],
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! WindowKeyChordPlan) return false;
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

/// Tier 3 Core Audio master volume adjustment (`0..100`).
final class VolumeSetPlan extends MediaDispatchPlan {
  final int volumePercent;
  const VolumeSetPlan(this.volumePercent);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VolumeSetPlan && other.volumePercent == volumePercent;

  @override
  int get hashCode => volumePercent.hashCode;
}

/// Tier 3 Core Audio mute toggle.
final class MuteTogglePlan extends MediaDispatchPlan {
  const MuteTogglePlan();

  @override
  bool operator ==(Object other) => other is MuteTogglePlan;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// Pure-Dart 3-tier universal media player classifier and command router.
///
/// Zero Flutter and zero Win32 imports so all routing decisions are tested
/// deterministically on every platform.
abstract final class MediaPlayerRouter {
  // Tier 1 global virtual keys
  static const int vkMediaNextTrack = 0xB0;
  static const int vkMediaPrevTrack = 0xB1;
  static const int vkMediaPlayPause = 0xB3;
  static const int vkVolumeMute = 0xAD;

  // Navigation / modifier virtual keys
  static const int vkShift = 0x10;
  static const int vkControl = 0x11;
  static const int vkMenu = 0x12; // Alt
  static const int vkLeft = 0x25;
  static const int vkUp = 0x26;
  static const int vkRight = 0x27;
  static const int vkDown = 0x28;
  static const int vkKeyJ = 0x4A;
  static const int vkKeyL = 0x4C;

  // PotPlayer WM_COMMAND IDs (background seek)
  static const int potSeekBackShort = 10059;
  static const int potSeekForwardShort = 10060;
  static const int potSeekBackLong = 10061;
  static const int potSeekForwardLong = 10062;

  // MPC-HC / MPC-BE WM_COMMAND IDs (background seek)
  static const int mpcSeekBackMedium = 901;
  static const int mpcSeekForwardMedium = 902;
  static const int mpcSeekBackLarge = 903;
  static const int mpcSeekForwardLarge = 904;

  static const Set<String> _browserProcesses = {
    'brave.exe',
    'chrome.exe',
    'msedge.exe',
    'firefox.exe',
    'opera.exe',
    'vivaldi.exe',
  };

  static const List<String> _mediaTitleHints = [
    'youtube',
    'netflix',
    'twitch',
    'prime video',
    'disney+',
    'plex',
    'jellyfin',
    'vimeo',
    'spotify',
    'soundcloud',
  ];

  /// Classifies a top-level window into its [MediaPlayerKind].
  static MediaPlayerKind classifyPlayer({
    required String processName,
    required String windowClass,
    required String title,
  }) {
    final proc = processName.toLowerCase().trim();
    final cls = windowClass.toLowerCase().trim();
    final ttl = title.toLowerCase().trim();

    if (proc.contains('potplayer') || cls.startsWith('potplayer')) {
      return MediaPlayerKind.potPlayer;
    }
    if (proc.contains('mpc-hc') ||
        proc.contains('mpc-be') ||
        cls == 'mediaplayerclassicw') {
      return MediaPlayerKind.mpc;
    }
    if (proc == 'vlc.exe' ||
        (cls.startsWith('qt') && ttl.endsWith('vlc media player'))) {
      return MediaPlayerKind.vlc;
    }
    if (proc == 'mpv.exe' || cls == 'mpv') {
      return MediaPlayerKind.mpv;
    }
    if (proc.contains('kmplayer')) {
      return MediaPlayerKind.kmPlayer;
    }
    if (proc.contains('gom.exe') || proc.contains('gomplayer')) {
      return MediaPlayerKind.gomPlayer;
    }
    if (proc == 'wmplayer.exe' || proc == 'microsoft.media.player.exe') {
      return MediaPlayerKind.wmp;
    }
    if (proc == 'spotify.exe') {
      return MediaPlayerKind.spotify;
    }
    if (_browserProcesses.contains(proc)) {
      return MediaPlayerKind.browser;
    }
    return MediaPlayerKind.unknown;
  }

  /// Selects the best active player window using deterministic priority rules.
  static DetectedPlayerWindow? selectBestPlayer(
    List<DetectedPlayerWindow> candidates,
  ) {
    final valid = candidates
        .where((w) => w.kind != MediaPlayerKind.unknown && w.title.trim().isNotEmpty)
        .toList(growable: false);
    if (valid.isEmpty) return null;

    int score(DetectedPlayerWindow w) {
      var pts = _kindPriority(w.kind);
      if (w.isForeground) pts += 1000;
      if (w.kind == MediaPlayerKind.browser && _looksLikeMediaTitle(w.title)) {
        pts += 80;
      }
      return pts;
    }

    DetectedPlayerWindow best = valid.first;
    var bestScore = score(best);
    for (var i = 1; i < valid.length; i++) {
      final candidate = valid[i];
      final s = score(candidate);
      if (s > bestScore) {
        best = candidate;
        bestScore = s;
      }
    }
    return best;
  }

  static int _kindPriority(MediaPlayerKind kind) => switch (kind) {
    MediaPlayerKind.potPlayer => 300,
    MediaPlayerKind.mpc => 290,
    MediaPlayerKind.vlc => 280,
    MediaPlayerKind.mpv => 270,
    MediaPlayerKind.kmPlayer => 250,
    MediaPlayerKind.gomPlayer => 240,
    MediaPlayerKind.wmp => 220,
    MediaPlayerKind.spotify => 210,
    MediaPlayerKind.browser => 100,
    MediaPlayerKind.unknown => 0,
  };

  static bool _looksLikeMediaTitle(String title) {
    final lower = title.toLowerCase();
    for (final hint in _mediaTitleHints) {
      if (lower.contains(hint)) return true;
    }
    return false;
  }

  /// Strips noisy trailing player/browser suffixes from a window title.
  static String cleanWindowTitle(String rawTitle, MediaPlayerKind kind) {
    var result = rawTitle.trim();
    if (result.isEmpty) return '';

    const suffixes = [
      ' - PotPlayer',
      ' - VLC media player',
      ' - Media Player Classic',
      ' - MPC-HC',
      ' - MPC-BE',
      ' - mpv',
      ' - KMPlayer',
      ' - GOM Player',
      ' - Brave',
      ' - Google Chrome',
      ' - Microsoft\u200B Edge',
      ' - Microsoft Edge',
      ' — Mozilla Firefox',
      ' - Mozilla Firefox',
    ];
    for (final suffix in suffixes) {
      if (result.endsWith(suffix)) {
        result = result.substring(0, result.length - suffix.length).trim();
        break;
      }
    }
    return result;
  }

  /// Plans the exact Tier 1 / Tier 2 / Tier 3 dispatch instruction for [action].
  static MediaDispatchPlan? planCommand({
    required String action,
    int? value,
    DetectedPlayerWindow? activePlayer,
  }) {
    switch (action) {
      case 'play_pause':
        return const GlobalMediaKeyPlan(vkMediaPlayPause);
      case 'next':
        return const GlobalMediaKeyPlan(vkMediaNextTrack);
      case 'prev':
        return const GlobalMediaKeyPlan(vkMediaPrevTrack);
      case 'mute_toggle':
        return const MuteTogglePlan();
      case 'volume_set':
        return VolumeSetPlan((value ?? 0).clamp(0, 100));
      case 'seek_back':
      case 'seek_forward':
      case 'seek_back_long':
      case 'seek_forward_long':
        return _planSeek(action, activePlayer);
      default:
        return null;
    }
  }

  static MediaDispatchPlan _planSeek(
    String action,
    DetectedPlayerWindow? player,
  ) {
    final isBack = action == 'seek_back' || action == 'seek_back_long';
    final isLong = action == 'seek_back_long' || action == 'seek_forward_long';
    final kind = player?.kind ?? MediaPlayerKind.unknown;
    final hwnd = player?.hwnd;

    // Tier 2: Direct background WM_COMMAND seek for PotPlayer & MPC-HC/BE.
    if (hwnd != null && kind == MediaPlayerKind.potPlayer) {
      final cmdId = isLong
          ? (isBack ? potSeekBackLong : potSeekForwardLong)
          : (isBack ? potSeekBackShort : potSeekForwardShort);
      return WindowCommandPlan(hwnd: hwnd, commandId: cmdId);
    }
    if (hwnd != null && kind == MediaPlayerKind.mpc) {
      final cmdId = isLong
          ? (isBack ? mpcSeekBackLarge : mpcSeekForwardLarge)
          : (isBack ? mpcSeekBackMedium : mpcSeekForwardMedium);
      return WindowCommandPlan(hwnd: hwnd, commandId: cmdId);
    }

    // Tier 2: Targeted key chords for VLC, MPV, browsers, and other players.
    return switch (kind) {
      MediaPlayerKind.vlc => WindowKeyChordPlan(
        targetHwnd: hwnd,
        virtualKey: isBack ? vkLeft : vkRight,
        modifierKeys: [isLong ? vkMenu : vkShift],
      ),
      MediaPlayerKind.mpv => WindowKeyChordPlan(
        targetHwnd: hwnd,
        virtualKey: isLong
            ? (isBack ? vkDown : vkUp)
            : (isBack ? vkLeft : vkRight),
      ),
      MediaPlayerKind.browser => WindowKeyChordPlan(
        targetHwnd: hwnd,
        virtualKey: isLong
            ? (isBack ? vkKeyJ : vkKeyL)
            : (isBack ? vkLeft : vkRight),
      ),
      _ => WindowKeyChordPlan(
        targetHwnd: hwnd,
        virtualKey: isBack ? vkLeft : vkRight,
        modifierKeys: isLong ? const [vkControl] : const [],
      ),
    };
  }
}
