import 'package:collection/collection.dart';

import '../../domain/entity/discovered_peer.dart';
import '../../domain/entity/local_device_info.dart';
import '../../domain/entity/pairing_session.dart';

/// Pure-Dart state union for discovery and pairing workflows.
sealed class PairingState {
  const PairingState();
}

final class PairingInitial extends PairingState {
  const PairingInitial();
}

final class PairingLoading extends PairingState {
  const PairingLoading();
}

final class PairingLoaded extends PairingState {
  final LocalDeviceInfo localInfo;
  final PairingSession? activeSession;
  final List<DiscoveredPeer> discoveredPeers;
  final bool isScanning;
  final bool isPairingInProgress;
  final String? actionError;
  final String? actionSuccessMessage;

  const PairingLoaded({
    required this.localInfo,
    this.activeSession,
    this.discoveredPeers = const [],
    this.isScanning = false,
    this.isPairingInProgress = false,
    this.actionError,
    this.actionSuccessMessage,
  });

  static const ListEquality<DiscoveredPeer> _listEq =
      ListEquality<DiscoveredPeer>();

  PairingLoaded copyWith({
    LocalDeviceInfo? localInfo,
    PairingSession? Function()? activeSession,
    List<DiscoveredPeer>? discoveredPeers,
    bool? isScanning,
    bool? isPairingInProgress,
    String? Function()? actionError,
    String? Function()? actionSuccessMessage,
  }) => PairingLoaded(
    localInfo: localInfo ?? this.localInfo,
    activeSession: activeSession != null ? activeSession() : this.activeSession,
    discoveredPeers: discoveredPeers ?? this.discoveredPeers,
    isScanning: isScanning ?? this.isScanning,
    isPairingInProgress: isPairingInProgress ?? this.isPairingInProgress,
    actionError: actionError != null ? actionError() : this.actionError,
    actionSuccessMessage: actionSuccessMessage != null
        ? actionSuccessMessage()
        : this.actionSuccessMessage,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PairingLoaded &&
          other.localInfo == localInfo &&
          other.activeSession == activeSession &&
          _listEq.equals(other.discoveredPeers, discoveredPeers) &&
          other.isScanning == isScanning &&
          other.isPairingInProgress == isPairingInProgress &&
          other.actionError == actionError &&
          other.actionSuccessMessage == actionSuccessMessage;

  @override
  int get hashCode => Object.hash(
    localInfo,
    activeSession,
    _listEq.hash(discoveredPeers),
    isScanning,
    isPairingInProgress,
    actionError,
    actionSuccessMessage,
  );
}

final class PairingError extends PairingState {
  final String message;

  const PairingError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PairingError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
