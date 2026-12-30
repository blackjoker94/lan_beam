import 'package:collection/collection.dart';

import '../../domain/entity/incoming_transfer_offer.dart';
import '../../domain/entity/shared_files_draft.dart';
import '../../domain/entity/transfer_item.dart';

/// Pure-Dart state union for high-speed streaming file / photo / APK drop.
sealed class TransferState {
  const TransferState();
}

final class TransferInitial extends TransferState {
  const TransferInitial();
}

final class TransferLoading extends TransferState {
  const TransferLoading();
}

final class TransferLoaded extends TransferState {
  final List<TransferItem> transfers;
  final List<IncomingTransferOffer> incomingOffers;
  final String downloadDirectory;
  final Set<String> selectedTargetPeerIds;
  final bool sendToAllOnline;
  final SharedFilesDraft? pendingSharedFilesDraft;
  final bool isPicking;
  final String? actionError;
  final String? actionSuccessMessage;

  const TransferLoaded({
    this.transfers = const [],
    this.incomingOffers = const [],
    this.downloadDirectory = '',
    this.selectedTargetPeerIds = const {},
    this.sendToAllOnline = false,
    this.pendingSharedFilesDraft,
    this.isPicking = false,
    this.actionError,
    this.actionSuccessMessage,
  });

  static const ListEquality<TransferItem> _transfersEq =
      ListEquality<TransferItem>();
  static const ListEquality<IncomingTransferOffer> _offersEq =
      ListEquality<IncomingTransferOffer>();
  static const SetEquality<String> _setEq = SetEquality<String>();

  int get activeCount => transfers.where((t) => t.isActive).length;
  int get completedCount =>
      transfers.where((t) => t.status == TransferStatus.completed).length;

  double get peakSpeedBps {
    var best = 0.0;
    for (final item in transfers) {
      if (item.speedBps > best) best = item.speedBps;
    }
    return best;
  }

  TransferLoaded copyWith({
    List<TransferItem>? transfers,
    List<IncomingTransferOffer>? incomingOffers,
    String? downloadDirectory,
    Set<String>? selectedTargetPeerIds,
    bool? sendToAllOnline,
    SharedFilesDraft? Function()? pendingSharedFilesDraft,
    bool? isPicking,
    String? Function()? actionError,
    String? Function()? actionSuccessMessage,
  }) => TransferLoaded(
    transfers: transfers ?? this.transfers,
    incomingOffers: incomingOffers ?? this.incomingOffers,
    downloadDirectory: downloadDirectory ?? this.downloadDirectory,
    selectedTargetPeerIds: selectedTargetPeerIds ?? this.selectedTargetPeerIds,
    sendToAllOnline: sendToAllOnline ?? this.sendToAllOnline,
    pendingSharedFilesDraft: pendingSharedFilesDraft != null
        ? pendingSharedFilesDraft()
        : this.pendingSharedFilesDraft,
    isPicking: isPicking ?? this.isPicking,
    actionError: actionError != null ? actionError() : this.actionError,
    actionSuccessMessage: actionSuccessMessage != null
        ? actionSuccessMessage()
        : this.actionSuccessMessage,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TransferLoaded &&
          _transfersEq.equals(other.transfers, transfers) &&
          _offersEq.equals(other.incomingOffers, incomingOffers) &&
          other.downloadDirectory == downloadDirectory &&
          _setEq.equals(other.selectedTargetPeerIds, selectedTargetPeerIds) &&
          other.sendToAllOnline == sendToAllOnline &&
          other.pendingSharedFilesDraft == pendingSharedFilesDraft &&
          other.isPicking == isPicking &&
          other.actionError == actionError &&
          other.actionSuccessMessage == actionSuccessMessage;

  @override
  int get hashCode => Object.hash(
    _transfersEq.hash(transfers),
    _offersEq.hash(incomingOffers),
    downloadDirectory,
    _setEq.hash(selectedTargetPeerIds),
    sendToAllOnline,
    pendingSharedFilesDraft,
    isPicking,
    actionError,
    actionSuccessMessage,
  );
}

final class TransferError extends TransferState {
  final String message;

  const TransferError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TransferError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
