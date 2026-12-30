import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import '../protocol/protocol_constants.dart';
import 'audio_endpoint_classifier.dart';

/// Platform abstraction for listing and switching Windows default audio outputs.
abstract interface class AudioOutputService {
  Future<List<LocalAudioEndpoint>> listOutputs();
  Future<bool> setDefaultOutput(String endpointId);
}

/// No-op implementation used on Android and non-Windows runners.
final class NoopAudioOutputService implements AudioOutputService {
  const NoopAudioOutputService();

  @override
  Future<List<LocalAudioEndpoint>> listOutputs() async => const [];

  @override
  Future<bool> setDefaultOutput(String endpointId) async => false;
}

/// Minimal manual COM binding for Windows `IPolicyConfig::SetDefaultEndpoint`.
final class _PolicyConfigBinding {
  static final GUID clsidPolicyConfigClient = GUID.fromComponents(
    0x870AF99C,
    0x171D,
    0x4F9E,
    .fromList(const [0xAF, 0x0D, 0xE6, 0x3D, 0xF4, 0x0C, 0x2B, 0xC9]),
  );

  static final GUID iidIPolicyConfig = GUID.fromComponents(
    0xF8679F50,
    0x850A,
    0x41CF,
    .fromList(const [0x9C, 0x72, 0x43, 0x0F, 0x29, 0x02, 0x90, 0xC8]),
  );

  // VTable index 13 = SetDefaultEndpoint(PCWSTR wszDeviceId, ERole role)
  static int setDefaultEndpoint(
    VTablePointer self,
    Pointer<Utf16> deviceId,
    int role,
  ) {
    final vtbl = self.value.cast<Pointer<Pointer<Void>>>();
    final fn = (vtbl + 13)
        .value
        .cast<
          NativeFunction<Int32 Function(VTablePointer, Pointer<Utf16>, Uint32)>
        >()
        .asFunction<int Function(VTablePointer, Pointer<Utf16>, int)>();
    return fn(self, deviceId, role);
  }

  static int release(VTablePointer self) {
    final vtbl = self.value.cast<Pointer<Pointer<Void>>>();
    final fn = (vtbl + 2)
        .value
        .cast<NativeFunction<Uint32 Function(VTablePointer)>>()
        .asFunction<int Function(VTablePointer)>();
    return fn(self);
  }
}

/// Windows Core Audio implementation using `IMMDeviceEnumerator` + `IPolicyConfig`.
final class WindowsAudioOutputService implements AudioOutputService {
  static const int _rpcEChangedMode = -2147417850;
  static const int _sOk = 0;
  static const int _sFalse = 1;
  static const int _vtLpwstr = 31;

  static final DynamicLibrary _ole32 = DynamicLibrary.open('ole32.dll');
  static final int Function(
    Pointer<GUID>,
    VTablePointer,
    int,
    Pointer<GUID>,
    Pointer<VTablePointer>,
  ) _coCreateInstance = _ole32
      .lookupFunction<
        Int32 Function(
          Pointer<GUID>,
          VTablePointer,
          Uint32,
          Pointer<GUID>,
          Pointer<VTablePointer>,
        ),
        int Function(
          Pointer<GUID>,
          VTablePointer,
          int,
          Pointer<GUID>,
          Pointer<VTablePointer>,
        )
      >('CoCreateInstance');

  static final GUID _clsidMMDeviceEnumerator = GUID.fromComponents(
    0xBCDE0395,
    0xE52F,
    0x467C,
    .fromList(const [0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E]),
  );

