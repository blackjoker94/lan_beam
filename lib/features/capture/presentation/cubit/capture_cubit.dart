import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../domain/entity/capture_models.dart';
import '../../domain/repo/capture_repo.dart';
import 'capture_state.dart';

class CaptureCubit extends Cubit<CaptureState> {
  final CaptureRepo _repo;
  StreamSubscription<Uint8List>? _peekSub;
  StreamSubscription<double>? _micVuSub;
  StreamSubscription<double>? _pcAudioVuSub;
  StreamSubscription<bool>? _pcAudioActiveSub;
  StreamSubscription<int>? _camSub;
  StreamSubscription<CaptureStreamStoppedEvent>? _stoppedSub;

  CaptureCubit(this._repo)
    : super(
        _repo.isPcAudioActive
            ? CaptureLoaded(
                peerDeviceId: _repo.activePcAudioPeerId ?? '',
                pcAudioActive: true,
              )
            : const CaptureIdle(),
      ) {
    _peekSub = _repo.peekFrameStream.listen((frame) {
      if (isClosed) return;
      final cur = state;
      if (cur is CaptureLoaded) {
        emit(cur.copyWith(latestFrameBytes: frame, isPeeking: true));
      }
    });
    _micVuSub = _repo.micVuLevelStream.listen((level) {
      if (isClosed) return;
      final cur = state;
      if (cur is CaptureLoaded && cur.micActive) {
        emit(cur.copyWith(micVuLevel: level));
      }
    });
    _pcAudioVuSub = _repo.pcAudioVuLevelStream.listen((level) {
      if (isClosed) return;
      final cur = state;
      if (cur is CaptureLoaded && cur.pcAudioActive) {
        emit(cur.copyWith(pcAudioVuLevel: level));
      }
    });
    _pcAudioActiveSub = _repo.pcAudioActiveStream.listen((active) {
      if (isClosed) return;
      final activePeer = _repo.activePcAudioPeerId;
      final cur = state;
      if (cur is CaptureLoaded) {
        final resolvedPeer =
            (cur.peerDeviceId.isEmpty && activePeer != null)
                ? activePeer
                : cur.peerDeviceId;
        if (cur.pcAudioActive != active || resolvedPeer != cur.peerDeviceId) {
          emit(
            cur.copyWith(
              peerDeviceId: resolvedPeer,
              pcAudioActive: active,
              pcAudioVuLevel: active ? cur.pcAudioVuLevel : 0.0,
            ),
          );
        }
      } else if (active) {
        emit(
          CaptureLoaded(
            peerDeviceId: activePeer ?? '',
            pcAudioActive: true,
          ),
        );
      }
    });
    _camSub = _repo.camFramesSentStream.listen((count) {
      if (isClosed) return;
      final cur = state;
      if (cur is CaptureLoaded && cur.camActive) {
        emit(cur.copyWith(camFramesSent: count));
      }
    });
    _stoppedSub = _repo.streamStoppedStream.listen((event) {
      if (isClosed) return;
      final cur = state;
      if (cur is! CaptureLoaded) return;
      final cleared = cur.copyWith(clearMessages: true);
      switch (event.kind) {
        case CaptureStreamKind.peek:
          emit(cleared.copyWith(isPeeking: false, actionMessage: event.reason));
        case CaptureStreamKind.mic:
          emit(
            cleared.copyWith(
              micActive: false,
              micVuLevel: 0.0,
              actionMessage: event.reason,
            ),
          );
        case CaptureStreamKind.cam:
          emit(cleared.copyWith(camActive: false, actionMessage: event.reason));
        case CaptureStreamKind.pcAudio:
          emit(
            cleared.copyWith(
              pcAudioActive: false,
              pcAudioVuLevel: 0.0,
              actionMessage: event.reason,
            ),
          );
      }
    });
  }

  /// Stops active captures and resets loaded display state when the user
  /// switches to a different paired PC.
  Future<void> syncActivePeer(String? peerDeviceId) async {
    final cur = state;
    if (cur is! CaptureLoaded) return;
    if (cur.peerDeviceId.isEmpty && peerDeviceId != null) {
      emit(cur.copyWith(peerDeviceId: peerDeviceId));
      return;
    }
    if (cur.peerDeviceId == peerDeviceId) return;
    if (cur.isPeeking) await _repo.stopScreenPeek();
    if (cur.pcAudioActive) await _repo.stopPcAudioListen();
    if (cur.micActive) await _repo.stopLanMic();
    if (cur.camActive) await _repo.stopLanCam();
    if (isClosed) return;
    emit(const CaptureIdle());
  }

