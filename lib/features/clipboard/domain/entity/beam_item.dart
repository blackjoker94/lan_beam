import 'dart:typed_data';

enum BeamItemKind { text, url, image }

enum BeamDirection { incoming, outgoing }

/// Memory-only clipboard, URL, or PNG image beam history entry.
///
/// Redacts [content] and omits raw [imageBytes] in [toString] so sensitive
/// clipboard values never leak into debug or crash logs.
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
  final String? imageId;
  final int? imageWidth;
  final int? imageHeight;
  final int? imageSizeBytes;
  final Uint8List? imageBytes;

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
    this.imageId,
    this.imageWidth,
    this.imageHeight,
    this.imageSizeBytes,
    this.imageBytes,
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
          other.recipientCount == recipientCount &&
          other.imageId == imageId &&
          other.imageWidth == imageWidth &&
          other.imageHeight == imageHeight &&
          other.imageSizeBytes == imageSizeBytes &&
          other.imageBytes?.length == imageBytes?.length;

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
    imageId,
    imageWidth,
    imageHeight,
    imageSizeBytes,
    imageBytes?.length,
  );

  @override
  String toString() =>
      'ClipboardBeamItem(id: $id, kind: ${kind.name}, direction: ${direction.name}, length: ${content.length}, imageId: $imageId, content: <redacted>)';
}
