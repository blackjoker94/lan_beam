import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';

import '../protocol/protocol_constants.dart';
import '../security/path_sanitizer.dart';

/// Progress/completion/failure event emitted by [FileTransferServerBridge].
final class ServerTransferProgressEvent {
  final String batchId;
  final String fileId;
  final String peerDeviceId;
  final bool isUpload;
  final int bytesTransferred;
  final int totalBytes;
  final double speedBps;
  final String? savedPath;
  final String? savedFileName;
  final String? sha256Hex;
  final bool isComplete;
  final bool isCancelled;
  final String? errorMessage;

  const ServerTransferProgressEvent({
    required this.batchId,
    required this.fileId,
    required this.peerDeviceId,
    required this.isUpload,
    required this.bytesTransferred,
    required this.totalBytes,
    required this.speedBps,
    this.savedPath,
    this.savedFileName,
    this.sha256Hex,
    this.isComplete = false,
    this.isCancelled = false,
    this.errorMessage,
  });
}

final class _UploadSlot {
  final String batchId;
  final String fileId;
  final String allowedDeviceId;
  final String rawFileName;
  final int expectedSizeBytes;
  final String downloadRoot;
  final DateTime expiresAt;

  Completer<void>? activeDoneCompleter;
  bool consumed = false;
  bool cancelled = false;
  String? activePartPath;
  IOSink? activeSink;
  StreamSubscription<List<int>>? activeSub;

  _UploadSlot({
    required this.batchId,
    required this.fileId,
    required this.allowedDeviceId,
    required this.rawFileName,
    required this.expectedSizeBytes,
    required this.downloadRoot,
    required this.expiresAt,
  });

  String get key => '$batchId:$fileId';
}

final class _DownloadTicketSlot {
  final String ticket;
  final String batchId;
  final String fileId;
  final String allowedDeviceId;
  final String localFilePath;
  final String fileName;
  final int sizeBytes;
  final DateTime expiresAt;

  Completer<void>? activeDoneCompleter;
  bool consumed = false;
  bool cancelled = false;
  StreamController<List<int>>? activeController;
  StreamSubscription<List<int>>? activeSub;

  _DownloadTicketSlot({
    required this.ticket,
    required this.batchId,
    required this.fileId,
    required this.allowedDeviceId,
    required this.localFilePath,
    required this.fileName,
    required this.sizeBytes,
    required this.expiresAt,
  });
}

/// Zero-RAM-bloat streaming bridge attached to [LanHttpsServer] for:
/// - `POST /api/v1/files/upload?batchId=...&fileId=...`
/// - `GET /api/v1/files/download/<oneTimeTicket>`
///
/// Streams chunks directly between TLS sockets and disk (`File.openRead` /
/// `IOSink`), verifies exact byte counts and incremental SHA-256, uses
/// [PathSanitizer] for crash-safe `.lanbeam.part` atomic writes, and enforces
/// strict device binding & single-use ticket consumption.
final class FileTransferServerBridge {
  static const int _flushThresholdBytes = 1024 * 1024; // 1 MB
  static const Duration _progressThrottle = Duration(milliseconds: 120);

  final DateTime Function() _now;
  final Map<String, _UploadSlot> _uploadSlots = {};
  final Map<String, _DownloadTicketSlot> _downloadTickets = {};
  final Set<String> _consumedTickets = {};
  final StreamController<ServerTransferProgressEvent> _eventsController =
      StreamController<ServerTransferProgressEvent>.broadcast();

  bool _disposed = false;

  FileTransferServerBridge({this._now = DateTime.now});

  Stream<ServerTransferProgressEvent> get eventsStream =>
      _eventsController.stream;

  /// Authorizes an incoming upload slot for [allowedDeviceId].
  void authorizeUpload({
    required String batchId,
    required String fileId,
    required String allowedDeviceId,
    required String fileName,
    required int expectedSizeBytes,
    required String downloadRoot,
    Duration ttl = ProtocolConstants.transferUploadSlotTtl,
  }) {
    if (_disposed) return;
    final slot = _UploadSlot(
      batchId: batchId,
      fileId: fileId,
      allowedDeviceId: allowedDeviceId,
      rawFileName: fileName,
      expectedSizeBytes: expectedSizeBytes,
      downloadRoot: downloadRoot,
      expiresAt: _now().add(ttl),
    );
    _uploadSlots[slot.key] = slot;
  }