  Future<void> loadDisplays(String peerDeviceId) async {
    final res = await _repo.listDisplays(peerDeviceId);
    if (isClosed) return;
    switch (res) {
      case ApiFailure(:final failure):
        final cur = state;
        if (cur is CaptureLoaded &&
            (cur.peerDeviceId == peerDeviceId || cur.peerDeviceId.isEmpty)) {
          emit(
            cur
                .copyWith(clearMessages: true)
                .copyWith(
                  peerDeviceId: peerDeviceId,
                  actionError: failure.message,
                ),
          );
        } else {
          emit(
            CaptureLoaded(
              peerDeviceId: peerDeviceId,
              actionError: failure.message,
            ),
          );
        }
      case ApiSuccess(:final data):
        final primary = data.where((d) => d.isPrimary).firstOrNull;
        final selected = primary?.id ?? data.firstOrNull?.id;
        final cur = state;
        if (cur is CaptureLoaded &&
            (cur.peerDeviceId == peerDeviceId || cur.peerDeviceId.isEmpty)) {
          emit(
            cur
                .copyWith(clearMessages: true)
                .copyWith(
                  peerDeviceId: peerDeviceId,
                  displays: data,
                  selectedDisplayId: selected,
                ),
          );
        } else {
          emit(
            CaptureLoaded(
              peerDeviceId: peerDeviceId,
              displays: data,
              selectedDisplayId: selected,
            ),
          );
        }
    }
  }

  void selectDisplay(String displayId) {
    final cur = state;
    if (cur is! CaptureLoaded) return;
    emit(cur.copyWith(selectedDisplayId: displayId, clearMessages: true));
  }

