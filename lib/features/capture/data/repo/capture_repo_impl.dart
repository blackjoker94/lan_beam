import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/peer_connection_provider.dart';
import '../../../../core/network/peer_message_transport.dart';
import '../../../../core/platform/android_capture_service.dart';
import '../../../../core/platform/file_transfer_platform_service.dart';
import '../../../../core/protocol/lan_audio_frame.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/protocol/udp_mic_packet.dart';
import '../../../../core/protocol/wire_envelope.dart';
import '../../../../core/security/certificate_service.dart';
import '../../domain/entity/capture_models.dart';
import '../../domain/repo/capture_repo.dart';
import '../datasource/multipart_frame_parser.dart';

/// Concrete [CaptureRepo] implementing pinned TLS 1.3 Screen Peek/Grab,
/// authenticated UDP/HTTPS LAN Mic, and JPEG LAN Cam streaming.
final class CaptureRepoImpl implements CaptureRepo {
  final PeerConnectionProvider _connectionProvider;
  final CertificateService _certificateService;
  final PeerMessageTransport _transport;
  final AndroidCaptureService _captureService;
  final FileTransferPlatformService _filePlatform;

  final StreamController<Uint8List> _peekFrameCtrl =
      StreamController<Uint8List>.broadcast();
  final StreamController<double> _micVuCtrl =
      StreamController<double>.broadcast();
  final StreamController<double> _pcAudioVuCtrl =
      StreamController<double>.broadcast();
  final StreamController<bool> _pcAudioActiveCtrl =
      StreamController<bool>.broadcast();
  bool _pcAudioActive = false;
  final StreamController<int> _camFramesCtrl =
      StreamController<int>.broadcast();
  final StreamController<CaptureStreamStoppedEvent> _streamStoppedCtrl =
      StreamController<CaptureStreamStoppedEvent>.broadcast();

  StreamSubscription<IncomingPeerEnvelope>? _wssSub;
  StreamSubscription<NativeCaptureEvent>? _nativeSub;
  HttpClient? _peekClient;
  String? _peekPeerId;
  HttpClient? _pcAudioClient;
  String? _pcAudioPeerId;
  DateTime _lastPcAudioVuEmitAt = DateTime.fromMillisecondsSinceEpoch(0);
  double _pcAudioGain = 1.0;
  Completer<Map<String, Object?>>? _micReadyCompleter;

  String? _micPeerId;
  PeerHttpsEndpoint? _micEndpoint;
  String? _micLocalDeviceId;
  String? _micSessionId;
  int? _micUdpPort;
  int _micSeq = 0;
  RawDatagramSocket? _micSocket;
  bool _micHttpInFlight = false;

  String? _camPeerId;
  PeerHttpsEndpoint? _camEndpoint;
  String? _camLocalDeviceId;
  bool _camUploadInFlight = false;
  int _camFramesSent = 0;

  CaptureRepoImpl({
    required this._connectionProvider,
    required this._certificateService,
    required this._transport,
    required this._captureService,
    required this._filePlatform,
  }) {
    _wssSub = _transport.incomingEnvelopes.listen(_onIncomingWssMessage);
  }

  @override
  Stream<Uint8List> get peekFrameStream => _peekFrameCtrl.stream;

  @override
  Stream<double> get micVuLevelStream => _micVuCtrl.stream;

  @override
  Stream<double> get pcAudioVuLevelStream => _pcAudioVuCtrl.stream;

  @override
  Stream<bool> get pcAudioActiveStream => _pcAudioActiveCtrl.stream;

  @override
  bool get isPcAudioActive => _pcAudioActive;

  @override
  String? get activePcAudioPeerId => _pcAudioPeerId;

  @override
  Stream<int> get camFramesSentStream => _camFramesCtrl.stream;

  @override
  Stream<CaptureStreamStoppedEvent> get streamStoppedStream =>
      _streamStoppedCtrl.stream;

