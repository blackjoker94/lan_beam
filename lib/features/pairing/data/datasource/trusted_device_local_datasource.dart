import 'dart:convert';

import '../../../../core/security/secure_key_value_store.dart';
import '../model/stored_trusted_device_model.dart';

/// Encrypted local storage datasource for paired peers and active target ID.
final class TrustedDeviceLocalDataSource {
  static const String _keyDevices = 'lanbeam.pairing.trusted_devices';
  static const String _keyActiveTarget = 'lanbeam.pairing.active_target_id';

  final SecureKeyValueStore _store;
  Map<String, StoredTrustedDeviceModel>? _cache;
  String? _activeTargetCache;

  TrustedDeviceLocalDataSource(this._store);

  Future<Map<String, StoredTrustedDeviceModel>> _ensureLoaded() async {
    final cached = _cache;
    if (cached != null) return cached;

    final raw = await _store.read(_keyDevices);
    final map = <String, StoredTrustedDeviceModel>{};
    if (raw != null && raw.trim().isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        for (final item in decoded) {
          if (item is Map<String, dynamic>) {
            try {
              final model = StoredTrustedDeviceModel.fromJson(item);
              map[model.deviceId] = model;
            } catch (_) {
              // Skip malformed record rather than crashing all trusted devices.
            }
          }
        }
      }
    }

    _activeTargetCache = await _store.read(_keyActiveTarget);
    _cache = map;
    return map;
  }

  Future<List<StoredTrustedDeviceModel>> getAll() async {
    final map = await _ensureLoaded();
    return List<StoredTrustedDeviceModel>.unmodifiable(map.values);
  }

  Future<StoredTrustedDeviceModel?> getById(String deviceId) async {
    final map = await _ensureLoaded();
    return map[deviceId];
  }

  Future<String?> getActiveTargetId() async {
    await _ensureLoaded();
    return _activeTargetCache;
  }

  Future<void> setActiveTargetId(String? deviceId) async {
    await _ensureLoaded();
    _activeTargetCache = deviceId;
    if (deviceId == null || deviceId.isEmpty) {
      await _store.delete(_keyActiveTarget);
    } else {
      await _store.write(_keyActiveTarget, deviceId);
    }
  }

  Future<void> upsert(StoredTrustedDeviceModel model) async {
    final map = await _ensureLoaded();
    map[model.deviceId] = model;
    await _persist(map);
  }

  Future<void> remove(String deviceId) async {
    final map = await _ensureLoaded();
    map.remove(deviceId);
    await _persist(map);
    if (_activeTargetCache == deviceId) {
      final next = map.keys.isEmpty ? null : map.keys.first;
      await setActiveTargetId(next);
    }
  }

  Future<void> updateHost({
    required String deviceId,
    required String host,
    required int port,
    DateTime? lastSeenAt,
  }) async {
    final map = await _ensureLoaded();
    final existing = map[deviceId];
    if (existing == null) return;
    map[deviceId] = existing.copyWith(
      lastKnownHost: host,
      lastKnownPort: port,
      lastSeenAt: lastSeenAt,
    );
    await _persist(map);
  }

  Future<void> _persist(Map<String, StoredTrustedDeviceModel> map) async {
    final encoded = jsonEncode(
      map.values.map((m) => m.toJson()).toList(growable: false),
    );
    await _store.write(_keyDevices, encoded);
  }
}
