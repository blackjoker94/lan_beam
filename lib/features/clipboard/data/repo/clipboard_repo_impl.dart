import 'dart:async';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'dart:convert';
import 'dart:io';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/peer_connection_provider.dart';
import '../../../../core/network/peer_message_transport.dart';
import '../../../../core/platform/external_url_launcher_service.dart';
import '../../../../core/platform/share_intent_service.dart';
import '../../../../core/platform/system_clipboard_service.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/protocol/wire_envelope.dart';
import '../../../../core/security/certificate_service.dart';
import '../../../../core/security/hmac_verifier.dart';
import '../../../../core/security/url_validator.dart';
import '../../domain/entity/beam_item.dart';
import '../../domain/entity/beam_target.dart';
import '../../domain/entity/shared_beam_draft.dart';
import '../../domain/repo/clipboard_repo.dart';
import '../datasource/auto_sync_prefs_datasource.dart';
import '../datasource/clipboard_loop_guard.dart';

/// Concrete [ClipboardRepo] implementing Phase 2 bidirectional clipboard sync,
/// quick URL push, SHA-256 echo suppression, memory-only history, and Android
/// Share Sheet draft forwarding.
final class ClipboardRepoImpl implements ClipboardRepo {
  final PeerMessageTransport _transport;
  final SystemClipboardService _clipboardService;
  final ExternalUrlLauncherService _urlLauncher;
  final ShareIntentService _shareIntentService;
  final AutoSyncPrefsDataSource _autoSyncPrefs;
  final ClipboardLoopGuard _loopGuard;
  final PeerConnectionProvider? _connectionProvider;
  final CertificateService? _certificateService;
  final Duration autoSyncPollInterval;
  final Duration pullTimeout;
  final int maxHistoryItems;
  final DateTime Function() _now;
  final Uuid _uuid;

  final List<ClipboardBeamItem> _history = [];
  final Set<String> _autoSyncPeerIds = {};
  final Map<String, Completer<ApiResult<ClipboardBeamItem>>> _pendingPulls = {};

  final StreamController<List<ClipboardBeamItem>> _historyController =
      StreamController<List<ClipboardBeamItem>>.broadcast();
  final StreamController<Set<String>> _autoSyncController =
      StreamController<Set<String>>.broadcast();
  final StreamController<SharedBeamDraft> _shareController =
      StreamController<SharedBeamDraft>.broadcast();

  StreamSubscription<IncomingPeerEnvelope>? _incomingSub;
  StreamSubscription<SharedPayload>? _shareSub;
  Timer? _pollTimer;
  bool _initialized = false;
  bool _disposed = false;
  bool _isPolling = false;

  ClipboardRepoImpl({
    required this._transport,
    required this._clipboardService,
    required this._urlLauncher,
    required this._shareIntentService,
    required this._autoSyncPrefs,
    this._connectionProvider,
    this._certificateService,
    ClipboardLoopGuard? loopGuard,
    this.autoSyncPollInterval = const Duration(milliseconds: 1200),
    this.pullTimeout = const Duration(seconds: 5),
    this.maxHistoryItems = 50,
    DateTime Function() now = DateTime.now,
    this._uuid = const Uuid(),
  }) : _loopGuard = loopGuard ?? ClipboardLoopGuard(now: now),
       _now = now;

  @override
  Stream<List<ClipboardBeamItem>> get historyStream => _historyController.stream;

  @override
  Stream<Set<String>> get autoSyncPeerIdsStream => _autoSyncController.stream;

  @override
  Stream<SharedBeamDraft> get incomingShareStream => _shareController.stream;

  @override
  List<ClipboardBeamItem> get currentHistory =>
      List<ClipboardBeamItem>.unmodifiable(_history);

  @override
  Set<String> get currentAutoSyncPeerIds =>
      Set<String>.unmodifiable(_autoSyncPeerIds);

