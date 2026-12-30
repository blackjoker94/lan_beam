enum BeamItemKind { text, url }

enum BeamDirection { incoming, outgoing }

/// Memory-only clipboard or URL beam history entry.
///
/// Redacts [content] in [toString] so sensitive clipboard values never leak
/// into debug or crash logs.
final class ClipboardBeamItem {
  final String id;
  final BeamItemKind kind;
  final BeamDirection direction;
  final String content;
  final String sha256;
  final String peerDeviceId;
  final String peerDeviceName;
  final DateTime timestamp;
  final bool isAutoSync;
  final bool isBroadcast;
  final int recipientCount;

  const ClipboardBeamItem({
    required this.id,
    required this.kind,
    required this.direction,
    required this.content,
    required this.sha256,
    required this.peerDeviceId,
    required this.peerDeviceName,
    required this.timestamp,
    this.isAutoSync = false,
    this.isBroadcast = false,
    this.recipientCount = 1,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ClipboardBeamItem &&
          other.id == id &&
          other.kind == kind &&
          other.direction == direction &&
          other.content == content &&
          other.sha256 == sha256 &&
          other.peerDeviceId == peerDeviceId &&
          other.peerDeviceName == peerDeviceName &&
          other.timestamp == timestamp &&
          other.isAutoSync == isAutoSync &&
          other.isBroadcast == isBroadcast &&
          other.recipientCount == recipientCount;

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    direction,
    content,
    sha256,
    peerDeviceId,
    peerDeviceName,
    timestamp,
    isAutoSync,
    isBroadcast,
    recipientCount,
  );

  @override
  String toString() =>
      'ClipboardBeamItem(id: $id, kind: ${kind.name}, direction: ${direction.name}, length: ${content.length}, content: <redacted>)';
}
