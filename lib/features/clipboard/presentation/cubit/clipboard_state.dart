import 'package:collection/collection.dart';

import '../../domain/entity/beam_item.dart';
import '../../domain/entity/shared_beam_draft.dart';

enum BeamHistoryFilter { all, incoming, links }

/// Pure-Dart state union for two-way clipboard sync and quick URL beaming.
sealed class ClipboardState {
  const ClipboardState();
}

final class ClipboardInitial extends ClipboardState {
  const ClipboardInitial();
}

final class ClipboardLoading extends ClipboardState {
  const ClipboardLoading();
}

final class ClipboardLoaded extends ClipboardState {
  final List<ClipboardBeamItem> history;
  final Set<String> autoSyncPeerIds;
  final bool broadcastToAll;
  final String? selectedPeerIdOverride;
  final BeamHistoryFilter historyFilter;
  final SharedBeamDraft? pendingShareDraft;
  final bool isBeaming;
  final bool isPulling;
  final String? lastCopiedItemId;
  final String? actionError;
  final String? actionSuccessMessage;

  const ClipboardLoaded({
    this.history = const [],
    this.autoSyncPeerIds = const {},
    this.broadcastToAll = false,
    this.selectedPeerIdOverride,
    this.historyFilter = BeamHistoryFilter.all,
    this.pendingShareDraft,
    this.isBeaming = false,
    this.isPulling = false,
    this.lastCopiedItemId,
    this.actionError,
    this.actionSuccessMessage,
  });

  static const ListEquality<ClipboardBeamItem> _listEq =
      ListEquality<ClipboardBeamItem>();
  static const SetEquality<String> _setEq = SetEquality<String>();

  List<ClipboardBeamItem> get filteredHistory => switch (historyFilter) {
    BeamHistoryFilter.all => history,
    BeamHistoryFilter.incoming =>
      history
          .where((item) => item.direction == BeamDirection.incoming)
          .toList(growable: false),
    BeamHistoryFilter.links =>
      history
          .where((item) => item.kind == BeamItemKind.url)
          .toList(growable: false),
  };

  ClipboardLoaded copyWith({
    List<ClipboardBeamItem>? history,
    Set<String>? autoSyncPeerIds,
    bool? broadcastToAll,
    String? Function()? selectedPeerIdOverride,
    BeamHistoryFilter? historyFilter,
    SharedBeamDraft? Function()? pendingShareDraft,
    bool? isBeaming,
    bool? isPulling,
    String? Function()? lastCopiedItemId,
    String? Function()? actionError,
    String? Function()? actionSuccessMessage,
  }) => ClipboardLoaded(
    history: history ?? this.history,
    autoSyncPeerIds: autoSyncPeerIds ?? this.autoSyncPeerIds,
    broadcastToAll: broadcastToAll ?? this.broadcastToAll,
    selectedPeerIdOverride: selectedPeerIdOverride != null
        ? selectedPeerIdOverride()
        : this.selectedPeerIdOverride,
    historyFilter: historyFilter ?? this.historyFilter,
    pendingShareDraft: pendingShareDraft != null
        ? pendingShareDraft()
        : this.pendingShareDraft,
    isBeaming: isBeaming ?? this.isBeaming,
    isPulling: isPulling ?? this.isPulling,
    lastCopiedItemId: lastCopiedItemId != null
        ? lastCopiedItemId()
        : this.lastCopiedItemId,
    actionError: actionError != null ? actionError() : this.actionError,
    actionSuccessMessage: actionSuccessMessage != null
        ? actionSuccessMessage()
        : this.actionSuccessMessage,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ClipboardLoaded &&
          _listEq.equals(other.history, history) &&
          _setEq.equals(other.autoSyncPeerIds, autoSyncPeerIds) &&
          other.broadcastToAll == broadcastToAll &&
          other.selectedPeerIdOverride == selectedPeerIdOverride &&
          other.historyFilter == historyFilter &&
          other.pendingShareDraft == pendingShareDraft &&
          other.isBeaming == isBeaming &&
          other.isPulling == isPulling &&
          other.lastCopiedItemId == lastCopiedItemId &&
          other.actionError == actionError &&
          other.actionSuccessMessage == actionSuccessMessage;

  @override
  int get hashCode => Object.hash(
    _listEq.hash(history),
    _setEq.hash(autoSyncPeerIds),
    broadcastToAll,
    selectedPeerIdOverride,
    historyFilter,
    pendingShareDraft,
    isBeaming,
    isPulling,
    lastCopiedItemId,
    actionError,
    actionSuccessMessage,
  );
}

final class ClipboardError extends ClipboardState {
  final String message;

  const ClipboardError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ClipboardError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
