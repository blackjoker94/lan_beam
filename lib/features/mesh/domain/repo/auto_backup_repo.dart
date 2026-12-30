import '../../../../core/error/api_result.dart';
import '../entity/auto_backup_models.dart';

/// Pure-Dart repository contract for Android → PC incremental Auto-Backup rules.
abstract interface class AutoBackupRepo {
  Stream<List<AutoBackupRule>> get rulesStream;
  Stream<AutoBackupStatus> get statusStream;

  List<AutoBackupRule> get currentRules;
  AutoBackupStatus get currentStatus;

  Future<ApiResult<void>> initialize();
  Future<ApiResult<AutoBackupRule>> saveRule(AutoBackupRule rule);
  Future<ApiResult<AutoBackupRule>> toggleRule(String ruleId, bool enabled);
  Future<ApiResult<void>> removeRule(String ruleId);
  Future<ApiResult<AutoBackupStatus>> runBackupNow(String ruleId);
  Future<void> dispose();
}