  /// Registers a single-use, device-bound download [ticket].
  void registerDownloadTicket({
    required String ticket,
    required String batchId,
    required String fileId,
    required String allowedDeviceId,
    required String localFilePath,
    required String fileName,
    required int sizeBytes,
    Duration ttl = ProtocolConstants.transferTicketTtl,
  }) {
    if (_disposed) return;
    _downloadTickets[ticket] = _DownloadTicketSlot(
      ticket: ticket,
      batchId: batchId,
      fileId: fileId,
      allowedDeviceId: allowedDeviceId,
      localFilePath: localFilePath,
      fileName: fileName,
      sizeBytes: sizeBytes,
      expiresAt: _now().add(ttl),
    );
  }

  /// Handles an authenticated streaming upload request.
  Future<Response> handleUpload(
    String authenticatedDeviceId,
    Request request,
  ) async {
    final batchId = request.url.queryParameters['batchId']?.trim();
    final fileId = request.url.queryParameters['fileId']?.trim();
    if (batchId == null ||
        batchId.isEmpty ||
        fileId == null ||
        fileId.isEmpty) {
      return _json(400, {'error': 'Missing batchId or fileId.'});
    }

    final slotKey = '$batchId:$fileId';
    final slot = _uploadSlots[slotKey];
    if (slot == null) {
      return _json(404, {'error': 'Upload slot not found.'});
    }
    if (slot.allowedDeviceId != authenticatedDeviceId) {
      return _json(403, {'error': 'Forbidden for this device.'});
    }
    if (slot.cancelled || _now().isAfter(slot.expiresAt) || slot.consumed) {
      _uploadSlots.remove(slotKey);
      return _json(403, {'error': 'Upload slot expired, cancelled, or used.'});
    }

    final rawLength = request.headers['content-length']?.trim();
    final contentLength = rawLength != null ? int.tryParse(rawLength) : null;
    if (contentLength == null || contentLength != slot.expectedSizeBytes) {
      _uploadSlots.remove(slotKey);
      return _json(400, {
        'error': 'Content-Length must match offered file size.',
      });
    }

    slot.consumed = true;

    SafeFileTarget safeTarget;
    try {
      await Directory(slot.downloadRoot).create(recursive: true);
      safeTarget = PathSanitizer.resolveSafeTargetPath(
        downloadRoot: slot.downloadRoot,
        rawName: slot.rawFileName,
      );
    } catch (e) {
      _uploadSlots.remove(slotKey);
      _emitError(slot, 'Invalid destination path: $e');
      return _json(400, {'error': 'Invalid file name.'});
    }

    final partFile = File(safeTarget.partPath);
    slot.activePartPath = safeTarget.partPath;

    IOSink sink;
    try {
      sink = partFile.openWrite();
      slot.activeSink = sink;
    } catch (e) {
      _uploadSlots.remove(slotKey);
      _emitError(slot, 'Cannot create temporary file: $e');
      return _json(500, {'error': 'Unable to create destination file.'});
    }

    final digestOutput = _SingleDigestSink();
    final hashInput = sha256.startChunkedConversion(digestOutput);
    final startedAt = _now();
    var lastEmitAt = startedAt;
    var receivedBytes = 0;
    var bytesSinceFlush = 0;
    var exceededSize = false;
    Object? streamError;

    final doneCompleter = Completer<void>();

    final sub = request.read().listen(
      (chunk) {
        if (slot.cancelled || _disposed) {
          if (!doneCompleter.isCompleted) doneCompleter.complete();
          return;
        }
        receivedBytes += chunk.length;
        if (receivedBytes > slot.expectedSizeBytes) {
          exceededSize = true;
          if (!doneCompleter.isCompleted) doneCompleter.complete();
          return;
        }

        hashInput.add(chunk);
        sink.add(chunk);
        bytesSinceFlush += chunk.length;

        final now = _now();
        if (now.difference(lastEmitAt) >= _progressThrottle) {
          lastEmitAt = now;
          final elapsedMs = now.difference(startedAt).inMilliseconds;
          final speedBps = elapsedMs > 0
              ? (receivedBytes * 1000.0) / elapsedMs
              : 0.0;
          _emit(
            ServerTransferProgressEvent(
              batchId: slot.batchId,
              fileId: slot.fileId,
              peerDeviceId: slot.allowedDeviceId,
              isUpload: true,
              bytesTransferred: receivedBytes,
              totalBytes: slot.expectedSizeBytes,
              speedBps: speedBps,
            ),
          );
        }

        if (bytesSinceFlush >= _flushThresholdBytes) {
          bytesSinceFlush = 0;
          final activeSub = slot.activeSub;
          activeSub?.pause();
          unawaited(
            sink.flush().whenComplete(() {
              if (!slot.cancelled && !_disposed) {
                activeSub?.resume();
              }
            }),
          );
        }
      },
      onError: (Object err) {
        streamError = err;
        if (!doneCompleter.isCompleted) doneCompleter.complete();
      },
      onDone: () {
        if (!doneCompleter.isCompleted) doneCompleter.complete();
      },
      cancelOnError: true,
    );

    slot.activeSub = sub;
    slot.activeDoneCompleter = doneCompleter;
    await doneCompleter.future;
    slot.activeDoneCompleter = null;
    final remainingSub = slot.activeSub;
    slot.activeSub = null;
    if (remainingSub != null) {
      unawaited(remainingSub.cancel());
    }

    if (exceededSize) {
      await _abortAndDeletePart(slot);
      _uploadSlots.remove(slotKey);
      _emitError(slot, 'Uploaded stream exceeded expected file size.');
      return _json(413, {'error': 'Payload exceeds expected file size.'});
    }

    if (slot.cancelled || _disposed) {
      await _abortAndDeletePart(slot);
      _uploadSlots.remove(slotKey);
      _emit(
        ServerTransferProgressEvent(
          batchId: slot.batchId,
          fileId: slot.fileId,
          peerDeviceId: slot.allowedDeviceId,
          isUpload: true,
          bytesTransferred: receivedBytes,
          totalBytes: slot.expectedSizeBytes,
          speedBps: 0,
          isCancelled: true,
        ),
      );
      return _json(499, {'error': 'Transfer cancelled.'});
    }

    if (streamError != null || receivedBytes != slot.expectedSizeBytes) {
      await _abortAndDeletePart(slot);
      _uploadSlots.remove(slotKey);
      final msg = streamError != null
          ? 'Upload interrupted: $streamError'
          : 'Upload truncated ($receivedBytes / ${slot.expectedSizeBytes} bytes).';
      _emitError(slot, msg);
      return _json(400, {'error': msg});
    }

    try {
      await sink.flush();
      await sink.close();
      slot.activeSink = null;

      hashInput.close();
      final sha256Hex = digestOutput.value.toString().toLowerCase();

      // Re-resolve safely if a concurrent file appeared at targetPath.
      var finalPath = safeTarget.targetPath;
      var savedName = safeTarget.fileName;
      if (File(finalPath).existsSync() || Directory(finalPath).existsSync()) {
        final fallback = PathSanitizer.resolveSafeTargetPath(
          downloadRoot: slot.downloadRoot,
          rawName: slot.rawFileName,
        );
        finalPath = fallback.targetPath;
        savedName = fallback.fileName;
      }

      await partFile.rename(finalPath);
      slot.activePartPath = null;
      _uploadSlots.remove(slotKey);

      final elapsedMs = _now().difference(startedAt).inMilliseconds;
      final speedBps = elapsedMs > 0
          ? (receivedBytes * 1000.0) / elapsedMs
          : receivedBytes.toDouble();

      _emit(
        ServerTransferProgressEvent(
          batchId: slot.batchId,
          fileId: slot.fileId,
          peerDeviceId: slot.allowedDeviceId,
          isUpload: true,
          bytesTransferred: receivedBytes,
          totalBytes: slot.expectedSizeBytes,
          speedBps: speedBps,
          savedPath: finalPath,
          savedFileName: savedName,
          sha256Hex: sha256Hex,
          isComplete: true,
        ),
      );

      return _json(200, {
        'ok': true,
        'fileId': slot.fileId,
        'savedName': savedName,
        'bytesReceived': receivedBytes,
        'sha256': sha256Hex,
      });
    } catch (e) {
      await _abortAndDeletePart(slot);
      _uploadSlots.remove(slotKey);
      _emitError(slot, 'Failed to finalize file: $e');
      return _json(500, {'error': 'Failed to finalize uploaded file.'});
    }
  }

