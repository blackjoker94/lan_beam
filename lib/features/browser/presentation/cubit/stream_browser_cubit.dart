import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../domain/entity/stream_browser_models.dart';
import '../../domain/repo/stream_browser_repo.dart';
import 'stream_browser_state.dart';

class StreamBrowserCubit extends Cubit<StreamBrowserState> {
  final StreamBrowserRepo _repo;

  StreamBrowserCubit(this._repo) : super(const StreamBrowserInitial());

  Future<void> loadRoots(String peerDeviceId) async {
    emit(const StreamBrowserLoading());
    final res = await _repo.listRoots(peerDeviceId);
    if (isClosed) return;
    switch (res) {
      case ApiFailure(:final failure):
        emit(StreamBrowserError(failure.message));
      case ApiSuccess(:final data):
        if (data.isEmpty) {
          emit(StreamBrowserLoaded(peerDeviceId: peerDeviceId, roots: data));
          return;
        }
        final firstId = data.first.id;
        emit(
          StreamBrowserLoaded(
            peerDeviceId: peerDeviceId,
            roots: data,
            activeRootId: firstId,
          ),
        );
        await browseDirectory(
          peerDeviceId: peerDeviceId,
          rootId: firstId,
          relativePath: '',
        );
    }
  }

  Future<void> selectRoot(String rootId) async {
    final cur = state;
    if (cur is! StreamBrowserLoaded) return;
    await browseDirectory(
      peerDeviceId: cur.peerDeviceId,
      rootId: rootId,
      relativePath: '',
    );
  }

  Future<void> browseDirectory({
    required String peerDeviceId,
    required String rootId,
    String relativePath = '',
  }) async {
    final cur = state;
    final res = await _repo.browseDirectory(
      peerDeviceId: peerDeviceId,
      rootId: rootId,
      relativePath: relativePath,
    );
    if (isClosed) return;
    switch (res) {
      case ApiFailure(:final failure):
        if (cur is StreamBrowserLoaded) {
          emit(
            cur
                .copyWith(clearMessages: true)
                .copyWith(actionError: failure.message),
          );
        } else {
          emit(StreamBrowserError(failure.message));
        }
      case ApiSuccess(:final data):
        final roots = cur is StreamBrowserLoaded
            ? cur.roots
            : [RemoteMediaRoot(id: data.rootId, label: data.rootLabel)];
        emit(
          StreamBrowserLoaded(
            peerDeviceId: peerDeviceId,
            roots: roots,
            activeRootId: data.rootId,
            relativePath: data.relativePath,
            entries: data.entries,
          ),
        );
    }
  }

  Future<void> goUp() async {
    final cur = state;
    if (cur is! StreamBrowserLoaded ||
        cur.activeRootId == null ||
        cur.relativePath.isEmpty) {
      return;
    }
    final parts = cur.relativePath.split('/')..removeWhere((s) => s.isEmpty);
    if (parts.isNotEmpty) parts.removeLast();
    await browseDirectory(
      peerDeviceId: cur.peerDeviceId,
      rootId: cur.activeRootId!,
      relativePath: parts.join('/'),
    );
  }

  Future<void> openStream(RemoteBrowseEntry entry) async {
    final cur = state;
    if (cur is! StreamBrowserLoaded || cur.activeRootId == null) return;
    final res = await _repo.openStream(
      peerDeviceId: cur.peerDeviceId,
      rootId: cur.activeRootId!,
      entry: entry,
    );
    if (isClosed) return;
    final latest = state;
    if (latest is! StreamBrowserLoaded) return;
    switch (res) {
      case ApiFailure(:final failure):
        emit(
          latest
              .copyWith(clearMessages: true)
              .copyWith(actionError: failure.message),
        );
      case ApiSuccess():
        emit(
          latest
              .copyWith(clearMessages: true)
              .copyWith(actionMessage: 'Streaming ${entry.name}'),
        );
    }
  }

  /// Resets loaded folders when the user switches to a different paired PC.
  void syncActivePeer(String? activeDeviceId) {
    final cur = state;
    if (cur is StreamBrowserLoaded && cur.peerDeviceId != activeDeviceId) {
      emit(const StreamBrowserInitial());
    }
  }

  Future<void> copyStreamUrl(RemoteBrowseEntry entry) async {
    final cur = state;
    if (cur is! StreamBrowserLoaded || cur.activeRootId == null) return;
    final res = await _repo.copyStreamUrl(
      peerDeviceId: cur.peerDeviceId,
      rootId: cur.activeRootId!,
      entry: entry,
    );
    if (isClosed) return;
    final latest = state;
    if (latest is! StreamBrowserLoaded) return;
    switch (res) {
      case ApiFailure(:final failure):
        emit(
          latest
              .copyWith(clearMessages: true)
              .copyWith(actionError: failure.message),
        );
      case ApiSuccess():
        emit(
          latest
              .copyWith(clearMessages: true)
              .copyWith(actionMessage: 'Local stream URL copied.'),
        );
    }
  }

  Future<String?> prepareCopyUrl(RemoteBrowseEntry entry) async {
    final cur = state;
    if (cur is! StreamBrowserLoaded || cur.activeRootId == null) return null;
    final res = await _repo.prepareStreamUrl(
      peerDeviceId: cur.peerDeviceId,
      rootId: cur.activeRootId!,
      entry: entry,
    );
    if (isClosed) return null;
    switch (res) {
      case ApiFailure(:final failure):
        final latest = state;
        if (latest is StreamBrowserLoaded) {
          emit(
            latest
                .copyWith(clearMessages: true)
                .copyWith(actionError: failure.message),
          );
        }
        return null;
      case ApiSuccess(:final data):
        return data.localUrl;
    }
  }
}
