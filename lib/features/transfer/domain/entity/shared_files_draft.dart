import 'package:collection/collection.dart';

/// Pending file paths received from the Android Share Sheet (Gallery / Files).
///
/// Redacts raw filesystem paths in [toString].
final class SharedFilesDraft {
  final List<String> filePaths;
  final DateTime receivedAt;

  const SharedFilesDraft({
    required this.filePaths,
    required this.receivedAt,
  });

  static const ListEquality<String> _listEq = ListEquality<String>();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SharedFilesDraft &&
          _listEq.equals(other.filePaths, filePaths) &&
          other.receivedAt == receivedAt;

  @override
  int get hashCode => Object.hash(_listEq.hash(filePaths), receivedAt);

  @override
  String toString() => 'SharedFilesDraft(count: ${filePaths.length})';
}
