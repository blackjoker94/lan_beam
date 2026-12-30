/// Base type for all typed errors returned across layer boundaries.
sealed class Failure {
  final String message;

  const Failure(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other.runtimeType == runtimeType &&
          other is Failure &&
          other.message == message;

  @override
  int get hashCode => Object.hash(runtimeType, message);

  @override
  String toString() => '$runtimeType($message)';
}

final class NetworkFailure extends Failure {
  const NetworkFailure([super.message = 'Unable to reach device on the LAN.']);
}

final class TlsPinMismatchFailure extends Failure {
  const TlsPinMismatchFailure([
    super.message =
        'TLS certificate fingerprint mismatch. Pairing was blocked for security.',
  ]);
}

final class AuthFailure extends Failure {
  const AuthFailure([
    super.message = 'Device authorization was rejected or revoked.',
  ]);
}

final class PairingLockedFailure extends Failure {
  const PairingLockedFailure([
    super.message =
        'Pairing session locked or expired. Generate a new code on the PC.',
  ]);
}

final class ValidationFailure extends Failure {
  const ValidationFailure(super.message);
}

final class StorageFailure extends Failure {
  const StorageFailure([super.message = 'Failed to access secure storage.']);
}

final class ServerFailure extends Failure {
  final int? statusCode;

  const ServerFailure(super.message, {this.statusCode});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ServerFailure &&
          other.message == message &&
          other.statusCode == statusCode;

  @override
  int get hashCode => Object.hash(runtimeType, message, statusCode);
}

final class PlatformFailure extends Failure {
  const PlatformFailure([
    super.message = 'Platform service operation failed.',
  ]);
}

final class UnexpectedFailure extends Failure {
  const UnexpectedFailure([super.message = 'An unexpected error occurred.']);
}
