import 'package:collection/collection.dart';

import '../../domain/entity/continuity_models.dart';

/// Pure-Dart state union for Phase 7 Smart Continuity & OTP Mirror.
sealed class ContinuityState {
  const ContinuityState();
}

final class ContinuityInitial extends ContinuityState {
  const ContinuityInitial();
}

final class ContinuityLoading extends ContinuityState {
  const ContinuityLoading();
}

final class ContinuityLoaded extends ContinuityState {
  final ContinuitySettings settings;
  final ContinuityStatus status;
  final List<MirroredNotification> notifications;
  final String? actionError;
  final String? actionSuccessMessage;

  const ContinuityLoaded({
    this.settings = const ContinuitySettings(),
    this.status = const ContinuityStatus(),
    this.notifications = const [],
    this.actionError,
    this.actionSuccessMessage,
  });

  static const ListEquality<MirroredNotification> _listEq =
      ListEquality<MirroredNotification>();

  MirroredNotification? get latestOtpNotification {
    for (final item in notifications) {
      if (item.hasOtp) return item;
    }
    return notifications.isEmpty ? null : notifications.first;
  }

  ContinuityLoaded copyWith({
    ContinuitySettings? settings,
    ContinuityStatus? status,
    List<MirroredNotification>? notifications,
    String? Function()? actionError,
    String? Function()? actionSuccessMessage,
  }) => ContinuityLoaded(
    settings: settings ?? this.settings,
    status: status ?? this.status,
    notifications: notifications ?? this.notifications,
    actionError: actionError != null ? actionError() : this.actionError,
    actionSuccessMessage: actionSuccessMessage != null
        ? actionSuccessMessage()
        : this.actionSuccessMessage,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContinuityLoaded &&
          other.settings == settings &&
          other.status == status &&
          _listEq.equals(other.notifications, notifications) &&
          other.actionError == actionError &&
          other.actionSuccessMessage == actionSuccessMessage;

  @override
  int get hashCode => Object.hash(
    settings,
    status,
    _listEq.hash(notifications),
    actionError,
    actionSuccessMessage,
  );
}

final class ContinuityError extends ContinuityState {
  final String message;

  const ContinuityError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContinuityError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
