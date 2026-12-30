import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/entity/auto_backup_models.dart';

abstract interface class AutoBackupPrefsDataSource {
  Future<List<AutoBackupRule>> loadRules();
  Future<void> saveRules(List<AutoBackupRule> rules);
}

final class SharedPrefsAutoBackupPrefsDataSource
    implements AutoBackupPrefsDataSource {
  static const String _key = 'lanbeam_auto_backup_rules_v1';

  const SharedPrefsAutoBackupPrefsDataSource();

  @override
  Future<List<AutoBackupRule>> loadRules() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map<Object?, Object?>>()
          .map((m) => AutoBackupRule.fromJson(Map<String, Object?>.from(m)))
          .where((r) => r.id.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> saveRules(List<AutoBackupRule> rules) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(rules.map((r) => r.toJson()).toList());
    await prefs.setString(_key, encoded);
  }
}

final class InMemoryAutoBackupPrefsDataSource
    implements AutoBackupPrefsDataSource {
  List<AutoBackupRule> _rules = const [];

  @override
  Future<List<AutoBackupRule>> loadRules() async => List.of(_rules);

  @override
  Future<void> saveRules(List<AutoBackupRule> rules) async {
    _rules = List.of(rules);
  }
}
