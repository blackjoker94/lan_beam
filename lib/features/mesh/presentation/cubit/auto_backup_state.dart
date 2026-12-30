import 'package:collection/collection.dart';

import '../../domain/entity/auto_backup_models.dart';

sealed class AutoBackupState {
  const AutoBackupState();
}

final class AutoBackupInitial extends AutoBackupState {
  const AutoBackupInitial();
}

final class AutoBackupLoading extends AutoBackupState {
  const AutoBackupLoading();
}

final class AutoBackupLoaded extends AutoBackupState {
  final List<AutoBackupRule> rules;
  final AutoBackupStatus status;
  final String? actionMessage;
  final String? actionError;

  const AutoBackupLoaded({
    required this.rules,
    required this.status,
    this.actionMessage,
    this.actionError,
  });

  AutoBackupLoaded copyWith({
    List<AutoBackupRule>? rules,
    AutoBackupStatus? status,
    String? actionMessage,
    String? actionError,
    bool clearMessages = false,
  }) {
    return AutoBackupLoaded(
      rules: rules ?? this.rules,
      status: status ?? this.status,
      actionMessage: clearMessages ? null : (actionMessage ?? this.actionMessage),
      actionError: clearMessages ? null : (actionError ?? this.actionError),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AutoBackupLoaded &&
          const ListEquality<AutoBackupRule>().equals(other.rules, rules) &&
          other.status == status &&
          other.actionMessage == actionMessage &&
          other.actionError == actionError;

  @override
  int get hashCode => Object.hash(
    const ListEquality<AutoBackupRule>().hash(rules),
    status,
    actionMessage,
    actionError,
  );
}

final class AutoBackupError extends AutoBackupState {
  final String message;

  const AutoBackupError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AutoBackupError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
