import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/file_transfer_server_bridge.dart';
import '../../../../core/network/peer_connection_provider.dart';
import '../../../../core/network/peer_message_transport.dart';
import '../../../../core/platform/file_transfer_platform_service.dart';
import '../../../../core/platform/share_intent_service.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/protocol/wire_envelope.dart';
import '../../../../core/security/certificate_service.dart';
import '../../../../core/security/hmac_verifier.dart';
import '../../../../core/security/path_sanitizer.dart';
import '../../../../core/utils/byte_formatter.dart';
import '../../domain/entity/incoming_transfer_offer.dart';
import '../../domain/entity/shared_files_draft.dart';
import '../../domain/entity/transfer_item.dart';
import '../../domain/repo/transfer_repo.dart';
import '../datasource/transfer_prefs_datasource.dart';

final class _PendingUploadBatch {
  final String batchId;
  final String peerDeviceId;
  final List<({String fileId, PickedFileItem file})> files;
  final Completer<bool> acceptCompleter = Completer<bool>();
  bool cancelled = false;

  _PendingUploadBatch({
    required this.batchId,
    required this.peerDeviceId,
    required this.files,
  });
}

/// Concrete [TransferRepo] supporting zero-RAM streaming uploads & single-use
/// ticketed downloads over pinned TLS 1.3 with parallel multi-PC sending,
/// live progress/speed telemetry, atomic `.lanbeam.part` writes, and instant
/// cancellation cleanup.
final class TransferRepoImpl implements TransferRepo {
  static const Duration _progressThrottle = Duration(milliseconds: 120);
  static const Duration _offerAcceptTimeout = Duration(seconds: 60);

  final PeerMessageTransport _transport;
  final PeerConnectionProvider _connectionProvider;
  final FileTransferServerBridge _serverBridge;
  final CertificateService _certificateService;
  final FileTransferPlatformService _platformService;
  final ShareIntentService _shareIntentService;
  final TransferPrefsDataSource _prefsDataSource;
  final bool autoAcceptIncoming;
  final bool isServerMode;
  final DateTime Function() _now;
  final Uuid _uuid;

  final List<TransferItem> _transfers = [];
  final Map<String, IncomingTransferOffer> _incomingOffers = {};
  final Map<String, _PendingUploadBatch> _pendingUploads = {};
  final Map<String, HttpClient> _activeHttpClients = {};
  final Set<String> _cancelledKeys = {};

  String _downloadDirectory = '';
  bool _initialized = false;
  bool _disposed = false;

  StreamSubscription<IncomingPeerEnvelope>? _incomingSub;
  StreamSubscription<ServerTransferProgressEvent>? _bridgeSub;
  StreamSubscription<SharedPayload>? _shareSub;

  final StreamController<List<TransferItem>> _transfersController =
      StreamController<List<TransferItem>>.broadcast();
  final StreamController<List<IncomingTransferOffer>> _offersController =
      StreamController<List<IncomingTransferOffer>>.broadcast();
  final StreamController<String> _downloadDirController =
      StreamController<String>.broadcast();
  final StreamController<SharedFilesDraft> _sharedFilesController =
      StreamController<SharedFilesDraft>.broadcast();

  TransferRepoImpl({
    required this._transport,
    required this._connectionProvider,
    required this._serverBridge,
    required this._certificateService,
    required this._platformService,
    required this._shareIntentService,
    required this._prefsDataSource,
    required this.autoAcceptIncoming,
    required this.isServerMode,
    this._now = DateTime.now,
    this._uuid = const Uuid(),
  });

  @override
  Stream<List<TransferItem>> get transfersStream => _transfersController.stream;

  @override
  Stream<List<IncomingTransferOffer>> get incomingOffersStream =>
      _offersController.stream;

  @override
  Stream<String> get downloadDirectoryStream => _downloadDirController.stream;

  @override
  Stream<SharedFilesDraft> get incomingSharedFilesStream =>
      _sharedFilesController.stream;

  @override
  List<TransferItem> get currentTransfers =>
      List<TransferItem>.unmodifiable(_transfers);

  @override
  List<IncomingTransferOffer> get currentIncomingOffers =>
      List<IncomingTransferOffer>.unmodifiable(_incomingOffers.values);

  @override
  String get currentDownloadDirectory => _downloadDirectory;

