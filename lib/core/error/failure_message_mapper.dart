import 'failures.dart';

/// Maps typed [Failure] instances to user-facing messages.
String mapFailureToMessage(Failure failure) => switch (failure) {
  ValidationFailure(:final message) => message,
  TlsPinMismatchFailure(:final message) => message,
  PairingLockedFailure(:final message) => message,
  AuthFailure(:final message) => message,
  NetworkFailure(:final message) => message,
  ServerFailure(:final message) => message,
  StorageFailure(:final message) => message,
  PlatformFailure(:final message) => message,
  UnexpectedFailure(:final message) => message,
};
