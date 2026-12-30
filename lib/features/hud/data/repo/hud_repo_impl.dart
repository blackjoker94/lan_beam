import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/peer_message_transport.dart';
import '../../../../core/network/wol_service.dart';
import '../../../../core/platform/audio_endpoint_classifier.dart';
import '../../../../core/platform/audio_output_service.dart';
import '../../../../core/platform/system_telemetry_service.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/protocol/wire_envelope.dart';
import '../../domain/entity/hud_models.dart';
import '../../domain/repo/hud_repo.dart';

/// Concrete [HudRepo] bridging [PeerMessageTransport], [WolService],
/// [AudioOutputService], and [SystemTelemetryService].
final class HudRepoImpl implements HudRepo {
  static const String localKey = 'local';

  final PeerMessageTransport _transport;
  final WolService _wolService;
  final AudioOutputService _audioService;
  final SystemTelemetryService _telemetryService;
  final bool isServerMode;
  final Duration telemetryPollInterval;
  final Duration batteryPollInterval;
  final DateTime Function() _now;
  final Uuid _uuid;

  final Map<String, HostTelemetrySnapshot> _telemetryByDevice = {};
  final Map<String, List<AudioOutputDevice>> _audioByDevice = {};
  final Map<String, PeerBatterySnapshot> _batteriesByDevice = {};

  final StreamController<Map<String, HostTelemetrySnapshot>>
  _telemetryController =
      StreamController<Map<String, HostTelemetrySnapshot>>.broadcast();
  final StreamController<Map<String, List<AudioOutputDevice>>>
  _audioController =
      StreamController<Map<String, List<AudioOutputDevice>>>.broadcast();
  final StreamController<Map<String, PeerBatterySnapshot>> _batteryController =
      StreamController<Map<String, PeerBatterySnapshot>>.broadcast();

  StreamSubscription<IncomingPeerEnvelope>? _incomingSub;
  Timer? _pollTimer;
  bool _initialized = false;
  bool _disposed = false;
  bool _isPolling = false;

  HudRepoImpl({
    required this._transport,
    required this._wolService,
    required this._audioService,
    required this._telemetryService,
    required this.isServerMode,
    this.telemetryPollInterval = const Duration(seconds: 4),
    this.batteryPollInterval = const Duration(seconds: 30),
    this._now = DateTime.now,
    this._uuid = const Uuid(),
  });

  @override
  Stream<Map<String, HostTelemetrySnapshot>> get telemetryStream =>
      _telemetryController.stream;

  @override
  Stream<Map<String, List<AudioOutputDevice>>> get audioOutputsStream =>
      _audioController.stream;

  @override
  Stream<Map<String, PeerBatterySnapshot>> get peerBatteriesStream =>
      _batteryController.stream;

  @override
  Map<String, HostTelemetrySnapshot> get currentTelemetry =>
      Map<String, HostTelemetrySnapshot>.unmodifiable(_telemetryByDevice);

  @override
  Map<String, List<AudioOutputDevice>> get currentAudioOutputs =>
      Map<String, List<AudioOutputDevice>>.unmodifiable(_audioByDevice);

  @override
  Map<String, PeerBatterySnapshot> get currentPeerBatteries =>
      Map<String, PeerBatterySnapshot>.unmodifiable(_batteriesByDevice);