  @override
  Future<ApiResult<void>> initialize() async {
    if (_disposed) {
      return const ApiFailure(PlatformFailure('Transfer service disposed.'));
    }
    if (_initialized) {
      return const ApiSuccess(null);
    }

    try {
      final savedDir = await _prefsDataSource.loadDownloadDirectory();
      if (_disposed) {
        return const ApiFailure(PlatformFailure('Transfer service disposed.'));
      }
      _downloadDirectory = savedDir ??
          await _platformService.getDefaultDownloadDirectory();
      if (_disposed) {
        return const ApiFailure(PlatformFailure('Transfer service disposed.'));
      }
      await Directory(_downloadDirectory).create(recursive: true);
      if (_disposed) {
        return const ApiFailure(PlatformFailure('Transfer service disposed.'));
      }
      _emitDownloadDir();

      await _incomingSub?.cancel();
      _incomingSub = _transport.incomingEnvelopes.listen(_handleIncoming);

      await _bridgeSub?.cancel();
      _bridgeSub = _serverBridge.eventsStream.listen(_handleBridgeEvent);

      await _shareSub?.cancel();
      _shareSub = _shareIntentService.sharedPayloadStream.listen(
        _emitSharedFiles,
      );

      final initialShare = await _shareIntentService.getInitialSharedPayload();
      if (_disposed) {
        return const ApiFailure(PlatformFailure('Transfer service disposed.'));
      }
      if (initialShare != null && initialShare.hasFiles) {
        _emitSharedFiles(initialShare);
        await _shareIntentService.reset();
        if (_disposed) {
          return const ApiFailure(
            PlatformFailure('Transfer service disposed.'),
          );
        }
      }

      _initialized = true;
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Failed to initialize file transfer service: $e'),
      );
    }
  }

  @override
  Future<ApiResult<int>> pickAndSendFiles({
    required List<String> targetPeerIds,
  }) async {
    if (targetPeerIds.isEmpty) {
      return const ApiFailure(
        ValidationFailure('Select at least one online device.'),
      );
    }
    try {
      final picked = await _platformService.pickFiles();
      if (picked.isEmpty) {
        return const ApiSuccess(0);
      }
      return await _sendPickedFiles(picked, targetPeerIds);
    } catch (e) {
      return ApiFailure(PlatformFailure('Failed to pick files: $e'));
    }
  }

  @override
  Future<ApiResult<int>> pickAndSendFolder({
    required List<String> targetPeerIds,
  }) async {
    if (targetPeerIds.isEmpty) {
      return const ApiFailure(
        ValidationFailure('Select at least one online device.'),
      );
    }
    try {
      final picked = await _platformService.pickFolderFiles();
      if (picked.isEmpty) {
        return const ApiSuccess(0);
      }
      return await _sendPickedFiles(picked, targetPeerIds);
    } catch (e) {
      return ApiFailure(PlatformFailure('Failed to pick folder: $e'));
    }
  }

  @override
  Future<ApiResult<int>> sendFilePaths({
    required List<String> filePaths,
    required List<String> targetPeerIds,
    String? backupRuleId,
  }) async {
    if (targetPeerIds.isEmpty) {
      return const ApiFailure(
        ValidationFailure('Select at least one online device.'),
      );
    }
    if (filePaths.isEmpty) {
      return const ApiFailure(
        ValidationFailure('Select at least one file to send.'),
      );
    }
    try {
      final picked = await _platformService.inspectFilePaths(filePaths);
      if (picked.isEmpty) {
        return const ApiFailure(
          ValidationFailure('None of the selected files exist.'),
        );
      }
      return await _sendPickedFiles(
        picked,
        targetPeerIds,
        backupRuleId: backupRuleId,
      );
    } catch (e) {
      return ApiFailure(PlatformFailure('Failed to read selected files: $e'));
    }
  }

  Future<ApiResult<int>> _sendPickedFiles(
    List<PickedFileItem> files,
    List<String> requestedPeerIds, {
    String? backupRuleId,
  }) async {
    final online = _transport.onlinePeerIds;
    final targets = requestedPeerIds
        .toSet()
        .where(online.contains)
        .toList(growable: false);
    if (targets.isEmpty) {
      return const ApiFailure(
        NetworkFailure('No selected devices are currently online.'),
      );
    }

    // Stream to each target peer concurrently in parallel.
    await Future.wait(
      targets.map(
        (peerId) => isServerMode
            ? _sendBatchAsServer(files, peerId)
            : _sendBatchAsClient(files, peerId, backupRuleId: backupRuleId),
      ),
    );
    return ApiSuccess(files.length * targets.length);
  }

  /// Server mode (PC → Phone): registers single-use download tickets and sends
  /// a `transfer.offer` (`direction: "download"`).
  Future<void> _sendBatchAsServer(
    List<PickedFileItem> files,
    String peerDeviceId,
  ) async {
    final batchId = _uuid.v4();
    final peerName = _transport.resolvePeerName(peerDeviceId) ?? peerDeviceId;
    final offerFiles = <Map<String, Object?>>[];

    for (final file in files) {
      final fileId = _uuid.v4();
      final ticket = HmacVerifier.generateNonce(byteLength: 24);
      _serverBridge.registerDownloadTicket(
        ticket: ticket,
        batchId: batchId,
        fileId: fileId,
        allowedDeviceId: peerDeviceId,
        localFilePath: file.path,
        fileName: file.name,
        sizeBytes: file.sizeBytes,
      );

      _upsertTransfer(
        TransferItem(
          batchId: batchId,
          fileId: fileId,
          fileName: file.name,
          sizeBytes: file.sizeBytes,
          bytesTransferred: 0,
          speedBps: 0,
          mimeType: file.mimeType,
          direction: TransferDirection.outgoing,
          status: TransferStatus.awaitingAccept,
          peerDeviceId: peerDeviceId,
          peerDeviceName: peerName,
          startedAt: _now(),
        ),
      );

      offerFiles.add({
        'transferId': fileId,
        'fileId': fileId,
        'fileName': file.name,
        'name': file.name,
        'sizeBytes': file.sizeBytes,
        'mimeType': file.mimeType,
        'downloadTicket': ticket,
        'ticket': ticket,
      });
    }

    final sent = _transport.sendToPeer(
      peerDeviceId,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventTransferOffer,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'batchId': batchId,
          'direction': 'download',
          'files': offerFiles,
        },
      ),
    );
    if (!sent) {
      await _serverBridge.cancelTransfer(batchId: batchId);
      _markBatchStatus(
        batchId: batchId,
        peerDeviceId: peerDeviceId,
        status: TransferStatus.failed,
        errorMessage: 'Peer disconnected before offer could be delivered.',
      );
    }
  }

  /// Client mode (Phone → PC): sends `transfer.offer` (`direction: "upload"`),
  /// waits for `transfer.accept`, then streams each file over pinned TLS.
  Future<void> _sendBatchAsClient(
    List<PickedFileItem> files,
    String peerDeviceId, {
    String? backupRuleId,
  }) async {
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (_disposed) return;
    if (endpoint == null) return;

    final batchId = _uuid.v4();
    final batchFiles = <({String fileId, PickedFileItem file})>[];
    final offerFiles = <Map<String, Object?>>[];

    for (final file in files) {
      final fileId = _uuid.v4();
      batchFiles.add((fileId: fileId, file: file));
      offerFiles.add({
        'transferId': fileId,
        'fileId': fileId,
        'fileName': file.name,
        'name': file.name,
        'sizeBytes': file.sizeBytes,
        'mimeType': file.mimeType,
      });
      _upsertTransfer(
        TransferItem(
          batchId: batchId,
          fileId: fileId,
          fileName: file.name,
          sizeBytes: file.sizeBytes,
          bytesTransferred: 0,
          speedBps: 0,
          mimeType: file.mimeType,
          direction: TransferDirection.outgoing,
          status: TransferStatus.awaitingAccept,
          peerDeviceId: peerDeviceId,
          peerDeviceName: endpoint.deviceName,
          startedAt: _now(),
        ),
      );
    }

    final pending = _PendingUploadBatch(
      batchId: batchId,
      peerDeviceId: peerDeviceId,
      files: batchFiles,
    );
    _pendingUploads[batchId] = pending;

    final sent = _transport.sendToPeer(
      peerDeviceId,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventTransferOffer,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'batchId': batchId,
          'direction': 'upload',
          'files': offerFiles,
          if (backupRuleId != null && backupRuleId.isNotEmpty)
            'backupRuleId': backupRuleId,
        },
      ),
    );
    if (!sent) {
      _pendingUploads.remove(batchId);
      _markBatchStatus(
        batchId: batchId,
        peerDeviceId: peerDeviceId,
        status: TransferStatus.failed,
        errorMessage: 'Device is offline.',
      );
      return;
    }

    bool accepted;
    try {
      accepted = await pending.acceptCompleter.future.timeout(
        _offerAcceptTimeout,
      );
    } on TimeoutException {
      _pendingUploads.remove(batchId);
      _markBatchStatus(
        batchId: batchId,
        peerDeviceId: peerDeviceId,
        status: TransferStatus.failed,
        errorMessage: 'Timed out waiting for device to accept.',
      );
      return;
    }

    _pendingUploads.remove(batchId);
    if (!accepted || pending.cancelled || _disposed) {
      _markBatchStatus(
        batchId: batchId,
        peerDeviceId: peerDeviceId,
        status: TransferStatus.cancelled,
      );
      return;
    }

    final localDeviceId = await _connectionProvider.getLocalDeviceId();
    for (final entry in batchFiles) {
      if (_disposed ||
          pending.cancelled ||
          _isCancelled(batchId, peerDeviceId, entry.fileId)) {
        _markItemCancelled(batchId, peerDeviceId, entry.fileId);
        continue;
      }
      await _uploadSingleFile(
        batchId: batchId,
        fileId: entry.fileId,
        file: entry.file,
        endpoint: endpoint,
        localDeviceId: localDeviceId,
      );
    }
  }

  Future<void> _uploadSingleFile({
    required String batchId,
    required String fileId,
    required PickedFileItem file,
    required PeerHttpsEndpoint endpoint,
    required String localDeviceId,
  }) async {
    final key = '$batchId:${endpoint.deviceId}:$fileId';
    final client = _certificateService.createPinnedHttpClient(
      endpoint.certFingerprint,
    );
    _activeHttpClients[key] = client;

    _updateTransfer(
      key,
      (item) => item.copyWith(status: TransferStatus.transferring),
    );

    final startedAt = _now();
    var lastEmitAt = startedAt;
    var sentBytes = 0;

    try {
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeFilesUpload,
        queryParameters: {'batchId': batchId, 'fileId': fileId},
      );

      final request = await client.postUrl(uri);
      request.bufferOutput = false;
      request.headers.set(ProtocolConstants.headerDeviceId, localDeviceId);
      request.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      request.headers.contentType = ContentType.binary;
      request.contentLength = file.sizeBytes;

      final sourceStream = File(file.path).openRead().map((chunk) {
        if (_isCancelled(batchId, endpoint.deviceId, fileId) || _disposed) {
          throw const HttpException('Transfer cancelled.');
        }
        sentBytes += chunk.length;
        final now = _now();
        if (now.difference(lastEmitAt) >= _progressThrottle) {
          lastEmitAt = now;
          final elapsedMs = now.difference(startedAt).inMilliseconds;
          final speed = elapsedMs > 0 ? (sentBytes * 1000.0) / elapsedMs : 0.0;
          _updateTransfer(
            key,
            (item) => item.copyWith(
              bytesTransferred: sentBytes,
              speedBps: speed,
            ),
          );
        }
        return chunk;
      });

      await request.addStream(sourceStream);
      final response = await request.close();
      final body = await utf8.decodeStream(response);

      if (_isCancelled(batchId, endpoint.deviceId, fileId) || _disposed) {
        _markItemCancelled(batchId, endpoint.deviceId, fileId);
        return;
      }

      if (response.statusCode != 200) {
        String errMsg = 'Upload failed (HTTP ${response.statusCode}).';
        try {
          final json = jsonDecode(body);
          if (json is Map<String, dynamic> && json['error'] is String) {
            errMsg = json['error'] as String;
          }
        } catch (_) {}
        _updateTransfer(
          key,
          (item) => item.copyWith(
            status: TransferStatus.failed,
            errorMessage: () => errMsg,
          ),
        );
        return;
      }

      String? sha256Hex;
      try {
        final json = jsonDecode(body);
        if (json is Map<String, dynamic> && json['sha256'] is String) {
          sha256Hex = json['sha256'] as String;
        }
      } catch (_) {}

      final elapsedMs = _now().difference(startedAt).inMilliseconds;
      final speed = elapsedMs > 0
          ? (sentBytes * 1000.0) / elapsedMs
          : sentBytes.toDouble();

      _updateTransfer(
        key,
        (item) => item.copyWith(
          bytesTransferred: file.sizeBytes,
          speedBps: speed,
          status: TransferStatus.completed,
          sha256Hex: () => sha256Hex,
          completedAt: () => _now(),
        ),
      );
    } catch (e) {
      if (_isCancelled(batchId, endpoint.deviceId, fileId) || _disposed) {
        _markItemCancelled(batchId, endpoint.deviceId, fileId);
      } else {
        _updateTransfer(
          key,
          (item) => item.copyWith(
            status: TransferStatus.failed,
            speedBps: 0,
            errorMessage: () => 'Transfer error: $e',
          ),
        );
      }
    } finally {
      _activeHttpClients.remove(key);
      client.close(force: true);
    }
  }

  @override
  Future<ApiResult<void>> acceptIncomingOffer(String batchId) async {
    final offer = _incomingOffers.remove(batchId);
    if (offer == null) {
      return const ApiFailure(
        ValidationFailure('Transfer offer is no longer available.'),
      );
    }
    _emitOffers();

    if (offer.transportMode == 'upload') {
      // Server mode (PC receiving uploads from Phone)
      try {
        await Directory(_downloadDirectory).create(recursive: true);
      } catch (e) {
        return ApiFailure(
          PlatformFailure('Cannot create download folder: $e'),
        );
      }

      for (final file in offer.files) {
        _serverBridge.authorizeUpload(
          batchId: offer.batchId,
          fileId: file.fileId,
          allowedDeviceId: offer.peerDeviceId,
          fileName: file.name,
          expectedSizeBytes: file.sizeBytes,
          downloadRoot: _downloadDirectory,
        );
        _upsertTransfer(
          TransferItem(
            batchId: offer.batchId,
            fileId: file.fileId,
            fileName: file.name,
            sizeBytes: file.sizeBytes,
            bytesTransferred: 0,
            speedBps: 0,
            mimeType: file.mimeType,
            direction: TransferDirection.incoming,
            status: TransferStatus.transferring,
            peerDeviceId: offer.peerDeviceId,
            peerDeviceName: offer.peerDeviceName,
            startedAt: _now(),
          ),
        );
      }

      _transport.sendToPeer(
        offer.peerDeviceId,
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventTransferAccept,
          ts: _now().millisecondsSinceEpoch,
          payload: {
            'batchId': offer.batchId,
            'accepted': true,
            'transferIds': [for (final f in offer.files) f.fileId],
          },
        ),
      );
      return const ApiSuccess(null);
    }

    // Client mode (Phone downloading ticketed files from PC)
    final endpoint = await _connectionProvider.resolveEndpoint(
      offer.peerDeviceId,
    );
    if (_disposed) return const ApiSuccess(null);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Sender device is not paired.'));
    }

    _transport.sendToPeer(
      offer.peerDeviceId,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventTransferAccept,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'batchId': offer.batchId,
          'accepted': true,
          'transferIds': [for (final f in offer.files) f.fileId],
        },
      ),
    );

    final localDeviceId = await _connectionProvider.getLocalDeviceId();
    for (final file in offer.files) {
      _upsertTransfer(
        TransferItem(
          batchId: offer.batchId,
          fileId: file.fileId,
          fileName: file.name,
          sizeBytes: file.sizeBytes,
          bytesTransferred: 0,
          speedBps: 0,
          mimeType: file.mimeType,
          direction: TransferDirection.incoming,
          status: TransferStatus.transferring,
          peerDeviceId: offer.peerDeviceId,
          peerDeviceName: offer.peerDeviceName,
          startedAt: _now(),
        ),
      );
    }

    unawaited(() async {
      for (final file in offer.files) {
        if (_disposed ||
            _isCancelled(offer.batchId, offer.peerDeviceId, file.fileId)) {
          _markItemCancelled(offer.batchId, offer.peerDeviceId, file.fileId);
          continue;
        }
        await _downloadSingleFile(
          batchId: offer.batchId,
          file: file,
          endpoint: endpoint,
          localDeviceId: localDeviceId,
        );
      }
    }());
    return const ApiSuccess(null);
  }

  Future<void> _downloadSingleFile({
    required String batchId,
    required OfferedFileMeta file,
    required PeerHttpsEndpoint endpoint,
    required String localDeviceId,
  }) async {
    final key = '$batchId:${endpoint.deviceId}:${file.fileId}';
    final ticket = file.downloadTicket;
    if (ticket == null || ticket.isEmpty) {
      _updateTransfer(
        key,
        (item) => item.copyWith(
          status: TransferStatus.failed,
          errorMessage: () => 'Missing download ticket.',
        ),
      );
      return;
    }

    SafeFileTarget safeTarget;
    try {
      await Directory(_downloadDirectory).create(recursive: true);
      safeTarget = PathSanitizer.resolveSafeTargetPath(
        downloadRoot: _downloadDirectory,
        rawName: file.name,
      );
    } catch (e) {
      _updateTransfer(
        key,
        (item) => item.copyWith(
          status: TransferStatus.failed,
          errorMessage: () => 'Invalid destination path: $e',
        ),
      );
      return;
    }

    final client = _certificateService.createPinnedHttpClient(
      endpoint.certFingerprint,
    );
    _activeHttpClients[key] = client;
    final partFile = File(safeTarget.partPath);
    IOSink? sink;

    final startedAt = _now();
    var lastEmitAt = startedAt;
    var receivedBytes = 0;

    try {
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: '${ProtocolConstants.routeFilesDownloadPrefix}$ticket',
      );
      final request = await client.getUrl(uri);
      request.headers.set(ProtocolConstants.headerDeviceId, localDeviceId);
      request.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      final response = await request.close();
      if (response.statusCode != 200) {
        await response.drain<void>();
        _updateTransfer(
          key,
          (item) => item.copyWith(
            status: TransferStatus.failed,
            errorMessage: () => 'Download rejected (HTTP ${response.statusCode}).',
          ),
        );
        return;
      }

      sink = partFile.openWrite();
      final digestOut = _SingleDigestSink();
      final hashIn = sha256.startChunkedConversion(digestOut);

      await for (final chunk in response) {
        if (_disposed ||
            _isCancelled(batchId, endpoint.deviceId, file.fileId)) {
          throw const HttpException('Transfer cancelled.');
        }
        receivedBytes += chunk.length;
        if (receivedBytes > file.sizeBytes) {
          throw const HttpException('Received more bytes than declared.');
        }
        hashIn.add(chunk);
        sink.add(chunk);

        final now = _now();
        if (now.difference(lastEmitAt) >= _progressThrottle) {
          lastEmitAt = now;
          final elapsedMs = now.difference(startedAt).inMilliseconds;
          final speed = elapsedMs > 0
              ? (receivedBytes * 1000.0) / elapsedMs
              : 0.0;
          _updateTransfer(
            key,
            (item) => item.copyWith(
              bytesTransferred: receivedBytes,
              speedBps: speed,
            ),
          );
          _transport.sendToPeer(
            endpoint.deviceId,
            WireEnvelope(
              id: _uuid.v4(),
              type: ProtocolConstants.eventTransferProgress,
              ts: now.millisecondsSinceEpoch,
              payload: {
                'batchId': batchId,
                'transferId': file.fileId,
                'fileId': file.fileId,
                'bytesTransferred': receivedBytes,
                'bytesSent': receivedBytes,
                'totalBytes': file.sizeBytes,
                'speedBps': speed,
                'status': 'transferring',
              },
            ),
          );
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;
      hashIn.close();

      if (receivedBytes != file.sizeBytes) {
        throw HttpException(
          'Download truncated ($receivedBytes / ${file.sizeBytes} bytes).',
        );
      }

      await partFile.rename(safeTarget.targetPath);
      final elapsedMs = _now().difference(startedAt).inMilliseconds;
      final speed = elapsedMs > 0
          ? (receivedBytes * 1000.0) / elapsedMs
          : receivedBytes.toDouble();

      _updateTransfer(
        key,
        (item) => item.copyWith(
          fileName: safeTarget.fileName,
          bytesTransferred: receivedBytes,
          speedBps: speed,
          status: TransferStatus.completed,
          savedPath: () => safeTarget.targetPath,
          sha256Hex: () => digestOut.value.toString().toLowerCase(),
          completedAt: () => _now(),
        ),
      );
      _transport.sendToPeer(
        endpoint.deviceId,
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventTransferProgress,
          ts: _now().millisecondsSinceEpoch,
          payload: {
            'batchId': batchId,
            'transferId': file.fileId,
            'fileId': file.fileId,
            'bytesTransferred': receivedBytes,
            'bytesSent': receivedBytes,
            'totalBytes': file.sizeBytes,
            'speedBps': speed,
            'status': 'completed',
          },
        ),
      );
    } catch (e) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (partFile.existsSync()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      if (_isCancelled(batchId, endpoint.deviceId, file.fileId) || _disposed) {
        _markItemCancelled(batchId, endpoint.deviceId, file.fileId);
      } else {
        _updateTransfer(
          key,
          (item) => item.copyWith(
            status: TransferStatus.failed,
            speedBps: 0,
            errorMessage: () => 'Download error: $e',
          ),
        );
      }
    } finally {
      _activeHttpClients.remove(key);
      client.close(force: true);
    }
  }

  @override
  Future<ApiResult<void>> declineIncomingOffer(String batchId) async {
    final offer = _incomingOffers.remove(batchId);
    if (offer == null) return const ApiSuccess(null);
    _emitOffers();
    _transport.sendToPeer(
      offer.peerDeviceId,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventTransferCancel,
        ts: _now().millisecondsSinceEpoch,
        payload: {'batchId': offer.batchId},
      ),
    );
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> cancelTransfer({
    required String batchId,
    required String peerDeviceId,
    String? fileId,
  }) async {
    if (fileId != null) {
      _cancelledKeys.add('$batchId:$peerDeviceId:$fileId');
    } else {
      for (final item in _transfers) {
        if (item.batchId == batchId && item.peerDeviceId == peerDeviceId) {
          _cancelledKeys.add(item.transferKey);
        }
      }
    }

    final pending = _pendingUploads[batchId];
    if (pending != null && pending.peerDeviceId == peerDeviceId) {
      pending.cancelled = true;
      if (!pending.acceptCompleter.isCompleted) {
        pending.acceptCompleter.complete(false);
      }
    }

    final matchingClients = _activeHttpClients.entries
        .where(
          (e) =>
              e.key.startsWith('$batchId:$peerDeviceId:') &&
              (fileId == null || e.key.endsWith(':$fileId')),
        )
        .toList(growable: false);
    for (final entry in matchingClients) {
      _activeHttpClients.remove(entry.key);
      entry.value.close(force: true);
    }

    await _serverBridge.cancelTransfer(batchId: batchId, fileId: fileId);

    _transport.sendToPeer(
      peerDeviceId,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventTransferCancel,
        ts: _now().millisecondsSinceEpoch,
        payload: {
          'batchId': batchId,
          'transferId': ?fileId,
          'fileId': ?fileId,
        },
      ),
    );

    if (fileId != null) {
      _markItemCancelled(batchId, peerDeviceId, fileId);
    } else {
      _markBatchStatus(
        batchId: batchId,
        peerDeviceId: peerDeviceId,
        status: TransferStatus.cancelled,
      );
    }
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<String>> changeDownloadDirectory() async {
    try {
      final picked = await _platformService.pickDownloadDirectory();
      if (_disposed) {
        return const ApiFailure(PlatformFailure('Transfer service disposed.'));
      }
      if (picked == null || picked.trim().isEmpty) {
        return ApiSuccess(_downloadDirectory);
      }
      await _prefsDataSource.saveDownloadDirectory(picked);
      _downloadDirectory = picked;
      _emitDownloadDir();
      return ApiSuccess(picked);
    } catch (e) {
      return ApiFailure(
        PlatformFailure('Failed to update download folder: $e'),
      );
    }
  }

  @override
  Future<ApiResult<void>> openTransferredFile(String filePath) async {
    try {
      final ok = await _platformService.openFile(filePath);
      if (!ok) {
        return const ApiFailure(
          PlatformFailure('Unable to open file on this device.'),
        );
      }
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(PlatformFailure('Failed to open file: $e'));
    }
  }

  @override
  Future<ApiResult<void>> showTransferredInFolder(String filePath) async {
    try {
      final ok = await _platformService.showInFolder(filePath);
      if (!ok) {
        return const ApiFailure(PlatformFailure('Unable to open folder.'));
      }
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(PlatformFailure('Failed to open folder: $e'));
    }
  }

  @override
  void clearCompleted() {
    _transfers.removeWhere((item) => !item.isActive);
    _emitTransfers();
  }

  void _handleIncoming(IncomingPeerEnvelope incoming) {
    if (_disposed) return;
    switch (incoming.envelope.type) {
      case ProtocolConstants.eventTransferOffer:
        _handleIncomingOffer(incoming);
      case ProtocolConstants.eventTransferAccept:
        final batchId = incoming.envelope.payload['batchId'];
        if (batchId is String) {
          final pending = _pendingUploads[batchId];
          if (pending != null &&
              pending.peerDeviceId == incoming.peerDeviceId &&
              !pending.acceptCompleter.isCompleted) {
            final accepted = incoming.envelope.payload['accepted'];
            if (accepted == false) {
              pending.cancelled = true;
              pending.acceptCompleter.complete(false);
            } else {
              pending.acceptCompleter.complete(true);
            }
          }
        }
      case ProtocolConstants.eventTransferCancel:
        unawaited(_handleIncomingCancel(incoming));
      case ProtocolConstants.eventTransferProgress:
        _handleIncomingProgress(incoming);
      default:
        break;
    }
  }

  void _handleIncomingOffer(IncomingPeerEnvelope incoming) {
    final payload = incoming.envelope.payload;
    final batchId = payload['batchId'];
    final rawDirection = payload['direction'];
    final rawFiles = payload['files'];
    if (batchId is! String ||
        batchId.isEmpty ||
        rawFiles is! List ||
        rawFiles.isEmpty) {
      return;
    }

    final files = <OfferedFileMeta>[];
    var hasTicket = false;
    for (final raw in rawFiles) {
      if (raw is! Map) continue;
      final fileId = raw['transferId'] ?? raw['fileId'];
      final name = raw['fileName'] ?? raw['name'];
      final sizeBytes = raw['sizeBytes'];
      final mimeType = raw['mimeType'];
      final ticket = raw['downloadTicket'] ?? raw['ticket'];
      if (fileId is! String ||
          fileId.isEmpty ||
          name is! String ||
          name.isEmpty ||
          sizeBytes is! num ||
          sizeBytes < 0) {
        continue;
      }
      final parsedTicket = ticket is String && ticket.isNotEmpty ? ticket : null;
      if (parsedTicket != null) hasTicket = true;
      files.add(
        OfferedFileMeta(
          fileId: fileId,
          name: name,
          sizeBytes: sizeBytes.toInt(),
          mimeType: mimeType is String && mimeType.isNotEmpty
              ? mimeType
              : ByteFormatter.inferMimeTypeFromName(name),
          downloadTicket: parsedTicket,
        ),
      );
    }
    if (files.isEmpty) return;

    final resolvedDirection =
        (rawDirection == 'upload' || rawDirection == 'download')
        ? rawDirection as String
        : (hasTicket ? 'download' : 'upload');

    final offer = IncomingTransferOffer(
      batchId: batchId,
      peerDeviceId: incoming.peerDeviceId,
      peerDeviceName:
          _transport.resolvePeerName(incoming.peerDeviceId) ??
          incoming.peerDeviceId,
      transportMode: resolvedDirection,
      files: List<OfferedFileMeta>.unmodifiable(files),
      receivedAt: _now(),
    );

    _incomingOffers[batchId] = offer;
    _emitOffers();

    if (autoAcceptIncoming) {
      unawaited(acceptIncomingOffer(batchId));
    }
  }

  Future<void> _handleIncomingCancel(IncomingPeerEnvelope incoming) async {
    final rawBatchId = incoming.envelope.payload['batchId'];
    final rawFileId =
        incoming.envelope.payload['transferId'] ??
        incoming.envelope.payload['fileId'];
    final parsedFileId = rawFileId is String && rawFileId.isNotEmpty
        ? rawFileId
        : null;
    String? batchId = rawBatchId is String && rawBatchId.isNotEmpty
        ? rawBatchId
        : null;

    if (batchId == null && parsedFileId != null) {
      for (final item in _transfers) {
        if (item.peerDeviceId == incoming.peerDeviceId &&
            item.fileId == parsedFileId) {
          batchId = item.batchId;
          break;
        }
      }
      if (batchId == null) {
        for (final offer in _incomingOffers.values) {
          if (offer.peerDeviceId == incoming.peerDeviceId &&
              offer.files.any((f) => f.fileId == parsedFileId)) {
            batchId = offer.batchId;
            break;
          }
        }
      }
    }
    if (batchId == null || batchId.isEmpty) return;

    if (_incomingOffers.remove(batchId) != null) {
      _emitOffers();
    }

    final pending = _pendingUploads[batchId];
    if (pending != null && pending.peerDeviceId == incoming.peerDeviceId) {
      pending.cancelled = true;
      if (!pending.acceptCompleter.isCompleted) {
        pending.acceptCompleter.complete(false);
      }
    }

    final matchingClients = _activeHttpClients.entries
        .where(
          (e) =>
              e.key.startsWith('$batchId:${incoming.peerDeviceId}:') &&
              (parsedFileId == null || e.key.endsWith(':$parsedFileId')),
        )
        .toList(growable: false);
    for (final entry in matchingClients) {
      _activeHttpClients.remove(entry.key);
      entry.value.close(force: true);
    }

    await _serverBridge.cancelTransfer(batchId: batchId, fileId: parsedFileId);
    if (parsedFileId != null) {
      _markItemCancelled(batchId, incoming.peerDeviceId, parsedFileId);
    } else {
      _markBatchStatus(
        batchId: batchId,
        peerDeviceId: incoming.peerDeviceId,
        status: TransferStatus.cancelled,
      );
    }
  }

  void _handleIncomingProgress(IncomingPeerEnvelope incoming) {
    final payload = incoming.envelope.payload;
    final rawBatchId = payload['batchId'];
    final rawFileId = payload['transferId'] ?? payload['fileId'];
    final rawBytes = payload['bytesTransferred'] ?? payload['bytesSent'];
    final speedBps = payload['speedBps'];
    final statusStr = payload['status'];
    if (rawFileId is! String || rawFileId.isEmpty || rawBytes is! num) return;

    final fileId = rawFileId;
    final bytesTransferred = rawBytes.toInt();
    String? batchId = rawBatchId is String && rawBatchId.isNotEmpty
        ? rawBatchId
        : null;
    if (batchId == null) {
      for (final item in _transfers) {
        if (item.peerDeviceId == incoming.peerDeviceId &&
            item.fileId == fileId) {
          batchId = item.batchId;
          break;
        }
      }
    }
    if (batchId == null) return;

    final key = '$batchId:${incoming.peerDeviceId}:$fileId';
    _updateTransfer(
      key,
      (item) {
        if (!item.isActive) return item;
        return switch (statusStr) {
          'completed' => item.copyWith(
            status: TransferStatus.completed,
            bytesTransferred: item.sizeBytes,
            speedBps: 0,
            completedAt: () => _now(),
          ),
          'cancelled' => item.copyWith(
            status: TransferStatus.cancelled,
            speedBps: 0,
          ),
          'failed' => item.copyWith(
            status: TransferStatus.failed,
            speedBps: 0,
          ),
          _ => item.copyWith(
            status: TransferStatus.transferring,
            bytesTransferred: bytesTransferred,
            speedBps: speedBps is num ? speedBps.toDouble() : item.speedBps,
          ),
        };
      },
    );
  }

  void _handleBridgeEvent(ServerTransferProgressEvent event) {
    if (_disposed) return;
    final key = '${event.batchId}:${event.peerDeviceId}:${event.fileId}';

    if (event.isCancelled) {
      _markItemCancelled(event.batchId, event.peerDeviceId, event.fileId);
      return;
    }
    if (event.errorMessage != null) {
      _updateTransfer(
        key,
        (item) => item.copyWith(
          status: TransferStatus.failed,
          speedBps: 0,
          errorMessage: () => event.errorMessage,
        ),
      );
      return;
    }
    if (event.isComplete) {
      _updateTransfer(
        key,
        (item) => item.copyWith(
          fileName: event.savedFileName ?? item.fileName,
          bytesTransferred: event.bytesTransferred,
          speedBps: event.speedBps,
          status: TransferStatus.completed,
          savedPath: () => event.savedPath ?? item.savedPath,
          sha256Hex: () => event.sha256Hex ?? item.sha256Hex,
          completedAt: () => _now(),
        ),
      );
      return;
    }
    _updateTransfer(
      key,
      (item) => item.copyWith(
        status: TransferStatus.transferring,
        bytesTransferred: event.bytesTransferred,
        speedBps: event.speedBps,
      ),
    );
  }

  bool _isCancelled(String batchId, String peerDeviceId, String fileId) =>
      _cancelledKeys.contains('$batchId:$peerDeviceId:$fileId');

  void _markItemCancelled(String batchId, String peerDeviceId, String fileId) {
    final key = '$batchId:$peerDeviceId:$fileId';
    _updateTransfer(
      key,
      (item) => item.status == TransferStatus.completed
          ? item
          : item.copyWith(status: TransferStatus.cancelled, speedBps: 0),
    );
  }

  void _markBatchStatus({
    required String batchId,
    required String peerDeviceId,
    required TransferStatus status,
    String? errorMessage,
  }) {
    var changed = false;
    for (var i = 0; i < _transfers.length; i++) {
      final item = _transfers[i];
      if (item.batchId == batchId &&
          item.peerDeviceId == peerDeviceId &&
          item.status != TransferStatus.completed) {
        _transfers[i] = item.copyWith(
          status: status,
          speedBps: 0,
          errorMessage: errorMessage != null ? () => errorMessage : null,
        );
        changed = true;
      }
    }
    if (changed) _emitTransfers();
  }

  void _upsertTransfer(TransferItem item) {
    if (_disposed) return;
    final idx = _transfers.indexWhere((t) => t.transferKey == item.transferKey);
    if (idx == -1) {
      _transfers.insert(0, item);
    } else {
      _transfers[idx] = item;
    }
    _emitTransfers();
  }

  void _updateTransfer(
    String transferKey,
    TransferItem Function(TransferItem item) transform,
  ) {
    if (_disposed) return;
    final idx = _transfers.indexWhere((t) => t.transferKey == transferKey);
    if (idx == -1) return;
    _transfers[idx] = transform(_transfers[idx]);
    _emitTransfers();
  }

  void _emitSharedFiles(SharedPayload payload) {
    if (!payload.hasFiles || _sharedFilesController.isClosed) return;
    _sharedFilesController.add(
      SharedFilesDraft(
        filePaths: payload.filePaths,
        receivedAt: payload.receivedAt,
      ),
    );
  }

  void _emitTransfers() {
    if (!_disposed && !_transfersController.isClosed) {
      _transfersController.add(currentTransfers);
    }
  }

  void _emitOffers() {
    if (!_disposed && !_offersController.isClosed) {
      _offersController.add(currentIncomingOffers);
    }
  }

  void _emitDownloadDir() {
    if (!_disposed && !_downloadDirController.isClosed) {
      _downloadDirController.add(_downloadDirectory);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _incomingSub?.cancel();
    await _bridgeSub?.cancel();
    await _shareSub?.cancel();
    _incomingSub = null;
    _bridgeSub = null;
    _shareSub = null;

    for (final pending in _pendingUploads.values) {
      pending.cancelled = true;
      if (!pending.acceptCompleter.isCompleted) {
        pending.acceptCompleter.complete(false);
      }
    }
    _pendingUploads.clear();

    final clients = _activeHttpClients.values.toList(growable: false);
    _activeHttpClients.clear();
    for (final client in clients) {
      client.close(force: true);
    }

    _incomingOffers.clear();
    _transfers.clear();
    _cancelledKeys.clear();

    if (!_transfersController.isClosed) await _transfersController.close();
    if (!_offersController.isClosed) await _offersController.close();
    if (!_downloadDirController.isClosed) await _downloadDirController.close();
    if (!_sharedFilesController.isClosed) await _sharedFilesController.close();
  }
}

final class _SingleDigestSink implements Sink<Digest> {
  Digest? _value;

  Digest get value => _value!;

  @override
  void add(Digest data) {
    _value = data;
  }

  @override
  void close() {}
}
