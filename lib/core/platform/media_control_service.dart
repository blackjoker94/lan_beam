import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import 'media_player_router.dart';
import 'windows_input_helpers.dart';

/// Current local PC media & master audio telemetry snapshot.
final class LocalMediaState {
  final int volumePercent;
  final bool isMuted;
  final String activePlayerName;
  final String activePlayerTitle;
  final MediaPlayerKind playerKind;

  const LocalMediaState({
    required this.volumePercent,
    required this.isMuted,
    required this.activePlayerName,
    required this.activePlayerTitle,
    required this.playerKind,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalMediaState &&
          other.volumePercent == volumePercent &&
          other.isMuted == isMuted &&
          other.activePlayerName == activePlayerName &&
          other.activePlayerTitle == activePlayerTitle &&
          other.playerKind == playerKind;

  @override
  int get hashCode => Object.hash(
    volumePercent,
    isMuted,
    activePlayerName,
    activePlayerTitle,
    playerKind,
  );
}

/// Platform abstraction for 3-tier universal media playback & Core Audio volume.
abstract interface class MediaControlService {
  Future<LocalMediaState> readMediaState();
  Future<LocalMediaState> executeCommand({
    required String action,
    int? value,
  });
}

/// No-op implementation used on Android and non-Windows runners.
final class NoopMediaControlService implements MediaControlService {
  const NoopMediaControlService();

  @override
  Future<LocalMediaState> readMediaState() async => const LocalMediaState(
    volumePercent: 0,
    isMuted: false,
    activePlayerName: 'System Audio',
    activePlayerTitle: 'No active player',
    playerKind: MediaPlayerKind.unknown,
  );

  @override
  Future<LocalMediaState> executeCommand({
    required String action,
    int? value,
  }) => readMediaState();
}

/// Minimal manual FFI vtable binding for `IAudioEndpointVolume`
/// (`{5CDF2C82-841E-4546-9722-0CF74078229A}`), which is not pre-generated
/// in `win32` v6.4.0.
final class _AudioEndpointVolumeBinding {
  static final GUID clsidMMDeviceEnumerator = GUID.fromComponents(
    0xBCDE0395,
    0xE52F,
    0x467C,
    .fromList(const [0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E]),
  );

  static final GUID iidAudioEndpointVolume = GUID.fromComponents(
    0x5CDF2C82,
    0x841E,
    0x4546,
    .fromList(const [0x97, 0x22, 0x0C, 0xF7, 0x40, 0x78, 0x22, 0x9A]),
  );

  // VTable indices from endpointvolume.h (IUnknown = 0..2):
  // 7  = SetMasterVolumeLevelScalar(float fLevel, LPCGUID pguidEventContext)
  // 9  = GetMasterVolumeLevelScalar(float *pfLevel)
  // 14 = SetMute(BOOL bMute, LPCGUID pguidEventContext)
  // 15 = GetMute(BOOL *pbMute)
  static int _setMasterVolumeScalar(VTablePointer self, double level) {
    final vtbl = self.value.cast<Pointer<Pointer<Void>>>();
    final fn = (vtbl + 7)
        .value
        .cast<
          NativeFunction<Int32 Function(VTablePointer, Float, Pointer<GUID>)>
        >()
        .asFunction<int Function(VTablePointer, double, Pointer<GUID>)>();
    return fn(self, level.clamp(0.0, 1.0), nullptr);
  }

  static int _getMasterVolumeScalar(
    VTablePointer self,
    Pointer<Float> outLevel,
  ) {
    final vtbl = self.value.cast<Pointer<Pointer<Void>>>();
    final fn = (vtbl + 9)
        .value
        .cast<NativeFunction<Int32 Function(VTablePointer, Pointer<Float>)>>()
        .asFunction<int Function(VTablePointer, Pointer<Float>)>();
    return fn(self, outLevel);
  }

  static int _setMute(VTablePointer self, int bMute) {
    final vtbl = self.value.cast<Pointer<Pointer<Void>>>();
    final fn = (vtbl + 14)
        .value
        .cast<
          NativeFunction<Int32 Function(VTablePointer, Int32, Pointer<GUID>)>
        >()
        .asFunction<int Function(VTablePointer, int, Pointer<GUID>)>();
    return fn(self, bMute, nullptr);
  }

  static int _getMute(VTablePointer self, Pointer<Int32> outMute) {
    final vtbl = self.value.cast<Pointer<Pointer<Void>>>();
    final fn = (vtbl + 15)
        .value
        .cast<NativeFunction<Int32 Function(VTablePointer, Pointer<Int32>)>>()
        .asFunction<int Function(VTablePointer, Pointer<Int32>)>();
    return fn(self, outMute);
  }

  static int _release(VTablePointer self) {
    final vtbl = self.value.cast<Pointer<Pointer<Void>>>();
    final fn = (vtbl + 2)
        .value
        .cast<NativeFunction<Uint32 Function(VTablePointer)>>()
        .asFunction<int Function(VTablePointer)>();
    return fn(self);
  }
}

/// Windows 3-tier universal media engine backed by `win32` v6:
/// - Tier 1: Global `SendInput` media keys (`Play/Pause`, `Next`, `Prev`).
/// - Tier 2: `EnumWindows` active player detection + background `WM_COMMAND`
///   for PotPlayer/MPC-HC/BE or targeted key chords for VLC/MPV/browsers.
/// - Tier 3: Windows Core Audio master volume & mute (`IAudioEndpointVolume`).
final class WindowsMediaControlService implements MediaControlService {
  static const int _wmCommand = 0x0111;
  static const int _rpcEChangedMode = -2147417850; // 0x80010106
  static const int _sOk = 0;
  static const int _sFalse = 1;

  int _cachedVolumePercent = 50;
  bool _cachedMuted = false;

  @override
  Future<LocalMediaState> readMediaState() async {
    if (!Platform.isWindows) {
      return const NoopMediaControlService().readMediaState();
    }

    final activePlayer = detectWindowsBestPlayerWindow();
    final audio = _readCoreAudioVolume();
    if (audio != null) {
      _cachedVolumePercent = audio.volumePercent;
      _cachedMuted = audio.isMuted;
    }

    return LocalMediaState(
      volumePercent: _cachedVolumePercent,
      isMuted: _cachedMuted,
      activePlayerName: activePlayer?.kind.displayName ?? 'System Audio',
      activePlayerTitle: activePlayer != null
          ? MediaPlayerRouter.cleanWindowTitle(
              activePlayer.title,
              activePlayer.kind,
            )
          : 'Ready for playback',
      playerKind: activePlayer?.kind ?? MediaPlayerKind.unknown,
    );
  }

  @override
  Future<LocalMediaState> executeCommand({
    required String action,
    int? value,
  }) async {
    if (!Platform.isWindows) {
      return const NoopMediaControlService().executeCommand(
        action: action,
        value: value,
      );
    }

    final activePlayer = detectWindowsBestPlayerWindow();
    final plan = MediaPlayerRouter.planCommand(
      action: action,
      value: value,
      activePlayer: activePlayer,
    );

    if (plan != null) {
      switch (plan) {
        case GlobalMediaKeyPlan(:final virtualKey):
          sendWindowsKeyChord(virtualKey);
        case WindowCommandPlan(:final hwnd, :final commandId):
          PostMessage(
            HWND(Pointer<Void>.fromAddress(hwnd)),
            _wmCommand,
            WPARAM(commandId),
            const LPARAM(0),
          );
        case WindowKeyChordPlan(
          :final targetHwnd,
          :final virtualKey,
          :final modifierKeys,
        ):
          if (targetHwnd != null) {
            SetForegroundWindow(HWND(Pointer<Void>.fromAddress(targetHwnd)));
          }
          sendWindowsKeyChord(virtualKey, modifiers: modifierKeys);
        case VolumeSetPlan(:final volumePercent):
          final ok = _writeCoreAudioVolume(volumePercent: volumePercent);
          if (ok) {
            _cachedVolumePercent = volumePercent;
            if (volumePercent > 0) _cachedMuted = false;
          }
        case MuteTogglePlan():
          final current = _readCoreAudioVolume();
          final nextMuted = !(current?.isMuted ?? _cachedMuted);
          final ok = _writeCoreAudioMute(nextMuted);
          if (ok) {
            _cachedMuted = nextMuted;
          } else {
            sendWindowsKeyChord(MediaPlayerRouter.vkVolumeMute);
            _cachedMuted = nextMuted;
          }
      }
    }

    return readMediaState();
  }

  ({int volumePercent, bool isMuted})? _readCoreAudioVolume() {
    return _withAudioEndpointVolume((endpoint) {
      return using((arena) {
        final volPtr = arena<Float>();
        final mutePtr = arena<Int32>();
        final hrVol = _AudioEndpointVolumeBinding._getMasterVolumeScalar(
          endpoint,
          volPtr,
        );
        final hrMute = _AudioEndpointVolumeBinding._getMute(endpoint, mutePtr);
        if (hrVol < 0 || hrMute < 0) return null;
        return (
          volumePercent: (volPtr.value * 100).round().clamp(0, 100),
          isMuted: mutePtr.value != 0,
        );
      });
    });
  }

  bool _writeCoreAudioVolume({required int volumePercent}) {
    final result = _withAudioEndpointVolume((endpoint) {
      final hr = _AudioEndpointVolumeBinding._setMasterVolumeScalar(
        endpoint,
        volumePercent.clamp(0, 100) / 100.0,
      );
      if (hr >= 0 && volumePercent > 0) {
        _AudioEndpointVolumeBinding._setMute(endpoint, 0);
      }
      return hr >= 0;
    });
    return result ?? false;
  }

  bool _writeCoreAudioMute(bool muted) {
    final result = _withAudioEndpointVolume((endpoint) {
      final hr = _AudioEndpointVolumeBinding._setMute(endpoint, muted ? 1 : 0);
      return hr >= 0;
    });
    return result ?? false;
  }

  T? _withAudioEndpointVolume<T>(T? Function(VTablePointer endpoint) action) {
    final hrInit = CoInitializeEx(COINIT_APARTMENTTHREADED);
    final hrInt = hrInit as int;
    final shouldUninit = hrInt == _sOk || hrInt == _sFalse;
    if (!shouldUninit && hrInt != _rpcEChangedMode) {
      return null;
    }

    IMMDeviceEnumerator? enumerator;
    IMMDevice? device;
    VTablePointer? endpoint;

    try {
      return using((arena) {
        final clsidPtr = _AudioEndpointVolumeBinding.clsidMMDeviceEnumerator
            .toNative(allocator: arena);
        enumerator = CoCreateInstance<IMMDeviceEnumerator>(
          clsidPtr,
          null,
          CLSCTX_ALL,
        );
        device = enumerator!.getDefaultAudioEndpoint(eRender, eMultimedia);
        if (device == null) return null;

        final vtbl = device!.ptr.value.cast<IMMDeviceVtbl>().ref;
        final activateFn = vtbl.Activate.asFunction<
          int Function(
            VTablePointer,
            Pointer<GUID>,
            int,
            Pointer<PROPVARIANT>,
            Pointer<VTablePointer>,
          )
        >();
        final iidPtr = _AudioEndpointVolumeBinding.iidAudioEndpointVolume
            .toNative(allocator: arena);
        final outPtr = arena<VTablePointer>();
        final hr = activateFn(
          device!.ptr,
          iidPtr,
          CLSCTX_ALL as int,
          nullptr,
          outPtr,
        );
        if (hr < 0 || outPtr.value.address == 0) return null;
        endpoint = outPtr.value;
        return action(endpoint!);
      });
    } catch (_) {
      return null;
    } finally {
      if (endpoint != null) {
        _AudioEndpointVolumeBinding._release(endpoint!);
      }
      device?.release();
      enumerator?.release();
      if (shouldUninit) {
        CoUninitialize();
      }
    }
  }
}
