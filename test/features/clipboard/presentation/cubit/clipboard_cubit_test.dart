import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_item.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_target.dart';
import 'package:lan_beam/features/clipboard/domain/entity/shared_beam_draft.dart';
import 'package:lan_beam/features/clipboard/domain/repo/clipboard_repo.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_cubit.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_state.dart';
import 'package:mocktail/mocktail.dart';

class MockClipboardRepo extends Mock implements ClipboardRepo {}

void main() {
  late MockClipboardRepo repo;
  late StreamController<List<ClipboardBeamItem>> historyCtrl;
  late StreamController<Set<String>> autoSyncCtrl;
  late StreamController<SharedBeamDraft> shareCtrl;
  late ClipboardCubit cubit;

  final textItem = ClipboardBeamItem(
    id: 'i1',
    kind: BeamItemKind.text,
    direction: BeamDirection.outgoing,
    content: 'docker compose up',
    sha256: 'a' * 64,
    peerDeviceId: 'pc-1',
    peerDeviceName: 'Gaming-PC',
    timestamp: DateTime(2026, 12, 29, 12, 0),
  );

  final urlItem = ClipboardBeamItem(
    id: 'i2',
    kind: BeamItemKind.url,
    direction: BeamDirection.incoming,
    content: 'https://github.com/blackjoker94/lan_beam',
    sha256: 'b' * 64,
    peerDeviceId: 'pc-1',
    peerDeviceName: 'Gaming-PC',
    timestamp: DateTime(2026, 12, 29, 12, 1),
  );

  setUpAll(() {
    registerFallbackValue(const ActivePeerTarget());
  });

  setUp(() {
    repo = MockClipboardRepo();
    historyCtrl = StreamController<List<ClipboardBeamItem>>.broadcast();
    autoSyncCtrl = StreamController<Set<String>>.broadcast();
    shareCtrl = StreamController<SharedBeamDraft>.broadcast();

    when(() => repo.historyStream).thenAnswer((_) => historyCtrl.stream);
    when(() => repo.autoSyncPeerIdsStream).thenAnswer((_) => autoSyncCtrl.stream);
    when(() => repo.incomingShareStream).thenAnswer((_) => shareCtrl.stream);
    when(() => repo.currentHistory).thenReturn(const []);
    when(() => repo.currentAutoSyncPeerIds).thenReturn(const {});
    when(() => repo.initialize()).thenAnswer((_) async => const ApiSuccess(null));

    cubit = ClipboardCubit(repo);
  });

  tearDown(() async {
    await cubit.close();
    await historyCtrl.close();
    await autoSyncCtrl.close();
    await shareCtrl.close();
  });

  test('initialize emits [Loading, Loaded] on success', () async {
    final expectation = expectLater(
      cubit.stream,
      emitsInOrder([
        const ClipboardLoading(),
        const ClipboardLoaded(),
      ]),
    );

    await cubit.initialize();
    await expectation;
  });

  test('initialize emits [Loading, Error] when repository fails', () async {
    when(() => repo.initialize()).thenAnswer(
      (_) async => const ApiFailure(PlatformFailure('Clipboard unavailable')),
    );

    final expectation = expectLater(
      cubit.stream,
      emitsInOrder([
        const ClipboardLoading(),
        const ClipboardError('Clipboard unavailable'),
      ]),
    );

    await cubit.initialize();
    await expectation;
  });

  test('beamClipboardText short-circuits empty input without calling repo', () async {
    await cubit.initialize();
    await cubit.beamClipboardText('   ');

    verifyNever(() => repo.pushClipboard(text: any(named: 'text'), target: any(named: 'target')));
    final state = cubit.state as ClipboardLoaded;
    expect(state.actionError, equals('Enter or paste text before beaming.'));
  });

  test('beamUrl short-circuits unsafe URL without calling repo', () async {
    await cubit.initialize();
    await cubit.beamUrl('javascript:alert(1)');

    verifyNever(() => repo.sendUrl(url: any(named: 'url'), target: any(named: 'target')));
    final state = cubit.state as ClipboardLoaded;
    expect(state.actionError, equals('Enter a valid http:// or https:// URL.'));
  });

  test('broadcast toggle sends to AllOnlinePeersTarget', () async {
    when(
      () => repo.pushClipboard(
        text: 'hello all',
        target: const AllOnlinePeersTarget(),
      ),
    ).thenAnswer((_) async => ApiSuccess(textItem));

    await cubit.initialize();
    cubit.setBroadcastToAll(true);
    await cubit.beamClipboardText('hello all');

    verify(
      () => repo.pushClipboard(
        text: 'hello all',
        target: const AllOnlinePeersTarget(),
      ),
    ).called(1);
  });

  test('history filter returns all, incoming, and links correctly', () async {
    await cubit.initialize();
    historyCtrl.add([textItem, urlItem]);
    await pumpEventQueue();

    var loaded = cubit.state as ClipboardLoaded;
    expect(loaded.filteredHistory.length, equals(2));

    cubit.setHistoryFilter(BeamHistoryFilter.incoming);
    loaded = cubit.state as ClipboardLoaded;
    expect(loaded.filteredHistory, equals([urlItem]));

    cubit.setHistoryFilter(BeamHistoryFilter.links);
    loaded = cubit.state as ClipboardLoaded;
    expect(loaded.filteredHistory, equals([urlItem]));
  });

  test('toggleAutoSyncForPeer delegates cleanly to repo', () async {
    when(
      () => repo.setAutoSyncForPeer(peerDeviceId: 'pc-1', enabled: true),
    ).thenAnswer((_) async => const ApiSuccess(null));

    await cubit.initialize();
    await cubit.toggleAutoSyncForPeer('pc-1', true);

    verify(
      () => repo.setAutoSyncForPeer(peerDeviceId: 'pc-1', enabled: true),
    ).called(1);
  });

  test('captures cold-start Share Sheet draft emitted during initialize()', () async {
    final draft = SharedBeamDraft(
      text: 'https://youtu.be/test',
      detectedUrl: 'https://youtu.be/test',
      receivedAt: DateTime(2026, 12, 29),
    );
    when(() => repo.initialize()).thenAnswer((_) async {
      shareCtrl.add(draft);
      return const ApiSuccess(null);
    });

    await cubit.initialize();
    final loaded = cubit.state as ClipboardLoaded;
    expect(loaded.pendingShareDraft, equals(draft));
  });

  test('beamShareDraftUrl retains draft on failure and clears draft on success', () async {
    final draft = SharedBeamDraft(
      text: 'Watch https://youtu.be/test',
      detectedUrl: 'https://youtu.be/test',
      receivedAt: DateTime(2026, 12, 29),
    );
    when(() => repo.initialize()).thenAnswer((_) async {
      shareCtrl.add(draft);
      return const ApiSuccess(null);
    });
    when(
      () => repo.sendUrl(
        url: 'https://youtu.be/test',
        target: any(named: 'target'),
      ),
    ).thenAnswer((_) async => const ApiFailure(NetworkFailure('PC offline')));

    await cubit.initialize();
    await cubit.beamShareDraftUrl();
    var loaded = cubit.state as ClipboardLoaded;
    expect(loaded.pendingShareDraft, equals(draft));
    expect(loaded.actionError, equals('PC offline'));

    when(
      () => repo.sendUrl(
        url: 'https://youtu.be/test',
        target: any(named: 'target'),
      ),
    ).thenAnswer((_) async => ApiSuccess(urlItem));

    await cubit.beamShareDraftUrl();
    loaded = cubit.state as ClipboardLoaded;
    expect(loaded.pendingShareDraft, isNull);
  });

  test('beamShareDraftText retains draft on failure and clears draft on success', () async {
    final draft = SharedBeamDraft(
      text: 'shared note',
      receivedAt: DateTime(2026, 12, 29),
    );
    when(() => repo.initialize()).thenAnswer((_) async {
      shareCtrl.add(draft);
      return const ApiSuccess(null);
    });
    when(
      () => repo.pushClipboard(
        text: 'shared note',
        target: any(named: 'target'),
      ),
    ).thenAnswer((_) async => const ApiFailure(NetworkFailure('PC offline')));

    await cubit.initialize();
    await cubit.beamShareDraftText();
    var loaded = cubit.state as ClipboardLoaded;
    expect(loaded.pendingShareDraft, equals(draft));
    expect(loaded.actionError, equals('PC offline'));

    when(
      () => repo.pushClipboard(
        text: 'shared note',
        target: any(named: 'target'),
      ),
    ).thenAnswer((_) async => ApiSuccess(textItem));

    await cubit.beamShareDraftText();
    loaded = cubit.state as ClipboardLoaded;
    expect(loaded.pendingShareDraft, isNull);
  });

  test('does not emit after cubit is closed while beamClipboardText is in flight', () async {
    final completer = Completer<ApiResult<ClipboardBeamItem>>();
    when(
      () => repo.pushClipboard(
        text: any(named: 'text'),
        target: any(named: 'target'),
      ),
    ).thenAnswer((_) => completer.future);

    await cubit.initialize();
    final future = cubit.beamClipboardText('inflight');
    await cubit.close();
    completer.complete(ApiSuccess(textItem));

    await expectLater(future, completes);
  });
}
