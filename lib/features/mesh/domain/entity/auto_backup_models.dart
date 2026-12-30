import 'package:collection/collection.dart';

/// Persisted Android → PC incremental Auto-Backup rule.
final class AutoBackupRule {
  final String id;
  final String label;
  final List<String> localFolders;
  final String targetDeviceId;
  final String targetDeviceName;
  final bool enabled;
  final bool wifiOnly;
  final int backedUpCount;
  final int skippedCount;
  final DateTime? lastSyncAt;

  const AutoBackupRule({
    required this.id,
    required this.label,
    required this.localFolders,
    required this.targetDeviceId,
    required this.targetDeviceName,
    this.enabled = true,
    this.wifiOnly = true,
    this.backedUpCount = 0,
    this.skippedCount = 0,
    this.lastSyncAt,
  });

  AutoBackupRule copyWith({
    String? id,
    String? label,
    List<String>? localFolders,
    String? targetDeviceId,
    String? targetDeviceName,
    bool? enabled,
    bool? wifiOnly,
    int? backedUpCount,
    int? skippedCount,
    DateTime? lastSyncAt,
  }) {
    return AutoBackupRule(
      id: id ?? this.id,
      label: label ?? this.label,
      localFolders: localFolders ?? this.localFolders,
      targetDeviceId: targetDeviceId ?? this.targetDeviceId,
      targetDeviceName: targetDeviceName ?? this.targetDeviceName,
      enabled: enabled ?? this.enabled,
      wifiOnly: wifiOnly ?? this.wifiOnly,
      backedUpCount: backedUpCount ?? this.backedUpCount,
      skippedCount: skippedCount ?? this.skippedCount,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'localFolders': localFolders,
    'targetDeviceId': targetDeviceId,
    'targetDeviceName': targetDeviceName,
    'enabled': enabled,
    'wifiOnly': wifiOnly,
    'backedUpCount': backedUpCount,
    'skippedCount': skippedCount,
    'lastSyncAtMs': lastSyncAt?.millisecondsSinceEpoch,
  };

  factory AutoBackupRule.fromJson(Map<String, Object?> json) {
    final rawFolders = json['localFolders'];
    final folders = rawFolders is List
        ? rawFolders.whereType<String>().toList(growable: false)
        : const <String>[];
    final lastMs = json['lastSyncAtMs'];
    return AutoBackupRule(
      id: (json['id'] as String?) ?? '',
      label: (json['label'] as String?) ?? 'DCIM/Screenshots',
      localFolders: folders,
      targetDeviceId: (json['targetDeviceId'] as String?) ?? '',
      targetDeviceName: (json['targetDeviceName'] as String?) ?? 'PC',
      enabled: (json['enabled'] as bool?) ?? true,
      wifiOnly: (json['wifiOnly'] as bool?) ?? true,
      backedUpCount: (json['backedUpCount'] as num?)?.toInt() ?? 0,
      skippedCount: (json['skippedCount'] as num?)?.toInt() ?? 0,
      lastSyncAt: lastMs is num
          ? DateTime.fromMillisecondsSinceEpoch(lastMs.toInt())
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AutoBackupRule &&
          other.id == id &&
          other.label == label &&
          const ListEquality<String>().equals(
            other.localFolders,
            localFolders,
          ) &&
          other.targetDeviceId == targetDeviceId &&
          other.targetDeviceName == targetDeviceName &&
          other.enabled == enabled &&
          other.wifiOnly == wifiOnly &&
          other.backedUpCount == backedUpCount &&
          other.skippedCount == skippedCount &&
          other.lastSyncAt == lastSyncAt;

  @override
  int get hashCode => Object.hash(
    id,
    label,
    const ListEquality<String>().hash(localFolders),
    targetDeviceId,
    targetDeviceName,
    enabled,
    wifiOnly,
    backedUpCount,
    skippedCount,
    lastSyncAt,
  );
}

/// Candidate file discovered locally for incremental SHA-256 backup manifest.
final class BackupCandidateFile {
  final String fullPath;
  final String relativePath;
  final String fileName;
  final int sizeBytes;
  final String sha256;
  final int modifiedAtMs;

  const BackupCandidateFile({
    required this.fullPath,
    required this.relativePath,
    required this.fileName,
    required this.sizeBytes,
    required this.sha256,
    required this.modifiedAtMs,
  });

  Map<String, Object?> toManifestJson() => {
    'relativePath': relativePath,
    'fileName': fileName,
    'sizeBytes': sizeBytes,
    'sha256': sha256,
    'modifiedAtMs': modifiedAtMs,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BackupCandidateFile &&
          other.fullPath == fullPath &&
          other.relativePath == relativePath &&
          other.fileName == fileName &&
          other.sizeBytes == sizeBytes &&
          other.sha256 == sha256 &&
          other.modifiedAtMs == modifiedAtMs;

  @override
  int get hashCode => Object.hash(
    fullPath,
    relativePath,
    fileName,
    sizeBytes,
    sha256,
    modifiedAtMs,
  );
}

enum AutoBackupStatusKind { idle, scanning, syncing, completed, rejected, error }

final class AutoBackupStatus {
  final AutoBackupStatusKind kind;
  final String? ruleId;
  final int backedUpCount;
  final int skippedCount;
  final String message;

  const AutoBackupStatus({
    this.kind = AutoBackupStatusKind.idle,
    this.ruleId,
    this.backedUpCount = 0,
    this.skippedCount = 0,
    this.message = 'Ready for incremental LAN backup',
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AutoBackupStatus &&
          other.kind == kind &&
          other.ruleId == ruleId &&
          other.backedUpCount == backedUpCount &&
          other.skippedCount == skippedCount &&
          other.message == message;

  @override
  int get hashCode =>
      Object.hash(kind, ruleId, backedUpCount, skippedCount, message);
}
