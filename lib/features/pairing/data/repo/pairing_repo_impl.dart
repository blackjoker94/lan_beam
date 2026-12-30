import 'dart:async';
import 'dart:io';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/lan_https_server.dart';
import '../../../../core/network/file_transfer_server_bridge.dart';
import '../../../../core/network/network_interface_helper.dart';
import '../../../../core/network/peer_message_transport.dart';
import '../../../../core/network/peer_session_pool.dart';
import '../../../../core/network/udp_discovery_service.dart';
import '../../../../core/protocol/pairing_qr_payload.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/security/certificate_service.dart';
import '../../../../core/security/hmac_verifier.dart';
import '../../domain/entity/discovered_peer.dart';
import '../../domain/entity/local_device_info.dart';
import '../../domain/entity/pairing_session.dart';
import '../../domain/entity/peer_session_status.dart';
import '../../domain/entity/trusted_device.dart';
import '../../domain/repo/pairing_repo.dart';
import '../datasource/pairing_http_client_datasource.dart';
import '../datasource/trusted_device_local_datasource.dart';
import '../model/stored_trusted_device_model.dart';

/// Concrete [PairingRepo] orchestrating TLS identity, UDP discovery, embedded
/// HTTPS/WSS server (Windows hub mode), and concurrent multi-PC WSS pool
/// (Android client mode).
final class PairingRepoImpl implements PairingRepo {
  final CertificateService _certificateService;
  final TrustedDeviceLocalDataSource _localDataSource;
  final PairingHttpClientDataSource _httpClientDataSource;
  final NetworkInterfaceHelper _networkHelper;
  final UdpDiscoveryService _discoveryService;
  final LanPeerMessageTransport? _messageTransport;
  final FileTransferServerBridge? _fileTransferBridge;
  final bool startServer;
  final bool enableDiscovery;
  final int serverPort;
  final Object? serverBindAddress;
  final String? deviceNameOverride;
  final String? platformOverride;
  final Duration wsPingInterval;
  final Duration wsPongTimeout;
  final List<Duration> reconnectBackoff;
  final int maxPairingAttempts;
  final Duration pairingTtl;

  DeviceIdentityMaterial? _identity;
  LocalDeviceInfo? _localInfo;
  LanHttpsServer? _server;
  PeerSessionPool? _pool;

  StreamSubscription<List<DiscoveredPeerRecord>>? _discoverySub;
  StreamSubscription<Set<String>>? _serverClientsSub;
  StreamSubscription<ServerPairingSessionState?>? _serverPairingSub;
  StreamSubscription<PeerPoolSnapshot>? _poolSub;

  final StreamController<List<DiscoveredPeer>> _discoveredPeersController =
      StreamController<List<DiscoveredPeer>>.broadcast();
  final StreamController<PairingSession?> _pairingSessionController =
      StreamController<PairingSession?>.broadcast();
  final StreamController<List<PeerSessionState>> _peerSessionsController =
      StreamController<List<PeerSessionState>>.broadcast();
  final StreamController<String?> _activeTargetController =
      StreamController<String?>.broadcast();

  Set<String> _connectedServerClients = const {};
  List<DiscoveredPeerRecord> _latestDiscoveryRecords = const [];
  bool _initialized = false;

  PairingRepoImpl({
    required this._certificateService,
    required this._localDataSource,
    required this._httpClientDataSource,
    NetworkInterfaceHelper networkHelper = const SystemNetworkInterfaceHelper(),
    UdpDiscoveryService? discoveryService,
    this._messageTransport,
    this._fileTransferBridge,
    this.startServer = false,
    this.enableDiscovery = true,
    this.serverPort = ProtocolConstants.defaultHttpsPort,
    this.serverBindAddress,
    this.deviceNameOverride,
    this.platformOverride,
    this.wsPingInterval = ProtocolConstants.wsPingInterval,
    this.wsPongTimeout = ProtocolConstants.wsPongTimeout,
    this.reconnectBackoff = ProtocolConstants.reconnectBackoffSchedule,
    this.maxPairingAttempts = ProtocolConstants.pairingMaxAttempts,
    this.pairingTtl = ProtocolConstants.pairingSessionTtl,
  }) : _networkHelper = networkHelper,
       _discoveryService =
           discoveryService ??
           UdpDiscoveryService(networkHelper: networkHelper);

  int get boundServerPort => _server?.port ?? 0;

