import 'trusted_device.dart';

enum PeerConnectionStatus {
  disconnected,
  connecting,
  connected,
  reconnecting,
  unauthorized,
}

/// Live connection state of a single paired device (token-free).
final class PeerSessionState {
  final TrustedDevice device;
  final PeerConnectionStatus status;
  final int? latencyMs;
  final bool isActiveTarget;

  const PeerSessionState({
    required this.device,
    required this.status,
    this.latencyMs,
    required this.isActiveTarget,
  });

  bool get isOnline => status == PeerConnectionStatus.connected;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PeerSessionState &&
          other.device == device &&
          other.status == status &&
          other.latencyMs == latencyMs &&
          other.isActiveTarget == isActiveTarget;

  @override
  int get hashCode => Object.hash(device, status, latencyMs, isActiveTarget);
}
