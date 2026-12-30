import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/transfer/domain/entity/incoming_transfer_offer.dart';
import 'package:lan_beam/features/transfer/domain/entity/shared_files_draft.dart';
import 'package:lan_beam/features/transfer/domain/entity/transfer_item.dart';
import 'package:lan_beam/features/transfer/domain/repo/transfer_repo.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_cubit.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_state.dart';
import 'package:mocktail/mocktail.dart';

class MockTransferRepo extends Mock implements TransferRepo {}

void main() {
  late MockTransferRepo repo;
  late StreamController<List<TransferItem>> transfersCtrl;
  late StreamController<List<IncomingTransferOffer>> offersCtrl;
  late StreamController<String> dirCtrl;
  late StreamController<SharedFilesDraft> shareCtrl;
  late TransferCubit cubit;

  setUp(() {
    repo = MockTransferRepo();
    transfersCtrl = StreamController<List<TransferItem>>.broadcast();
    offersCtrl = StreamController<List<IncomingTransferOffer>>.broadcast();
    dirCtrl = StreamController<String>.broadcast();
    shareCtrl = StreamController<SharedFilesDraft>.broadcast();

    when(() => repo.transfersStream).thenAnswer((_) => transfersCtrl.stream);
    when(() => repo.incomingOffersStream).thenAnswer((_) => offersCtrl.stream);
    when(() => repo.downloadDirectoryStream).thenAnswer((_) => dirCtrl.stream);
    when(() => repo.incomingSharedFilesStream)
        .thenAnswer((_) => shareCtrl.stream);
    when(() => repo.currentTransfers).thenReturn(const []);
    when(() => repo.currentIncomingOffers).thenReturn(const []);
    when(() => repo.currentDownloadDirectory).thenReturn('C:/Downloads/LanBeam');
    when(() => repo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));

    cubit = TransferCubit(repo);
  });

  tearDown(() async {
    await cubit.close();
    await transfersCtrl.close();
    await offersCtrl.close();
    await dirCtrl.close();
    await shareCtrl.close();
  });

  test('initialize emits [Loading, Loaded] on success', () async {
    final expectation = expectLater(
      cubit.stream,
      emitsInOrder([
        const TransferLoading(),
        const TransferLoaded(downloadDirectory: 'C:/Downloads/LanBeam'),
      ]),
    );

    await cubit.initialize();
    await expectation;
  });

  test('initialize emits [Loading, Error] on failure', () async {
    when(() => repo.initialize()).thenAnswer(
      (_) async => const ApiFailure(PlatformFailure('Permission denied')),
    );

    final expectation = expectLater(
      cubit.stream,
      emitsInOrder([
        const TransferLoading(),
        const TransferError('Permission denied'),
      ]),
    );

    await cubit.initialize();
    await expectation;
  });

  test('pickAndSendFiles short-circuits when targetPeerIds is empty', () async {
    await cubit.initialize();
    await cubit.pickAndSendFiles(targetPeerIds: const []);

    verifyNever(
      () => repo.pickAndSendFiles(targetPeerIds: any(named: 'targetPeerIds')),
    );
    final loaded = cubit.state as TransferLoaded;
    expect(loaded.actionError, equals('Select at least one online device.'));
  });

  test('sendSharedFilesDraft retains draft on failure and clears only on success', () async {
    final draft = SharedFilesDraft(
      filePaths: const ['/storage/photo.jpg'],
      receivedAt: DateTime(2026, 12, 29),
    );
    when(() => repo.initialize()).thenAnswer((_) async {
      shareCtrl.add(draft);
      return const ApiSuccess(null);
    });
    when(
      () => repo.sendFilePaths(
        filePaths: draft.filePaths,
        targetPeerIds: const ['pc-1'],
      ),
    ).thenAnswer((_) async => const ApiFailure(NetworkFailure('PC offline')));

    await cubit.initialize();
    await cubit.sendSharedFilesDraft(targetPeerIds: const ['pc-1']);

    var loaded = cubit.state as TransferLoaded;
    expect(loaded.pendingSharedFilesDraft, equals(draft));
    expect(loaded.actionError, equals('PC offline'));

    when(
      () => repo.sendFilePaths(
        filePaths: draft.filePaths,
        targetPeerIds: const ['pc-1'],
      ),
    ).thenAnswer((_) async => const ApiSuccess(1));

    await cubit.sendSharedFilesDraft(targetPeerIds: const ['pc-1']);
    loaded = cubit.state as TransferLoaded;
    expect(loaded.pendingSharedFilesDraft, isNull);
  });

  test('acceptOffer, declineOffer, and cancelTransfer delegate to repo', () async {
    when(() => repo.acceptIncomingOffer('b1'))
        .thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.declineIncomingOffer('b2'))
        .thenAnswer((_) async => const ApiSuccess(null));
    when(
      () => repo.cancelTransfer(
        batchId: 'b3',
        peerDeviceId: 'pc-1',
        fileId: 'f1',
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));

    await cubit.initialize();
    await cubit.acceptOffer('b1');
    await cubit.declineOffer('b2');
    await cubit.cancelTransfer(
      batchId: 'b3',
      peerDeviceId: 'pc-1',
      fileId: 'f1',
    );

    verify(() => repo.acceptIncomingOffer('b1')).called(1);
    verify(() => repo.declineIncomingOffer('b2')).called(1);
    verify(
      () => repo.cancelTransfer(
        batchId: 'b3',
        peerDeviceId: 'pc-1',
        fileId: 'f1',
      ),
    ).called(1);
  });

  test('does not emit after cubit is closed while pickAndSendFiles is in flight', () async {
    final completer = Completer<ApiResult<int>>();
    when(
      () => repo.pickAndSendFiles(targetPeerIds: any(named: 'targetPeerIds')),
    ).thenAnswer((_) => completer.future);

    await cubit.initialize();
    final future = cubit.pickAndSendFiles(targetPeerIds: const ['pc-1']);
    await cubit.close();
    completer.complete(const ApiSuccess(2));

    await expectLater(future, completes);
  });
}