  /// Handles an authenticated, single-use ticketed streaming download request.
  Future<Response> handleDownload(
    String authenticatedDeviceId,
    String ticket,
    Request request,
  ) async {
    final slot = _downloadTickets[ticket];
    if (slot == null) {
      if (_consumedTickets.contains(ticket)) {
        return _json(410, {'error': 'Download ticket expired or already used.'});
      }
      return _json(404, {'error': 'Download ticket not found.'});
    }
    if (slot.allowedDeviceId != authenticatedDeviceId) {
      return _json(403, {'error': 'Ticket not authorized for this device.'});
    }
    if (slot.consumed || slot.cancelled || _now().isAfter(slot.expiresAt)) {
      _downloadTickets.remove(ticket);
      _consumedTickets.add(ticket);
      return _json(410, {'error': 'Download ticket expired or already used.'});
    }

    // Strict single-use consumption BEFORE streaming starts.
    slot.consumed = true;
    _consumedTickets.add(ticket);
    final file = File(slot.localFilePath);
    if (!file.existsSync()) {
      _downloadTickets.remove(ticket);
      return _json(404, {'error': 'Source file no longer exists.'});
    }

    final startedAt = _now();
    var lastEmitAt = startedAt;
    var sentBytes = 0;
    final digestOutput = _SingleDigestSink();
    final hashInput = sha256.startChunkedConversion(digestOutput);

    final outController = StreamController<List<int>>();
    slot.activeController = outController;

    final fileSub = file.openRead().listen(
      (chunk) {
        if (slot.cancelled || _disposed) {
          unawaited(slot.activeSub?.cancel());
          if (!outController.isClosed) {
            outController.addError(const HttpException('Transfer cancelled.'));
            unawaited(outController.close());
          }
          return;
        }
        sentBytes += chunk.length;
        hashInput.add(chunk);
        outController.add(chunk);

        final now = _now();
        if (now.difference(lastEmitAt) >= _progressThrottle) {
          lastEmitAt = now;
          final elapsedMs = now.difference(startedAt).inMilliseconds;
          final speedBps = elapsedMs > 0
              ? (sentBytes * 1000.0) / elapsedMs
              : 0.0;
          _emit(
            ServerTransferProgressEvent(
              batchId: slot.batchId,
              fileId: slot.fileId,
              peerDeviceId: slot.allowedDeviceId,
              isUpload: false,
              bytesTransferred: sentBytes,
              totalBytes: slot.sizeBytes,
              speedBps: speedBps,
            ),
          );
        }
      },
      onError: (Object err) {
        if (!outController.isClosed) {
          outController.addError(err);
          unawaited(outController.close());
        }
        _downloadTickets.remove(ticket);
        _emit(
          ServerTransferProgressEvent(
            batchId: slot.batchId,
            fileId: slot.fileId,
            peerDeviceId: slot.allowedDeviceId,
            isUpload: false,
            bytesTransferred: sentBytes,
            totalBytes: slot.sizeBytes,
            speedBps: 0,
            errorMessage: 'Download stream error: $err',
          ),
        );
      },
      onDone: () {
        if (!outController.isClosed) {
          unawaited(outController.close());
        }
        _downloadTickets.remove(ticket);
        if (slot.cancelled || _disposed) {
          _emit(
            ServerTransferProgressEvent(
              batchId: slot.batchId,
              fileId: slot.fileId,
              peerDeviceId: slot.allowedDeviceId,
              isUpload: false,
              bytesTransferred: sentBytes,
              totalBytes: slot.sizeBytes,
              speedBps: 0,
              isCancelled: true,
            ),
          );
          return;
        }
        hashInput.close();
        final elapsedMs = _now().difference(startedAt).inMilliseconds;
        final speedBps = elapsedMs > 0
            ? (sentBytes * 1000.0) / elapsedMs
            : sentBytes.toDouble();
        _emit(
          ServerTransferProgressEvent(
            batchId: slot.batchId,
            fileId: slot.fileId,
            peerDeviceId: slot.allowedDeviceId,
            isUpload: false,
            bytesTransferred: sentBytes,
            totalBytes: slot.sizeBytes,
            speedBps: speedBps,
            sha256Hex: digestOutput.value.toString().toLowerCase(),
            isComplete: sentBytes == slot.sizeBytes,
          ),
        );
      },
      cancelOnError: true,
    );
    slot.activeSub = fileSub;

    outController.onCancel = () async {
      await fileSub.cancel();
      if (!slot.cancelled && sentBytes < slot.sizeBytes) {
        slot.cancelled = true;
        _downloadTickets.remove(ticket);
        _emit(
          ServerTransferProgressEvent(
            batchId: slot.batchId,
            fileId: slot.fileId,
            peerDeviceId: slot.allowedDeviceId,
            isUpload: false,
            bytesTransferred: sentBytes,
            totalBytes: slot.sizeBytes,
            speedBps: 0,
            isCancelled: true,
          ),
        );
      }
    };

    return Response.ok(
      outController.stream,
      headers: {
        'content-type': 'application/octet-stream',
        'content-length': '${slot.sizeBytes}',
        'cache-control': 'no-store',
      },
      context: const {'shelf.io.buffer_output': false},
    );
  }

