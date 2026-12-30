import 'dart:convert';
import 'dart:io';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/local_stream_proxy.dart';
import '../../../../core/network/peer_connection_provider.dart';
import '../../../../core/platform/external_url_launcher_service.dart';
import '../../../../core/platform/system_clipboard_service.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/security/certificate_service.dart';
import '../../domain/entity/stream_browser_models.dart';
import '../../domain/repo/stream_browser_repo.dart';

/// Concrete [StreamBrowserRepo] backed by pinned TLS 1.3 HTTPS browsing calls
/// and a localhost-only `HTTP 206` proxy ([LocalStreamProxyServer]).
final class StreamBrowserRepoImpl implements StreamBrowserRepo {
  final PeerConnectionProvider _connectionProvider;
  final CertificateService _certificateService;
  final LocalStreamProxyServer _proxy;
  final ExternalUrlLauncherService _urlLauncher;
  final SystemClipboardService _clipboardService;

  const StreamBrowserRepoImpl({
    required this._connectionProvider,
    required this._certificateService,
    required this._proxy,
    required this._urlLauncher,
    required this._clipboardService,
  });

  @override
  Future<ApiResult<List<RemoteMediaRoot>>> listRoots(
    String peerDeviceId,
  ) async {
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }

    HttpClient? client;
    try {
      client = _certificateService.createPinnedHttpClient(
        endpoint.certFingerprint,
      );
      final localId = await _connectionProvider.getLocalDeviceId();
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeStreamRoots,
      );
      final req = await client.getUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      final res = await req.close();
      final body = await utf8.decodeStream(res);
      if (res.statusCode != HttpStatus.ok) {
        return ApiFailure(
          NetworkFailure('Failed loading shared folders (${res.statusCode}).'),
        );
      }
      final json = jsonDecode(body) as Map<String, Object?>;
      final rawRoots = json['roots'];
      final roots = rawRoots is List
          ? rawRoots
                .whereType<Map<Object?, Object?>>()
                .map(
                  (m) => RemoteMediaRoot.fromJson(Map<String, Object?>.from(m)),
                )
                .where((r) => r.id.isNotEmpty)
                .toList(growable: false)
          : const <RemoteMediaRoot>[];
      return ApiSuccess(roots);
    } catch (e) {
      return ApiFailure(NetworkFailure('Failed to reach PC shares: $e'));
    } finally {
      client?.close(force: false);
    }
  }

  @override
  Future<ApiResult<BrowseDirectoryListing>> browseDirectory({
    required String peerDeviceId,
    required String rootId,
    String relativePath = '',
  }) async {
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }

    HttpClient? client;
    try {
      client = _certificateService.createPinnedHttpClient(
        endpoint.certFingerprint,
      );
      final localId = await _connectionProvider.getLocalDeviceId();
      final uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: endpoint.port,
        path: ProtocolConstants.routeStreamBrowse,
        queryParameters: {'rootId': rootId, 'path': relativePath},
      );
      final req = await client.getUrl(uri);
      req.headers.set(ProtocolConstants.headerDeviceId, localId);
      req.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${endpoint.authToken}',
      );
      final res = await req.close();
      final body = await utf8.decodeStream(res);
      if (res.statusCode != HttpStatus.ok) {
        return ApiFailure(
          NetworkFailure('Failed browsing folder (${res.statusCode}).'),
        );
      }
      final json = jsonDecode(body) as Map<String, Object?>;
      final rawEntries = json['entries'];
      final entries = rawEntries is List
          ? rawEntries
                .whereType<Map<Object?, Object?>>()
                .map(
                  (m) =>
                      RemoteBrowseEntry.fromJson(Map<String, Object?>.from(m)),
                )
                .toList(growable: false)
          : const <RemoteBrowseEntry>[];
      return ApiSuccess(
        BrowseDirectoryListing(
          rootId: (json['rootId'] as String?) ?? rootId,
          rootLabel: (json['rootLabel'] as String?) ?? 'Shared Folder',
          relativePath: (json['relativePath'] as String?) ?? relativePath,
          entries: entries,
        ),
      );
    } catch (e) {
      return ApiFailure(NetworkFailure('Failed browsing PC folder: $e'));
    } finally {
      client?.close(force: false);
    }
  }

  @override
  Future<ApiResult<PreparedStreamLink>> prepareStreamUrl({
    required String peerDeviceId,
    required String rootId,
    required RemoteBrowseEntry entry,
  }) async {
    final endpoint = await _connectionProvider.resolveEndpoint(peerDeviceId);
    if (endpoint == null) {
      return const ApiFailure(NetworkFailure('Selected PC is not connected.'));
    }
    try {
      final localId = await _connectionProvider.getLocalDeviceId();
      final localUri = await _proxy.registerStreamSession(
        endpoint: endpoint,
        localDeviceId: localId,
        rootId: rootId,
        relativePath: entry.relativePath,
        fileName: entry.name,
      );
      return ApiSuccess(
        PreparedStreamLink(
          localUrl: localUri.toString(),
          fileName: entry.name,
          mimeType: entry.mimeType,
        ),
      );
    } catch (e) {
      return ApiFailure(PlatformFailure('Failed preparing stream proxy: $e'));
    }
  }

  @override
  Future<ApiResult<PreparedStreamLink>> copyStreamUrl({
    required String peerDeviceId,
    required String rootId,
    required RemoteBrowseEntry entry,
  }) async {
    final prepared = await prepareStreamUrl(
      peerDeviceId: peerDeviceId,
      rootId: rootId,
      entry: entry,
    );
    switch (prepared) {
      case ApiFailure(:final failure):
        return ApiFailure(failure);
      case ApiSuccess(:final data):
        try {
          await _clipboardService.writeText(data.localUrl);
          return ApiSuccess(data);
        } catch (e) {
          return ApiFailure(PlatformFailure('Failed copying stream URL: $e'));
        }
    }
  }

  @override
  Future<ApiResult<PreparedStreamLink>> openStream({
    required String peerDeviceId,
    required String rootId,
    required RemoteBrowseEntry entry,
  }) async {
    final prepared = await prepareStreamUrl(
      peerDeviceId: peerDeviceId,
      rootId: rootId,
      entry: entry,
    );
    switch (prepared) {
      case ApiFailure(:final failure):
        return ApiFailure(failure);
      case ApiSuccess(:final data):
        final opened = await _urlLauncher.openExternalUrl(
          Uri.parse(data.localUrl),
        );
        if (!opened) {
          return const ApiFailure(
            PlatformFailure('No player available to open stream URL.'),
          );
        }
        return ApiSuccess(data);
    }
  }

  @override
  Future<void> dispose() => _proxy.dispose();
}