  LanHttpsServer? get serverForTesting => _server;

  String _resolvePlatform() =>
      platformOverride ?? (Platform.isWindows ? 'windows' : 'android');

  String _resolveDeviceName() {
    if (deviceNameOverride != null && deviceNameOverride!.trim().isNotEmpty) {
      return deviceNameOverride!.trim();
    }
    try {
      final host = Platform.localHostname.trim();
      if (host.isNotEmpty) return host;
    } catch (_) {}
    return Platform.isWindows ? 'Windows-PC' : 'Android-Phone';
  }

  @override
  Stream<List<DiscoveredPeer>> get discoveredPeersStream =>
      _discoveredPeersController.stream;

  @override
  Stream<PairingSession?> get activePairingSessionStream =>
      _pairingSessionController.stream;

  @override
  Stream<List<PeerSessionState>> get peerSessionsStream =>
      _peerSessionsController.stream;

  @override
  Stream<String?> get activeTargetDeviceIdStream =>
      _activeTargetController.stream;

  @override
  Future<ApiResult<LocalDeviceInfo>> initialize() async {
    if (_initialized && _localInfo != null) {
      return ApiSuccess(_localInfo!);
    }

    try {
      final identity = await _certificateService.getOrCreateIdentity();
      _identity = identity;
      final deviceName = _resolveDeviceName();
      final platform = _resolvePlatform();
      final localIps = await _networkHelper.getLocalIpv4Addresses();
      final macAddress = await _networkHelper.getPrimaryMacAddress();

      var listeningPort = serverPort;
      var serverListening = false;

      if (startServer) {
        final server = LanHttpsServer(
          identity: identity,
          deviceName: deviceName,
          platform: platform,
          certificateService: _certificateService,
          fileTransferBridge: _fileTransferBridge,
          macAddress: macAddress,
          maxPairingAttempts: maxPairingAttempts,
          pairingTtl: pairingTtl,
          onLookupClientAuth: (deviceId) async {
            final stored = await _localDataSource.getById(deviceId);
            if (stored == null) return null;
            return TrustedClientAuth(
              deviceId: stored.deviceId,
              authToken: stored.authToken,
            );
          },
          onClientPaired: (credential) async {
            final model = StoredTrustedDeviceModel(
              deviceId: credential.deviceId,
              deviceName: credential.deviceName,
              platform: credential.platform,
              certFingerprint: credential.certFp,
              authToken: credential.authToken,
              lastKnownHost: credential.lastKnownHost,
              lastKnownPort: credential.lastKnownPort,
              capabilities: credential.capabilities,
              pairedAt: credential.pairedAt,
              lastSeenAt: credential.pairedAt,
            );
            await _localDataSource.upsert(model);
            final currentActive = await _localDataSource.getActiveTargetId();
            if (currentActive == null) {
              await _localDataSource.setActiveTargetId(model.deviceId);
            }
            await _emitPeerSessions();
            await _emitDiscoveredPeers();
          },
          onClientRevoked: (deviceId) async {
            await _localDataSource.remove(deviceId);
            _messageTransport?.notifyPeerUnpaired(deviceId);
            await _emitPeerSessions();
            await _emitDiscoveredPeers();
          },
        );

        listeningPort = await server.start(
          bindAddress: serverBindAddress,
          port: serverPort,
        );
        serverListening = true;
        _server = server;

        _serverClientsSub = server.connectedClientsStream.listen((clients) {
          _connectedServerClients = clients;
          unawaited(_emitPeerSessions());
        });
        _serverPairingSub = server.pairingSessionStream.listen((state) {
          _emitPairingSessionFromServer(state);
        });
      }

      // Initialize multi-PC concurrent WSS pool (primarily active on Android/client mode).
      final pool = PeerSessionPool(
        certificateService: _certificateService,
        localDeviceIdProvider: () => _identity?.deviceId ?? '',
        localDeviceNameProvider: () => deviceName,
        localPlatform: platform,
        pingInterval: wsPingInterval,
        pongTimeout: wsPongTimeout,
        reconnectBackoff: reconnectBackoff,
      );
      _pool = pool;
      _messageTransport?.setLocalIdentity(
        deviceId: identity.deviceId,
        deviceName: deviceName,
      );
      _messageTransport?.attach(server: _server, pool: pool);
      _poolSub = pool.snapshotStream.listen((snapshot) {
        unawaited(_emitPeerSessions());
        if (!_activeTargetController.isClosed) {
          _activeTargetController.add(snapshot.activeTargetDeviceId);
        }
      });

      if (!startServer) {
        final storedDevices = await _localDataSource.getAll();
        final savedActive = await _localDataSource.getActiveTargetId();
        for (final device in storedDevices) {
          await pool.upsertPeer(
            deviceId: device.deviceId,
            host: device.lastKnownHost,
            port: device.lastKnownPort,
            certFp: device.certFingerprint,
            authToken: device.authToken,
            autoConnect: true,
          );
        }
        if (savedActive != null) {
          pool.setActiveTarget(savedActive);
        }
      }

      if (enableDiscovery) {
        try {
          await _discoveryService.start(
            deviceId: identity.deviceId,
            deviceName: deviceName,
            platform: platform,
            httpsPort: listeningPort,
            certFp: identity.certFingerprint,
            macAddress: macAddress,
          );
          _discoverySub = _discoveryService.peersStream.listen((records) {
            _latestDiscoveryRecords = records;
            unawaited(_handleDiscoveryUpdates(records));
          });
        } catch (_) {
          // Discovery port may already be busy on single-machine tests; manual IP/QR remain usable.
        }
      }

      final info = LocalDeviceInfo(
        deviceId: identity.deviceId,
        deviceName: deviceName,
        platform: platform,
        certFingerprint: identity.certFingerprint,
        localIpv4s: localIps,
        httpsPort: listeningPort,
        isServerListening: serverListening,
        capabilities: ProtocolConstants.supportedCapabilities,
        macAddress: macAddress,
      );
      _localInfo = info;
      _initialized = true;

      await _emitPeerSessions();
      return ApiSuccess(info);
    } on SocketException catch (e) {
      return ApiFailure(NetworkFailure('Failed to bind LAN server: ${e.message}'));
    } catch (e) {
      return ApiFailure(UnexpectedFailure('Failed to initialize LanBeam: $e'));
    }
  }

