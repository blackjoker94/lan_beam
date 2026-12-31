import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failure_message_mapper.dart';
import '../../domain/entity/incoming_transfer_offer.dart';
import '../../domain/entity/shared_files_draft.dart';
import '../../domain/entity/transfer_item.dart';
import '../../domain/repo/transfer_repo.dart';
import 'transfer_state.dart';

/// Orchestrates Phase 3 streaming file/photo/APK transfers, multi-PC target
/// selection, incoming offer acceptance, cancellation, and Gallery Share Sheet
/// drafts.
class TransferCubit extends Cubit<TransferState> {
  final TransferRepo _repo;

  StreamSubscription<List<TransferItem>>? _transfersSub;
  StreamSubscription<List<IncomingTransferOffer>>? _offersSub;
  StreamSubscription<String>? _downloadDirSub;
  StreamSubscription<SharedFilesDraft>? _shareSub;
  SharedFilesDraft? _queuedInitialDraft;

  TransferCubit(this._repo) : super(const TransferInitial());

  Future<void> initialize() async {
    emit(const TransferLoading());
    _queuedInitialDraft = null;
    // Subscribe BEFORE repo.initialize() so cold-start Gallery Share Sheet
    // drafts emitted on the broadcast stream are never lost.
    _subscribe();

    final result = await _repo.initialize();
    if (isClosed) return;

    switch (result) {
      case ApiFailure(:final failure):
        emit(TransferError(mapFailureToMessage(failure)));
      case ApiSuccess():
        final draft = _queuedInitialDraft;
        _queuedInitialDraft = null;
        emit(
          TransferLoaded(
            transfers: _repo.currentTransfers,
            incomingOffers: _repo.currentIncomingOffers,
            downloadDirectory: _repo.currentDownloadDirectory,
            pendingSharedFilesDraft: draft,
          ),
        );
    }
  }

  void _subscribe() {
    _transfersSub?.cancel();
    _transfersSub = _repo.transfersStream.listen((items) {
      final current = state;
      if (isClosed || current is! TransferLoaded) return;
      emit(current.copyWith(transfers: items));
    });

    _offersSub?.cancel();
    _offersSub = _repo.incomingOffersStream.listen((offers) {
      final current = state;
      if (isClosed || current is! TransferLoaded) return;
      emit(current.copyWith(incomingOffers: offers));
    });

    _downloadDirSub?.cancel();
    _downloadDirSub = _repo.downloadDirectoryStream.listen((dir) {
      final current = state;
      if (isClosed || current is! TransferLoaded) return;
      emit(current.copyWith(downloadDirectory: dir));
    });

    _shareSub?.cancel();
    _shareSub = _repo.incomingSharedFilesStream.listen((draft) {
      if (isClosed) return;
      final current = state;
      if (current is TransferLoaded) {
        emit(current.copyWith(pendingSharedFilesDraft: () => draft));
      } else {
        _queuedInitialDraft = draft;
      }
    });
  }

  void toggleTargetPeer(String peerDeviceId) {
    final current = state;
    if (current is! TransferLoaded) return;
    final next = Set<String>.from(current.selectedTargetPeerIds);
    if (!next.add(peerDeviceId)) {
      next.remove(peerDeviceId);
    }
    emit(
      current.copyWith(
        selectedTargetPeerIds: next,
        sendToAllOnline: false,
      ),
    );
  }

  void setSendToAllOnline(bool enabled) {
    final current = state;
    if (current is! TransferLoaded) return;
    emit(current.copyWith(sendToAllOnline: enabled));
  }

  void dismissSharedFilesDraft() {
    final current = state;
    if (current is! TransferLoaded) return;
    emit(current.copyWith(pendingSharedFilesDraft: () => null));
  }