  Future<void> grabScreenshot(String peerDeviceId) async {
    final cur = state;
    final displayId = cur is CaptureLoaded ? cur.selectedDisplayId : null;
    if (cur is CaptureLoaded) {
      emit(cur.copyWith(isGrabbing: true, clearMessages: true));
    } else {
      emit(CaptureLoaded(peerDeviceId: peerDeviceId, isGrabbing: true));
    }

    final res = await _repo.grabScreenshot(
      peerDeviceId: peerDeviceId,
      displayId: displayId,
      maxWidth: ProtocolConstants.defaultScreenshotMaxWidth,
    );
    if (isClosed) return;
    final latest = state;
    final base = latest is CaptureLoaded
        ? latest
        : CaptureLoaded(peerDeviceId: peerDeviceId);
    switch (res) {
      case ApiFailure(:final failure):
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(isGrabbing: false, actionError: failure.message),
        );
      case ApiSuccess(:final data):
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(
                isGrabbing: false,
                latestFrameBytes: data.bytes,
                latestSavedPath: data.savedPath,
                actionMessage:
                    'Saved screenshot (${data.width}x${data.height})',
              ),
        );
    }
  }

  Future<void> togglePeek([String? peerDeviceId]) async {
    final cur = state;
    if (cur is CaptureLoaded && cur.isPeeking) {
      await _repo.stopScreenPeek();
      if (isClosed) return;
      final latest = state;
      if (latest is CaptureLoaded) {
        emit(
          latest
              .copyWith(clearMessages: true)
              .copyWith(isPeeking: false, actionMessage: 'Screen Peek stopped'),
        );
      }
      return;
    }

    if (peerDeviceId == null || peerDeviceId.isEmpty) return;
    final displayId = cur is CaptureLoaded ? cur.selectedDisplayId : null;
    final res = await _repo.startScreenPeek(
      peerDeviceId: peerDeviceId,
      displayId: displayId,
      fps: ProtocolConstants.defaultScreenPeekFps,
      maxWidth: ProtocolConstants.defaultPeekMaxWidth,
    );
    if (isClosed) return;
    final latest = state;
    final base = latest is CaptureLoaded
        ? latest
        : CaptureLoaded(peerDeviceId: peerDeviceId);
    switch (res) {
      case ApiFailure(:final failure):
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(isPeeking: false, actionError: failure.message),
        );
      case ApiSuccess():
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(
                isPeeking: true,
                actionMessage: 'Live Screen Peek active',
              ),
        );
    }
  }

  Future<void> toggleMic([String? peerDeviceId]) async {
    final cur = state;
    if (cur is CaptureLoaded && cur.micActive) {
      await _repo.stopLanMic();
      if (isClosed) return;
      final latest = state;
      if (latest is CaptureLoaded) {
        emit(
          latest
              .copyWith(clearMessages: true)
              .copyWith(
                micActive: false,
                micVuLevel: 0.0,
                actionMessage: 'LAN Mic stopped',
              ),
        );
      }
      return;
    }

    if (peerDeviceId == null || peerDeviceId.isEmpty) return;
    final res = await _repo.startLanMic(peerDeviceId);
    if (isClosed) return;
    final latest = state;
    final base = latest is CaptureLoaded
        ? latest
        : CaptureLoaded(peerDeviceId: peerDeviceId);
    switch (res) {
      case ApiFailure(:final failure):
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(micActive: false, actionError: failure.message),
        );
      case ApiSuccess(:final data):
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(
                micActive: true,
                micTransport: data,
                actionMessage: 'LAN Mic live ($data)',
              ),
        );
    }
  }

  Future<void> toggleCam([String? peerDeviceId]) async {
    final cur = state;
    if (cur is CaptureLoaded && cur.camActive) {
      await _repo.stopLanCam();
      if (isClosed) return;
      final latest = state;
      if (latest is CaptureLoaded) {
        emit(
          latest
              .copyWith(clearMessages: true)
              .copyWith(camActive: false, actionMessage: 'LAN Cam stopped'),
        );
      }
      return;
    }

    if (peerDeviceId == null || peerDeviceId.isEmpty) return;
    final useFront = cur is CaptureLoaded ? cur.useFrontCamera : false;
    final res = await _repo.startLanCam(
      peerDeviceId: peerDeviceId,
      useFrontCamera: useFront,
    );
    if (isClosed) return;
    final latest = state;
    final base = latest is CaptureLoaded
        ? latest
        : CaptureLoaded(peerDeviceId: peerDeviceId);
    switch (res) {
      case ApiFailure(:final failure):
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(camActive: false, actionError: failure.message),
        );
      case ApiSuccess():
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(
                camActive: true,
                camFramesSent: 0,
                actionMessage: 'LAN Cam streaming',
              ),
        );
    }
  }

  Future<void> flipCamera(String peerDeviceId) async {
    final cur = state;
    final nextFront = cur is CaptureLoaded ? !cur.useFrontCamera : true;
    final base = cur is CaptureLoaded
        ? cur
        : CaptureLoaded(peerDeviceId: peerDeviceId);
    emit(base.copyWith(useFrontCamera: nextFront, clearMessages: true));
    if (base.camActive) {
      final res = await _repo.startLanCam(
        peerDeviceId: peerDeviceId,
        useFrontCamera: nextFront,
      );
      if (isClosed) return;
      if (res is ApiFailure) {
        final latest = state;
        if (latest is CaptureLoaded) {
          emit(
            latest
                .copyWith(clearMessages: true)
                .copyWith(camActive: false, actionError: res.failure.message),
          );
        }
      }
    }
  }

  Future<void> togglePcAudioListen([String? peerDeviceId]) async {
    final cur = state;
    if (cur is CaptureLoaded && cur.pcAudioActive) {
      await _repo.stopPcAudioListen();
      if (isClosed) return;
      final latest = state;
      if (latest is CaptureLoaded) {
        emit(
          latest
              .copyWith(clearMessages: true)
              .copyWith(
                pcAudioActive: false,
                pcAudioVuLevel: 0.0,
                actionMessage: 'Private Listening stopped',
              ),
        );
      }
      return;
    }

    if (peerDeviceId == null || peerDeviceId.isEmpty) return;
    final res = await _repo.startPcAudioListen(peerDeviceId);
    if (isClosed) return;
    final latest = state;
    final base = latest is CaptureLoaded
        ? latest
        : CaptureLoaded(peerDeviceId: peerDeviceId);
    switch (res) {
      case ApiFailure(:final failure):
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(pcAudioActive: false, actionError: failure.message),
        );
      case ApiSuccess():
        emit(
          base
              .copyWith(clearMessages: true)
              .copyWith(
                pcAudioActive: true,
                actionMessage: 'Private Listening live (48 kHz Stereo)',
              ),
        );
    }
  }

  Future<void> setPcAudioGain(double gain, [String? peerDeviceId]) async {
    final clamped = gain.clamp(0.0, 1.0);
    await _repo.setPcAudioGain(clamped);
    if (isClosed) return;
    final cur = state;
    if (cur is CaptureLoaded) {
      emit(cur.copyWith(pcAudioGain: clamped));
    } else if (cur is CaptureIdle) {
      emit(
        CaptureLoaded(
          peerDeviceId: peerDeviceId ?? '',
          pcAudioGain: clamped,
        ),
      );
    }
  }

  Future<void> openLastScreenshot() async {
    final cur = state;
    if (cur is! CaptureLoaded || cur.latestSavedPath == null) return;
    final res = await _repo.openSavedScreenshot(cur.latestSavedPath!);
    if (isClosed) return;
    if (res is ApiFailure) {
      final latest = state;
      if (latest is CaptureLoaded) {
        emit(
          latest
              .copyWith(clearMessages: true)
              .copyWith(actionError: res.failure.message),
        );
      }
    }
  }

  @override
  Future<void> close() async {
    await _peekSub?.cancel();
    await _micVuSub?.cancel();
    await _pcAudioVuSub?.cancel();
    await _pcAudioActiveSub?.cancel();
    await _camSub?.cancel();
    await _stoppedSub?.cancel();
    await _repo.stopScreenPeek();
    await _repo.stopPcAudioListen();
    await _repo.stopLanMic();
    await _repo.stopLanCam();
    return super.close();
  }
}