  Future<void> _handleDiscoveryUpdates(
    List<DiscoveredPeerRecord> records,
  ) async {
    // DHCP IP-drift healing: update saved peer IP ONLY if deviceId AND certFp match.
    for (final record in records) {
      final stored = await _localDataSource.getById(record.deviceId);
      if (stored == null) continue;
      if (stored.certFingerprint != record.certFp.toLowerCase()) continue;

      if (stored.lastKnownHost != record.host ||
          stored.lastKnownPort != record.httpsPort) {
        await _localDataSource.updateHost(
          deviceId: record.deviceId,
          host: record.host,
          port: record.httpsPort,
          lastSeenAt: record.lastSeenAt,
        );
        await _pool?.updatePeerHostFromDiscovery(
          deviceId: record.deviceId,
          discoveredCertFp: record.certFp,
          newHost: record.host,
          newPort: record.httpsPort,
        );
      }
    }
    await _emitDiscoveredPeers();
  }

  Future<void> _emitDiscoveredPeers() async {
    if (_discoveredPeersController.isClosed) return;
    final stored = await _localDataSource.getAll();
    final pairedIds = stored.map((d) => d.deviceId).toSet();

    final mapped = _latestDiscoveryRecords
        .map(
          (r) => DiscoveredPeer(
            deviceId: r.deviceId,
            deviceName: r.deviceName,
            platform: r.platform,
            host: r.host,
            httpsPort: r.httpsPort,
            certFingerprint: r.certFp,
            capabilities: r.capabilities,
            macAddress: r.macAddress,
            isPaired: pairedIds.contains(r.deviceId),
            lastSeenAt: r.lastSeenAt,
          ),
        )
        .toList(growable: false);
    _discoveredPeersController.add(mapped);
  }

  void _emitPairingSessionFromServer(ServerPairingSessionState? state) {
    if (_pairingSessionController.isClosed) return;
    final info = _localInfo;
    if (state == null || info == null) {
      _pairingSessionController.add(null);
      return;
    }
    final payload = PairingQrPayload(
      deviceId: info.deviceId,
      deviceName: info.deviceName,
      ips: info.localIpv4s,
      port: info.httpsPort,
      certFp: info.certFingerprint,
      nonce: state.nonce,
      pin: state.pin,
    );
    _pairingSessionController.add(
      PairingSession(
        qrUri: payload.toUri(),
        pin: state.pin,
        nonce: state.nonce,
        expiresAt: state.expiresAt,
        failedAttempts: state.failedAttempts,
        maxAttempts: state.maxAttempts,
        isLocked: state.isLocked,
      ),
    );
  }