  void _onIncomingWssMessage(IncomingPeerEnvelope msg) {
    switch (msg.envelope.type) {
      case ProtocolConstants.eventCaptureMicReady:
        if (_micPeerId == msg.peerDeviceId) {
          final completer = _micReadyCompleter;
          if (completer != null && !completer.isCompleted) {
            completer.complete(msg.envelope.payload);
          }
        }
      case ProtocolConstants.eventCaptureMicStop:
        if (_micPeerId == msg.peerDeviceId) {
          unawaited(
            _stopLanMicInternal(
              notifyPeer: false,
              emitStoppedEvent: true,
              reason: 'LAN Mic stopped by PC',
            ),
          );
        }
      case ProtocolConstants.eventCaptureCamStop:
        if (_camPeerId == msg.peerDeviceId) {
          unawaited(
            _stopLanCamInternal(
              notifyPeer: false,
              emitStoppedEvent: true,
              reason: 'LAN Cam stopped by PC',
            ),
          );
        }
      case ProtocolConstants.eventCaptureAudioStop:
        if (_pcAudioPeerId == msg.peerDeviceId) {
          unawaited(
            _stopPcAudioInternal(
              emitStoppedEvent: true,
              reason: 'Private Listening stopped by PC',
            ),
          );
        }
      case ProtocolConstants.eventSessionUnpair:
        if (_peekPeerId == msg.peerDeviceId) {
          unawaited(
            _stopScreenPeekInternal(
              emitStoppedEvent: true,
              reason: 'Screen Peek stopped (PC unpaired)',
            ),
          );
        }
        if (_pcAudioPeerId == msg.peerDeviceId) {
          unawaited(
            _stopPcAudioInternal(
              emitStoppedEvent: true,
              reason: 'Private Listening stopped (PC unpaired)',
            ),
          );
        }
        if (_micPeerId == msg.peerDeviceId) {
          unawaited(
            _stopLanMicInternal(
              notifyPeer: false,
              emitStoppedEvent: true,
              reason: 'LAN Mic stopped (PC unpaired)',
            ),
          );
        }
        if (_camPeerId == msg.peerDeviceId) {
          unawaited(
            _stopLanCamInternal(
              notifyPeer: false,
              emitStoppedEvent: true,
              reason: 'LAN Cam stopped (PC unpaired)',
            ),
          );
        }
    }
  }

