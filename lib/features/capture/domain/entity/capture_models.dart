import 'dart:typed_data';

/// Metadata describing a display reported by a remote Windows PC.
final class RemoteDisplayInfo {
  final String id;
  final String name;
  final int width;
  final int height;
  final bool isPrimary;

  const RemoteDisplayInfo({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    required this.isPrimary,
  });

  factory RemoteDisplayInfo.fromJson(Map<String, Object?> json) =>
      RemoteDisplayInfo(
        id: (json['id'] as String?) ?? 'display-0',
        name: (json['name'] as String?) ?? 'Display',
        width: (json['width'] as num?)?.toInt() ?? 0,
        height: (json['height'] as num?)?.toInt() ?? 0,
        isPrimary: json['isPrimary'] == true,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RemoteDisplayInfo &&
          other.id == id &&
          other.name == name &&
          other.width == width &&
          other.height == height &&
          other.isPrimary == isPrimary;

  @override
  int get hashCode => Object.hash(id, name, width, height, isPrimary);
}

/// Result of a 1-tap PC screenshot grab saved locally on Android.
final class CapturedScreenshotResult {
  final Uint8List bytes;
  final int width;
  final int height;
  final String savedPath;
  final DateTime capturedAt;

  const CapturedScreenshotResult({
    required this.bytes,
    required this.width,
    required this.height,
    required this.savedPath,
    required this.capturedAt,
  });
}

/// Identifies a live Phase 10 / v2.1 capture stream.
enum CaptureStreamKind { peek, mic, cam, pcAudio }

/// Lifecycle event emitted when a capture stream stops remotely or ends on EOF.
final class CaptureStreamStoppedEvent {
  final CaptureStreamKind kind;
  final String? reason;

  const CaptureStreamStoppedEvent({required this.kind, this.reason});
}
