/// Active ephemeral pairing session displayed on the Windows Hub.
final class PairingSession {
  final String qrUri;
  final String pin;
  final String nonce;
  final DateTime expiresAt;
  final int failedAttempts;
  final int maxAttempts;
  final bool isLocked;

  const PairingSession({
    required this.qrUri,
    required this.pin,
    required this.nonce,
    required this.expiresAt,
    required this.failedAttempts,
    required this.maxAttempts,
    required this.isLocked,
  });

  String get formattedPin =>
      pin.length == 6 ? '${pin.substring(0, 3)} ${pin.substring(3)}' : pin;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PairingSession &&
          other.qrUri == qrUri &&
          other.pin == pin &&
          other.nonce == nonce &&
          other.expiresAt == expiresAt &&
          other.failedAttempts == failedAttempts &&
          other.maxAttempts == maxAttempts &&
          other.isLocked == isLocked;

  @override
  int get hashCode => Object.hash(
    qrUri,
    pin,
    nonce,
    expiresAt,
    failedAttempts,
    maxAttempts,
    isLocked,
  );

  @override
  String toString() =>
      'PairingSession(expiresAt: $expiresAt, attempts: $failedAttempts/$maxAttempts, locked: $isLocked)';
}
