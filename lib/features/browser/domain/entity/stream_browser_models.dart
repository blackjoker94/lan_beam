import 'package:collection/collection.dart';

/// Enabled pinned media root exposed by a paired Windows PC (no raw host paths).
final class RemoteMediaRoot {
  final String id;
  final String label;

  const RemoteMediaRoot({required this.id, required this.label});

  factory RemoteMediaRoot.fromJson(Map<String, Object?> json) =>
      RemoteMediaRoot(
        id: (json['id'] as String?) ?? '',
        label: (json['label'] as String?) ?? 'Shared Folder',
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RemoteMediaRoot && other.id == id && other.label == label;

  @override
  int get hashCode => Object.hash(id, label);
}

/// Directory or file entry returned by `GET /api/v1/stream/browse`.
final class RemoteBrowseEntry {
  final String name;
  final String relativePath;
  final bool isDir;
  final int sizeBytes;
  final String mimeType;
  final bool isStreamableMedia;
  final int modifiedAtMs;

  const RemoteBrowseEntry({
    required this.name,
    required this.relativePath,
    required this.isDir,
    required this.sizeBytes,
    required this.mimeType,
    required this.isStreamableMedia,
    this.modifiedAtMs = 0,
  });

  factory RemoteBrowseEntry.fromJson(Map<String, Object?> json) =>
      RemoteBrowseEntry(
        name: (json['name'] as String?) ?? '',
        relativePath: (json['relativePath'] as String?) ?? '',
        isDir: (json['isDir'] as bool?) ?? false,
        sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
        mimeType: (json['mimeType'] as String?) ?? 'application/octet-stream',
        isStreamableMedia: (json['isStreamableMedia'] as bool?) ?? false,
        modifiedAtMs: (json['modifiedAtMs'] as num?)?.toInt() ?? 0,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RemoteBrowseEntry &&
          other.name == name &&
          other.relativePath == relativePath &&
          other.isDir == isDir &&
          other.sizeBytes == sizeBytes &&
          other.mimeType == mimeType &&
          other.isStreamableMedia == isStreamableMedia &&
          other.modifiedAtMs == modifiedAtMs;

  @override
  int get hashCode => Object.hash(
    name,
    relativePath,
    isDir,
    sizeBytes,
    mimeType,
    isStreamableMedia,
    modifiedAtMs,
  );
}

/// Directory listing returned by the PC's pinned zero-copy browser endpoint.
final class BrowseDirectoryListing {
  final String rootId;
  final String rootLabel;
  final String relativePath;
  final List<RemoteBrowseEntry> entries;

  const BrowseDirectoryListing({
    required this.rootId,
    required this.rootLabel,
    required this.relativePath,
    required this.entries,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BrowseDirectoryListing &&
          other.rootId == rootId &&
          other.rootLabel == rootLabel &&
          other.relativePath == relativePath &&
          const ListEquality<RemoteBrowseEntry>().equals(
            other.entries,
            entries,
          );

  @override
  int get hashCode => Object.hash(
    rootId,
    rootLabel,
    relativePath,
    const ListEquality<RemoteBrowseEntry>().hash(entries),
  );
}

/// Localhost loopback stream URL prepared for an external player (zero tokens).
final class PreparedStreamLink {
  final String localUrl;
  final String fileName;
  final String mimeType;

  const PreparedStreamLink({
    required this.localUrl,
    required this.fileName,
    required this.mimeType,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PreparedStreamLink &&
          other.localUrl == localUrl &&
          other.fileName == fileName &&
          other.mimeType == mimeType;

  @override
  int get hashCode => Object.hash(localUrl, fileName, mimeType);
}
