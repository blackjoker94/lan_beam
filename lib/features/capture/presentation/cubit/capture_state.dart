import 'dart:typed_data';

import 'package:collection/collection.dart';

import '../../domain/entity/capture_models.dart';

sealed class CaptureState {
  const CaptureState();
}

final class CaptureIdle extends CaptureState {
  const CaptureIdle();
}

final class CaptureLoaded extends CaptureState {
  final String peerDeviceId;
  final List<RemoteDisplayInfo> displays;
  final String? selectedDisplayId;
  final Uint8List? latestFrameBytes;
  final String? latestSavedPath;
  final bool isPeeking;
  final bool isGrabbing;
  final bool micActive;
  final String? micTransport;
  final double micVuLevel;
  final bool pcAudioActive;
  final double pcAudioVuLevel;
  final double pcAudioGain;
  final bool camActive;
  final bool useFrontCamera;
  final int camFramesSent;
  final String? actionMessage;
  final String? actionError;

  const CaptureLoaded({
    required this.peerDeviceId,
    this.displays = const [],
    this.selectedDisplayId,
    this.latestFrameBytes,
    this.latestSavedPath,
    this.isPeeking = false,
    this.isGrabbing = false,
    this.micActive = false,
    this.micTransport,
    this.micVuLevel = 0.0,
    this.pcAudioActive = false,
    this.pcAudioVuLevel = 0.0,
    this.pcAudioGain = 1.0,
    this.camActive = false,
    this.useFrontCamera = false,
    this.camFramesSent = 0,
    this.actionMessage,
    this.actionError,
  });

  CaptureLoaded copyWith({
    String? peerDeviceId,
    List<RemoteDisplayInfo>? displays,
    String? selectedDisplayId,
    Uint8List? latestFrameBytes,
    String? latestSavedPath,
    bool? isPeeking,
    bool? isGrabbing,
    bool? micActive,
    String? micTransport,
    double? micVuLevel,
    bool? pcAudioActive,
    double? pcAudioVuLevel,
    double? pcAudioGain,
    bool? camActive,
    bool? useFrontCamera,
    int? camFramesSent,
    String? actionMessage,
    String? actionError,
    bool clearMessages = false,
  }) {
    return CaptureLoaded(
      peerDeviceId: peerDeviceId ?? this.peerDeviceId,
      displays: displays ?? this.displays,
      selectedDisplayId: selectedDisplayId ?? this.selectedDisplayId,
      latestFrameBytes: latestFrameBytes ?? this.latestFrameBytes,
      latestSavedPath: latestSavedPath ?? this.latestSavedPath,
      isPeeking: isPeeking ?? this.isPeeking,
      isGrabbing: isGrabbing ?? this.isGrabbing,
      micActive: micActive ?? this.micActive,
      micTransport: micTransport ?? this.micTransport,
      micVuLevel: micVuLevel ?? this.micVuLevel,
      pcAudioActive: pcAudioActive ?? this.pcAudioActive,
      pcAudioVuLevel: pcAudioVuLevel ?? this.pcAudioVuLevel,
      pcAudioGain: pcAudioGain ?? this.pcAudioGain,
      camActive: camActive ?? this.camActive,
      useFrontCamera: useFrontCamera ?? this.useFrontCamera,
      camFramesSent: camFramesSent ?? this.camFramesSent,
      actionMessage: clearMessages
          ? null
          : (actionMessage ?? this.actionMessage),
      actionError: clearMessages ? null : (actionError ?? this.actionError),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CaptureLoaded &&
          other.peerDeviceId == peerDeviceId &&
          const ListEquality<RemoteDisplayInfo>().equals(
            other.displays,
            displays,
          ) &&
          other.selectedDisplayId == selectedDisplayId &&
          identical(other.latestFrameBytes, latestFrameBytes) &&
          other.latestSavedPath == latestSavedPath &&
          other.isPeeking == isPeeking &&
          other.isGrabbing == isGrabbing &&
          other.micActive == micActive &&
          other.micTransport == micTransport &&
          other.micVuLevel == micVuLevel &&
          other.pcAudioActive == pcAudioActive &&
          other.pcAudioVuLevel == pcAudioVuLevel &&
          other.pcAudioGain == pcAudioGain &&
          other.camActive == camActive &&
          other.useFrontCamera == useFrontCamera &&
          other.camFramesSent == camFramesSent &&
          other.actionMessage == actionMessage &&
          other.actionError == actionError;

  @override
  int get hashCode => Object.hash(
    peerDeviceId,
    const ListEquality<RemoteDisplayInfo>().hash(displays),
    selectedDisplayId,
    latestFrameBytes?.length,
    latestSavedPath,
    isPeeking,
    isGrabbing,
    micActive,
    micTransport,
    micVuLevel,
    pcAudioActive,
    pcAudioVuLevel,
    pcAudioGain,
    camActive,
    useFrontCamera,
    camFramesSent,
    actionMessage,
    actionError,
  );
}
