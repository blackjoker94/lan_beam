import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/platform/system_clipboard_service.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_item.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_target.dart';
import 'package:lan_beam/features/clipboard/domain/entity/shared_beam_draft.dart';
import 'package:lan_beam/features/clipboard/domain/repo/clipboard_repo.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_cubit.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_state.dart';
import 'package:mocktail/mocktail.dart';

class _MockClipboardRepo extends Mock implements ClipboardRepo {}

void main() {
  late _MockClipboardRepo repo;
  late StreamController<List<ClipboardBeamItem>> historyCtrl;
  late StreamController<Set<String>> autoSyncCtrl;
  late StreamController<SharedBeamDraft> shareCtrl;

  final pngBytes = Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  ]);

  final imageItem = ClipboardBeamItem(
    id: 'img-item-1',
    kind: BeamItemKind.image,
    direction: BeamDirection.incoming,
    content: '',
    sha256: 'abc123',
    peerDeviceId: 'pc-1',
    peerDeviceName: 'Studio-PC',
    timestamp: DateTime(2026, 12, 31),
    imageId: 'img-1',
    imageWidth: 1280,
    imageHeight: 720,
    imageSizeBytes: pngBytes.length,
    imageBytes: pngBytes,
  );

  setUpAll(() {
    registerFallbackValue(const ActivePeerTarget());
    registerFallbackValue(Uint8List(0));
  });

  setUp(() {
    repo = _MockClipboardRepo();
    historyCtrl = StreamController<List<ClipboardBeamItem>>.broadcast();
    autoSyncCtrl = StreamController<Set<String>>.broadcast();
    shareCtrl = StreamController<SharedBeamDraft>.broadcast();

    when(() => repo.initialize()).thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.historyStream).thenAnswer((_) => historyCtrl.stream);
    when(() => repo.autoSyncPeerIdsStream)
        .thenAnswer((_) => autoSyncCtrl.stream);
    when(() => repo.incomingShareStream).thenAnswer((_) => shareCtrl.stream);
    when(() => repo.currentHistory).thenReturn([imageItem]);
    when(() => repo.currentAutoSyncPeerIds).thenReturn(const {});
    when(
      () => repo.pushClipboardImage(
        pngBytes: any(named: 'pngBytes'),
        width: any(named: 'width'),
        height: any(named: 'height'),
        target: any(named: 'target'),
      ),
    ).thenAnswer((_) async => ApiSuccess(imageItem));
    when(
      () => repo.pullClipboardImage(peerDeviceId: any(named: 'peerDeviceId')),
    ).thenAnswer((_) async => ApiSuccess(imageItem));
    when(() => repo.writeLocalClipboardImage(any()))
        .thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await historyCtrl.close();
    await autoSyncCtrl.close();
    await shareCtrl.close();
  });

  test('ClipboardBeamItem redacts content and imageBytes in toString()', () {
    final text = imageItem.toString();
    expect(text, contains('<redacted>'));
    expect(text, isNot(contains('137')));
  });

  test('beamClipboardImage, pullClipboardImageFromPeer, and copyHistoryItem work', () async {
    final cubit = ClipboardCubit(repo);
    await cubit.initialize();

    await cubit.beamClipboardImage(
      pngBytes: pngBytes,
      width: 1280,
      height: 720,
      target: const ActivePeerTarget(deviceIdOverride: 'pc-1'),
    );
    var loaded = cubit.state as ClipboardLoaded;
    expect(loaded.isBeaming, isFalse);
    expect(loaded.actionSuccessMessage, contains('Studio-PC'));

    await cubit.pullClipboardImageFromPeer(peerDeviceId: 'pc-1');
    loaded = cubit.state as ClipboardLoaded;
    expect(loaded.isPulling, isFalse);
    expect(loaded.actionSuccessMessage, contains('Pulled image'));

    await cubit.copyHistoryItem(imageItem);
    loaded = cubit.state as ClipboardLoaded;
    expect(loaded.lastCopiedItemId, imageItem.id);
    verify(() => repo.writeLocalClipboardImage(pngBytes)).called(1);

    await cubit.close();
  });

  test('SystemClipboardService.inspectPngDimensions parses IHDR and rejects non-PNG', () {
    final header = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, // IHDR
      0x00, 0x00, 0x05, 0x00, // width = 1280
      0x00, 0x00, 0x02, 0xD0, // height = 720
    ]);
    expect(SystemClipboardService.inspectPngDimensions(header), (1280, 720));
    expect(
      SystemClipboardService.inspectPngDimensions(Uint8List.fromList([1, 2, 3])),
      isNull,
    );
  });

  test('pickAndBeamClipboardImage delegates to repo and updates success message', () async {
    when(
      () => repo.pickAndPushClipboardImage(target: any(named: 'target')),
    ).thenAnswer((_) async => ApiSuccess(imageItem));

    final cubit = ClipboardCubit(repo);
    await cubit.initialize();
    await cubit.pickAndBeamClipboardImage(
      target: const ActivePeerTarget(deviceIdOverride: 'pc-1'),
    );

    final loaded = cubit.state as ClipboardLoaded;
    expect(loaded.isBeaming, isFalse);
    expect(loaded.actionSuccessMessage, contains('Studio-PC'));
    verify(
      () => repo.pickAndPushClipboardImage(target: any(named: 'target')),
    ).called(1);
    await cubit.close();
  });
}
