/// Persisted preferences for the Android Always-On Background Bridge (`v2.2`).
final class BackgroundBridgeSettings {
  final bool keepAliveEnabled;
  final bool lockScreenRemoteEnabled;
  final bool volumeRockerControlsPc;

  const BackgroundBridgeSettings({
    this.keepAliveEnabled = true,
    this.lockScreenRemoteEnabled = true,
    this.volumeRockerControlsPc = false,
  });

  BackgroundBridgeSettings copyWith({
    bool? keepAliveEnabled,
    bool? lockScreenRemoteEnabled,
    bool? volumeRockerControlsPc,
  }) => BackgroundBridgeSettings(
    keepAliveEnabled: keepAliveEnabled ?? this.keepAliveEnabled,
    lockScreenRemoteEnabled:
        lockScreenRemoteEnabled ?? this.lockScreenRemoteEnabled,
    volumeRockerControlsPc:
        volumeRockerControlsPc ?? this.volumeRockerControlsPc,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BackgroundBridgeSettings &&
          other.keepAliveEnabled == keepAliveEnabled &&
          other.lockScreenRemoteEnabled == lockScreenRemoteEnabled &&
          other.volumeRockerControlsPc == volumeRockerControlsPc;

  @override
  int get hashCode => Object.hash(
    keepAliveEnabled,
    lockScreenRemoteEnabled,
    volumeRockerControlsPc,
  );
}

/// Live runtime status of the Android Always-On Background Bridge.
final class BackgroundBridgeStatus {
  final bool isServiceRunning;
  final bool notificationPermissionGranted;
  final String activePcName;
  final bool isPcOnline;
  final bool isPrivateListening;
  final String lastActionSummary;

  const BackgroundBridgeStatus({
    this.isServiceRunning = false,
    this.notificationPermissionGranted = false,
    this.activePcName = 'LanBeam',
    this.isPcOnline = false,
    this.isPrivateListening = false,
    this.lastActionSummary = 'Idle',
  });

  BackgroundBridgeStatus copyWith({
    bool? isServiceRunning,
    bool? notificationPermissionGranted,
    String? activePcName,
    bool? isPcOnline,
    bool? isPrivateListening,
    String? lastActionSummary,
  }) => BackgroundBridgeStatus(
    isServiceRunning: isServiceRunning ?? this.isServiceRunning,
    notificationPermissionGranted:
        notificationPermissionGranted ?? this.notificationPermissionGranted,
    activePcName: activePcName ?? this.activePcName,
    isPcOnline: isPcOnline ?? this.isPcOnline,
    isPrivateListening: isPrivateListening ?? this.isPrivateListening,
    lastActionSummary: lastActionSummary ?? this.lastActionSummary,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BackgroundBridgeStatus &&
          other.isServiceRunning == isServiceRunning &&
          other.notificationPermissionGranted == notificationPermissionGranted &&
          other.activePcName == activePcName &&
          other.isPcOnline == isPcOnline &&
          other.isPrivateListening == isPrivateListening &&
          other.lastActionSummary == lastActionSummary;

  @override
  int get hashCode => Object.hash(
    isServiceRunning,
    notificationPermissionGranted,
    activePcName,
    isPcOnline,
    isPrivateListening,
    lastActionSummary,
  );
}
