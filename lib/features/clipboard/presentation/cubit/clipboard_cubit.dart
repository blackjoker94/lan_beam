import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failure_message_mapper.dart';
import '../../../../core/security/url_validator.dart';
import '../../domain/entity/beam_item.dart';
import '../../domain/entity/beam_target.dart';
import '../../domain/entity/shared_beam_draft.dart';
import '../../domain/repo/clipboard_repo.dart';
import 'clipboard_state.dart';

/// Orchestrates Phase 2 two-way clipboard sync, quick URL pushing, history
/// filtering, per-PC Auto-Sync toggles, and incoming Android Share Sheet drafts.
class ClipboardCubit extends Cubit<ClipboardState> {
  final ClipboardRepo _repo;

  StreamSubscription<List<ClipboardBeamItem>>? _historySub;
  StreamSubscription<Set<String>>? _autoSyncSub;
  StreamSubscription<SharedBeamDraft>? _shareSub;
  SharedBeamDraft? _queuedInitialShare;

  ClipboardCubit(this._repo) : super(const ClipboardInitial());

  Future<void> initialize() async {
    emit(const ClipboardLoading());
    _queuedInitialShare = null;
    // Subscribe BEFORE repo.initialize() so cold-start Share Sheet drafts
    // emitted on the broadcast stream are never dropped.
    _subscribe();

    final result = await _repo.initialize();
    if (isClosed) return;

    switch (result) {
      case ApiFailure(:final failure):
        emit(ClipboardError(mapFailureToMessage(failure)));
      case ApiSuccess():
        final draft = _queuedInitialShare;
        _queuedInitialShare = null;
        emit(
          ClipboardLoaded(
            history: _repo.currentHistory,
            autoSyncPeerIds: _repo.currentAutoSyncPeerIds,
            pendingShareDraft: draft,
          ),
        );
    }
  }

  void _subscribe() {
    _historySub?.cancel();
    _historySub = _repo.historyStream.listen((items) {
      final current = state;
      if (isClosed || current is! ClipboardLoaded) return;
      emit(current.copyWith(history: items));
    });

    _autoSyncSub?.cancel();
    _autoSyncSub = _repo.autoSyncPeerIdsStream.listen((peerIds) {
      final current = state;
      if (isClosed || current is! ClipboardLoaded) return;
      emit(current.copyWith(autoSyncPeerIds: peerIds));
    });

    _shareSub?.cancel();
    _shareSub = _repo.incomingShareStream.listen((draft) {
      if (isClosed) return;
      final current = state;
      if (current is ClipboardLoaded) {
        emit(current.copyWith(pendingShareDraft: () => draft));
      } else {
        _queuedInitialShare = draft;
      }
    });
  }

  void setBroadcastToAll(bool enabled) {
    final current = state;
    if (current is! ClipboardLoaded) return;
    emit(
      current.copyWith(
        broadcastToAll: enabled,
        selectedPeerIdOverride: enabled ? () => null : null,
      ),
    );
  }

  void selectPeerOverride(String? peerDeviceId) {
    final current = state;
    if (current is! ClipboardLoaded) return;
    emit(
      current.copyWith(
        broadcastToAll: false,
        selectedPeerIdOverride: () => peerDeviceId,
      ),
    );
  }

  void setHistoryFilter(BeamHistoryFilter filter) {
    final current = state;
    if (current is! ClipboardLoaded) return;
    emit(current.copyWith(historyFilter: filter));
  }

  void dismissShareDraft() {
    final current = state;
    if (current is! ClipboardLoaded) return;
    emit(current.copyWith(pendingShareDraft: () => null));
  }

  Future<String?> readLocalClipboardText() async {
    final result = await _repo.readLocalClipboard();
    if (isClosed) return null;
    switch (result) {
      case ApiSuccess(:final data):
        return data;
      case ApiFailure(:final failure):
        final current = state;
        if (current is ClipboardLoaded) {
          emit(
            current.copyWith(actionError: () => mapFailureToMessage(failure)),
          );
        }
        return null;
    }
  }

