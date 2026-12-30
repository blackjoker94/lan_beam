import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failure_message_mapper.dart';
import '../../../../core/protocol/pairing_qr_payload.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../domain/entity/discovered_peer.dart';
import '../../domain/entity/pairing_session.dart';
import '../../domain/repo/pairing_repo.dart';
import 'pairing_state.dart';

/// Manages local node initialization, UDP discovery refresh, Windows pairing
/// QR/PIN session generation, and Android QR/Manual pairing submission.
class PairingCubit extends Cubit<PairingState> {
  final PairingRepo _repo;
  StreamSubscription<List<DiscoveredPeer>>? _peersSub;
  StreamSubscription<PairingSession?>? _sessionSub;

  PairingCubit(this._repo) : super(const PairingInitial());

  Future<void> initialize({bool openHostPairingSession = false}) async {
    emit(const PairingLoading());

    final result = await _repo.initialize();
    if (isClosed) return;

    switch (result) {
      case ApiFailure(:final failure):
        emit(PairingError(mapFailureToMessage(failure)));
      case ApiSuccess(:final data):
        _subscribeStreams();
        emit(PairingLoaded(localInfo: data));
        if (openHostPairingSession && data.isServerListening) {
          await openPairingSession();
        }
    }
  }

  void _subscribeStreams() {
    _peersSub?.cancel();
    _peersSub = _repo.discoveredPeersStream.listen((peers) {
      final current = state;
      if (isClosed || current is! PairingLoaded) return;
      emit(current.copyWith(discoveredPeers: peers, isScanning: false));
    });

    _sessionSub?.cancel();
    _sessionSub = _repo.activePairingSessionStream.listen((session) {
      final current = state;
      if (isClosed || current is! PairingLoaded) return;
      emit(current.copyWith(activeSession: () => session));
    });
  }

  Future<void> refreshDiscovery() async {
    final current = state;
    if (current is! PairingLoaded) return;

    emit(current.copyWith(isScanning: true, actionError: () => null));
    final result = await _repo.refreshDiscovery();
    if (isClosed) return;

    final latest = state;
    if (latest is! PairingLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(latest.copyWith(isScanning: false));
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isScanning: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> openPairingSession() async {
    final current = state;
    if (current is! PairingLoaded) return;

    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
    final result = await _repo.openPairingSession();
    if (isClosed) return;

    final latest = state;
    if (latest is! PairingLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(latest.copyWith(activeSession: () => data));
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> closePairingSession() async {
    final result = await _repo.closePairingSession();
    if (isClosed) return;
    final latest = state;
    if (latest is! PairingLoaded) return;
    if (result is ApiSuccess<void>) {
      emit(latest.copyWith(activeSession: () => null));
    }
  }

  Future<void> pairWithQrUri(String rawUri) async {
    final current = state;
    if (current is! PairingLoaded) return;

    // Inline validation short-circuit before calling repository.
    try {
      PairingQrPayload.parse(rawUri);
    } on FormatException catch (e) {
      emit(
        current.copyWith(
          actionError: () => e.message,
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        isPairingInProgress: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final result = await _repo.pairWithQrUri(rawUri);
    if (isClosed) return;

    final latest = state;
    if (latest is! PairingLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isPairingInProgress: false,
            actionSuccessMessage: () => 'Paired with ${data.deviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isPairingInProgress: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> pairManually({
    required String host,
    required String portText,
    required String pin,
  }) async {
    final current = state;
    if (current is! PairingLoaded) return;

    final trimmedHost = host.trim();
    final port = int.tryParse(portText.trim());
    final cleanPin = pin.replaceAll(' ', '').trim();

    if (!ProtocolConstants.isValidIpv4(trimmedHost)) {
      emit(
        current.copyWith(
          actionError: () => 'Enter a valid IPv4 address (e.g. 192.168.1.15).',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }
    if (port == null || !ProtocolConstants.isValidPort(port)) {
      emit(
        current.copyWith(
          actionError: () => 'Enter a valid port between 1 and 65535.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }
    if (!ProtocolConstants.pinRegex.hasMatch(cleanPin)) {
      emit(
        current.copyWith(
          actionError: () => 'Enter the exact 6-digit PIN shown on the PC.',
          actionSuccessMessage: () => null,
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        isPairingInProgress: true,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final result = await _repo.pairManually(
      host: trimmedHost,
      port: port,
      pin: cleanPin,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! PairingLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            isPairingInProgress: false,
            actionSuccessMessage: () => 'Paired with ${data.deviceName}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            isPairingInProgress: false,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  void clearActionMessages() {
    final current = state;
    if (current is! PairingLoaded) return;
    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _peersSub?.cancel();
    await _sessionSub?.cancel();
    return super.close();
  }
}
