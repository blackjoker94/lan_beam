import 'dart:convert';

import 'package:collection/collection.dart';

import 'protocol_constants.dart';

/// Bidirectional WSS control message envelope for `lanbeam/1`.
final class WireEnvelope {
  final String id;
  final String type;
  final int ts;
  final Map<String, Object?> payload;

  const WireEnvelope({
    required this.id,
    required this.type,
    required this.ts,
    this.payload = const {},
  });

  static const DeepCollectionEquality _deepEq = DeepCollectionEquality();

  Map<String, Object?> toJson() => {
    'id': id,
    'type': type,
    'ts': ts,
    'payload': payload,
  };

  /// Encodes this envelope as UTF-8 JSON and rejects oversized frames.
  String encode() {
    if (id.trim().isEmpty || type.trim().isEmpty) {
      throw const FormatException('Envelope id and type must be non-empty.');
    }
    final encoded = jsonEncode(toJson());
    if (utf8.encode(encoded).length > ProtocolConstants.maxWsFrameBytes) {
      throw const FormatException(
        'Envelope exceeds maximum allowed WebSocket frame size (64 KB).',
      );
    }
    return encoded;
  }

  /// Decodes and validates an incoming UTF-8 JSON control envelope.
  factory WireEnvelope.decode(String raw) {
    final byteLength = utf8.encode(raw).length;
    if (byteLength == 0 || byteLength > ProtocolConstants.maxWsFrameBytes) {
      throw const FormatException('Envelope frame size is out of bounds.');
    }

    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Envelope JSON must be an object.');
    }

    final id = decoded['id'];
    final type = decoded['type'];
    final ts = decoded['ts'];
    final payload = decoded['payload'];

    if (id is! String || id.trim().isEmpty) {
      throw const FormatException('Envelope missing valid string id.');
    }
    if (type is! String || type.trim().isEmpty) {
      throw const FormatException('Envelope missing valid string type.');
    }
    if (ts is! int) {
      throw const FormatException('Envelope missing valid integer ts.');
    }
    if (payload != null && payload is! Map<String, dynamic>) {
      throw const FormatException('Envelope payload must be a JSON object.');
    }

    return WireEnvelope(
      id: id,
      type: type,
      ts: ts,
      payload: payload == null
          ? const {}
          : Map<String, Object?>.unmodifiable(
              payload.map((key, value) => MapEntry(key, value)),
            ),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WireEnvelope &&
          other.id == id &&
          other.type == type &&
          other.ts == ts &&
          _deepEq.equals(other.payload, payload);

  @override
  int get hashCode =>
      Object.hash(id, type, ts, _deepEq.hash(payload));

  @override
  String toString() => 'WireEnvelope(id: $id, type: $type, ts: $ts)';
}
