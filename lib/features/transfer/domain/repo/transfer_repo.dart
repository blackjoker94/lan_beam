import '../../../../core/error/api_result.dart';
import '../entity/incoming_transfer_offer.dart';
import '../entity/shared_files_draft.dart';
import '../entity/transfer_item.dart';

/// Pure-Dart repository contract for high-speed streaming file/photo/APK drop.
abstract interface class TransferRepo {
  Stream<List<TransferItem>> get transfersStream;
  Stream<List<IncomingTransferOffer>> get incomingOffersStream;
  Stream<String> get downloadDirectoryStream;
  Stream<SharedFilesDraft> get incomingSharedFilesStream;

  List<TransferItem> get currentTransfers;
  List<IncomingTransferOffer> get currentIncomingOffers;
  String get currentDownloadDirectory;

  Future<ApiResult<void>> initialize();

  Future<ApiResult<int>> pickAndSendFiles({required List<String> targetPeerIds});
  Future<ApiResult<int>> pickAndSendFolder({required List<String> targetPeerIds});
  Future<ApiResult<int>> sendFilePaths({
    required List<String> filePaths,
    required List<String> targetPeerIds,
    String? backupRuleId,
  });

  Future<ApiResult<void>> acceptIncomingOffer(String batchId);
  Future<ApiResult<void>> declineIncomingOffer(String batchId);
  Future<ApiResult<void>> cancelTransfer({
    required String batchId,
    required String peerDeviceId,
    String? fileId,
  });

  Future<ApiResult<void>> resumeTransfer({
    required String batchId,
    required String peerDeviceId,
    required String fileId,
  });

  Future<ApiResult<String>> changeDownloadDirectory();
  Future<ApiResult<void>> openTransferredFile(String filePath);
  Future<ApiResult<void>> showTransferredInFolder(String filePath);

  void clearCompleted();
  Future<void> dispose();
}