  @override
  Future<List<LocalAudioEndpoint>> listOutputs() async {
    if (!Platform.isWindows) return const [];

    final hrInit = CoInitializeEx(COINIT_APARTMENTTHREADED);
    final hrInt = hrInit as int;
    final shouldUninit = hrInt == _sOk || hrInt == _sFalse;
    if (!shouldUninit && hrInt != _rpcEChangedMode) return const [];

    IMMDeviceEnumerator? enumerator;
    IMMDevice? defaultDevice;
    IMMDeviceCollection? collection;

    try {
      final result = using((arena) {
        final clsidPtr = _clsidMMDeviceEnumerator.toNative(allocator: arena);
        enumerator = CoCreateInstance<IMMDeviceEnumerator>(
          clsidPtr,
          null,
          CLSCTX_ALL,
        );
        if (enumerator == null) return const <LocalAudioEndpoint>[];

        String defaultId = '';
        try {
          defaultDevice = enumerator!.getDefaultAudioEndpoint(
            eRender,
            eMultimedia,
          );
          if (defaultDevice != null) {
            final pwstr = defaultDevice!.getId();
            try {
              defaultId = pwstr.toDartString();
            } finally {
              CoTaskMemFree(pwstr);
            }
          }
        } catch (_) {
          // Proceed even if no default endpoint is currently selected.
        }

        collection = enumerator!.enumAudioEndpoints(
          eRender,
          DEVICE_STATE_ACTIVE,
        );
        if (collection == null) return const <LocalAudioEndpoint>[];

        final count = collection!.getCount();
        final limit = count > ProtocolConstants.maxAudioEndpoints
            ? ProtocolConstants.maxAudioEndpoints
            : count;
        final results = <LocalAudioEndpoint>[];

        for (var i = 0; i < limit; i++) {
          IMMDevice? device;
          IPropertyStore? store;
          try {
            device = collection!.item(i);
            if (device == null) continue;

            final idPtr = device.getId();
            final String id;
            try {
              id = idPtr.toDartString();
            } finally {
              CoTaskMemFree(idPtr);
            }
            if (id.isEmpty) continue;

            var name = id;
            store = device.openPropertyStore(STGM_READ);
            if (store != null) {
              final pkey = arena<PROPERTYKEY>();
              pkey.ref.fmtid.setGUID(
                '{A45C254E-DF1C-4EFD-8020-67D146A850E0}',
              );
              pkey.ref.pid = 14;
              final pv = store.getValue(pkey);
              try {
                if (pv.ref.vt == _vtLpwstr && pv.ref.pwszVal.address != 0) {
                  name = pv.ref.pwszVal.toDartString();
                }
              } finally {
                PropVariantClear(pv);
                free(pv);
              }
            }

            results.add(
              LocalAudioEndpoint(
                id: id,
                name: name,
                category: classifyAudioEndpoint(name),
                isDefault: id == defaultId,
              ),
            );
          } catch (_) {
            // Skip unreadable endpoint without failing the whole list.
          } finally {
            store?.release();
            device?.release();
          }
        }

        return results;
      });
      return result;
    } catch (_) {
      return const [];
    } finally {
      collection?.release();
      defaultDevice?.release();
      enumerator?.release();
      if (shouldUninit) {
        CoUninitialize();
      }
    }
  }

  @override
  Future<bool> setDefaultOutput(String endpointId) async {
    if (!Platform.isWindows || endpointId.trim().isEmpty) return false;

    final hrInit = CoInitializeEx(COINIT_APARTMENTTHREADED);
    final hrInt = hrInit as int;
    final shouldUninit = hrInt == _sOk || hrInt == _sFalse;
    if (!shouldUninit && hrInt != _rpcEChangedMode) return false;

    VTablePointer? policyConfig;
    try {
      final result = using((arena) {
        final clsidPtr = _PolicyConfigBinding.clsidPolicyConfigClient.toNative(
          allocator: arena,
        );
        final iidPtr = _PolicyConfigBinding.iidIPolicyConfig.toNative(
          allocator: arena,
        );
        final outPtr = arena<VTablePointer>();
        final hrCreate = _coCreateInstance(
          clsidPtr,
          nullptr,
          CLSCTX_ALL as int,
          iidPtr,
          outPtr,
        );
        if (hrCreate < 0 || outPtr.value.address == 0) return false;
        policyConfig = outPtr.value;

        final idPtr = endpointId.toNativeUtf16(allocator: arena);
        // Roles: 0 = eConsole, 1 = eMultimedia, 2 = eCommunications
        var ok = true;
        for (var role = 0; role < 3; role++) {
          final hr = _PolicyConfigBinding.setDefaultEndpoint(
            policyConfig!,
            idPtr,
            role,
          );
          if (hr < 0) ok = false;
        }
        return ok;
      });
      return result;
    } catch (_) {
      return false;
    } finally {
      if (policyConfig != null) {
        _PolicyConfigBinding.release(policyConfig!);
      }
      if (shouldUninit) {
        CoUninitialize();
      }
    }
  }
}
