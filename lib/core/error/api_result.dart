import 'failures.dart';

/// Discriminated union representing a typed repository result.
sealed class ApiResult<T> {
  const ApiResult();

  bool get isSuccess => this is ApiSuccess<T>;
  bool get isFailure => this is ApiFailure<T>;
}

final class ApiSuccess<T> extends ApiResult<T> {
  final T data;

  const ApiSuccess(this.data);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ApiSuccess<T> && other.data == data;

  @override
  int get hashCode => Object.hash(runtimeType, data);

  @override
  String toString() => 'ApiSuccess($data)';
}

final class ApiFailure<T> extends ApiResult<T> {
  final Failure failure;

  const ApiFailure(this.failure);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ApiFailure<T> && other.failure == failure;

  @override
  int get hashCode => Object.hash(runtimeType, failure);

  @override
  String toString() => 'ApiFailure($failure)';
}
