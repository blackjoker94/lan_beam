import 'dart:async';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/peer_connection_provider.dart';
import '../../../../core/network/peer_message_transport.dart';
import '../../../../core/network/udp_input_channel.dart';
import '../../../../core/platform/input_control_service.dart';
import '../../../../core/platform/input_hotkey_router.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/protocol/wire_envelope.dart';
import '../../../../core/security/hmac_verifier.dart';
import '../../domain/entity/trackpad_input_models.dart';
import '../../domain/repo/input_repo.dart';

final class _ClientUdpTarget {
  final String host;
  final int port;
  final String sessionId;
  final String authToken;
  final String localDeviceId;
  int seq = 0;

  _ClientUdpTarget({
    required this.host,
    required this.port,
    required this.sessionId,
    required this.authToken,
    required this.localDeviceId,
  });
}

/// Concrete [InputRepo] bridging [PeerMessageTransport],
/// [PeerConnectionProvider], [UdpInputChannel], and [InputControlService].
///
/// Server mode (Windows PC): listens for authenticated HMAC-signed UDP fast-path
/// packets (pointer move & scroll) and reliable WSS events (clicks, text,
/// special keys, movie hotkeys).
/// Client mode (Android): negotiates UDP fast-path per PC with seamless WSS
/// fallback when UDP is unavailable or blocked by a router.
final class InputRepoImpl implements InputRepo {
  static const String localKey = 'local';

  final PeerMessageTransport _transport;
  final PeerConnectionProvider _connectionProvider;
  final UdpInputChannel _udpChannel;
  final InputControlService _inputService;
  final bool isServerMode;
  final InternetAddress? udpBindAddress;
  final int udpListenPort;
  final DateTime Function() _now;
  final Uuid _uuid;

  final Map<String, InputChannelStatus> _statuses = {};
  final Map<String, List<CustomMacroTile>> _macrosByPeer = {};
  final Map<String, Completer<ApiResult<String>>> _pendingMacroAcks = {};
  final Map<String, _ClientUdpTarget> _clientTargets = {};
  final StreamController<Map<String, InputChannelStatus>> _statusController =
      StreamController<Map<String, InputChannelStatus>>.broadcast();
  final StreamController<Map<String, List<CustomMacroTile>>> _macrosController =
      StreamController<Map<String, List<CustomMacroTile>>>.broadcast();

  StreamSubscription<IncomingPeerEnvelope>? _incomingSub;
  StreamSubscription<IncomingUdpInputEvent>? _udpSub;
  bool _initialized = false;
  bool _disposed = false;

  InputRepoImpl({
    required this._transport,
    required this._connectionProvider,
    required this._udpChannel,
    required this._inputService,
    required this.isServerMode,
    this.udpBindAddress,
    this.udpListenPort = ProtocolConstants.inputUdpPort,
    this._now = DateTime.now,
    this._uuid = const Uuid(),
  });

  @override
  Stream<Map<String, InputChannelStatus>> get statusesStream =>
      _statusController.stream;

  @override
  Map<String, InputChannelStatus> get currentStatuses =>
      Map<String, InputChannelStatus>.unmodifiable(_statuses);

  @override
  Stream<Map<String, List<CustomMacroTile>>> get macrosStream =>
      _macrosController.stream;

  @override
  Map<String, List<CustomMacroTile>> get currentMacros =>
      Map<String, List<CustomMacroTile>>.unmodifiable(_macrosByPeer);