  @override
  Future<ApiResult<void>> initialize() async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Clipboard service disposed.'));
    }
    if (_initialized) {
      return const ApiSuccess(null);
    }

    try {
      final enabledIds = await _autoSyncPrefs.loadEnabledPeerIds();
      if (_disposed) {
        return const ApiFailure(PlatformFailure('Clipboard service disposed.'));
      }
      _autoSyncPeerIds
        ..clear()
        ..addAll(enabledIds);
      _emitAutoSync();

      await _incomingSub?.cancel();
      _incomingSub = _transport.incomingEnvelopes.listen(_handleIncoming);

      await _shareSub?.cancel();
      _shareSub = _shareIntentService.sharedPayloadStream.listen(
        _emitSharedPayload,
      );

      if (_autoSyncPeerIds.isNotEmpty) {
        await _primeLocalClipboardHash();
        if (_disposed) {
          return const ApiFailure(
            PlatformFailure('Clipboard service disposed.'),
          );
        }
        _ensurePollTimer();
      }

      // Check for a cold-start Share Sheet payload after subscriptions attach.
      final initialShare = await _shareIntentService.getInitialSharedPayload();
      if (_disposed) {
        return const ApiFailure(PlatformFailure('Clipboard service disposed.'));
      }
      if (initialShare != null && initialShare.hasText) {
        _emitSharedPayload(initialShare);
        await _shareIntentService.reset();
        if (_disposed) {
          return const ApiFailure(
            PlatformFailure('Clipboard service disposed.'),
          );
        }
      }

      _initialized = true;
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Failed to initialize clipboard service: $e'),
      );
    }
  }

  @override
  Future<ApiResult<String?>> readLocalClipboard() async {
    try {
      final text = await _clipboardService.readText();
      return ApiSuccess(text);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Unable to read system clipboard: $e'),
      );
    }
  }

  @override
  Future<ApiResult<void>> writeLocalClipboard(String text) async {
    try {
      final hash = ClipboardLoopGuard.computeSha256(text);
      _loopGuard.markLocalObserved(hash);
      await _clipboardService.writeText(text);
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Unable to write system clipboard: $e'),
      );
    }
  }

  @override
  Future<ApiResult<ClipboardBeamItem>> pushClipboard({
    required String text,
    required BeamTarget target,
  }) async {
    if (text.trim().isEmpty) {
      return const ApiFailure(
        ValidationFailure('Clipboard text cannot be empty.'),
      );
    }

    final hash = ClipboardLoopGuard.computeSha256(text);
    final envelope = WireEnvelope(
      id: _uuid.v4(),
      type: ProtocolConstants.eventClipboardPush,
      ts: _now().millisecondsSinceEpoch,
      payload: {
        'text': text,
        'sha256': hash,
        'autoSync': false,
      },
    );

    try {
      // Validates UTF-8 encoded size <= 64 KB before transmission.
      envelope.encode();
    } on FormatException catch (e) {
      return ApiFailure(ValidationFailure(e.message));
    }

    return _sendBeamEnvelope(
      envelope: envelope,
      target: target,
      kind: BeamItemKind.text,
      content: text,
      sha256: hash,
      isAutoSync: false,
    );
  }

  @override
  Future<ApiResult<ClipboardBeamItem>> pullClipboard({
    String? peerDeviceId,
  }) async {
    final targetId = _resolveSingleTargetId(peerDeviceId);
    if (targetId == null) {
      return const ApiFailure(
        NetworkFailure('No online paired device selected.'),
      );
    }

    final requestId = _uuid.v4();
    final completer = Completer<ApiResult<ClipboardBeamItem>>();
    _pendingPulls[requestId] = completer;

    final envelope = WireEnvelope(
      id: requestId,
      type: ProtocolConstants.eventClipboardPullReq,
      ts: _now().millisecondsSinceEpoch,
      payload: {'requestId': requestId},
    );

    final sent = _transport.sendToPeer(targetId, envelope);
    if (!sent) {
      _pendingPulls.remove(requestId);
      return const ApiFailure(
        NetworkFailure('Selected device is not currently connected.'),
      );
    }

    try {
      return await completer.future.timeout(pullTimeout);
    } on TimeoutException {
      _pendingPulls.remove(requestId);
      return const ApiFailure(
        NetworkFailure('Timed out waiting for peer clipboard.'),
      );
    }
  }

  @override
  Future<ApiResult<ClipboardBeamItem>> sendUrl({
    required String url,
    required BeamTarget target,
  }) async {
    final parsed = UrlValidator.parseValidHttpUrl(url);
    if (parsed == null) {
      return const ApiFailure(
        ValidationFailure('Enter a valid http:// or https:// URL.'),
      );
    }

    final normalizedUrl = parsed.toString();
    final hash = ClipboardLoopGuard.computeSha256(normalizedUrl);
    final envelope = WireEnvelope(
      id: _uuid.v4(),
      type: ProtocolConstants.eventUrlOpen,
      ts: _now().millisecondsSinceEpoch,
      payload: {'url': normalizedUrl},
    );

    try {
      envelope.encode();
    } on FormatException catch (e) {
      return ApiFailure(ValidationFailure(e.message));
    }

    return _sendBeamEnvelope(
      envelope: envelope,
      target: target,
      kind: BeamItemKind.url,
      content: normalizedUrl,
      sha256: hash,
      isAutoSync: false,
    );
  }

  @override
  Future<ApiResult<void>> openUrlLocally(String url) async {
    final parsed = UrlValidator.parseValidHttpUrl(url);
    if (parsed == null) {
      return const ApiFailure(
        ValidationFailure('Blocked unsafe or invalid URL scheme.'),
      );
    }
    try {
      final launched = await _urlLauncher.openExternalUrl(parsed);
      if (!launched) {
        return const ApiFailure(
          PlatformFailure('No browser available to open this URL.'),
        );
      }
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(PlatformFailure('Failed to open URL: $e'));
    }
  }

  @override
  Future<ApiResult<void>> setAutoSyncForPeer({
    required String peerDeviceId,
    required bool enabled,
  }) async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Clipboard service disposed.'));
    }

    final trimmedId = peerDeviceId.trim();
    if (trimmedId.isEmpty) {
      return const ApiFailure(ValidationFailure('Invalid device identifier.'));
    }

    try {
      final nextPeerIds = Set<String>.from(_autoSyncPeerIds);
      if (enabled) {
        nextPeerIds.add(trimmedId);
      } else {
        nextPeerIds.remove(trimmedId);
      }

      await _autoSyncPrefs.saveEnabledPeerIds(nextPeerIds);
      if (_disposed) {
        return const ApiFailure(PlatformFailure('Clipboard service disposed.'));
      }

      if (enabled) {
        // Prime hash BEFORE committing the new peer so neither a running timer
        // nor enabling a 2nd online peer blasts pre-existing clipboard text.
        await _primeLocalClipboardHash();
        if (_disposed) {
          return const ApiFailure(
            PlatformFailure('Clipboard service disposed.'),
          );
        }
      }

      _autoSyncPeerIds
        ..clear()
        ..addAll(nextPeerIds);
      _emitAutoSync();
      _syncPollTimerState();
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        StorageFailure('Failed to save auto-sync preference: $e'),
      );
    }
  }

  /// Polls the local OS clipboard once and pushes changes ONLY to online peers
  /// that have Auto-Sync enabled. Exposed for deterministic unit testing.
  Future<void> pollClipboardForAutoSync() async {
    if (_disposed || _isPolling || _autoSyncPeerIds.isEmpty) return;

    final initialTargets = _transport.onlinePeerIds
        .where(_autoSyncPeerIds.contains)
        .toList(growable: false);
    if (initialTargets.isEmpty) return;

    _isPolling = true;
    try {
      String? rawText;
      try {
        rawText = await _clipboardService.readText();
      } catch (_) {
        return;
      }
      if (_disposed) return;
      if (rawText == null || rawText.trim().isEmpty) return;

      final targets = _transport.onlinePeerIds
          .where(_autoSyncPeerIds.contains)
          .toList(growable: false);
      if (targets.isEmpty) return;

      final hash = ClipboardLoopGuard.computeSha256(rawText);
      if (_loopGuard.shouldSuppressAutoSync(hash)) {
        return;
      }

      final envelope = WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventClipboardPush,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'text': rawText,
          'sha256': hash,
          'autoSync': true,
        },
      );

      try {
        envelope.encode();
      } on FormatException {
        return;
      }

      var sentCount = 0;
      String? lastPeerId;
      for (final peerId in targets) {
        if (_transport.sendToPeer(peerId, envelope)) {
          sentCount++;
          lastPeerId = peerId;
        }
      }

      if (sentCount > 0 && lastPeerId != null) {
        _loopGuard.recordOutboundSent(hash);
        final isBroadcast = sentCount > 1;
        _prependHistory(
          ClipboardBeamItem(
            id: envelope.id,
            kind: BeamItemKind.text,
            direction: BeamDirection.outgoing,
            content: rawText,
            sha256: hash,
            peerDeviceId: isBroadcast ? 'broadcast' : lastPeerId,
            peerDeviceName: isBroadcast
                ? '$sentCount Auto-Sync Devices'
                : (_transport.resolvePeerName(lastPeerId) ?? lastPeerId),
            timestamp: _now(),
            isAutoSync: true,
            isBroadcast: isBroadcast,
            recipientCount: sentCount,
          ),
        );
      }
    } finally {
      _isPolling = false;
    }
  }

  @override
  void clearHistory() {
    _history.clear();
    _emitHistory();
  }

  ApiResult<ClipboardBeamItem> _sendBeamEnvelope({
    required WireEnvelope envelope,
    required BeamTarget target,
    required BeamItemKind kind,
    required String content,
    required String sha256,
    required bool isAutoSync,
  }) {
    switch (target) {
      case AllOnlinePeersTarget():
        final sentCount = _transport.broadcastToOnlinePeers(envelope);
        if (sentCount == 0) {
          return const ApiFailure(
            NetworkFailure('No online paired devices available.'),
          );
        }
        if (kind == BeamItemKind.text) {
          _loopGuard.recordOutboundSent(sha256);
        }
        final item = ClipboardBeamItem(
          id: envelope.id,
          kind: kind,
          direction: BeamDirection.outgoing,
          content: content,
          sha256: sha256,
          peerDeviceId: 'broadcast',
          peerDeviceName: 'All Online ($sentCount)',
          timestamp: _now(),
          isAutoSync: isAutoSync,
          isBroadcast: true,
          recipientCount: sentCount,
        );
        _prependHistory(item);
        return ApiSuccess(item);

      case ActivePeerTarget(:final deviceIdOverride):
        final targetId = _resolveSingleTargetId(deviceIdOverride);
        if (targetId == null) {
          return const ApiFailure(
            NetworkFailure('No online paired device selected.'),
          );
        }
        final sent = _transport.sendToPeer(targetId, envelope);
        if (!sent) {
          return const ApiFailure(
            NetworkFailure('Selected device is not currently connected.'),
          );
        }
        if (kind == BeamItemKind.text) {
          _loopGuard.recordOutboundSent(sha256);
        }
        final item = ClipboardBeamItem(
          id: envelope.id,
          kind: kind,
          direction: BeamDirection.outgoing,
          content: content,
          sha256: sha256,
          peerDeviceId: targetId,
          peerDeviceName: _transport.resolvePeerName(targetId) ?? targetId,
          timestamp: _now(),
          isAutoSync: isAutoSync,
          isBroadcast: false,
          recipientCount: 1,
        );
        _prependHistory(item);
        return ApiSuccess(item);
    }
  }

  String? _resolveSingleTargetId(String? override) {
    final online = _transport.onlinePeerIds;
    if (override != null && override.trim().isNotEmpty) {
      return online.contains(override) ? override : null;
    }
    final active = _transport.activeTargetPeerId;
    if (active != null && online.contains(active)) {
      return active;
    }
    return online.isEmpty ? null : online.first;
  }

  void _handleIncoming(IncomingPeerEnvelope incoming) {
    if (_disposed) return;
    final envelope = incoming.envelope;
    switch (envelope.type) {
      case ProtocolConstants.eventClipboardPush:
        unawaited(_handleIncomingClipboardPush(incoming));
      case ProtocolConstants.eventClipboardPullReq:
        unawaited(_handleIncomingPullRequest(incoming));
      case ProtocolConstants.eventClipboardPullRes:
        unawaited(_handleIncomingPullResponse(incoming));
      case ProtocolConstants.eventClipboardImageReady:
        unawaited(_handleIncomingImageReady(incoming));
      case ProtocolConstants.eventClipboardImagePullReq:
        unawaited(_handleIncomingImagePullRequest(incoming));
      case ProtocolConstants.eventUrlOpen:
        unawaited(_handleIncomingUrlOpen(incoming));
      default:
        break;
    }
  }

  @override
  Future<ApiResult<void>> writeLocalClipboardImage(Uint8List pngBytes) async {
    try {
      final hash = _computeBytesSha256(pngBytes);
      _loopGuard.markLocalObserved(hash);
      await _clipboardService.writeImagePng(pngBytes);
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Unable to write clipboard image: $e'),
      );
    }
  }

  @override
  Future<ApiResult<ClipboardBeamItem>> pushClipboardImage({
    Uint8List? pngBytes,
    int? width,
    int? height,
    required BeamTarget target,
  }) async {
    final conn = _connectionProvider;
    final certs = _certificateService;
    if (conn == null || certs == null) {
      return const ApiFailure(
        PlatformFailure('Image clipboard networking is not configured.'),
      );
    }

    Uint8List bytes;
    var w = width ?? 0;
    var h = height ?? 0;
    if (pngBytes != null) {
      bytes = pngBytes;
    } else {
      final clip = await _clipboardService.readImagePng();
      if (clip == null || clip.pngBytes.isEmpty) {
        return const ApiFailure(
          ValidationFailure('No image found in phone clipboard.'),
        );
      }
      bytes = clip.pngBytes;
      w = clip.width;
      h = clip.height;
    }

    if (bytes.length > ProtocolConstants.maxClipboardImageBytes) {
      return const ApiFailure(
        ValidationFailure('Clipboard image exceeds 10 MB limit.'),
      );
    }
    if (!_isPngHeader(bytes)) {
      return const ApiFailure(
        ValidationFailure('Clipboard image must be a valid PNG.'),
      );
    }
    if (w <= 0 || h <= 0) {
      final dims = SystemClipboardService.inspectPngDimensions(bytes);
      if (dims != null) {
        w = dims.$1;
        h = dims.$2;
      }
    }

    final sha256Hex = _computeBytesSha256(bytes);
    final peerIds = switch (target) {
      AllOnlinePeersTarget() => List<String>.from(_transport.onlinePeerIds),
      ActivePeerTarget(:final deviceIdOverride) => () {
        final single = _resolveSingleTargetId(deviceIdOverride);
        return single == null ? const <String>[] : <String>[single];
      }(),
    };
    if (peerIds.isEmpty) {
      return const ApiFailure(
        NetworkFailure('No online paired PC selected.'),
      );
    }

    final localId = await conn.getLocalDeviceId();
    var successCount = 0;
    String? lastImageId;
    String lastPeerId = peerIds.first;
    String? lastError;

    for (final peerId in peerIds) {
      final res = await _uploadClipboardImageToPeer(
        peerId: peerId,
        localId: localId,
        pngBytes: bytes,
        sha256Hex: sha256Hex,
        autoSync: false,
      );
      switch (res) {
        case ApiSuccess(:final data):
          successCount++;
          lastImageId = data;
          lastPeerId = peerId;
        case ApiFailure(:final failure):
          lastError = failure.message;
      }
    }

    if (successCount == 0) {
      return ApiFailure(
        NetworkFailure(lastError ?? 'Failed beaming image to PC.'),
      );
    }

    _loopGuard.recordOutboundSent(sha256Hex);
    final isBroadcast = successCount > 1;
    final item = ClipboardBeamItem(
      id: _uuid.v4(),
      kind: BeamItemKind.image,
      direction: BeamDirection.outgoing,
      content: w > 0 && h > 0 ? 'PNG ${w}x$h' : 'Clipboard Image',
      sha256: sha256Hex,
      peerDeviceId: isBroadcast ? 'broadcast' : lastPeerId,
      peerDeviceName: isBroadcast
          ? 'All Online ($successCount)'
          : (_transport.resolvePeerName(lastPeerId) ?? lastPeerId),
      timestamp: _now(),
      isBroadcast: isBroadcast,
      recipientCount: successCount,
      imageId: lastImageId,
      imageWidth: w > 0 ? w : null,
      imageHeight: h > 0 ? h : null,
      imageSizeBytes: bytes.length,
      imageBytes: bytes,
    );
    _prependHistory(item);
    return ApiSuccess(item);
  }

  @override
  Future<ApiResult<ClipboardBeamItem?>> pickAndPushClipboardImage({
    required BeamTarget target,
  }) async {
    try {
      final picked = await _clipboardService.pickImageAsPng();
      if (picked == null || picked.pngBytes.isEmpty) {
        return const ApiSuccess(null);
      }
      return await pushClipboardImage(
        pngBytes: picked.pngBytes,
        width: picked.width,
        height: picked.height,
        target: target,
      );
    } catch (e) {
      return ApiFailure(PlatformFailure('Unable to read selected image: $e'));
    }
  }

  @override
  Future<ApiResult<ClipboardBeamItem>> pullClipboardImage({
    String? peerDeviceId,
  }) async {
    final conn = _connectionProvider;
    final certs = _certificateService;
    if (conn == null || certs == null) {
      return const ApiFailure(
        PlatformFailure('Image clipboard networking is not configured.'),
      );
    }
    final targetId = _resolveSingleTargetId(peerDeviceId);
    if (targetId == null) {
      return const ApiFailure(
        NetworkFailure('No online paired PC selected.'),
      );
    }
    final endpoint = await conn.resolveEndpoint(targetId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }

    HttpClient? client;
    try {
      client = certs.createPinnedHttpClient(endpoint.certFingerprint);
      final localId = await conn.getLocalDeviceId();
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeClipboardImageCurrent,
      );
      final req = await client.getUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      final res = await req.close();
      if (res.statusCode == HttpStatus.noContent) {
        return const ApiFailure(
          ValidationFailure('PC clipboard has no image.'),
        );
      }
      if (res.statusCode != HttpStatus.ok) {
        return ApiFailure(
          NetworkFailure('Image pull failed (HTTP ${res.statusCode}).'),
        );
      }

      final bytes = await _readBoundedBytes(
        res,
        ProtocolConstants.maxClipboardImageBytes,
      );
      if (bytes == null || !_isPngHeader(bytes)) {
        return const ApiFailure(
          ValidationFailure('Invalid PNG received from PC clipboard.'),
        );
      }

      final computed = _computeBytesSha256(bytes);
      final claimed = res.headers.value('x-lanbeam-sha256');
      if (claimed != null &&
          claimed.isNotEmpty &&
          !_hasValidSha256(claimed, computed)) {
        return const ApiFailure(
          ValidationFailure('Clipboard image integrity check failed.'),
        );
      }
      final w = int.tryParse(res.headers.value('x-lanbeam-width') ?? '');
      final h = int.tryParse(res.headers.value('x-lanbeam-height') ?? '');
      final imageId = res.headers.value('x-lanbeam-image-id');

      _loopGuard.recordRemoteReceived(computed);
      try {
        await _clipboardService.writeImagePng(bytes);
      } catch (_) {
        // Still keep image in memory history if OS clipboard write is blocked.
      }

      final item = ClipboardBeamItem(
        id: _uuid.v4(),
        kind: BeamItemKind.image,
        direction: BeamDirection.incoming,
        content: w != null && h != null ? 'PNG ${w}x$h' : 'Clipboard Image',
        sha256: computed,
        peerDeviceId: targetId,
        peerDeviceName: _transport.resolvePeerName(targetId) ?? targetId,
        timestamp: _now(),
        imageId: imageId,
        imageWidth: w,
        imageHeight: h,
        imageSizeBytes: bytes.length,
        imageBytes: bytes,
      );
      _prependHistory(item);
      return ApiSuccess(item);
    } catch (e) {
      return ApiFailure(NetworkFailure('Failed pulling clipboard image: $e'));
    } finally {
      client?.close(force: false);
    }
  }

  Future<ApiResult<String?>> _uploadClipboardImageToPeer({
    required String peerId,
    required String localId,
    required Uint8List pngBytes,
    required String sha256Hex,
    String? requestId,
    required bool autoSync,
  }) async {
    final conn = _connectionProvider;
    final certs = _certificateService;
    if (conn == null || certs == null) {
      return const ApiFailure(
        PlatformFailure('Image clipboard networking unavailable.'),
      );
    }
    final endpoint = await conn.resolveEndpoint(peerId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }
    HttpClient? client;
    try {
      client = certs.createPinnedHttpClient(endpoint.certFingerprint);
      final query = <String, String>{
        if (requestId != null && requestId.isNotEmpty) 'requestId': requestId,
        if (autoSync) 'autoSync': 'true',
      };
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeClipboardImage,
        queryParameters: query.isEmpty ? null : query,
      );
      final req = await client.postUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      req.headers.set('x-lanbeam-sha256', sha256Hex);
      req.headers.contentType = ContentType('image', 'png');
      req.contentLength = pngBytes.length;
      req.add(pngBytes);
      final res = await req.close();
      final body = await utf8.decodeStream(res);
      if (res.statusCode != HttpStatus.ok) {
        return ApiFailure(
          NetworkFailure('Image upload failed (HTTP ${res.statusCode}).'),
        );
      }
      final map = jsonDecode(body);
      final imageId = map is Map ? map['imageId'] as String? : null;
      return ApiSuccess(imageId);
    } catch (e) {
      return ApiFailure(NetworkFailure('Failed uploading image: $e'));
    } finally {
      client?.close(force: false);
    }
  }

  Future<void> _handleIncomingImageReady(IncomingPeerEnvelope incoming) async {
    final conn = _connectionProvider;
    final certs = _certificateService;
    if (conn == null || certs == null) return;

    final payload = incoming.envelope.payload;
    final imageId = payload['imageId'];
    final claimedSha = payload['sha256'];
    if (imageId is! String || imageId.isEmpty) return;

    final endpoint = await conn.resolveEndpoint(incoming.peerDeviceId);
    if (endpoint == null) return;

    HttpClient? client;
    try {
      client = certs.createPinnedHttpClient(endpoint.certFingerprint);
      final localId = await conn.getLocalDeviceId();
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: '${ProtocolConstants.routeClipboardImagePrefix}$imageId',
      );
      final req = await client.getUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      final res = await req.close();
      if (res.statusCode != HttpStatus.ok) return;
      final bytes = await _readBoundedBytes(
        res,
        ProtocolConstants.maxClipboardImageBytes,
      );
      if (bytes == null || !_isPngHeader(bytes)) return;
      final computed = _computeBytesSha256(bytes);
      if (!_hasValidSha256(claimedSha, computed)) return;

      _loopGuard.recordRemoteReceived(computed);
      try {
        await _clipboardService.writeImagePng(bytes);
      } catch (_) {
        // Still keep image in memory history if OS clipboard write is blocked.
      }

      if (_disposed) return;
      final w = (payload['width'] as num?)?.toInt();
      final h = (payload['height'] as num?)?.toInt();
      _prependHistory(
        ClipboardBeamItem(
          id: incoming.envelope.id,
          kind: BeamItemKind.image,
          direction: BeamDirection.incoming,
          content: w != null && h != null ? 'PNG ${w}x$h' : 'Clipboard Image',
          sha256: computed,
          peerDeviceId: incoming.peerDeviceId,
          peerDeviceName:
              _transport.resolvePeerName(incoming.peerDeviceId) ??
              incoming.peerDeviceId,
          timestamp: _now(),
          isAutoSync: payload['autoSync'] == true,
          imageId: imageId,
          imageWidth: w,
          imageHeight: h,
          imageSizeBytes: bytes.length,
          imageBytes: bytes,
        ),
      );
    } catch (_) {
    } finally {
      client?.close(force: false);
    }
  }

  Future<void> _handleIncomingImagePullRequest(
    IncomingPeerEnvelope incoming,
  ) async {
    final requestId = incoming.envelope.payload['requestId'];
    if (requestId is! String || requestId.isEmpty) return;

    final clip = await _clipboardService.readImagePng();
    if (clip == null || clip.pngBytes.isEmpty) {
      _transport.sendToPeer(
        incoming.peerDeviceId,
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventClipboardImagePullRes,
          ts: _now().millisecondsSinceEpoch,
          payload: {'requestId': requestId, 'empty': true},
        ),
      );
      return;
    }

    final conn = _connectionProvider;
    if (conn == null) return;
    final localId = await conn.getLocalDeviceId();
    final sha = _computeBytesSha256(clip.pngBytes);
    final res = await _uploadClipboardImageToPeer(
      peerId: incoming.peerDeviceId,
      localId: localId,
      pngBytes: clip.pngBytes,
      sha256Hex: sha,
      requestId: requestId,
      autoSync: false,
    );
    if (res case ApiFailure(:final failure)) {
      _transport.sendToPeer(
        incoming.peerDeviceId,
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventClipboardImagePullRes,
          ts: _now().millisecondsSinceEpoch,
          payload: {'requestId': requestId, 'error': failure.message},
        ),
      );
    }
  }

  static String _computeBytesSha256(Uint8List bytes) =>
      sha256.convert(bytes).toString().toLowerCase();

  static bool _isPngHeader(Uint8List bytes) {
    const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    if (bytes.length < sig.length) return false;
    return const ListEquality<int>().equals(bytes.sublist(0, 8), sig);
  }

  static Future<Uint8List?> _readBoundedBytes(
    HttpClientResponse res,
    int maxBytes,
  ) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in res) {
      total += chunk.length;
      if (total > maxBytes) return null;
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  bool _hasValidSha256(Object? claimedHash, String computedHash) {
    if (claimedHash is! String) return false;
    final normalized = claimedHash.toLowerCase();
    return ProtocolConstants.sha256HexRegex.hasMatch(normalized) &&
        HmacVerifier.constantTimeEquals(computedHash, normalized);
  }

  Future<void> _handleIncomingClipboardPush(
    IncomingPeerEnvelope incoming,
  ) async {
    final payload = incoming.envelope.payload;
    final rawText = payload['text'];
    if (rawText is! String || rawText.trim().isEmpty) return;

    final computedHash = ClipboardLoopGuard.computeSha256(rawText);
    if (!_hasValidSha256(payload['sha256'], computedHash)) {
      // Drop frames with missing, malformed, or mismatched SHA-256 digests.
      return;
    }

    final isAutoSync = payload['autoSync'] == true;
    // Record remote hash BEFORE writing to OS clipboard to suppress echo loops.
    _loopGuard.recordRemoteReceived(computedHash);
    try {
      await _clipboardService.writeText(rawText);
    } catch (_) {
      // Still surface item in memory history even if OS clipboard write fails.
    }

    if (_disposed) return;
    _prependHistory(
      ClipboardBeamItem(
        id: incoming.envelope.id,
        kind: BeamItemKind.text,
        direction: BeamDirection.incoming,
        content: rawText,
        sha256: computedHash,
        peerDeviceId: incoming.peerDeviceId,
        peerDeviceName:
            _transport.resolvePeerName(incoming.peerDeviceId) ??
            incoming.peerDeviceId,
        timestamp: _now(),
        isAutoSync: isAutoSync,
      ),
    );
  }

  Future<void> _handleIncomingPullRequest(
    IncomingPeerEnvelope incoming,
  ) async {
    final rawReqId = incoming.envelope.payload['requestId'];
    final requestId = rawReqId is String && rawReqId.isNotEmpty
        ? rawReqId
        : incoming.envelope.id;

    String? text;
    try {
      text = await _clipboardService.readText();
    } catch (_) {
      _transport.sendToPeer(
        incoming.peerDeviceId,
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventClipboardPullRes,
          ts: _now().millisecondsSinceEpoch,
          payload: {
            'requestId': requestId,
            'error': 'Unable to read clipboard on peer.',
          },
        ),
      );
      return;
    }

    if (_disposed) return;

    if (text == null || text.trim().isEmpty) {
      _transport.sendToPeer(
        incoming.peerDeviceId,
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventClipboardPullRes,
          ts: _now().millisecondsSinceEpoch,
          payload: {
            'requestId': requestId,
            'empty': true,
          },
        ),
      );
      return;
    }

    final hash = ClipboardLoopGuard.computeSha256(text);
    final response = WireEnvelope(
      id: _uuid.v4(),
      type: ProtocolConstants.eventClipboardPullRes,
      ts: _now().millisecondsSinceEpoch,
      payload: {
        'requestId': requestId,
        'text': text,
        'sha256': hash,
        'empty': false,
      },
    );

    try {
      response.encode();
    } on FormatException {
      _transport.sendToPeer(
        incoming.peerDeviceId,
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventClipboardPullRes,
          ts: _now().millisecondsSinceEpoch,
          payload: {
            'requestId': requestId,
            'error': 'Peer clipboard exceeds maximum 64 KB frame limit.',
          },
        ),
      );
      return;
    }

    _transport.sendToPeer(incoming.peerDeviceId, response);
  }

  Future<void> _handleIncomingPullResponse(
    IncomingPeerEnvelope incoming,
  ) async {
    final payload = incoming.envelope.payload;
    final requestId = payload['requestId'];
    if (requestId is! String || requestId.isEmpty) return;

    final completer = _pendingPulls.remove(requestId);
    if (completer == null || completer.isCompleted) return;

    final error = payload['error'];
    if (error is String && error.isNotEmpty) {
      completer.complete(ApiFailure(ValidationFailure(error)));
      return;
    }
    if (payload['empty'] == true) {
      completer.complete(
        const ApiFailure(ValidationFailure('Peer clipboard is empty.')),
      );
      return;
    }

    final text = payload['text'];
    if (text is! String || text.trim().isEmpty) {
      completer.complete(
        const ApiFailure(ValidationFailure('Peer clipboard is empty.')),
      );
      return;
    }

    final computedHash = ClipboardLoopGuard.computeSha256(text);
    if (!_hasValidSha256(payload['sha256'], computedHash)) {
      completer.complete(
        const ApiFailure(
          ValidationFailure('Clipboard integrity check failed.'),
        ),
      );
      return;
    }

    _loopGuard.recordRemoteReceived(computedHash);
    try {
      await _clipboardService.writeText(text);
    } catch (_) {
      // Non-fatal: still return pulled text and show in history.
    }

    if (_disposed) {
      if (!completer.isCompleted) {
        completer.complete(
          const ApiFailure(NetworkFailure('Clipboard service stopped.')),
        );
      }
      return;
    }

    final item = ClipboardBeamItem(
      id: incoming.envelope.id,
      kind: BeamItemKind.text,
      direction: BeamDirection.incoming,
      content: text,
      sha256: computedHash,
      peerDeviceId: incoming.peerDeviceId,
      peerDeviceName:
          _transport.resolvePeerName(incoming.peerDeviceId) ??
          incoming.peerDeviceId,
      timestamp: _now(),
    );
    _prependHistory(item);
    completer.complete(ApiSuccess(item));
  }

  Future<void> _handleIncomingUrlOpen(IncomingPeerEnvelope incoming) async {
    final rawUrl = incoming.envelope.payload['url'];
    if (rawUrl is! String) return;

    // Strictly enforce http/https allowlist before launching externally.
    final parsed = UrlValidator.parseValidHttpUrl(rawUrl);
    if (parsed == null) return;

    final normalized = parsed.toString();
    final hash = ClipboardLoopGuard.computeSha256(normalized);

    _prependHistory(
      ClipboardBeamItem(
        id: incoming.envelope.id,
        kind: BeamItemKind.url,
        direction: BeamDirection.incoming,
        content: normalized,
        sha256: hash,
        peerDeviceId: incoming.peerDeviceId,
        peerDeviceName:
            _transport.resolvePeerName(incoming.peerDeviceId) ??
            incoming.peerDeviceId,
        timestamp: _now(),
      ),
    );

    try {
      await _urlLauncher.openExternalUrl(parsed);
    } catch (_) {
      // History item remains available for manual retry or copy.
    }
  }

  Future<void> _primeLocalClipboardHash() async {
    try {
      final text = await _clipboardService.readText();
      if (text != null && text.trim().isNotEmpty) {
        _loopGuard.markLocalObserved(ClipboardLoopGuard.computeSha256(text));
      }
    } catch (_) {}
    try {
      final img = await _clipboardService.readImagePng();
      if (img != null && img.pngBytes.isNotEmpty) {
        _loopGuard.markLocalObserved(_computeBytesSha256(img.pngBytes));
      }
    } catch (_) {}
  }

  void _ensurePollTimer() {
    if (_disposed || _pollTimer != null) return;
    _pollTimer = Timer.periodic(autoSyncPollInterval, (_) {
      unawaited(pollClipboardForAutoSync());
    });
  }

  void _syncPollTimerState() {
    if (_autoSyncPeerIds.isEmpty) {
      _pollTimer?.cancel();
      _pollTimer = null;
    } else {
      _ensurePollTimer();
    }
  }

  void _emitSharedPayload(SharedPayload payload) {
    if (!payload.hasText || _shareController.isClosed) return;
    _shareController.add(
      SharedBeamDraft(
        text: payload.text,
        detectedUrl: payload.detectedUrl,
        receivedAt: payload.receivedAt,
      ),
    );
  }

  void _prependHistory(ClipboardBeamItem item) {
    if (_disposed) return;
    _history.insert(0, item);
    if (_history.length > maxHistoryItems) {
      _history.removeRange(maxHistoryItems, _history.length);
    }
    _emitHistory();
  }

  void _emitHistory() {
    if (!_historyController.isClosed) {
      _historyController.add(currentHistory);
    }
  }

  void _emitAutoSync() {
    if (!_autoSyncController.isClosed) {
      _autoSyncController.add(currentAutoSyncPeerIds);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    await _incomingSub?.cancel();
    _incomingSub = null;
    await _shareSub?.cancel();
    _shareSub = null;

    for (final completer in _pendingPulls.values) {
      if (!completer.isCompleted) {
        completer.complete(
          const ApiFailure(NetworkFailure('Clipboard service stopped.')),
        );
      }
    }
    _pendingPulls.clear();
    _history.clear();
    _autoSyncPeerIds.clear();
    await _shareIntentService.dispose();

    if (!_historyController.isClosed) {
      await _historyController.close();
    }
    if (!_autoSyncController.isClosed) {
      await _autoSyncController.close();
    }
    if (!_shareController.isClosed) {
      await _shareController.close();
    }
  }
}
