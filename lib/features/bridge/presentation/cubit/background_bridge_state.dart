import '../../domain/entity/background_bridge_models.dart';

/// Dart 3 sealed state hierarchy for `BackgroundBridgeCubit`.
sealed class BackgroundBridgeState {
  const BackgroundBridgeState();
}

final class BackgroundBridgeInitial extends BackgroundBridgeState {
  const BackgroundBridgeInitial();
}

final class BackgroundBridgeLoading extends BackgroundBridgeState {
  const BackgroundBridgeLoading();
}

final class BackgroundBridgeLoaded extends BackgroundBridgeState {
  final BackgroundBridgeSettings settings;
  final BackgroundBridgeStatus status;
  final String? actionError;
  final String? actionSuccessMessage;

  const BackgroundBridgeLoaded({
    required this.settings,
    required this.status,
    this.actionError,
    this.actionSuccessMessage,
  });

  BackgroundBridgeLoaded copyWith({
    BackgroundBridgeSettings? settings,
    BackgroundBridgeStatus? status,
    String? Function()? actionError,
    String? Function()? actionSuccessMessage,
  }) => BackgroundBridgeLoaded(
    settings: settings ?? this.settings,
    status: status ?? this.status,
    actionError: actionError != null ? actionError() : this.actionError,
    actionSuccessMessage: actionSuccessMessage != null
        ? actionSuccessMessage()
        : this.actionSuccessMessage,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BackgroundBridgeLoaded &&
          other.settings == settings &&
          other.status == status &&
          other.actionError == actionError &&
          other.actionSuccessMessage == actionSuccessMessage;

  @override
  int get hashCode =>
      Object.hash(settings, status, actionError, actionSuccessMessage);
}

final class BackgroundBridgeError extends BackgroundBridgeState {
  final String message;

  const BackgroundBridgeError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BackgroundBridgeError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