  @override
  Future<ApiResult<void>> initialize() async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Input service disposed.'));
    }
    if (_initialized) return const ApiSuccess(null);

    try {
      await _incomingSub?.cancel();
      _incomingSub = _transport.incomingEnvelopes.listen(_handleIncomingWss);

      if (isServerMode) {
        final boundPort = await _udpChannel.startListening(
          bindAddress: udpBindAddress,
          port: udpListenPort,
          isPeerOnline: (peerId) => _transport.onlinePeerIds.contains(peerId),
        );
        if (_disposed) {
          return const ApiFailure(PlatformFailure('Input service disposed.'));
        }
        await _udpSub?.cancel();
        _udpSub = _udpChannel.incomingEvents.listen(_handleIncomingUdp);
        _setLocalStatus(
          InputChannelStatus(
            transportMode: boundPort != null
                ? InputTransportMode.udpFastPath
                : InputTransportMode.wssFallback,
            udpPort: boundPort,
            eventsHandledCount: 0,
            lastEventSummary: boundPort != null
                ? 'Listening on UDP :$boundPort'
                : 'Using TLS WSS fallback',
          ),
        );
      }

      _initialized = true;
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Failed to initialize remote input: $e'),
      );
    }
  }

  @override
  Future<ApiResult<void>> prepareFastPath(String targetDeviceId) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC to control.'));
    }
    if (_isLocalTarget(trimmed)) {
      return const ApiSuccess(null);
    }

    // Evict any stale UDP session before negotiating a new one so movements
    // during handshake fall back to WSS rather than using a dead sessionId.
    _clientTargets.remove(trimmed);
    _statuses[trimmed] = const InputChannelStatus(
      transportMode: InputTransportMode.wssFallback,
      lastEventSummary: 'Negotiating UDP fast-path…',
    );
    _emitStatuses();

    final endpoint = await _connectionProvider.resolveEndpoint(trimmed);
    if (_disposed) return const ApiSuccess(null);
    if (endpoint == null) {
      return const ApiFailure(
        NetworkFailure('Selected PC credentials not found.'),
      );
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputUdpReq,
        ts: _now().millisecondsSinceEpoch,
      ),
    );
    if (!sent) {
      _statuses[trimmed] = const InputChannelStatus(
        transportMode: InputTransportMode.wssFallback,
        lastEventSummary: 'Peer offline',
      );
      _emitStatuses();
      return const ApiFailure(
        NetworkFailure('Selected PC is not currently connected.'),
      );
    }
    unawaited(requestMacros(trimmed));
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> requestMacros(String targetDeviceId) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC first.'));
    }
    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputMacrosReq,
        ts: _now().millisecondsSinceEpoch,
      ),
    );
    if (!sent) {
      return const ApiFailure(NetworkFailure('Selected PC is offline.'));
    }
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<String>> triggerMacro({
    required String targetDeviceId,
    required String macroId,
  }) async {
    final trimmed = targetDeviceId.trim();
    final mid = macroId.trim();
    if (trimmed.isEmpty || mid.isEmpty) {
      return const ApiFailure(ValidationFailure('Invalid macro selection.'));
    }
    final key = '$trimmed:$mid';
    final completer = Completer<ApiResult<String>>();
    _pendingMacroAcks[key] = completer;

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputMacroTrigger,
        ts: _now().millisecondsSinceEpoch,
        payload: {'macroId': mid},
      ),
    );
    if (!sent) {
      _pendingMacroAcks.remove(key);
      return const ApiFailure(NetworkFailure('Selected PC is offline.'));
    }
    try {
      return await completer.future.timeout(const Duration(seconds: 6));
    } on TimeoutException {
      _pendingMacroAcks.remove(key);
      return const ApiFailure(NetworkFailure('Timed out triggering macro.'));
    }
  }

  @override
  Future<ApiResult<void>> sendPointerMove({
    required String targetDeviceId,
    required int dx,
    required int dy,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC to control.'));
    }
    final clampedX = InputHotkeyRouter.clampDelta(dx);
    final clampedY = InputHotkeyRouter.clampDelta(dy);
    if (clampedX == 0 && clampedY == 0) return const ApiSuccess(null);

    if (_isLocalTarget(trimmed)) {
      await _inputService.movePointerRelative(dx: clampedX, dy: clampedY);
      _recordLocalEvent('Move ($clampedX, $clampedY)');
      return const ApiSuccess(null);
    }

    final target = _clientTargets[trimmed];
    if (target != null && _transport.onlinePeerIds.contains(trimmed)) {
      final seq = ++target.seq;
      final sentUdp = await _udpChannel.sendSignedPacket(
        host: target.host,
        port: target.port,
        senderDeviceId: target.localDeviceId,
        sessionId: target.sessionId,
        authToken: target.authToken,
        seq: seq,
        kind: UdpInputKind.move,
        dx: clampedX,
        dy: clampedY,
      );
      if (sentUdp) return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputPointerMove,
        ts: _now().millisecondsSinceEpoch,
        payload: {'dx': clampedX, 'dy': clampedY},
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
  Future<ApiResult<void>> sendPointerClick({
    required String targetDeviceId,
    required InputButton button,
    InputClickKind kind = InputClickKind.click,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC to control.'));
    }

    if (_isLocalTarget(trimmed)) {
      final coreButton = PointerButton.tryParse(button.wireValue);
      final coreKind = PointerClickAction.tryParse(kind.wireValue);
      if (coreButton != null && coreKind != null) {
        await _inputService.pointerClick(button: coreButton, action: coreKind);
        _recordLocalEvent('Click ${button.wireValue} (${kind.wireValue})');
      }
      return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputPointerClick,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'button': button.wireValue,
          'action': kind.wireValue,
        },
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
  Future<ApiResult<void>> sendScroll({
    required String targetDeviceId,
    required int dx,
    required int dy,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC to control.'));
    }
    final clampedX = InputHotkeyRouter.clampDelta(dx);
    final clampedY = InputHotkeyRouter.clampDelta(dy);
    if (clampedX == 0 && clampedY == 0) return const ApiSuccess(null);

    if (_isLocalTarget(trimmed)) {
      await _inputService.scroll(dx: clampedX, dy: clampedY);
      _recordLocalEvent('Scroll ($clampedX, $clampedY)');
      return const ApiSuccess(null);
    }

    final target = _clientTargets[trimmed];
    if (target != null && _transport.onlinePeerIds.contains(trimmed)) {
      final seq = ++target.seq;
      final sentUdp = await _udpChannel.sendSignedPacket(
        host: target.host,
        port: target.port,
        senderDeviceId: target.localDeviceId,
        sessionId: target.sessionId,
        authToken: target.authToken,
        seq: seq,
        kind: UdpInputKind.scroll,
        dx: clampedX,
        dy: clampedY,
      );
      if (sentUdp) return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputScroll,
        ts: _now().millisecondsSinceEpoch,
        payload: {'dx': clampedX, 'dy': clampedY},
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
  Future<ApiResult<void>> sendText({
    required String targetDeviceId,
    required String text,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC to control.'));
    }
    if (text.isEmpty) {
      return const ApiFailure(ValidationFailure('Enter text to send.'));
    }
    if (text.length > ProtocolConstants.maxInputTextLength) {
      return const ApiFailure(
        ValidationFailure(
          'Text exceeds ${ProtocolConstants.maxInputTextLength} characters.',
        ),
      );
    }

    if (_isLocalTarget(trimmed)) {
      await _inputService.typeText(text);
      _recordLocalEvent('Typed ${text.length} chars');
      return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputKeyText,
        ts: _now().millisecondsSinceEpoch,
        payload: {'text': text},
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
  Future<ApiResult<void>> sendSpecialKey({
    required String targetDeviceId,
    required InputSpecialKey key,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC to control.'));
    }

    if (_isLocalTarget(trimmed)) {
      final coreKey = SpecialKey.tryParse(key.wireValue);
      if (coreKey != null) {
        await _inputService.pressSpecialKey(coreKey);
        _recordLocalEvent('Key ${key.wireValue}');
      }
      return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputKeySpecial,
        ts: _now().millisecondsSinceEpoch,
        payload: {'key': key.wireValue},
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
  Future<ApiResult<void>> sendMovieHotkey({
    required String targetDeviceId,
    required InputMovieHotkey hotkey,
  }) async {
    final trimmed = targetDeviceId.trim();
    if (trimmed.isEmpty) {
      return const ApiFailure(ValidationFailure('Select a PC to control.'));
    }

    if (_isLocalTarget(trimmed)) {
      final coreHotkey = MovieHotkey.tryParse(hotkey.wireValue);
      if (coreHotkey != null) {
        await _inputService.triggerMovieHotkey(coreHotkey);
        _recordLocalEvent('Hotkey: ${hotkey.label}');
      }
      return const ApiSuccess(null);
    }

    final sent = _transport.sendToPeer(
      trimmed,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputHotkey,
        ts: _now().millisecondsSinceEpoch,
        payload: {'hotkey': hotkey.wireValue},
      ),
    );
    if (!sent) {
      return const ApiFailure(
        NetworkFailure('Selected PC is not currently connected.'),
      );
    }
    return const ApiSuccess(null);
  }

  bool _isLocalTarget(String targetDeviceId) =>
      isServerMode &&
      (targetDeviceId == localKey ||
          targetDeviceId == _transport.localDeviceId);

  void _handleIncomingUdp(IncomingUdpInputEvent event) {
    if (_disposed || !isServerMode) return;
    switch (event.kind) {
      case UdpInputKind.move:
        unawaited(_inputService.movePointerRelative(dx: event.dx, dy: event.dy));
        _recordLocalEvent('UDP move (${event.dx}, ${event.dy})');
      case UdpInputKind.scroll:
        unawaited(_inputService.scroll(dx: event.dx, dy: event.dy));
        _recordLocalEvent('UDP scroll (${event.dx}, ${event.dy})');
    }
  }

  void _handleIncomingWss(IncomingPeerEnvelope incoming) {
    if (_disposed) return;
    final type = incoming.envelope.type;
    final payload = incoming.envelope.payload;

    switch (type) {
      case ProtocolConstants.eventInputUdpReq:
        if (isServerMode) {
          unawaited(_handleUdpReq(incoming.peerDeviceId));
        }
      case ProtocolConstants.eventInputUdpReady:
        unawaited(_handleUdpReady(incoming.peerDeviceId, payload));
      case ProtocolConstants.eventInputPointerMove:
        if (isServerMode) {
          final dx = payload['dx'];
          final dy = payload['dy'];
          if (dx is int && dy is int) {
            final cx = InputHotkeyRouter.clampDelta(dx);
            final cy = InputHotkeyRouter.clampDelta(dy);
            unawaited(_inputService.movePointerRelative(dx: cx, dy: cy));
            _recordLocalEvent('WSS move ($cx, $cy)');
          }
        }
      case ProtocolConstants.eventInputPointerClick:
        if (isServerMode) {
          final btn = PointerButton.tryParse(payload['button'] as String?);
          final act = PointerClickAction.tryParse(payload['action'] as String?);
          if (btn != null && act != null) {
            unawaited(_inputService.pointerClick(button: btn, action: act));
            _recordLocalEvent('Click ${btn.wireValue} (${act.wireValue})');
          }
        }
      case ProtocolConstants.eventInputScroll:
        if (isServerMode) {
          final dx = payload['dx'];
          final dy = payload['dy'];
          if (dx is int && dy is int) {
            final cx = InputHotkeyRouter.clampDelta(dx);
            final cy = InputHotkeyRouter.clampDelta(dy);
            unawaited(_inputService.scroll(dx: cx, dy: cy));
            _recordLocalEvent('WSS scroll ($cx, $cy)');
          }
        }
      case ProtocolConstants.eventInputKeyText:
        if (isServerMode) {
          final text = payload['text'];
          if (text is String &&
              text.isNotEmpty &&
              text.length <= ProtocolConstants.maxInputTextLength) {
            unawaited(_inputService.typeText(text));
            _recordLocalEvent('Typed ${text.length} chars');
          }
        }
      case ProtocolConstants.eventInputKeySpecial:
        if (isServerMode) {
          final key = SpecialKey.tryParse(payload['key'] as String?);
          if (key != null) {
            unawaited(_inputService.pressSpecialKey(key));
            _recordLocalEvent('Key ${key.wireValue}');
          }
        }
      case ProtocolConstants.eventInputHotkey:
        if (isServerMode) {
          final hotkey = MovieHotkey.tryParse(payload['hotkey'] as String?);
          if (hotkey != null) {
            unawaited(_inputService.triggerMovieHotkey(hotkey));
            _recordLocalEvent('Hotkey: ${hotkey.wireValue}');
          }
        }
      case ProtocolConstants.eventInputMacros:
        final rawList = payload['macros'];
        if (rawList is List) {
          final tiles = rawList
              .whereType<Map<Object?, Object?>>()
              .map(
                (e) => CustomMacroTile.fromJson(Map<String, Object?>.from(e)),
              )
              .where((t) => t.id.isNotEmpty)
              .toList(growable: false);
          _macrosByPeer[incoming.peerDeviceId] = List<CustomMacroTile>.unmodifiable(tiles);
          if (!_disposed && !_macrosController.isClosed) {
            _macrosController.add(currentMacros);
          }
        }
      case ProtocolConstants.eventInputMacroAck:
        final mid = payload['macroId'];
        if (mid is String && mid.isNotEmpty) {
          final key = '${incoming.peerDeviceId}:$mid';
          final completer = _pendingMacroAcks.remove(key);
          if (completer != null && !completer.isCompleted) {
            final ok = payload['ok'] == true;
            final msg = payload['message'] as String?;
            if (ok) {
              completer.complete(ApiSuccess(msg ?? 'Macro executed.'));
            } else {
              completer.complete(
                ApiFailure(ValidationFailure(msg ?? 'Macro failed on PC.')),
              );
            }
          }
        }
      case ProtocolConstants.eventSessionAck:
        final hadTarget = _clientTargets.remove(incoming.peerDeviceId) != null;
        if (isServerMode) {
          _udpChannel.revokePeerSession(incoming.peerDeviceId);
        } else {
          _statuses[incoming.peerDeviceId] = const InputChannelStatus(
            transportMode: InputTransportMode.wssFallback,
            lastEventSummary: 'TLS WSS connected',
          );
          _emitStatuses();
          if (hadTarget) {
            unawaited(prepareFastPath(incoming.peerDeviceId));
          }
        }
      case ProtocolConstants.eventSessionUnpair:
        _udpChannel.revokePeerSession(incoming.peerDeviceId);
        _clientTargets.remove(incoming.peerDeviceId);
        _statuses.remove(incoming.peerDeviceId);
        if (_macrosByPeer.remove(incoming.peerDeviceId) != null &&
            !_disposed &&
            !_macrosController.isClosed) {
          _macrosController.add(currentMacros);
        }
        _emitStatuses();
      default:
        break;
    }
  }

  Future<void> _handleUdpReq(String peerDeviceId) async {
    final port = _udpChannel.boundPort;
    if (port == null) {
      _transport.sendToPeer(
        peerDeviceId,
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventInputUdpReady,
          ts: _now().millisecondsSinceEpoch,
          payload: const {'enabled': false},
        ),
      );
      return;
    }

    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (_disposed || endpoint == null) return;

    final sessionId = HmacVerifier.generateNonce(byteLength: 16);
    _udpChannel.registerPeerSession(
      peerDeviceId: peerDeviceId,
      sessionId: sessionId,
      authToken: endpoint.authToken,
    );

    _transport.sendToPeer(
      peerDeviceId,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventInputUdpReady,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'enabled': true,
          'udpPort': port,
          'sessionId': sessionId,
        },
      ),
    );
  }

  Future<void> _handleUdpReady(
    String peerDeviceId,
    Map<String, dynamic> payload,
  ) async {
    final enabled = payload['enabled'] == true;
    final port = payload['udpPort'];
    final sessionId = payload['sessionId'];
    if (!enabled ||
        port is! int ||
        !ProtocolConstants.isValidPort(port) ||
        sessionId is! String ||
        sessionId.trim().isEmpty) {
      _clientTargets.remove(peerDeviceId);
      _statuses[peerDeviceId] = const InputChannelStatus(
        transportMode: InputTransportMode.wssFallback,
        lastEventSummary: 'TLS WSS fallback active',
      );
      _emitStatuses();
      return;
    }

    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    final localId = await _connectionProvider.getLocalDeviceId();
    if (_disposed || endpoint == null) return;

    _clientTargets[peerDeviceId] = _ClientUdpTarget(
      host: endpoint.host,
      port: port,
      sessionId: sessionId.trim(),
      authToken: endpoint.authToken,
      localDeviceId: localId,
    );
    _statuses[peerDeviceId] = InputChannelStatus(
      transportMode: InputTransportMode.udpFastPath,
      udpPort: port,
      lastEventSummary: 'UDP fast-path ready (:$port)',
    );
    _emitStatuses();
  }

  void _recordLocalEvent(String summary) {
    final prev = _statuses[localKey] ?? const InputChannelStatus();
    _setLocalStatus(
      prev.copyWith(
        eventsHandledCount: prev.eventsHandledCount + 1,
        lastEventSummary: summary,
      ),
    );
  }

  void _setLocalStatus(InputChannelStatus status) {
    _statuses[localKey] = status;
    final selfId = _transport.localDeviceId;
    if (selfId.isNotEmpty) {
      _statuses[selfId] = status;
    }
    _emitStatuses();
  }

  void _emitStatuses() {
    if (!_disposed && !_statusController.isClosed) {
      _statusController.add(currentStatuses);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _incomingSub?.cancel();
    await _udpSub?.cancel();
    _incomingSub = null;
    _udpSub = null;
    _clientTargets.clear();
    _statuses.clear();
    _macrosByPeer.clear();
    for (final c in _pendingMacroAcks.values) {
      if (!c.isCompleted) {
        c.complete(const ApiFailure(NetworkFailure('Input service stopped.')));
      }
    }
    _pendingMacroAcks.clear();
    await _udpChannel.dispose();
    if (!_statusController.isClosed) {
      await _statusController.close();
    }
    if (!_macrosController.isClosed) {
      await _macrosController.close();
    }
  }
}