  @override
  Future<ApiResult<void>> initialize() async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('HUD service disposed.'));
    }
    if (_initialized) return const ApiSuccess(null);

    try {
      await _incomingSub?.cancel();
      _incomingSub = _transport.incomingEnvelopes.listen(_handleIncoming);

      if (isServerMode) {
        await _readAndStoreLocalHostState();
        if (_disposed) {
          return const ApiFailure(PlatformFailure('HUD service disposed.'));
        }
        _pollTimer?.cancel();
        _pollTimer = Timer.periodic(telemetryPollInterval, (_) {
          unawaited(_pollLocalHostIfObserved());
        });
      } else {
        await _readAndBroadcastLocalBattery();
        if (_disposed) {
          return const ApiFailure(PlatformFailure('HUD service disposed.'));
        }
        _pollTimer?.cancel();
        _pollTimer = Timer.periodic(batteryPollInterval, (_) {
          unawaited(_readAndBroadcastLocalBattery());
        });
      }

      _initialized = true;
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(PlatformFailure('Failed to initialize HUD: $e'));
    }
  }

  @override
  Future<ApiResult<void>> refreshTarget(String targetDeviceId) async {
    final trimmed = targetDeviceId.trim();
    if (_isLocalTarget(trimmed)) {
      await _readAndStoreLocalHostState();
      final localTelemetry = _telemetryByDevice[localKey];
      final localAudio = _audioByDevice[localKey];
      if (localTelemetry != null && _transport.onlinePeerIds.isNotEmpty) {
        _transport.broadcastToOnlinePeers(
          _buildTelemetryEnvelope(localTelemetry),
        );
      }
      if (localAudio != null && _transport.onlinePeerIds.isNotEmpty) {
        _transport.broadcastToOnlinePeers(_buildAudioEnvelope(localAudio));
      }
      return const ApiSuccess(null);
    }

    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC first.'));
    }

    await _readAndBroadcastLocalBattery();
    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventHudTelemetryReq,
        ts: _now().millisecondsSinceEpoch,
      ),
    );
    if (!sent) {
      return const ApiFailure(
        NetworkFailure('Selected PC is not currently connected.'),
      );
    }
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> switchAudioOutput({
    required String targetDeviceId,
    required String endpointId,
  }) async {
    final target = targetDeviceId.trim();
    final endpoint = endpointId.trim();
    if (target.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC first.'));
    }
    if (endpoint.isEmpty) {
      return const ApiFailure(ValidationFailure('Invalid audio output ID.'));
    }

    if (_isLocalTarget(target)) {
      final known = _audioByDevice[localKey] ?? const [];
      if (!known.any((d) => d.id == endpoint)) {
        return const ApiFailure(
          ValidationFailure('Selected audio output is not available.'),
        );
      }
      final ok = await _audioService.setDefaultOutput(endpoint);
      if (_disposed) return const ApiSuccess(null);
      if (!ok) {
        return const ApiFailure(
          PlatformFailure('Windows could not switch the default audio output.'),
        );
      }
      final refreshed = await _refreshLocalAudioOutputs();
      if (_disposed) return const ApiSuccess(null);
      if (_transport.onlinePeerIds.isNotEmpty) {
        _transport.broadcastToOnlinePeers(_buildAudioEnvelope(refreshed));
      }
      return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      target,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventAudioSwitch,
        ts: _now().millisecondsSinceEpoch,
        payload: {'endpointId': endpoint},
      ),
    );
    if (!sent) {
      return const ApiFailure(
        NetworkFailure('Selected PC is not currently connected.'),
      );
    }
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<int>> wakeDevice({
    required String macAddress,
    String? lastKnownHost,
  }) async {
    final normalized = WolMagicPacket.normalizeMac(macAddress);
    if (normalized == null) {
      return const ApiFailure(
        ValidationFailure('Invalid MAC address. Use format AA:BB:CC:DD:EE:FF.'),
      );
    }
    try {
      final sent = await _wolService.sendMagicPacket(
        macAddress: normalized,
        lastKnownHost: lastKnownHost,
      );
      if (sent <= 0) {
        return const ApiFailure(
          NetworkFailure('Could not broadcast Wake-on-LAN packet on the LAN.'),
        );
      }
      return ApiSuccess(sent);
    } catch (e) {
      return ApiFailure(PlatformFailure('Wake-on-LAN failed: $e'));
    }
  }

  bool _isLocalTarget(String targetDeviceId) =>
      isServerMode &&
      (targetDeviceId == localKey ||
          targetDeviceId == _transport.localDeviceId);

  void _handleIncoming(IncomingPeerEnvelope incoming) {
    if (_disposed) return;
    switch (incoming.envelope.type) {
      case ProtocolConstants.eventHudTelemetryReq:
        if (isServerMode) {
          unawaited(_handleTelemetryReq(incoming.peerDeviceId));
        }
      case ProtocolConstants.eventHudTelemetry:
        _handleIncomingTelemetry(incoming);
      case ProtocolConstants.eventAudioEndpoints:
        _handleIncomingAudioEndpoints(incoming);
      case ProtocolConstants.eventAudioSwitch:
        if (isServerMode) {
          unawaited(_handleIncomingAudioSwitch(incoming));
        }
      case ProtocolConstants.eventHudBattery:
        _handleIncomingBattery(incoming);
      case ProtocolConstants.eventSessionUnpair:
        _telemetryByDevice.remove(incoming.peerDeviceId);
        _audioByDevice.remove(incoming.peerDeviceId);
        _batteriesByDevice.remove(incoming.peerDeviceId);
        _emitTelemetry();
        _emitAudio();
        _emitBatteries();
      default:
        break;
    }
  }

  Future<void> _handleTelemetryReq(String peerDeviceId) async {
    await _readAndStoreLocalHostState();
    if (_disposed) return;
    final tel = _telemetryByDevice[localKey];
    if (tel != null) {
      _transport.sendToPeer(peerDeviceId, _buildTelemetryEnvelope(tel));
    }
    final audio = _audioByDevice[localKey];
    if (audio != null) {
      _transport.sendToPeer(peerDeviceId, _buildAudioEnvelope(audio));
    }
  }

  Future<void> _handleIncomingAudioSwitch(IncomingPeerEnvelope incoming) async {
    final rawId = incoming.envelope.payload['endpointId'];
    if (rawId is! String || rawId.trim().isEmpty) return;
    final endpointId = rawId.trim();

    final known = _audioByDevice[localKey] ?? await _refreshLocalAudioOutputs();
    if (_disposed) return;
    if (!known.any((d) => d.id == endpointId)) return;

    final ok = await _audioService.setDefaultOutput(endpointId);
    if (_disposed || !ok) return;
    final refreshed = await _refreshLocalAudioOutputs();
    if (_disposed) return;
    if (_transport.onlinePeerIds.isNotEmpty) {
      _transport.broadcastToOnlinePeers(_buildAudioEnvelope(refreshed));
    }
  }

  void _handleIncomingTelemetry(IncomingPeerEnvelope incoming) {
    final p = incoming.envelope.payload;
    final cpu = p['cpuPercent'];
    final ramUsed = p['ramUsedMb'];
    final ramTotal = p['ramTotalMb'];
    final diskFree = p['diskFreeGb'];
    final diskTotal = p['diskTotalGb'];
    final uptime = p['uptimeSec'];
    final hostLabel = p['hostLabel'];

    _telemetryByDevice[incoming.peerDeviceId] = HostTelemetrySnapshot(
      cpuPercent: cpu is num ? cpu.round().clamp(0, 100) : 0,
      ramUsedMb: ramUsed is num && ramUsed >= 0 ? ramUsed.round() : 0,
      ramTotalMb: ramTotal is num && ramTotal >= 0 ? ramTotal.round() : 0,
      diskFreeGb: diskFree is num && diskFree >= 0 ? diskFree.round() : 0,
      diskTotalGb: diskTotal is num && diskTotal >= 0 ? diskTotal.round() : 0,
      uptimeSec: uptime is num && uptime >= 0 ? uptime.round() : 0,
      hostLabel: hostLabel is String ? hostLabel.trim() : '',
    );
    _emitTelemetry();
  }

  void _handleIncomingAudioEndpoints(IncomingPeerEnvelope incoming) {
    final raw = incoming.envelope.payload['endpoints'];
    if (raw is! List) return;
    final parsed = <AudioOutputDevice>[];
    for (final item in raw) {
      if (parsed.length >= ProtocolConstants.maxAudioEndpoints) break;
      if (item is! Map) continue;
      final id = item['id'];
      final name = item['name'];
      if (id is! String || id.trim().isEmpty || name is! String) continue;
      final cat =
          AudioEndpointCategory.tryParse(item['category'] as String?) ??
          classifyAudioEndpoint(name);
      parsed.add(
        AudioOutputDevice(
          id: id.trim(),
          name: name.trim(),
          category: cat,
          isDefault: item['isDefault'] == true,
        ),
      );
    }
    _audioByDevice[incoming.peerDeviceId] = List<AudioOutputDevice>.unmodifiable(
      parsed,
    );
    _emitAudio();
  }

  void _handleIncomingBattery(IncomingPeerEnvelope incoming) {
    final p = incoming.envelope.payload;
    final pct = p['percent'];
    if (pct is! num) return;
    final rawName = p['deviceName'];
    final peerName =
        rawName is String && rawName.trim().isNotEmpty
            ? rawName.trim()
            : (_transport.resolvePeerName(incoming.peerDeviceId) ?? 'Phone');
    _batteriesByDevice[incoming.peerDeviceId] = PeerBatterySnapshot(
      percent: pct.round().clamp(0, 100),
      isCharging: p['isCharging'] == true,
      deviceName: peerName,
    );
    _emitBatteries();
  }

  Future<void> _readAndStoreLocalHostState() async {
    final tel = await _telemetryService.readHostTelemetry();
    if (_disposed) return;
    if (tel != null) {
      final snap = HostTelemetrySnapshot(
        cpuPercent: tel.cpuPercent.clamp(0, 100),
        ramUsedMb: tel.ramUsedMb < 0 ? 0 : tel.ramUsedMb,
        ramTotalMb: tel.ramTotalMb < 0 ? 0 : tel.ramTotalMb,
        diskFreeGb: tel.diskFreeGb < 0 ? 0 : tel.diskFreeGb,
        diskTotalGb: tel.diskTotalGb < 0 ? 0 : tel.diskTotalGb,
        uptimeSec: tel.uptimeSec < 0 ? 0 : tel.uptimeSec,
        hostLabel: tel.hostLabel,
      );
      _setLocalTelemetry(snap);
    }
    await _refreshLocalAudioOutputs();
  }

  Future<List<AudioOutputDevice>> _refreshLocalAudioOutputs() async {
    final outputs = await _audioService.listOutputs();
    if (_disposed) return const [];
    final mapped = outputs
        .take(ProtocolConstants.maxAudioEndpoints)
        .map(
          (e) => AudioOutputDevice(
            id: e.id,
            name: e.name,
            category: e.category,
            isDefault: e.isDefault,
          ),
        )
        .toList(growable: false);
    final immutable = List<AudioOutputDevice>.unmodifiable(mapped);
    _setLocalAudio(immutable);
    return immutable;
  }

  Future<void> _pollLocalHostIfObserved() async {
    if (_disposed || _isPolling || !isServerMode) return;
    _isPolling = true;
    try {
      await _readAndStoreLocalHostState();
      if (_disposed) return;
      if (_transport.onlinePeerIds.isNotEmpty) {
        final tel = _telemetryByDevice[localKey];
        if (tel != null) {
          _transport.broadcastToOnlinePeers(_buildTelemetryEnvelope(tel));
        }
        final audio = _audioByDevice[localKey];
        if (audio != null) {
          _transport.broadcastToOnlinePeers(_buildAudioEnvelope(audio));
        }
      }
    } catch (_) {
      // Ignore transient polling failures.
    } finally {
      _isPolling = false;
    }
  }

  Future<void> _readAndBroadcastLocalBattery() async {
    final battery = await _telemetryService.readBatteryStatus();
    if (_disposed || battery == null) return;
    final snap = PeerBatterySnapshot(
      percent: battery.percent.clamp(0, 100),
      isCharging: battery.isCharging,
      deviceName: _transport.localDeviceName,
    );
    _batteriesByDevice[localKey] = snap;
    _emitBatteries();
    if (_transport.onlinePeerIds.isNotEmpty) {
      _transport.broadcastToOnlinePeers(
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventHudBattery,
          ts: _now().millisecondsSinceEpoch,
          payload: {
            'percent': snap.percent,
            'isCharging': snap.isCharging,
            'deviceName': snap.deviceName,
          },
        ),
      );
    }
  }

  void _setLocalTelemetry(HostTelemetrySnapshot snap) {
    _telemetryByDevice[localKey] = snap;
    final selfId = _transport.localDeviceId;
    if (selfId.isNotEmpty) {
      _telemetryByDevice[selfId] = snap;
    }
    _emitTelemetry();
  }

  void _setLocalAudio(List<AudioOutputDevice> devices) {
    _audioByDevice[localKey] = devices;
    final selfId = _transport.localDeviceId;
    if (selfId.isNotEmpty) {
      _audioByDevice[selfId] = devices;
    }
    _emitAudio();
  }

  WireEnvelope _buildTelemetryEnvelope(HostTelemetrySnapshot snap) =>
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventHudTelemetry,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'cpuPercent': snap.cpuPercent,
          'ramUsedMb': snap.ramUsedMb,
          'ramTotalMb': snap.ramTotalMb,
          'diskFreeGb': snap.diskFreeGb,
          'diskTotalGb': snap.diskTotalGb,
          'uptimeSec': snap.uptimeSec,
          'hostLabel': snap.hostLabel,
        },
      );

  WireEnvelope _buildAudioEnvelope(List<AudioOutputDevice> devices) =>
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventAudioEndpoints,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'endpoints': [
            for (final d in devices)
              {
                'id': d.id,
                'name': d.name,
                'category': d.category.wireValue,
                'isDefault': d.isDefault,
              },
          ],
        },
      );

  void _emitTelemetry() {
    if (!_disposed && !_telemetryController.isClosed) {
      _telemetryController.add(currentTelemetry);
    }
  }

  void _emitAudio() {
    if (!_disposed && !_audioController.isClosed) {
      _audioController.add(currentAudioOutputs);
    }
  }

  void _emitBatteries() {
    if (!_disposed && !_batteryController.isClosed) {
      _batteryController.add(currentPeerBatteries);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    await _incomingSub?.cancel();
    _incomingSub = null;
    _telemetryByDevice.clear();
    _audioByDevice.clear();
    _batteriesByDevice.clear();
    if (!_telemetryController.isClosed) await _telemetryController.close();
    if (!_audioController.isClosed) await _audioController.close();
    if (!_batteryController.isClosed) await _batteryController.close();
  }
}
