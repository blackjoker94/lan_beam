import 'dart:typed_data';

import '../../../../core/error/api_result.dart';
import '../entity/beam_item.dart';
import '../entity/beam_target.dart';
import '../entity/shared_beam_draft.dart';

/// Pure-Dart repository contract for two-way clipboard sync, quick URL beaming,
/// memory-only history, per-PC auto-sync, and Android Share Sheet drafts.
abstract interface class ClipboardRepo {
  Stream<List<ClipboardBeamItem>> get historyStream;
  Stream<Set<String>> get autoSyncPeerIdsStream;
  Stream<SharedBeamDraft> get incomingShareStream;

  List<ClipboardBeamItem> get currentHistory;
  Set<String> get currentAutoSyncPeerIds;

  Future<ApiResult<void>> initialize();
  Future<ApiResult<String?>> readLocalClipboard();
  Future<ApiResult<void>> writeLocalClipboard(String text);

  Future<ApiResult<ClipboardBeamItem>> pushClipboard({
    required String text,
    required BeamTarget target,
  });

  Future<ApiResult<ClipboardBeamItem>> pullClipboard({String? peerDeviceId});

  Future<ApiResult<ClipboardBeamItem>> pushClipboardImage({
    Uint8List? pngBytes,
    int? width,
    int? height,
    required BeamTarget target,
  });

  Future<ApiResult<ClipboardBeamItem?>> pickAndPushClipboardImage({
    required BeamTarget target,
  });

  Future<ApiResult<ClipboardBeamItem>> pullClipboardImage({
    String? peerDeviceId,
  });

  Future<ApiResult<void>> writeLocalClipboardImage(Uint8List pngBytes);

  Future<ApiResult<ClipboardBeamItem>> sendUrl({
    required String url,
    required BeamTarget target,
  });

  Future<ApiResult<void>> openUrlLocally(String url);

  Future<ApiResult<void>> setAutoSyncForPeer({
    required String peerDeviceId,
    required bool enabled,
  });

  void clearHistory();
  Future<void> dispose();
}