  /// Cancels active/pending upload & download slots matching [batchId] (and
  /// optional [fileId]) and deletes any in-flight `.lanbeam.part` files.
  Future<void> cancelTransfer({
    required String batchId,
    String? fileId,
  }) async {
    final matchingUploads = _uploadSlots.values
        .where(
          (s) =>
              s.batchId == batchId && (fileId == null || s.fileId == fileId),
        )
        .toList(growable: false);
    for (final slot in matchingUploads) {
      slot.cancelled = true;
      final sub = slot.activeSub;
      slot.activeSub = null;
      final done = slot.activeDoneCompleter;
      slot.activeDoneCompleter = null;
      if (done != null && !done.isCompleted) {
        done.complete();
      }
      if (sub != null) {
        unawaited(sub.cancel());
      }
      await _abortAndDeletePart(slot);
      _uploadSlots.remove(slot.key);
    }

    final matchingDownloads = _downloadTickets.values
        .where(
          (s) =>
              s.batchId == batchId && (fileId == null || s.fileId == fileId),
        )
        .toList(growable: false);
    for (final slot in matchingDownloads) {
      slot.cancelled = true;
      await slot.activeSub?.cancel();
      slot.activeSub = null;
      final ctrl = slot.activeController;
      slot.activeController = null;
      if (ctrl != null && !ctrl.isClosed) {
        await ctrl.close();
      }
      _downloadTickets.remove(slot.ticket);
    }
  }

