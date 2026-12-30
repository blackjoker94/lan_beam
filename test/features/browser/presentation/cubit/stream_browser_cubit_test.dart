import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/browser/domain/entity/stream_browser_models.dart';
import 'package:lan_beam/features/browser/domain/repo/stream_browser_repo.dart';
import 'package:lan_beam/features/browser/presentation/cubit/stream_browser_cubit.dart';
import 'package:lan_beam/features/browser/presentation/cubit/stream_browser_state.dart';
import 'package:mocktail/mocktail.dart';

class _MockStreamBrowserRepo extends Mock implements StreamBrowserRepo {}

void main() {
  late _MockStreamBrowserRepo repo;

  const root = RemoteMediaRoot(id: 'root-1', label: 'Movies');
  const file = RemoteBrowseEntry(
    name: 'Dune.mkv',
    relativePath: 'Dune.mkv',
    isDir: false,
    sizeBytes: 1024,
    mimeType: 'video/x-matroska',
    isStreamableMedia: true,
  );
  const listing = BrowseDirectoryListing(
    rootId: 'root-1',
    rootLabel: 'Movies',
    relativePath: '',
    entries: [file],
  );

  setUp(() {
    repo = _MockStreamBrowserRepo();
  });

  blocTest<StreamBrowserCubit, StreamBrowserState>(
    'loadRoots fetches roots and immediately browses the first root',
    setUp: () {
      when(() => repo.listRoots('pc-1'))
          .thenAnswer((_) async => const ApiSuccess([root]));
      when(
        () => repo.browseDirectory(
          peerDeviceId: 'pc-1',
          rootId: 'root-1',
          relativePath: '',
        ),
      ).thenAnswer((_) async => const ApiSuccess(listing));
    },
    build: () => StreamBrowserCubit(repo),
    act: (cubit) => cubit.loadRoots('pc-1'),
    expect: () => [
      const StreamBrowserLoading(),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
      ),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
        relativePath: '',
        entries: [file],
      ),
    ],
  );

  blocTest<StreamBrowserCubit, StreamBrowserState>(
    'openStream emits error message when repo fails',
    setUp: () {
      when(() => repo.listRoots('pc-1'))
          .thenAnswer((_) async => const ApiSuccess([root]));
      when(
        () => repo.browseDirectory(
          peerDeviceId: 'pc-1',
          rootId: 'root-1',
          relativePath: '',
        ),
      ).thenAnswer((_) async => const ApiSuccess(listing));
      when(
        () => repo.openStream(
          peerDeviceId: 'pc-1',
          rootId: 'root-1',
          entry: file,
        ),
      ).thenAnswer(
        (_) async => const ApiFailure(PlatformFailure('No player installed.')),
      );
    },
    build: () => StreamBrowserCubit(repo),
    act: (cubit) async {
      await cubit.loadRoots('pc-1');
      await cubit.openStream(file);
    },
    expect: () => [
      const StreamBrowserLoading(),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
      ),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
        relativePath: '',
        entries: [file],
      ),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
        relativePath: '',
        entries: [file],
        actionError: 'No player installed.',
      ),
    ],
  );

  blocTest<StreamBrowserCubit, StreamBrowserState>(
    'openStream success clears previous actionError',
    setUp: () {
      when(() => repo.listRoots('pc-1'))
          .thenAnswer((_) async => const ApiSuccess([root]));
      when(
        () => repo.browseDirectory(
          peerDeviceId: 'pc-1',
          rootId: 'root-1',
          relativePath: '',
        ),
      ).thenAnswer((_) async => const ApiSuccess(listing));
      var attempt = 0;
      when(
        () => repo.openStream(
          peerDeviceId: 'pc-1',
          rootId: 'root-1',
          entry: file,
        ),
      ).thenAnswer((_) async {
        attempt++;
        if (attempt == 1) {
          return const ApiFailure(PlatformFailure('No player installed.'));
        }
        return const ApiSuccess(
          PreparedStreamLink(
            localUrl: 'http://127.0.0.1:4000/s/tok/Dune.mkv',
            fileName: 'Dune.mkv',
            mimeType: 'video/x-matroska',
          ),
        );
      });
    },
    build: () => StreamBrowserCubit(repo),
    act: (cubit) async {
      await cubit.loadRoots('pc-1');
      await cubit.openStream(file);
      await cubit.openStream(file);
    },
    expect: () => [
      const StreamBrowserLoading(),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
      ),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
        relativePath: '',
        entries: [file],
      ),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
        relativePath: '',
        entries: [file],
        actionError: 'No player installed.',
      ),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
        relativePath: '',
        entries: [file],
        actionMessage: 'Streaming Dune.mkv',
      ),
    ],
  );

  blocTest<StreamBrowserCubit, StreamBrowserState>(
    'copyStreamUrl delegates to repo and emits confirmation message',
    setUp: () {
      when(() => repo.listRoots('pc-1'))
          .thenAnswer((_) async => const ApiSuccess([root]));
      when(
        () => repo.browseDirectory(
          peerDeviceId: 'pc-1',
          rootId: 'root-1',
          relativePath: '',
        ),
      ).thenAnswer((_) async => const ApiSuccess(listing));
      when(
        () => repo.copyStreamUrl(
          peerDeviceId: 'pc-1',
          rootId: 'root-1',
          entry: file,
        ),
      ).thenAnswer(
        (_) async => const ApiSuccess(
          PreparedStreamLink(
            localUrl: 'http://127.0.0.1:4000/s/tok/Dune.mkv',
            fileName: 'Dune.mkv',
            mimeType: 'video/x-matroska',
          ),
        ),
      );
    },
    build: () => StreamBrowserCubit(repo),
    act: (cubit) async {
      await cubit.loadRoots('pc-1');
      await cubit.copyStreamUrl(file);
    },
    expect: () => [
      const StreamBrowserLoading(),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
      ),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
        relativePath: '',
        entries: [file],
      ),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
        relativePath: '',
        entries: [file],
        actionMessage: 'Local stream URL copied.',
      ),
    ],
  );

  blocTest<StreamBrowserCubit, StreamBrowserState>(
    'syncActivePeer resets loaded folders when active PC changes',
    setUp: () {
      when(() => repo.listRoots('pc-1'))
          .thenAnswer((_) async => const ApiSuccess([root]));
      when(
        () => repo.browseDirectory(
          peerDeviceId: 'pc-1',
          rootId: 'root-1',
          relativePath: '',
        ),
      ).thenAnswer((_) async => const ApiSuccess(listing));
    },
    build: () => StreamBrowserCubit(repo),
    act: (cubit) async {
      await cubit.loadRoots('pc-1');
      cubit.syncActivePeer('pc-2');
    },
    expect: () => [
      const StreamBrowserLoading(),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
      ),
      const StreamBrowserLoaded(
        peerDeviceId: 'pc-1',
        roots: [root],
        activeRootId: 'root-1',
        relativePath: '',
        entries: [file],
      ),
      const StreamBrowserInitial(),
    ],
  );
}
