import 'package:collection/collection.dart';

import '../../domain/entity/stream_browser_models.dart';

sealed class StreamBrowserState {
  const StreamBrowserState();
}

final class StreamBrowserInitial extends StreamBrowserState {
  const StreamBrowserInitial();
}

final class StreamBrowserLoading extends StreamBrowserState {
  const StreamBrowserLoading();
}

final class StreamBrowserLoaded extends StreamBrowserState {
  final String peerDeviceId;
  final List<RemoteMediaRoot> roots;
  final String? activeRootId;
  final String relativePath;
  final List<RemoteBrowseEntry> entries;
  final String? actionMessage;
  final String? actionError;

  const StreamBrowserLoaded({
    required this.peerDeviceId,
    required this.roots,
    this.activeRootId,
    this.relativePath = '',
    this.entries = const [],
    this.actionMessage,
    this.actionError,
  });

  StreamBrowserLoaded copyWith({
    String? peerDeviceId,
    List<RemoteMediaRoot>? roots,
    String? activeRootId,
    String? relativePath,
    List<RemoteBrowseEntry>? entries,
    String? actionMessage,
    String? actionError,
    bool clearMessages = false,
  }) {
    return StreamBrowserLoaded(
      peerDeviceId: peerDeviceId ?? this.peerDeviceId,
      roots: roots ?? this.roots,
      activeRootId: activeRootId ?? this.activeRootId,
      relativePath: relativePath ?? this.relativePath,
      entries: entries ?? this.entries,
      actionMessage: clearMessages
          ? null
          : (actionMessage ?? this.actionMessage),
      actionError: clearMessages ? null : (actionError ?? this.actionError),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StreamBrowserLoaded &&
          other.peerDeviceId == peerDeviceId &&
          const ListEquality<RemoteMediaRoot>().equals(other.roots, roots) &&
          other.activeRootId == activeRootId &&
          other.relativePath == relativePath &&
          const ListEquality<RemoteBrowseEntry>().equals(
            other.entries,
            entries,
          ) &&
          other.actionMessage == actionMessage &&
          other.actionError == actionError;

  @override
  int get hashCode => Object.hash(
    peerDeviceId,
    const ListEquality<RemoteMediaRoot>().hash(roots),
    activeRootId,
    relativePath,
    const ListEquality<RemoteBrowseEntry>().hash(entries),
    actionMessage,
    actionError,
  );
}

final class StreamBrowserError extends StreamBrowserState {
  final String message;

  const StreamBrowserError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StreamBrowserError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
