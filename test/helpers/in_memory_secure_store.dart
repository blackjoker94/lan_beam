import 'package:lan_beam/core/security/secure_key_value_store.dart';

/// Deterministic in-memory [SecureKeyValueStore] for unit & integration tests.
final class InMemorySecureKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}
