import 'package:collection/collection.dart';

/// Metadata for a single file inside an incoming `transfer.offer` batch.
final class OfferedFileMeta {
  final String fileId;
  final String name;
  final String? relativePath;
  final int sizeBytes;
  final String mimeType;
  final String? downloadTicket;

  const OfferedFileMeta({
    required this.fileId,
    required this.name,
    this.relativePath,
    required this.sizeBytes,
    required this.mimeType,
    this.downloadTicket,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OfferedFileMeta &&
          other.fileId == fileId &&
          other.name == name &&
          other.relativePath == relativePath &&
          other.sizeBytes == sizeBytes &&
          other.mimeType == mimeType &&
          other.downloadTicket == downloadTicket;

  @override
  int get hashCode => Object.hash(
    fileId,
    name,
    relativePath,
    sizeBytes,
    mimeType,
    downloadTicket,
  );

  @override
  String toString() =>
      'OfferedFileMeta(fileId: $fileId, size: $sizeBytes, ticket: ${downloadTicket != null ? '[REDACTED]' : 'none'})';
}

/// Pending incoming transfer offer awaiting user acceptance or auto-accept.
final class IncomingTransferOffer {
  final String batchId;
  final String peerDeviceId;
  final String peerDeviceName;
  final String transportMode; // 'upload' or 'download'
  final List<OfferedFileMeta> files;
  final DateTime receivedAt;

  const IncomingTransferOffer({
    required this.batchId,
    required this.peerDeviceId,
    required this.peerDeviceName,
    required this.transportMode,
    required this.files,
    required this.receivedAt,
  });

  static const ListEquality<OfferedFileMeta> _listEq =
      ListEquality<OfferedFileMeta>();

  int get totalBytes => files.fold(0, (sum, f) => sum + f.sizeBytes);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IncomingTransferOffer &&
          other.batchId == batchId &&
          other.peerDeviceId == peerDeviceId &&
          other.peerDeviceName == peerDeviceName &&
          other.transportMode == transportMode &&
          _listEq.equals(other.files, files) &&
          other.receivedAt == receivedAt;

  @override
  int get hashCode => Object.hash(
    batchId,
    peerDeviceId,
    peerDeviceName,
    transportMode,
    _listEq.hash(files),
    receivedAt,
  );
}
