import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../domain/entity/auto_backup_models.dart';
import '../../domain/repo/auto_backup_repo.dart';
import 'auto_backup_state.dart';

class AutoBackupCubit extends Cubit<AutoBackupState> {
  final AutoBackupRepo _repo;
  StreamSubscription<List<AutoBackupRule>>? _rulesSub;
  StreamSubscription<AutoBackupStatus>? _statusSub;

  AutoBackupCubit(this._repo) : super(const AutoBackupInitial());

  Future<void> initialize() async {
    emit(const AutoBackupLoading());
    final res = await _repo.initialize();
    if (isClosed) return;

    switch (res) {
      case ApiFailure(:final failure):
        emit(AutoBackupError(failure.message));
      case ApiSuccess():
        emit(
          AutoBackupLoaded(
            rules: _repo.currentRules,
            status: _repo.currentStatus,
          ),
        );
        await _rulesSub?.cancel();
        _rulesSub = _repo.rulesStream.listen((rules) {
          if (isClosed) return;
          final cur = state;
          if (cur is AutoBackupLoaded) {
            emit(cur.copyWith(rules: rules));
          }
        });
        await _statusSub?.cancel();
        _statusSub = _repo.statusStream.listen((status) {
          if (isClosed) return;
          final cur = state;
          if (cur is AutoBackupLoaded) {
            emit(cur.copyWith(status: status));
          }
        });
    }
  }

  Future<void> saveRule(AutoBackupRule rule) async {
    final res = await _repo.saveRule(rule);
    if (isClosed) return;
    final cur = state;
    if (cur is! AutoBackupLoaded) return;
    switch (res) {
      case ApiFailure(:final failure):
        emit(
          cur.copyWith(clearMessages: true).copyWith(
            actionError: failure.message,
          ),
        );
      case ApiSuccess():
        emit(
          cur.copyWith(clearMessages: true).copyWith(
            rules: _repo.currentRules,
            actionMessage: 'Auto-Backup rule saved.',
          ),
        );
    }
  }

  Future<void> toggleRule(String ruleId, bool enabled) async {
    final res = await _repo.toggleRule(ruleId, enabled);
    if (isClosed) return;
    final cur = state;
    if (cur is! AutoBackupLoaded) return;
    if (res is ApiFailure<AutoBackupRule>) {
      emit(
        cur.copyWith(clearMessages: true).copyWith(
          actionError: res.failure.message,
        ),
      );
    } else {
      emit(cur.copyWith(clearMessages: true));
    }
  }

  Future<void> removeRule(String ruleId) async {
    await _repo.removeRule(ruleId);
    if (isClosed) return;
    final cur = state;
    if (cur is AutoBackupLoaded) {
      emit(
        cur.copyWith(clearMessages: true).copyWith(
          rules: _repo.currentRules,
          actionMessage: 'Auto-Backup rule removed.',
        ),
      );
    }
  }

  Future<void> runBackupNow(String ruleId) async {
    final res = await _repo.runBackupNow(ruleId);
    if (isClosed) return;
    final cur = state;
    if (cur is! AutoBackupLoaded) return;
    switch (res) {
      case ApiFailure(:final failure):
        emit(
          cur.copyWith(clearMessages: true).copyWith(
            actionError: failure.message,
          ),
        );
      case ApiSuccess(:final data):
        emit(
          cur.copyWith(clearMessages: true).copyWith(
            status: data,
            actionMessage: data.message,
          ),
        );
    }
  }

  void clearMessages() {
    final cur = state;
    if (cur is AutoBackupLoaded) {
      emit(cur.copyWith(clearMessages: true));
    }
  }

  @override
  Future<void> close() async {
    await _rulesSub?.cancel();
    await _statusSub?.cancel();
    return super.close();
  }
}
