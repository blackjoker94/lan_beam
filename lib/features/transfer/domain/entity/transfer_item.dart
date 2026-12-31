enum TransferDirection { incoming, outgoing }

enum TransferStatus {
  awaitingAccept,
  transferring,
  paused,
  completed,
  failed,
  cancelled,
}

/// Pure-Dart domain entity representing a single streaming file transfer.
final class TransferItem {
  final String batchId;
  final String fileId;
  final String fileName;
  final String? relativePath;
  final int sizeBytes;
  final int bytesTransferred;
  final double speedBps;
  final String mimeType;
  final TransferDirection direction;
  final TransferStatus status;
  final bool resumable;
  final String peerDeviceId;
  final String peerDeviceName;
  final String? savedPath;
  final String? sha256Hex;
  final String? errorMessage;
  final DateTime startedAt;
  final DateTime? completedAt;

  const TransferItem({
    required this.batchId,
    required this.fileId,
    required this.fileName,
    this.relativePath,
    required this.sizeBytes,
    required this.bytesTransferred,
    required this.speedBps,
    required this.mimeType,
    required this.direction,
    required this.status,
    this.resumable = false,
    required this.peerDeviceId,
    required this.peerDeviceName,
    required this.startedAt,
    this.savedPath,
    this.sha256Hex,
    this.errorMessage,
    this.completedAt,
  });

  String get transferKey => '$batchId:$peerDeviceId:$fileId';

  double get progress {
    if (status == TransferStatus.completed) return 1.0;
    if (sizeBytes <= 0) return 0.0;
    return (bytesTransferred / sizeBytes).clamp(0.0, 1.0);
  }

  bool get isActive =>
      status == TransferStatus.awaitingAccept ||
      status == TransferStatus.transferring;

  bool get isApk => fileName.toLowerCase().endsWith('.apk');

  int? get etaSeconds {
    if (status != TransferStatus.transferring || speedBps <= 0) return null;
    final remaining = sizeBytes - bytesTransferred;
    if (remaining <= 0) return 0;
    return (remaining / speedBps).ceil();
  }

  TransferItem copyWith({
    String? fileName,
    String? Function()? relativePath,
    int? bytesTransferred,
    double? speedBps,
    TransferStatus? status,
    bool? resumable,
    String? Function()? savedPath,
    String? Function()? sha256Hex,
    String? Function()? errorMessage,
    DateTime? Function()? completedAt,
  }) => TransferItem(
    batchId: batchId,
    fileId: fileId,
    fileName: fileName ?? this.fileName,
    relativePath: relativePath != null ? relativePath() : this.relativePath,
    sizeBytes: sizeBytes,
    bytesTransferred: bytesTransferred ?? this.bytesTransferred,
    speedBps: speedBps ?? this.speedBps,
    mimeType: mimeType,
    direction: direction,
    status: status ?? this.status,
    resumable: resumable ?? this.resumable,
    peerDeviceId: peerDeviceId,
    peerDeviceName: peerDeviceName,
    startedAt: startedAt,
    savedPath: savedPath != null ? savedPath() : this.savedPath,
    sha256Hex: sha256Hex != null ? sha256Hex() : this.sha256Hex,
    errorMessage: errorMessage != null ? errorMessage() : this.errorMessage,
    completedAt: completedAt != null ? completedAt() : this.completedAt,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TransferItem &&
          other.batchId == batchId &&
          other.fileId == fileId &&
          other.fileName == fileName &&
          other.relativePath == relativePath &&
          other.sizeBytes == sizeBytes &&
          other.bytesTransferred == bytesTransferred &&
          other.speedBps == speedBps &&
          other.mimeType == mimeType &&
          other.direction == direction &&
          other.status == status &&
          other.resumable == resumable &&
          other.peerDeviceId == peerDeviceId &&
          other.peerDeviceName == peerDeviceName &&
          other.savedPath == savedPath &&
          other.sha256Hex == sha256Hex &&
          other.errorMessage == errorMessage &&
          other.startedAt == startedAt &&
          other.completedAt == completedAt;

  @override
  int get hashCode => Object.hash(
    batchId,
    fileId,
    fileName,
    relativePath,
    sizeBytes,
    bytesTransferred,
    speedBps,
    mimeType,
    direction,
    status,
    resumable,
    peerDeviceId,
    peerDeviceName,
    savedPath,
    sha256Hex,
    errorMessage,
    startedAt,
    completedAt,
  );
}
