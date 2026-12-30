/// Pure-Dart snapshot of a remote PC's master volume & active media player.
final class RemoteMediaSnapshot {
  final int volumePercent;
  final bool isMuted;
  final String activePlayerName;
  final String activePlayerTitle;
  final String playerKind;

  const RemoteMediaSnapshot({
    this.volumePercent = 0,
    this.isMuted = false,
    this.activePlayerName = 'System Audio',
    this.activePlayerTitle = 'Ready for playback',
    this.playerKind = 'unknown',
  });

  RemoteMediaSnapshot copyWith({
    int? volumePercent,
    bool? isMuted,
    String? activePlayerName,
    String? activePlayerTitle,
    String? playerKind,
  }) => RemoteMediaSnapshot(
    volumePercent: volumePercent ?? this.volumePercent,
    isMuted: isMuted ?? this.isMuted,
    activePlayerName: activePlayerName ?? this.activePlayerName,
    activePlayerTitle: activePlayerTitle ?? this.activePlayerTitle,
    playerKind: playerKind ?? this.playerKind,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RemoteMediaSnapshot &&
          other.volumePercent == volumePercent &&
          other.isMuted == isMuted &&
          other.activePlayerName == activePlayerName &&
          other.activePlayerTitle == activePlayerTitle &&
          other.playerKind == playerKind;

  @override
  int get hashCode => Object.hash(
    volumePercent,
    isMuted,
    activePlayerName,
    activePlayerTitle,
    playerKind,
  );
}
