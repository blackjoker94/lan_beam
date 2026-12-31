import '../../../../core/error/api_result.dart';
import '../entity/trackpad_input_models.dart';

/// Domain contract for Phase 5 Couch Trackpad, Air-Scroll, Keyboard, and
/// Movie Hotkeys across paired PCs.
abstract interface class InputRepo {
  Stream<Map<String, InputChannelStatus>> get statusesStream;
  Map<String, InputChannelStatus> get currentStatuses;
  Stream<Map<String, List<CustomMacroTile>>> get macrosStream;
  Map<String, List<CustomMacroTile>> get currentMacros;

  Future<ApiResult<void>> initialize();
  Future<ApiResult<void>> prepareFastPath(String targetDeviceId);
  Future<ApiResult<void>> sendPointerMove({
    required String targetDeviceId,
    required int dx,
    required int dy,
  });
  Future<ApiResult<void>> sendPointerClick({
    required String targetDeviceId,
    required InputButton button,
    InputClickKind kind = InputClickKind.click,
  });
  Future<ApiResult<void>> sendScroll({
    required String targetDeviceId,
    required int dx,
    required int dy,
  });
  Future<ApiResult<void>> sendText({
    required String targetDeviceId,
    required String text,
  });
  Future<ApiResult<void>> sendSpecialKey({
    required String targetDeviceId,
    required InputSpecialKey key,
  });
  Future<ApiResult<void>> sendMovieHotkey({
    required String targetDeviceId,
    required InputMovieHotkey hotkey,
  });
  Future<ApiResult<void>> requestMacros(String targetDeviceId);
  Future<ApiResult<String>> triggerMacro({
    required String targetDeviceId,
    required String macroId,
  });
  Future<void> dispose();
}