  @override
  Future<ApiResult<void>> refreshDiscovery() async {
    try {
      await _discoveryService.broadcastProbe();
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(NetworkFailure('Discovery refresh failed: $e'));
    }
  }

  @override
  Future<ApiResult<PairingSession>> openPairingSession() async {
    final server = _server;
    final info = _localInfo;
    if (server == null || info == null) {
      return const ApiFailure(
        PlatformFailure('Pairing host server is not active on this device.'),
      );
    }

    try {
      final ips = await _networkHelper.getLocalIpv4Addresses();
      final updatedInfo = LocalDeviceInfo(
        deviceId: info.deviceId,
        deviceName: info.deviceName,
        platform: info.platform,
        certFingerprint: info.certFingerprint,
        localIpv4s: ips,
        httpsPort: server.port,
        isServerListening: server.isRunning,
        capabilities: info.capabilities,
        macAddress: info.macAddress,
      );
      _localInfo = updatedInfo;

      final state = server.openPairingSession();
      final qrUri = PairingQrPayload(
        deviceId: updatedInfo.deviceId,
        deviceName: updatedInfo.deviceName,
        ips: updatedInfo.localIpv4s,
        port: updatedInfo.httpsPort,
        certFp: updatedInfo.certFingerprint,
        nonce: state.nonce,
        pin: state.pin,
      ).toUri();

      return ApiSuccess(
        PairingSession(
          qrUri: qrUri,
          pin: state.pin,
          nonce: state.nonce,
          expiresAt: state.expiresAt,
          failedAttempts: state.failedAttempts,
          maxAttempts: state.maxAttempts,
          isLocked: state.isLocked,
        ),
      );
    } catch (e) {
      return ApiFailure(UnexpectedFailure('Failed to open pairing session: $e'));
    }
  }

