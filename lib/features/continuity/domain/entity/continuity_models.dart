/// Pure-Dart phone call lifecycle state reported by paired Android devices.
enum PhoneCallState {
  idle('idle'),
  ringing('ringing'),
  offhook('offhook');

  final String wireValue;
  const PhoneCallState(this.wireValue);

  static PhoneCallState? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }
}

/// Memory-only mirrored notification / SMS OTP entry.
///
/// Security invariant: [toString] redacts [body] and [otpCode].
final class MirroredNotification {
  final String id;
  final String peerDeviceId;
  final String peerDeviceName;
  final String appName;
  final String title;
  final String body;
  final String? otpCode;
  final String? formattedOtp;
  final DateTime receivedAt;

  const MirroredNotification({
    required this.id,
    required this.peerDeviceId,
    required this.peerDeviceName,
    required this.appName,
    required this.title,
    required this.body,
    this.otpCode,
    this.formattedOtp,
    required this.receivedAt,
  });

  bool get hasOtp => otpCode != null && otpCode!.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MirroredNotification &&
          other.id == id &&
          other.peerDeviceId == peerDeviceId &&
          other.peerDeviceName == peerDeviceName &&
          other.appName == appName &&
          other.title == title &&
          other.body == body &&
          other.otpCode == otpCode &&
          other.formattedOtp == formattedOtp &&
          other.receivedAt == receivedAt;

  @override
  int get hashCode => Object.hash(
    id,
    peerDeviceId,
    peerDeviceName,
    appName,
    title,
    body,
    otpCode,
    formattedOtp,
    receivedAt,
  );

  @override
  String toString() =>
      'MirroredNotification(id: $id, peer: $peerDeviceName, app: $appName, hasOtp: $hasOtp, body: [REDACTED])';
}

/// User-configurable Smart Continuity preferences.
final class ContinuitySettings {
  final bool autoPauseOnCall;
  final bool autoResumeAfterCall;
  final bool autoCopyOtp;
  final bool mirrorNotifications;

  const ContinuitySettings({
    this.autoPauseOnCall = true,
    this.autoResumeAfterCall = false,
    this.autoCopyOtp = false,
    this.mirrorNotifications = false,
  });

  ContinuitySettings copyWith({
    bool? autoPauseOnCall,
    bool? autoResumeAfterCall,
    bool? autoCopyOtp,
    bool? mirrorNotifications,
  }) => ContinuitySettings(
    autoPauseOnCall: autoPauseOnCall ?? this.autoPauseOnCall,
    autoResumeAfterCall: autoResumeAfterCall ?? this.autoResumeAfterCall,
    autoCopyOtp: autoCopyOtp ?? this.autoCopyOtp,
    mirrorNotifications: mirrorNotifications ?? this.mirrorNotifications,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContinuitySettings &&
          other.autoPauseOnCall == autoPauseOnCall &&
          other.autoResumeAfterCall == autoResumeAfterCall &&
          other.autoCopyOtp == autoCopyOtp &&
          other.mirrorNotifications == mirrorNotifications;

  @override
  int get hashCode => Object.hash(
    autoPauseOnCall,
    autoResumeAfterCall,
    autoCopyOtp,
    mirrorNotifications,
  );
}

/// Live Smart Continuity status snapshot across connected devices.
final class ContinuityStatus {
  final PhoneCallState activeCallState;
  final String? activeCallPeerName;
  final bool pausedByCall;
  final bool isPhoneRinging;
  final String? ringingPeerDeviceId;
  final bool phoneStatePermissionGranted;
  final bool notificationAccessGranted;

  const ContinuityStatus({
    this.activeCallState = PhoneCallState.idle,
    this.activeCallPeerName,
    this.pausedByCall = false,
    this.isPhoneRinging = false,
    this.ringingPeerDeviceId,
    this.phoneStatePermissionGranted = false,
    this.notificationAccessGranted = false,
  });

  ContinuityStatus copyWith({
    PhoneCallState? activeCallState,
    String? Function()? activeCallPeerName,
    bool? pausedByCall,
    bool? isPhoneRinging,
    String? Function()? ringingPeerDeviceId,
    bool? phoneStatePermissionGranted,
    bool? notificationAccessGranted,
  }) => ContinuityStatus(
    activeCallState: activeCallState ?? this.activeCallState,
    activeCallPeerName: activeCallPeerName != null
        ? activeCallPeerName()
        : this.activeCallPeerName,
    pausedByCall: pausedByCall ?? this.pausedByCall,
    isPhoneRinging: isPhoneRinging ?? this.isPhoneRinging,
    ringingPeerDeviceId: ringingPeerDeviceId != null
        ? ringingPeerDeviceId()
        : this.ringingPeerDeviceId,
    phoneStatePermissionGranted:
        phoneStatePermissionGranted ?? this.phoneStatePermissionGranted,
    notificationAccessGranted:
        notificationAccessGranted ?? this.notificationAccessGranted,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContinuityStatus &&
          other.activeCallState == activeCallState &&
          other.activeCallPeerName == activeCallPeerName &&
          other.pausedByCall == pausedByCall &&
          other.isPhoneRinging == isPhoneRinging &&
          other.ringingPeerDeviceId == ringingPeerDeviceId &&
          other.phoneStatePermissionGranted == phoneStatePermissionGranted &&
          other.notificationAccessGranted == notificationAccessGranted;

  @override
  int get hashCode => Object.hash(
    activeCallState,
    activeCallPeerName,
    pausedByCall,
    isPhoneRinging,
    ringingPeerDeviceId,
    phoneStatePermissionGranted,
    notificationAccessGranted,
  );
}