  @override
  Future<ApiResult<List<RemoteDisplayInfo>>> listDisplays(
    String peerDeviceId,
  ) async {
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }
    HttpClient? client;
    try {
      client = _certificateService.createPinnedHttpClient(
        endpoint.certFingerprint,
      );
      final localId = await _connectionProvider.getLocalDeviceId();
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeCaptureDisplays,
      );
      final req = await client.getUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      final res = await req.close();
      final body = await utf8.decodeStream(res);
      if (res.statusCode != HttpStatus.ok) {
        return ApiFailure(
          NetworkFailure('Failed listing displays (${res.statusCode}).'),
        );
      }
      final map = jsonDecode(body) as Map<String, Object?>;
      final rawList = map['displays'];
      final displays = rawList is List
          ? rawList
                .whereType<Map<Object?, Object?>>()
                .map(
                  (e) =>
                      RemoteDisplayInfo.fromJson(Map<String, Object?>.from(e)),
                )
                .toList(growable: false)
          : const <RemoteDisplayInfo>[];
      return ApiSuccess(displays);
    } catch (e) {
      return ApiFailure(NetworkFailure('Failed reaching PC displays: $e'));
    } finally {
      client?.close(force: false);
    }
  }

  @override
  Future<ApiResult<CapturedScreenshotResult>> grabScreenshot({
    required String peerDeviceId,
    String? displayId,
    int maxWidth = ProtocolConstants.defaultScreenshotMaxWidth,
  }) async {
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }
    HttpClient? client;
    try {
      client = _certificateService.createPinnedHttpClient(
        endpoint.certFingerprint,
      );
      final localId = await _connectionProvider.getLocalDeviceId();
      final query = <String, String>{'maxWidth': maxWidth.toString()};
      if (displayId != null && displayId.isNotEmpty) {
        query['displayId'] = displayId;
      }
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeCaptureScreenshot,
        queryParameters: query,
      );
      final req = await client.getUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      final res = await req.close();
      if (res.statusCode == HttpStatus.forbidden) {
        return const ApiFailure(
          AuthFailure('Screen Peek is disabled on the PC.'),
        );
      }
      if (res.statusCode != HttpStatus.ok) {
        return ApiFailure(
          NetworkFailure('Screenshot failed (${res.statusCode}).'),
        );
      }
      const maxScreenshotBytes = 25 * 1024 * 1024;
      final builder = BytesBuilder(copy: false);
      var totalBytes = 0;
      await for (final chunk in res) {
        totalBytes += chunk.length;
        if (totalBytes > maxScreenshotBytes) {
          return const ApiFailure(
            NetworkFailure('Screenshot exceeds 25 MB safety limit.'),
          );
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      final width =
          int.tryParse(res.headers.value('x-lanbeam-width') ?? '') ?? 0;
      final height =
          int.tryParse(res.headers.value('x-lanbeam-height') ?? '') ?? 0;

      final baseDir = await _filePlatform.getDefaultDownloadDirectory();
      final shotsDir = Directory(p.join(baseDir, 'Screenshots'));
      await shotsDir.create(recursive: true);
      final now = DateTime.now();
      final filePath = p.join(
        shotsDir.path,
        'LanBeam_${now.millisecondsSinceEpoch}.png',
      );
      final tmpFile = File('$filePath.part');
      await tmpFile.writeAsBytes(bytes, flush: true);
      await tmpFile.rename(filePath);

      return ApiSuccess(
        CapturedScreenshotResult(
          bytes: bytes,
          width: width,
          height: height,
          savedPath: filePath,
          capturedAt: now,
        ),
      );
    } catch (e) {
      return ApiFailure(NetworkFailure('Failed grabbing screenshot: $e'));
    } finally {
      client?.close(force: false);
    }
  }

  @override
  Future<ApiResult<void>> startScreenPeek({
    required String peerDeviceId,
    String? displayId,
    int fps = ProtocolConstants.defaultScreenPeekFps,
    int maxWidth = ProtocolConstants.defaultPeekMaxWidth,
  }) async {
    await stopScreenPeek();
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }
    try {
      final client = _certificateService.createPinnedHttpClient(
        endpoint.certFingerprint,
      );
      _peekClient = client;
      _peekPeerId = peerDeviceId;
      final localId = await _connectionProvider.getLocalDeviceId();
      final query = <String, String>{
        'fps': fps.clamp(1, ProtocolConstants.maxScreenPeekFps).toString(),
        'maxWidth': maxWidth
            .clamp(ProtocolConstants.minCaptureMaxWidth, 1280)
            .toString(),
      };
      if (displayId != null && displayId.isNotEmpty) {
        query['displayId'] = displayId;
      }
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeCapturePeek,
        queryParameters: query,
      );
      final req = await client.getUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      final res = await req.close();
      if (res.statusCode == HttpStatus.forbidden) {
        await stopScreenPeek();
        return const ApiFailure(
          AuthFailure('Screen Peek is disabled on the PC.'),
        );
      }
      if (res.statusCode != HttpStatus.ok) {
        await stopScreenPeek();
        return ApiFailure(
          NetworkFailure('Screen Peek failed (${res.statusCode}).'),
        );
      }

      final parser = MultipartFrameParser();
      unawaited(
        res
            .listen(
              (chunk) {
                for (final frame in parser.addChunk(chunk)) {
                  if (!_peekFrameCtrl.isClosed) {
                    _peekFrameCtrl.add(frame);
                  }
                }
              },
              onError: (_) {
                if (_peekClient == client) {
                  _peekClient?.close(force: true);
                  _peekClient = null;
                  _peekPeerId = null;
                  if (!_streamStoppedCtrl.isClosed) {
                    _streamStoppedCtrl.add(
                      const CaptureStreamStoppedEvent(
                        kind: CaptureStreamKind.peek,
                        reason: 'Screen Peek disconnected',
                      ),
                    );
                  }
                }
              },
              onDone: () {
                if (_peekClient == client) {
                  _peekClient?.close(force: true);
                  _peekClient = null;
                  _peekPeerId = null;
                  if (!_streamStoppedCtrl.isClosed) {
                    _streamStoppedCtrl.add(
                      const CaptureStreamStoppedEvent(
                        kind: CaptureStreamKind.peek,
                        reason: 'Screen Peek ended',
                      ),
                    );
                  }
                }
              },
            )
            .asFuture<void>(),
      );
      return const ApiSuccess(null);
    } catch (e) {
      await stopScreenPeek();
      return ApiFailure(NetworkFailure('Failed starting Screen Peek: $e'));
    }
  }

  @override
  Future<void> stopScreenPeek() =>
      _stopScreenPeekInternal(emitStoppedEvent: false);

  Future<void> _stopScreenPeekInternal({
    required bool emitStoppedEvent,
    String? reason,
  }) async {
    final client = _peekClient;
    _peekClient = null;
    _peekPeerId = null;
    client?.close(force: true);
    if (emitStoppedEvent && !_streamStoppedCtrl.isClosed) {
      _streamStoppedCtrl.add(
        CaptureStreamStoppedEvent(
          kind: CaptureStreamKind.peek,
          reason: reason,
        ),
      );
    }
  }

  @override
  Future<ApiResult<String>> startLanMic(String peerDeviceId) async {
    await stopLanMic();
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }

    var perms = await _captureService.getPermissions();
    if (!perms.micGranted) {
      final granted = await _captureService.requestMicPermission();
      if (!granted) {
        return const ApiFailure(
          AuthFailure('Microphone permission is required for LAN Mic.'),
        );
      }
    }

    final localId = await _connectionProvider.getLocalDeviceId();
    _micPeerId = peerDeviceId;
    _micEndpoint = endpoint;
    _micLocalDeviceId = localId;
    _micSeq = 0;

    // Attempt UDP fast-path negotiation via WSS.
    String transportLabel = 'HTTPS';
    try {
      final completer = Completer<Map<String, Object?>>();
      _micReadyCompleter = completer;
      _transport.sendToPeer(
        peerDeviceId,
        WireEnvelope(
          id: const Uuid().v4(),
          type: ProtocolConstants.eventCaptureMicReq,
          ts: DateTime.now().millisecondsSinceEpoch,
          payload: const {
            'sampleRate': ProtocolConstants.micSampleRateHz,
            'channels': ProtocolConstants.micChannels,
          },
        ),
      );
      final ready = await completer.future.timeout(const Duration(seconds: 2));
      if (ready['enabled'] == false) {
        await stopLanMic();
        return const ApiFailure(AuthFailure('LAN Mic is disabled on the PC.'));
      }
      if (ready['enabled'] == true &&
          ready['udpPort'] is num &&
          ready['sessionId'] is String) {
        _micUdpPort = (ready['udpPort'] as num).toInt();
        _micSessionId = ready['sessionId'] as String;
        _micSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        transportLabel = 'UDP :$_micUdpPort';
      }
    } catch (_) {
      _micUdpPort = null;
      _micSessionId = null;
    } finally {
      _micReadyCompleter = null;
    }

    _ensureNativeListener();
    final started = await _captureService.startMicCapture();
    if (!started) {
      await stopLanMic();
      return const ApiFailure(
        PlatformFailure('Unable to start Android microphone capture.'),
      );
    }
    return ApiSuccess(transportLabel);
  }

  @override
  Future<void> stopLanMic() =>
      _stopLanMicInternal(notifyPeer: true, emitStoppedEvent: false);

  Future<void> _stopLanMicInternal({
    required bool notifyPeer,
    required bool emitStoppedEvent,
    String? reason,
  }) async {
    final peerId = _micPeerId;
    _micPeerId = null;
    _micEndpoint = null;
    _micSessionId = null;
    _micUdpPort = null;
    _micSocket?.close();
    _micSocket = null;
    await _captureService.stopMicCapture();
    if (!_micVuCtrl.isClosed) _micVuCtrl.add(0.0);
    if (notifyPeer && peerId != null) {
      try {
        _transport.sendToPeer(
          peerId,
          WireEnvelope(
            id: const Uuid().v4(),
            type: ProtocolConstants.eventCaptureMicStop,
            ts: DateTime.now().millisecondsSinceEpoch,
            payload: const {},
          ),
        );
      } catch (_) {}
    }
    if (emitStoppedEvent && !_streamStoppedCtrl.isClosed) {
      _streamStoppedCtrl.add(
        CaptureStreamStoppedEvent(
          kind: CaptureStreamKind.mic,
          reason: reason,
        ),
      );
    }
    _maybeCancelNativeListener();
  }

  @override
  Future<ApiResult<void>> startLanCam({
    required String peerDeviceId,
    bool useFrontCamera = false,
  }) async {
    await stopLanCam();
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }

    var perms = await _captureService.getPermissions();
    if (!perms.cameraGranted) {
      final granted = await _captureService.requestCameraPermission();
      if (!granted) {
        return const ApiFailure(
          AuthFailure('Camera permission is required for LAN Cam.'),
        );
      }
    }

    _camPeerId = peerDeviceId;
    _camEndpoint = endpoint;
    _camLocalDeviceId = await _connectionProvider.getLocalDeviceId();
    _camFramesSent = 0;

    _ensureNativeListener();
    final started = await _captureService.startCamCapture(
      useFrontCamera: useFrontCamera,
    );
    if (!started) {
      await stopLanCam();
      return const ApiFailure(
        PlatformFailure('Unable to start Android camera capture.'),
      );
    }
    return const ApiSuccess(null);
  }

  @override
  Future<void> stopLanCam() =>
      _stopLanCamInternal(notifyPeer: true, emitStoppedEvent: false);

  Future<void> _stopLanCamInternal({
    required bool notifyPeer,
    required bool emitStoppedEvent,
    String? reason,
  }) async {
    final peerId = _camPeerId;
    _camPeerId = null;
    _camEndpoint = null;
    await _captureService.stopCamCapture();
    if (notifyPeer && peerId != null) {
      try {
        _transport.sendToPeer(
          peerId,
          WireEnvelope(
            id: const Uuid().v4(),
            type: ProtocolConstants.eventCaptureCamStop,
            ts: DateTime.now().millisecondsSinceEpoch,
            payload: const {},
          ),
        );
      } catch (_) {}
    }
    if (emitStoppedEvent && !_streamStoppedCtrl.isClosed) {
      _streamStoppedCtrl.add(
        CaptureStreamStoppedEvent(
          kind: CaptureStreamKind.cam,
          reason: reason,
        ),
      );
    }
    _maybeCancelNativeListener();
  }

  @override
  Future<ApiResult<void>> openSavedScreenshot(String path) async {
    final ok = await _filePlatform.openFile(path);
    return ok
        ? const ApiSuccess(null)
        : const ApiFailure(PlatformFailure('Could not open screenshot file.'));
  }

  void _ensureNativeListener() {
    _nativeSub ??= _captureService.eventsStream.listen(_handleNativeEvent);
  }

  void _maybeCancelNativeListener() {
    if (_micPeerId == null && _camPeerId == null) {
      unawaited(_nativeSub?.cancel());
      _nativeSub = null;
    }
  }

  void _handleNativeEvent(NativeCaptureEvent event) {
    switch (event) {
      case NativeMicPcmChunk(:final sampleRate, :final pcmBytes):
        _sendMicChunk(sampleRate, pcmBytes);
      case NativeCamJpegFrame(:final jpegBytes, :final width, :final height):
        unawaited(_uploadCamFrame(jpegBytes, width, height));
    }
  }

  void _sendMicChunk(int sampleRate, Uint8List pcmBytes) {
    final endpoint = _micEndpoint;
    final localId = _micLocalDeviceId;
    if (endpoint == null || localId == null || pcmBytes.length < 2) return;

    final vu = _computeRms(pcmBytes);
    if (!_micVuCtrl.isClosed) _micVuCtrl.add(vu);

    final socket = _micSocket;
    final port = _micUdpPort;
    final sid = _micSessionId;
    if (socket != null && port != null && sid != null) {
      _micSeq++;
      final pkt = UdpMicPacket.sign(
        authToken: endpoint.authToken,
        deviceId: localId,
        sessionId: sid,
        seq: _micSeq,
        sampleRate: sampleRate,
        pcmLe: pcmBytes,
      );
      final encoded = pkt?.encode();
      final addr = InternetAddress.tryParse(endpoint.host);
      if (encoded != null && addr != null) {
        socket.send(encoded, addr, port);
        return;
      }
    }

    if (!_micHttpInFlight) {
      unawaited(_uploadMicChunkHttps(endpoint, localId, sampleRate, pcmBytes));
    }
  }

  Future<void> _uploadMicChunkHttps(
    PeerHttpsEndpoint endpoint,
    String localId,
    int sampleRate,
    Uint8List pcmBytes,
  ) async {
    _micHttpInFlight = true;
    HttpClient? client;
    try {
      client = _certificateService.createPinnedHttpClient(
        endpoint.certFingerprint,
      );
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeCaptureMicChunk,
        queryParameters: {'sampleRate': sampleRate.toString()},
      );
      final req = await client.postUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      req.headers.contentType = ContentType.binary;
      req.contentLength = pcmBytes.length;
      req.add(pcmBytes);
      final res = await req.close();
      await res.drain<void>();
    } catch (_) {
    } finally {
      client?.close(force: false);
      _micHttpInFlight = false;
    }
  }

  Future<void> _uploadCamFrame(Uint8List jpeg, int width, int height) async {
    final endpoint = _camEndpoint;
    final localId = _camLocalDeviceId;
    if (endpoint == null || localId == null || _camUploadInFlight) return;
    _camUploadInFlight = true;
    HttpClient? client;
    try {
      client = _certificateService.createPinnedHttpClient(
        endpoint.certFingerprint,
      );
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeCaptureCamFrame,
      );
      final req = await client.postUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      req.headers.set('x-lanbeam-width', width.toString());
      req.headers.set('x-lanbeam-height', height.toString());
      req.headers.contentType = ContentType('image', 'jpeg');
      req.contentLength = jpeg.length;
      req.add(jpeg);
      final res = await req.close();
      await res.drain<void>();
      if (res.statusCode == HttpStatus.ok) {
        _camFramesSent++;
        if (!_camFramesCtrl.isClosed) _camFramesCtrl.add(_camFramesSent);
      }
    } catch (_) {
    } finally {
      client?.close(force: false);
      _camUploadInFlight = false;
    }
  }

  static double _computeRms(Uint8List pcmLe) {
    final samples = pcmLe.length ~/ 2;
    if (samples == 0) return 0.0;
    final bd = ByteData.sublistView(pcmLe);
    var sumSq = 0.0;
    for (var i = 0; i < samples; i++) {
      final s = bd.getInt16(i * 2, Endian.little) / 32767.0;
      sumSq += s * s;
    }
    return math.sqrt(sumSq / samples).clamp(0.0, 1.0);
  }

  @override
  Future<ApiResult<void>> startPcAudioListen(String peerDeviceId) async {
    await stopPcAudioListen();
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }
    HttpClient? client;
    try {
      client = _certificateService.createPinnedHttpClient(
        endpoint.certFingerprint,
      );
      _pcAudioClient = client;
      _pcAudioPeerId = peerDeviceId;
      final localId = await _connectionProvider.getLocalDeviceId();
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeAudioListen,
      );
      final req = await client.getUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      final res = await req.close();
      if (res.statusCode == HttpStatus.forbidden) {
        await stopPcAudioListen();
        return const ApiFailure(
          AuthFailure('Private Listening is disabled on the PC.'),
        );
      }
      if (res.statusCode != HttpStatus.ok) {
        await stopPcAudioListen();
        return ApiFailure(
          NetworkFailure('Private Listening failed (${res.statusCode}).'),
        );
      }

      final sampleRate =
          int.tryParse(res.headers.value('x-lanbeam-sample-rate') ?? '') ??
          ProtocolConstants.audioListenSampleRateHz;
      final channels =
          int.tryParse(res.headers.value('x-lanbeam-channels') ?? '') ??
          ProtocolConstants.audioListenChannels;

      final ok = await _captureService.startAudioPlayback(
        sampleRate: sampleRate,
        channels: channels,
      );
      if (!ok) {
        await stopPcAudioListen();
        return const ApiFailure(
          PlatformFailure('Could not initialize Android audio output.'),
        );
      }
      await _captureService.setAudioPlaybackGain(_pcAudioGain);
      _pcAudioActive = true;
      if (!_pcAudioActiveCtrl.isClosed) {
        _pcAudioActiveCtrl.add(true);
      }

      final parser = LanAudioFrameParser();
      unawaited(
        res
            .listen(
              (chunk) {
                try {
                  final frames = parser.addChunk(chunk);
                  for (final frame in frames) {
                    if (frame.isSilent && frame.pcmBytes.isEmpty) {
                      continue;
                    }
                    unawaited(_captureService.writeAudioPcm(frame.pcmBytes));
                    final now = DateTime.now();
                    if (now.difference(_lastPcAudioVuEmitAt).inMilliseconds >=
                        100) {
                      _lastPcAudioVuEmitAt = now;
                      final level = frame.isSilent
                          ? 0.0
                          : _computeRms(frame.pcmBytes);
                      if (!_pcAudioVuCtrl.isClosed) {
                        _pcAudioVuCtrl.add(level);
                      }
                    }
                  }
                } catch (_) {
                  unawaited(
                    _stopPcAudioInternal(
                      emitStoppedEvent: true,
                      reason: 'Private Listening stream format error',
                    ),
                  );
                }
              },
              onDone: () {
                if (identical(_pcAudioClient, client)) {
                  unawaited(
                    _stopPcAudioInternal(
                      emitStoppedEvent: true,
                      reason: 'Private Listening ended',
                    ),
                  );
                }
              },
              onError: (_) {
                if (identical(_pcAudioClient, client)) {
                  unawaited(
                    _stopPcAudioInternal(
                      emitStoppedEvent: true,
                      reason: 'Private Listening disconnected',
                    ),
                  );
                }
              },
              cancelOnError: true,
            )
            .asFuture<void>(),
      );
      return const ApiSuccess(null);
    } catch (e) {
      await stopPcAudioListen();
      return ApiFailure(
        NetworkFailure('Failed starting Private Listening: $e'),
      );
    }
  }

  @override
  Future<void> setPcAudioGain(double gain) async {
    _pcAudioGain = gain.clamp(0.0, 1.0);
    await _captureService.setAudioPlaybackGain(_pcAudioGain);
  }

  @override
  Future<void> stopPcAudioListen() async {
    await _stopPcAudioInternal(emitStoppedEvent: false);
  }

  Future<void> _stopPcAudioInternal({
    required bool emitStoppedEvent,
    String? reason,
  }) async {
    final hadActive =
        _pcAudioClient != null || _pcAudioPeerId != null || _pcAudioActive;
    final client = _pcAudioClient;
    _pcAudioClient = null;
    _pcAudioPeerId = null;
    _pcAudioActive = false;
    client?.close(force: true);
    await _captureService.stopAudioPlayback();
    if (!_pcAudioVuCtrl.isClosed) {
      _pcAudioVuCtrl.add(0.0);
    }
    if (hadActive && !_pcAudioActiveCtrl.isClosed) {
      _pcAudioActiveCtrl.add(false);
    }
    if (emitStoppedEvent && hadActive && !_streamStoppedCtrl.isClosed) {
      _streamStoppedCtrl.add(
        CaptureStreamStoppedEvent(
          kind: CaptureStreamKind.pcAudio,
          reason: reason,
        ),
      );
    }
  }

  @override
  Future<void> dispose() async {
    await stopScreenPeek();
    await stopPcAudioListen();
    await stopLanMic();
    await stopLanCam();
    await _wssSub?.cancel();
    await _nativeSub?.cancel();
    await _captureService.dispose();
    await _peekFrameCtrl.close();
    await _micVuCtrl.close();
    await _pcAudioVuCtrl.close();
    await _pcAudioActiveCtrl.close();
    await _camFramesCtrl.close();
    await _streamStoppedCtrl.close();
  }
}