  Future<void> _abortAndDeletePart(_UploadSlot slot) async {
    final sink = slot.activeSink;
    slot.activeSink = null;
    if (sink != null) {
      try {
        await sink.close();
      } catch (_) {}
    }

    final partPath = slot.activePartPath;
    if (partPath != null) {
      try {
        final file = File(partPath);
        if (file.existsSync()) {
          await file.delete();
        }
        slot.activePartPath = null;
      } catch (_) {}
    }
  }

  void _emitError(_UploadSlot slot, String message) {
    _emit(
      ServerTransferProgressEvent(
        batchId: slot.batchId,
        fileId: slot.fileId,
        peerDeviceId: slot.allowedDeviceId,
        isUpload: true,
        bytesTransferred: 0,
        totalBytes: slot.expectedSizeBytes,
        speedBps: 0,
        errorMessage: message,
      ),
    );
  }

  void _emit(ServerTransferProgressEvent event) {
    if (!_disposed && !_eventsController.isClosed) {
      _eventsController.add(event);
    }
  }

  Response _json(int status, Map<String, Object?> body) => Response(
    status,
    body: jsonEncode(body),
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );

  Future<void> dispose() async {
    _disposed = true;
    final uploads = _uploadSlots.values.toList(growable: false);
    _uploadSlots.clear();
    for (final slot in uploads) {
      slot.cancelled = true;
      await slot.activeSub?.cancel();
      await _abortAndDeletePart(slot);
    }

    final downloads = _downloadTickets.values.toList(growable: false);
    _downloadTickets.clear();
    _consumedTickets.clear();
    for (final slot in downloads) {
      slot.cancelled = true;
      await slot.activeSub?.cancel();
      final ctrl = slot.activeController;
      if (ctrl != null && !ctrl.isClosed) {
        await ctrl.close();
      }
    }

    if (!_eventsController.isClosed) {
      await _eventsController.close();
    }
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