  @override
  Future<ApiResult<void>> closePairingSession() async {
    _server?.closePairingSession();
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<TrustedDevice>> pairWithQrUri(String qrUri) async {
    PairingQrPayload payload;
    try {
      payload = PairingQrPayload.parse(qrUri);
    } on FormatException catch (e) {
      return ApiFailure(ValidationFailure(e.message));
    }

    return _performPairing(
      candidateHosts: payload.ips,
      port: payload.port,
      pin: payload.pin,
      expectedCertFp: payload.certFp,
      expectedNonce: payload.nonce,
    );
  }

  @override
  Future<ApiResult<TrustedDevice>> pairManually({
    required String host,
    required int port,
    required String pin,
  }) async {
    final trimmedHost = host.trim();
    final trimmedPin = pin.replaceAll(' ', '').trim();
    if (!ProtocolConstants.isValidIpv4(trimmedHost)) {
      return const ApiFailure(
        ValidationFailure('Enter a valid IPv4 address (e.g. 192.168.1.15).'),
      );
    }
    if (!ProtocolConstants.isValidPort(port)) {
      return const ApiFailure(
        ValidationFailure('Port must be between 1 and 65535.'),
      );
    }
    if (!ProtocolConstants.pinRegex.hasMatch(trimmedPin)) {
      return const ApiFailure(
        ValidationFailure('Enter the exact 6-digit PIN shown on the PC.'),
      );
    }

    return _performPairing(
      candidateHosts: [trimmedHost],
      port: port,
      pin: trimmedPin,
    );
  }

  Future<ApiResult<TrustedDevice>> _performPairing({
    required List<String> candidateHosts,
    required int port,
    required String pin,
    String? expectedCertFp,
    String? expectedNonce,
  }) async {
    try {
      final identity = _identity ?? await _certificateService.getOrCreateIdentity();
      _identity = identity;
      final localName = _resolveDeviceName();
      final localPlatform = _resolvePlatform();

      final resolved = candidateHosts.length > 1 && expectedCertFp != null
          ? await _httpClientDataSource.raceServerInfo(
              hosts: candidateHosts,
              port: port,
              expectedCertFp: expectedCertFp,
            )
          : await _httpClientDataSource.fetchServerInfo(
              host: candidateHosts.first,
              port: port,
              expectedCertFp: expectedCertFp,
            );

      final info = resolved.info;
      if (!info.pairingOpen || info.pairingNonce == null) {
        return const ApiFailure(
          PairingLockedFailure(
            'No active pairing session on this PC. Click "New Pairing Code".',
          ),
        );
      }

      final nonce = expectedNonce ?? info.pairingNonce!;
      if (expectedNonce != null && expectedNonce != info.pairingNonce) {
        return const ApiFailure(
          PairingLockedFailure(
            'This QR code is outdated. Generate a new code on the PC.',
          ),
        );
      }

      final hmacProof = HmacVerifier.computePairingProof(
        pin: pin,
        nonce: nonce,
        clientCertFp: identity.certFingerprint,
        serverCertFp: resolved.observedCertFp,
        clientDeviceId: identity.deviceId,
      );

      final response = await _httpClientDataSource.completePairing(
        host: resolved.host,
        port: port,
        pinnedServerCertFp: resolved.observedCertFp,
        clientDeviceId: identity.deviceId,
        clientDeviceName: localName,
        clientPlatform: localPlatform,
        clientCertFp: identity.certFingerprint,
        clientHttpsPort: _localInfo?.httpsPort ?? ProtocolConstants.defaultHttpsPort,
        hmacProof: hmacProof,
      );

      final now = DateTime.now();
      final model = StoredTrustedDeviceModel(
        deviceId: response.serverDeviceId,
        deviceName: response.serverDeviceName,
        platform: response.serverPlatform,
        certFingerprint: response.serverCertFp,
        authToken: response.authToken,
        lastKnownHost: resolved.host,
        lastKnownPort: port,
        capabilities: response.serverCapabilities,
        macAddress: response.serverMacAddress,
        pairedAt: now,
        lastSeenAt: now,
      );

      await _localDataSource.upsert(model);
      await _localDataSource.setActiveTargetId(model.deviceId);

      await _pool?.upsertPeer(
        deviceId: model.deviceId,
        host: model.lastKnownHost,
        port: model.lastKnownPort,
        certFp: model.certFingerprint,
        authToken: model.authToken,
        autoConnect: true,
      );
      _pool?.setActiveTarget(model.deviceId);

      await _emitPeerSessions();
      await _emitDiscoveredPeers();

      return ApiSuccess(model.toDomainEntity());
    } on TlsPinMismatchException catch (e) {
      return ApiFailure(TlsPinMismatchFailure(e.message));
    } on PairingHttpException catch (e) {
      if (e.statusCode == 423) {
        return ApiFailure(PairingLockedFailure(e.message));
      }
      if (e.statusCode == 403) {
        final suffix = e.remainingAttempts != null
            ? ' (${e.remainingAttempts} attempts left)'
            : '';
        return ApiFailure(AuthFailure('${e.message}$suffix'));
      }
      return ApiFailure(ServerFailure(e.message, statusCode: e.statusCode));
    } on TimeoutException {
      return const ApiFailure(
        NetworkFailure('Connection timed out. Check Wi-Fi / hotspot network.'),
      );
    } on SocketException catch (e) {
      return ApiFailure(
        NetworkFailure('Could not reach PC (${e.message}).'),
      );
    } on FormatException catch (e) {
      return ApiFailure(ValidationFailure(e.message));
    } catch (e) {
      return ApiFailure(UnexpectedFailure('Pairing failed: $e'));
    }
  }

  @override
  Future<ApiResult<void>> selectActiveTarget(String deviceId) async {
    final stored = await _localDataSource.getById(deviceId);
    if (stored == null) {
      return const ApiFailure(ValidationFailure('Selected device is not paired.'));
    }
    await _localDataSource.setActiveTargetId(deviceId);
    _pool?.setActiveTarget(deviceId);
    _messageTransport?.setHostActiveTargetPeerId(deviceId);
    await _emitPeerSessions();
    if (!_activeTargetController.isClosed) {
      _activeTargetController.add(deviceId);
    }
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> reconnectDevice(String deviceId) async {
    final pool = _pool;
    if (pool == null) {
      return const ApiFailure(PlatformFailure('Session pool not initialized.'));
    }
    await pool.reconnectPeer(deviceId);
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> reconnectAll() async {
    final pool = _pool;
    if (pool == null) {
      return const ApiFailure(PlatformFailure('Session pool not initialized.'));
    }
    await pool.reconnectAll();
    return const ApiSuccess(null);
  }

  @override
  Future<ApiResult<void>> unpairDevice(String deviceId) async {
    try {
      final stored = await _localDataSource.getById(deviceId);
      final identity = _identity;

      if (stored != null && identity != null && !startServer) {
        await _httpClientDataSource.sendUnpair(
          host: stored.lastKnownHost,
          port: stored.lastKnownPort,
          pinnedServerCertFp: stored.certFingerprint,
          localDeviceId: identity.deviceId,
          authToken: stored.authToken,
        );
      }

      await _server?.disconnectAndRevokeClient(deviceId);
      await _pool?.removePeer(deviceId, sendUnpairFrame: true);
      await _localDataSource.remove(deviceId);
      _messageTransport?.notifyPeerUnpaired(deviceId);

      final nextActive = await _localDataSource.getActiveTargetId();
      if (!_activeTargetController.isClosed) {
        _activeTargetController.add(nextActive);
      }
      await _emitPeerSessions();
      await _emitDiscoveredPeers();
      return const ApiSuccess(null);
    } catch (e) {
      return ApiFailure(StorageFailure('Failed to unpair device: $e'));
    }
  }

  @override
  Future<ApiResult<List<PeerSessionState>>> getPeerSessions() async {
    try {
      final sessions = await _buildPeerSessions();
      return ApiSuccess(sessions);
    } catch (e) {
      return ApiFailure(StorageFailure('Failed to load paired devices: $e'));
    }
  }

  Future<List<PeerSessionState>> _buildPeerSessions() async {
    final stored = await _localDataSource.getAll();
    final activeId =
        _pool?.currentSnapshot.activeTargetDeviceId ??
        await _localDataSource.getActiveTargetId();
    final poolSessions = _pool?.currentSnapshot.sessions ?? const {};
    final peerNames = <String, String>{};

    final list = <PeerSessionState>[];
    for (final model in stored) {
      final entity = model.toDomainEntity();
      peerNames[entity.deviceId] = entity.deviceName;
      if (startServer) {
        final isConnected = _connectedServerClients.contains(model.deviceId);
        list.add(
          PeerSessionState(
            device: entity,
            status: isConnected
                ? PeerConnectionStatus.connected
                : PeerConnectionStatus.disconnected,
            latencyMs: isConnected ? 1 : null,
            isActiveTarget: model.deviceId == activeId,
          ),
        );
      } else {
        final snap = poolSessions[model.deviceId];
        list.add(
          PeerSessionState(
            device: entity,
            status: _mapPoolStatus(snap?.status),
            latencyMs: snap?.latencyMs,
            isActiveTarget: model.deviceId == activeId,
          ),
        );
      }
    }

    _messageTransport?.updatePeerNames(peerNames);
    if (startServer) {
      _messageTransport?.setHostActiveTargetPeerId(activeId);
    }

    list.sort((a, b) => a.device.deviceName.compareTo(b.device.deviceName));
    return List<PeerSessionState>.unmodifiable(list);
  }

  PeerConnectionStatus _mapPoolStatus(PoolConnectionStatus? status) =>
      switch (status) {
        PoolConnectionStatus.connected => PeerConnectionStatus.connected,
        PoolConnectionStatus.connecting => PeerConnectionStatus.connecting,
        PoolConnectionStatus.reconnecting => PeerConnectionStatus.reconnecting,
        PoolConnectionStatus.unauthorized => PeerConnectionStatus.unauthorized,
        PoolConnectionStatus.disconnected ||
        null => PeerConnectionStatus.disconnected,
      };

  Future<void> _emitPeerSessions() async {
    if (_peerSessionsController.isClosed) return;
    final sessions = await _buildPeerSessions();
    if (!_peerSessionsController.isClosed) {
      _peerSessionsController.add(sessions);
    }
  }

  @override
  Future<void> dispose() async {
    await _discoverySub?.cancel();
    await _serverClientsSub?.cancel();
    await _serverPairingSub?.cancel();
    await _poolSub?.cancel();

    await _discoveryService.dispose();
    await _messageTransport?.detach();
    await _pool?.dispose();
    await _server?.dispose();

    if (!_discoveredPeersController.isClosed) {
      await _discoveredPeersController.close();
    }
    if (!_pairingSessionController.isClosed) {
      await _pairingSessionController.close();
    }
    if (!_peerSessionsController.isClosed) {
      await _peerSessionsController.close();
    }
    if (!_activeTargetController.isClosed) {
      await _activeTargetController.close();
    }
  }
}
