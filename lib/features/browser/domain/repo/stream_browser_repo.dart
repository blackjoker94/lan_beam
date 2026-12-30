import '../../../../core/error/api_result.dart';
import '../entity/stream_browser_models.dart';

/// Pure-Dart repository contract for zero-copy remote file browsing & HTTP 206 streaming.
abstract interface class StreamBrowserRepo {
  Future<ApiResult<List<RemoteMediaRoot>>> listRoots(String peerDeviceId);
  Future<ApiResult<BrowseDirectoryListing>> browseDirectory({
    required String peerDeviceId,
    required String rootId,
    String relativePath = '',
  });
  Future<ApiResult<PreparedStreamLink>> prepareStreamUrl({
    required String peerDeviceId,
    required String rootId,
    required RemoteBrowseEntry entry,
  });
  Future<ApiResult<PreparedStreamLink>> copyStreamUrl({
    required String peerDeviceId,
    required String rootId,
    required RemoteBrowseEntry entry,
  });
  Future<ApiResult<PreparedStreamLink>> openStream({
    required String peerDeviceId,
    required String rootId,
    required RemoteBrowseEntry entry,
  });
  Future<void> dispose();
}