  Future<void> beamClipboardText(String text, {BeamTarget? target}) async {
    final current = state;
    if (current is! ClipboardLoaded) return;

    if (text.trim().isEmpty) {
      emit(
        current.copyWith(
          actionError: () => 'Enter or paste text before beaming.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        isBeaming: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final resolvedTarget = target ?? _resolveTarget(current);
    final result = await _repo.pushClipboard(
      text: text,
      target: resolvedTarget,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! ClipboardLoaded) return;

    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionSuccessMessage: () => data.isBroadcast
                ? 'Beamed to ${data.recipientCount} online devices.'
                : 'Beamed to ${data.peerDeviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> pullClipboardFromPeer({String? peerDeviceId}) async {
    final current = state;
    if (current is! ClipboardLoaded) return;

    emit(
      current.copyWith(
        isPulling: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final targetId = peerDeviceId ?? current.selectedPeerIdOverride;
    final result = await _repo.pullClipboard(peerDeviceId: targetId);
    if (isClosed) return;

    final latest = state;
    if (latest is! ClipboardLoaded) return;

    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isPulling: false,
            actionSuccessMessage: () =>
                'Pulled clipboard from ${data.peerDeviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isPulling: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> beamUrl(String rawUrl, {BeamTarget? target}) async {
    final current = state;
    if (current is! ClipboardLoaded) return;

    if (!UrlValidator.isValidHttpUrl(rawUrl)) {
      emit(
        current.copyWith(
          actionError: () => 'Enter a valid http:// or https:// URL.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        isBeaming: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final resolvedTarget = target ?? _resolveTarget(current);
    final result = await _repo.sendUrl(url: rawUrl, target: resolvedTarget);
    if (isClosed) return;

    final latest = state;
    if (latest is! ClipboardLoaded) return;

    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionSuccessMessage: () => data.isBroadcast
                ? 'Opened link on ${data.recipientCount} devices.'
                : 'Opened link on ${data.peerDeviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> openUrlLocally(String url) async {
    final current = state;
    if (current is! ClipboardLoaded) return;

    if (!UrlValidator.isValidHttpUrl(url)) {
      emit(
        current.copyWith(
          actionError: () => 'Blocked unsafe or invalid URL scheme.',
        ),
      );
      return;
    }

    final result = await _repo.openUrlLocally(url);
    if (isClosed) return;

    final latest = state;
    if (latest is! ClipboardLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> copyHistoryItem(ClipboardBeamItem item) async {
    final current = state;
    if (current is! ClipboardLoaded) return;

    final result = item.kind == BeamItemKind.image && item.imageBytes != null
        ? await _repo.writeLocalClipboardImage(item.imageBytes!)
        : await _repo.writeLocalClipboard(item.content);
    if (isClosed) return;

    final latest = state;
    if (latest is! ClipboardLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(
          latest.copyWith(
            lastCopiedItemId: () => item.id,
            actionSuccessMessage: item.kind == BeamItemKind.image
                ? () => 'Image copied to phone clipboard.'
                : null,
          ),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> beamClipboardImage({
    Uint8List? pngBytes,
    int? width,
    int? height,
    BeamTarget? target,
  }) async {
    final current = state;
    if (current is! ClipboardLoaded) return;

    emit(
      current.copyWith(
        isBeaming: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
    final resolvedTarget = target ?? _resolveTarget(current);
    final result = await _repo.pushClipboardImage(
      pngBytes: pngBytes,
      width: width,
      height: height,
      target: resolvedTarget,
    );
    if (isClosed) return;
    final latest = state;
    if (latest is! ClipboardLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionSuccessMessage: () => data.isBroadcast
                ? 'Beamed image to ${data.recipientCount} PCs.'
                : 'Beamed image to ${data.peerDeviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> pickAndBeamClipboardImage({BeamTarget? target}) async {
    final current = state;
    if (current is! ClipboardLoaded) return;

    emit(
      current.copyWith(
        isBeaming: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
    final resolvedTarget = target ?? _resolveTarget(current);
    final result = await _repo.pickAndPushClipboardImage(
      target: resolvedTarget,
    );
    if (isClosed) return;
    final latest = state;
    if (latest is! ClipboardLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionSuccessMessage: data == null
                ? null
                : () => data.isBroadcast
                      ? 'Beamed image to ${data.recipientCount} PCs.'
                      : 'Beamed image to ${data.peerDeviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> pullClipboardImageFromPeer({String? peerDeviceId}) async {
    final current = state;
    if (current is! ClipboardLoaded) return;

    emit(
      current.copyWith(
        isPulling: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
    final targetId = peerDeviceId ?? current.selectedPeerIdOverride;
    final result = await _repo.pullClipboardImage(peerDeviceId: targetId);
    if (isClosed) return;
    final latest = state;
    if (latest is! ClipboardLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isPulling: false,
            actionSuccessMessage: () =>
                'Pulled image from ${data.peerDeviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isPulling: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> beamShareDraftUrl({BeamTarget? target}) async {
    final current = state;
    if (current is! ClipboardLoaded) return;
    final draft = current.pendingShareDraft;
    final rawUrl = draft?.detectedUrl;
    if (rawUrl == null || !UrlValidator.isValidHttpUrl(rawUrl)) {
      emit(
        current.copyWith(
          actionError: () => 'Enter a valid http:// or https:// URL.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        isBeaming: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final resolvedTarget = target ?? _resolveTarget(current);
    final result = await _repo.sendUrl(url: rawUrl, target: resolvedTarget);
    if (isClosed) return;

    final latest = state;
    if (latest is! ClipboardLoaded) return;

    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isBeaming: false,
            pendingShareDraft: () => null,
            actionSuccessMessage: () => data.isBroadcast
                ? 'Opened link on ${data.recipientCount} devices.'
                : 'Opened link on ${data.peerDeviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> beamShareDraftText({BeamTarget? target}) async {
    final current = state;
    if (current is! ClipboardLoaded) return;
    final draft = current.pendingShareDraft;
    if (draft == null || draft.text.trim().isEmpty) {
      emit(
        current.copyWith(
          actionError: () => 'Enter or paste text before beaming.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        isBeaming: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final resolvedTarget = target ?? _resolveTarget(current);
    final result = await _repo.pushClipboard(
      text: draft.text,
      target: resolvedTarget,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! ClipboardLoaded) return;

    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isBeaming: false,
            pendingShareDraft: () => null,
            actionSuccessMessage: () => data.isBroadcast
                ? 'Beamed to ${data.recipientCount} online devices.'
                : 'Beamed to ${data.peerDeviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isBeaming: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> rebeamHistoryItem(
    ClipboardBeamItem item, {
    BeamTarget? target,
  }) async {
    if (item.kind == BeamItemKind.url) {
      await beamUrl(item.content, target: target);
    } else {
      await beamClipboardText(item.content, target: target);
    }
  }

  Future<void> toggleAutoSyncForPeer(String peerDeviceId, bool enabled) async {
    final current = state;
    if (current is! ClipboardLoaded) return;

    final result = await _repo.setAutoSyncForPeer(
      peerDeviceId: peerDeviceId,
      enabled: enabled,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! ClipboardLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  void clearHistory() {
    final current = state;
    if (current is! ClipboardLoaded) return;
    _repo.clearHistory();
    emit(current.copyWith(lastCopiedItemId: () => null));
  }

  void clearActionMessages() {
    final current = state;
    if (current is! ClipboardLoaded) return;
    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
  }

  BeamTarget _resolveTarget(ClipboardLoaded current) => current.broadcastToAll
      ? const AllOnlinePeersTarget()
      : ActivePeerTarget(deviceIdOverride: current.selectedPeerIdOverride);

  @override
  Future<void> close() async {
    await _historySub?.cancel();
    await _autoSyncSub?.cancel();
    await _shareSub?.cancel();
    return super.close();
  }
}