  Future<void> pickAndSendFiles({required List<String> targetPeerIds}) async {
    final current = state;
    if (current is! TransferLoaded) return;
    if (targetPeerIds.isEmpty) {
      emit(
        current.copyWith(
          actionError: () => 'Select at least one online device.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        isPicking: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final result = await _repo.pickAndSendFiles(targetPeerIds: targetPeerIds);
    if (isClosed) return;
    _handleSendResult(result);
  }

  Future<void> pickAndSendFolder({required List<String> targetPeerIds}) async {
    final current = state;
    if (current is! TransferLoaded) return;
    if (targetPeerIds.isEmpty) {
      emit(
        current.copyWith(
          actionError: () => 'Select at least one online device.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        isPicking: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final result = await _repo.pickAndSendFolder(targetPeerIds: targetPeerIds);
    if (isClosed) return;
    _handleSendResult(result);
  }

  Future<void> sendDroppedFilePaths({
    required List<String> filePaths,
    required List<String> targetPeerIds,
  }) async {
    final current = state;
    if (current is! TransferLoaded) return;
    if (targetPeerIds.isEmpty) {
      emit(
        current.copyWith(
          actionError: () => 'Select at least one online device.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }
    if (filePaths.isEmpty) {
      emit(
        current.copyWith(
          actionError: () => 'Drop at least one valid file.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final result = await _repo.sendFilePaths(
      filePaths: filePaths,
      targetPeerIds: targetPeerIds,
    );
    if (isClosed) return;
    _handleSendResult(result);
  }

  Future<void> sendSharedFilesDraft({
    required List<String> targetPeerIds,
  }) async {
    final current = state;
    if (current is! TransferLoaded) return;
    final draft = current.pendingSharedFilesDraft;
    if (draft == null || draft.filePaths.isEmpty) return;

    if (targetPeerIds.isEmpty) {
      emit(
        current.copyWith(
          actionError: () => 'Select at least one online device.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final result = await _repo.sendFilePaths(
      filePaths: draft.filePaths,
      targetPeerIds: targetPeerIds,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! TransferLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            pendingSharedFilesDraft: () => null,
            actionSuccessMessage: () =>
                'Started $data file transfer${data == 1 ? '' : 's'}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  void _handleSendResult(ApiResult<int> result) {
    final latest = state;
    if (latest is! TransferLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isPicking: false,
            actionSuccessMessage: data > 0
                ? () => 'Started $data file transfer${data == 1 ? '' : 's'}.'
                : () => null,
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isPicking: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> acceptOffer(String batchId) async {
    final current = state;
    if (current is! TransferLoaded) return;
    final result = await _repo.acceptIncomingOffer(batchId);
    if (isClosed) return;
    final latest = state;
    if (latest is! TransferLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> declineOffer(String batchId) async {
    final current = state;
    if (current is! TransferLoaded) return;
    final result = await _repo.declineIncomingOffer(batchId);
    if (isClosed) return;
    final latest = state;
    if (latest is! TransferLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> cancelTransfer({
    required String batchId,
    required String peerDeviceId,
    String? fileId,
  }) async {
    final current = state;
    if (current is! TransferLoaded) return;
    final result = await _repo.cancelTransfer(
      batchId: batchId,
      peerDeviceId: peerDeviceId,
      fileId: fileId,
    );
    if (isClosed) return;
    final latest = state;
    if (latest is! TransferLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> resumeTransfer({
    required String batchId,
    required String peerDeviceId,
    required String fileId,
  }) async {
    final current = state;
    if (current is! TransferLoaded) return;
    final result = await _repo.resumeTransfer(
      batchId: batchId,
      peerDeviceId: peerDeviceId,
      fileId: fileId,
    );
    if (isClosed) return;
    final latest = state;
    if (latest is! TransferLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> changeDownloadDirectory() async {
    final current = state;
    if (current is! TransferLoaded) return;
    final result = await _repo.changeDownloadDirectory();
    if (isClosed) return;
    final latest = state;
    if (latest is! TransferLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            downloadDirectory: data,
            actionSuccessMessage: () => 'Save folder updated.',
          ),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> openFile(String filePath) async {
    final result = await _repo.openTransferredFile(filePath);
    if (isClosed) return;
    final latest = state;
    if (latest is! TransferLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> showInFolder(String filePath) async {
    final result = await _repo.showTransferredInFolder(filePath);
    if (isClosed) return;
    final latest = state;
    if (latest is! TransferLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  void clearCompleted() {
    final current = state;
    if (current is! TransferLoaded) return;
    _repo.clearCompleted();
  }

  void clearActionMessages() {
    final current = state;
    if (current is! TransferLoaded) return;
    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _transfersSub?.cancel();
    await _offersSub?.cancel();
    await _downloadDirSub?.cancel();
    await _shareSub?.cancel();
    return super.close();
  }
}
