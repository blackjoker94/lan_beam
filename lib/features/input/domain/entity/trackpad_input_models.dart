/// Transport mode currently active for Phase 5 trackpad/scroll input.
enum InputTransportMode {
  wssFallback('TLS WSS'),
  udpFastPath('UDP Low-Latency');

  final String label;
  const InputTransportMode(this.label);
}

enum InputButton {
  left('left'),
  right('right'),
  middle('middle');

  final String wireValue;
  const InputButton(this.wireValue);
}

enum InputClickKind {
  click('click'),
  doubleClick('double_click'),
  down('down'),
  up('up');

  final String wireValue;
  const InputClickKind(this.wireValue);
}

enum InputSpecialKey {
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
  const InputSpecialKey(this.wireValue);
}

enum InputMovieHotkey {
  fullscreen('fullscreen', 'Fullscreen'),
  subtitles('subtitles', 'Subtitles'),
  audioTrack('audio_track', 'Audio'),
  screenOff('screen_off', 'Screen Off'),
  screenWake('screen_wake', 'Wake Screen');

  final String wireValue;
  final String label;
  const InputMovieHotkey(this.wireValue, this.label);
}

/// Pure-Dart status snapshot for a peer's or local PC's Phase 5 input channel.
final class InputChannelStatus {
  final InputTransportMode transportMode;
  final int? udpPort;
  final int eventsHandledCount;
  final String lastEventSummary;

  const InputChannelStatus({
    this.transportMode = InputTransportMode.wssFallback,
    this.udpPort,
    this.eventsHandledCount = 0,
    this.lastEventSummary = 'Ready',
  });

  bool get isUdpFastPath => transportMode == InputTransportMode.udpFastPath;

  InputChannelStatus copyWith({
    InputTransportMode? transportMode,
    int? Function()? udpPort,
    int? eventsHandledCount,
    String? lastEventSummary,
  }) => InputChannelStatus(
    transportMode: transportMode ?? this.transportMode,
    udpPort: udpPort != null ? udpPort() : this.udpPort,
    eventsHandledCount: eventsHandledCount ?? this.eventsHandledCount,
    lastEventSummary: lastEventSummary ?? this.lastEventSummary,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InputChannelStatus &&
          other.transportMode == transportMode &&
          other.udpPort == udpPort &&
          other.eventsHandledCount == eventsHandledCount &&
          other.lastEventSummary == lastEventSummary;

  @override
  int get hashCode =>
      Object.hash(transportMode, udpPort, eventsHandledCount, lastEventSummary);
}

/// Safe LAN projection of a PC-owned Custom Macro Deck tile (no local file paths).
final class CustomMacroTile {
  final String id;
  final String label;
  final String icon;
  final String accent;
  final String actionSummary;

  const CustomMacroTile({
    required this.id,
    required this.label,
    required this.icon,
    required this.accent,
    required this.actionSummary,
  });

  factory CustomMacroTile.fromJson(Map<String, Object?> json) =>
      CustomMacroTile(
        id: (json['id'] as String?) ?? '',
        label: (json['label'] as String?) ?? 'Macro',
        icon: (json['icon'] as String?) ?? 'bolt',
        accent: (json['accent'] as String?) ?? 'neutral',
        actionSummary: (json['actionSummary'] as String?) ?? 'Action',
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CustomMacroTile &&
          other.id == id &&
          other.label == label &&
          other.icon == icon &&
          other.accent == accent &&
          other.actionSummary == actionSummary;

  @override
  int get hashCode => Object.hash(id, label, icon, accent, actionSummary);
}
