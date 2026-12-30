import 'package:collection/collection.dart';

import '../../domain/entity/peer_session_status.dart';

/// Pure-Dart state union for the concurrent multi-PC session pool.
sealed class SessionPoolState {
  const SessionPoolState();
}

final class SessionPoolInitial extends SessionPoolState {
  const SessionPoolInitial();
}

final class SessionPoolLoading extends SessionPoolState {
  const SessionPoolLoading();
}

final class SessionPoolLoaded extends SessionPoolState {
  final List<PeerSessionState> sessions;
  final String? activeTargetDeviceId;
  final String? busyDeviceId;
  final String? actionError;

  const SessionPoolLoaded({
    required this.sessions,
    this.activeTargetDeviceId,
    this.busyDeviceId,
    this.actionError,
  });

  static const ListEquality<PeerSessionState> _listEq =
      ListEquality<PeerSessionState>();

  PeerSessionState? get activeSession {
    final id = activeTargetDeviceId;
    if (id != null) {
      for (final session in sessions) {
        if (session.device.deviceId == id) return session;
      }
    }
    return sessions.isEmpty ? null : sessions.first;
  }

  int get onlineCount => sessions.where((s) => s.isOnline).length;

  SessionPoolLoaded copyWith({
    List<PeerSessionState>? sessions,
    String? Function()? activeTargetDeviceId,
    String? Function()? busyDeviceId,
    String? Function()? actionError,
  }) => SessionPoolLoaded(
    sessions: sessions ?? this.sessions,
    activeTargetDeviceId: activeTargetDeviceId != null
        ? activeTargetDeviceId()
        : this.activeTargetDeviceId,
    busyDeviceId: busyDeviceId != null ? busyDeviceId() : this.busyDeviceId,
    actionError: actionError != null ? actionError() : this.actionError,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionPoolLoaded &&
          _listEq.equals(other.sessions, sessions) &&
          other.activeTargetDeviceId == activeTargetDeviceId &&
          other.busyDeviceId == busyDeviceId &&
          other.actionError == actionError;

  @override
  int get hashCode => Object.hash(
    _listEq.hash(sessions),
    activeTargetDeviceId,
    busyDeviceId,
    actionError,
  );
}

final class SessionPoolError extends SessionPoolState {
  final String message;

  const SessionPoolError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionPoolError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
