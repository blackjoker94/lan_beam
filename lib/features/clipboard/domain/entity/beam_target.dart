/// Target routing choice for outbound clipboard and quick URL beams.
sealed class BeamTarget {
  const BeamTarget();
}

/// Targets a single paired peer (explicit [deviceIdOverride] or the current
/// active target from the session pool).
final class ActivePeerTarget extends BeamTarget {
  final String? deviceIdOverride;

  const ActivePeerTarget({this.deviceIdOverride});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ActivePeerTarget && other.deviceIdOverride == deviceIdOverride;

  @override
  int get hashCode => deviceIdOverride.hashCode;
}

/// Broadcasts the payload simultaneously to every currently online peer.
final class AllOnlinePeersTarget extends BeamTarget {
  const AllOnlinePeersTarget();

  @override
  bool operator ==(Object other) => other is AllOnlinePeersTarget;

  @override
  int get hashCode => runtimeType.hashCode;
}
