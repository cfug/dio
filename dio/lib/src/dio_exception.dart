import 'options.dart';
import 'response.dart';
import 'utils.dart' show warningLog;

/// Deprecated in favor of [DioExceptionType] and will be removed in future major versions.
@Deprecated('Use DioExceptionType instead. This will be removed in 6.0.0')
typedef DioErrorType = DioExceptionType;

/// [DioError] describes the exception info when a request failed.
@Deprecated('Use DioException instead. This will be removed in 6.0.0')
typedef DioError = DioException;

/// The exception enumeration indicates what type of exception
/// has happened during requests.
enum DioExceptionType {
  /// Caused by a connection timeout.
  connectionTimeout,

  /// It occurs when url is sent timeout.
  sendTimeout,

  /// It occurs when receiving timeout.
  receiveTimeout,

  /// Caused by an incorrect certificate as configured by [ValidateCertificate].
  badCertificate,

  /// The [DioException] was caused by an incorrect status code as configured by
  /// [ValidateStatus].
  badResponse,

  /// When the request is cancelled, dio will throw a error with this type.
  cancel,

  /// Caused for example by a `xhr.onError` or SocketExceptions.
  connectionError,

  /// Default error type, Some other [Error]. In this case, you can use the
  /// [DioException.error] if it is not null.
  unknown,

  /// It occurs when transforming timeout.
  transformTimeout,
}

extension _DioExceptionTypeExtension on DioExceptionType {
  String toPrettyDescription() {
    switch (this) {
      case DioExceptionType.connectionTimeout:
        return 'connection timeout';
      case DioExceptionType.sendTimeout:
        return 'send timeout';
      case DioExceptionType.receiveTimeout:
        return 'receive timeout';
      case DioExceptionType.transformTimeout:
        return 'transform timeout';
      case DioExceptionType.badCertificate:
        return 'bad certificate';
      case DioExceptionType.badResponse:
        return 'bad response';
      case DioExceptionType.cancel:
        return 'request cancelled';
      case DioExceptionType.connectionError:
        return 'connection error';
      case DioExceptionType.unknown:
        return 'unknown';
    }
  }
}

/// [DioException] describes the exception info when a request failed.
class DioException implements Exception {
  /// Prefer using one of the other constructors.
  /// They're most likely better fitting.
  DioException({
    required this.requestOptions,
    this.response,
    this.type = DioExceptionType.unknown,
    this.error,
    StackTrace? stackTrace,
    this.message,
  }) : stackTrace = identical(stackTrace, StackTrace.empty)
            ? requestOptions.sourceStackTrace ?? StackTrace.current
            : stackTrace ??
                requestOptions.sourceStackTrace ??
                StackTrace.current;

  factory DioException.badResponse({
    required int statusCode,
    required RequestOptions requestOptions,
    required Response response,
  }) =>
      DioException(
        type: DioExceptionType.badResponse,
        requestOptions: requestOptions,
        response: response,
        error: null,
        message: _badResponseExceptionMessage(statusCode),
      );

  factory DioException.connectionTimeout({
    required Duration timeout,
    required RequestOptions requestOptions,
    Object? error,
  }) =>
      DioException(
        type: DioExceptionType.connectionTimeout,
        requestOptions: requestOptions,
        response: null,
        error: error,
        message: 'The request connection took longer than $timeout '
            'and it was aborted. '
            'To get rid of this exception, try raising the '
            'RequestOptions.connectTimeout above the duration of $timeout or '
            'improve the response time of the server.',
      );

  factory DioException.sendTimeout({
    required Duration timeout,
    required RequestOptions requestOptions,
  }) =>
      DioException(
        type: DioExceptionType.sendTimeout,
        requestOptions: requestOptions,
        response: null,
        error: null,
        message: 'The request took longer than $timeout to send data. '
            'It was aborted. '
            'To get rid of this exception, try raising the '
            'RequestOptions.sendTimeout above the duration of $timeout or '
            'improve the response time of the server.',
      );

  factory DioException.receiveTimeout({
    required Duration timeout,
    required RequestOptions requestOptions,
    Object? error,
  }) =>
      DioException(
        type: DioExceptionType.receiveTimeout,
        requestOptions: requestOptions,
        response: null,
        error: error,
        message: 'The request took longer than $timeout to receive data. '
            'It was aborted. '
            'To get rid of this exception, try raising the '
            'RequestOptions.receiveTimeout above the duration of $timeout or '
            'improve the response time of the server.',
      );

  factory DioException.transformTimeout({
    required Duration timeout,
    required RequestOptions requestOptions,
    Object? error,
  }) =>
      DioException(
        type: DioExceptionType.transformTimeout,
        requestOptions: requestOptions,
        response: null,
        error: error,
        message: 'The request took longer than $timeout to transform data. '
            'It was aborted. '
            'To get rid of this exception, try raising the '
            'RequestOptions.transformTimeout above the duration of $timeout or '
            'improve the response data transformation.',
      );

  factory DioException.badCertificate({
    required RequestOptions requestOptions,
    Object? error,
  }) =>
      DioException(
        type: DioExceptionType.badCertificate,
        requestOptions: requestOptions,
        response: null,
        error: error,
        message: 'The certificate of the response is not approved.',
      );

  factory DioException.requestCancelled({
    required RequestOptions requestOptions,
    required Object? reason,
    StackTrace? stackTrace,
  }) =>
      DioException(
        type: DioExceptionType.cancel,
        requestOptions: requestOptions,
        response: null,
        error: reason,
        stackTrace: stackTrace,
        message: 'The request was manually cancelled by the user.',
      );

  factory DioException.connectionError({
    required RequestOptions requestOptions,
    required String reason,
    Object? error,
    StackTrace? stackTrace,
  }) =>
      DioException(
        type: DioExceptionType.connectionError,
        message: 'The connection errored: $reason '
            'This indicates an error which most likely cannot be solved by the library.',
        requestOptions: requestOptions,
        response: null,
        error: error,
        stackTrace: stackTrace,
      );

  /// Wraps a custom [error] and signals the request pipeline to rethrow
  /// [error] verbatim (preserving its runtime type) to the caller of the
  /// request method, instead of throwing this `DioException` wrapper.
  ///
  /// Use this from inside an [Interceptor] when you want callers to be
  /// able to `try { await dio.get(...) } on MyException catch (e)` and
  /// match by the original exception type.
  ///
  /// Example:
  /// ```dart
  /// dio.interceptors.add(InterceptorsWrapper(
  ///   onError: (err, handler) {
  ///     // The default `validateStatus` only accepts 2xx status codes,
  ///     // so a 401 response reaches `onError` instead of `onResponse`.
  ///     if (err.response?.statusCode == 401) {
  ///       handler.reject(DioException.custom(
  ///         UnauthorizedException(),
  ///         requestOptions: err.requestOptions,
  ///         response: err.response,
  ///       ));
  ///       return;
  ///     }
  ///     handler.next(err);
  ///   },
  /// ));
  ///
  /// try {
  ///   await dio.get('/protected');
  /// } on UnauthorizedException catch (_) {
  ///   // Matches.
  /// }
  /// ```
  ///
  /// Internally, the marker survives traversal through subsequent
  /// `onError` interceptors and through `QueuedInterceptor`s. The
  /// inner [error] is only thrown at the final boundary of `Dio.fetch`.
  ///
  /// Requests that an interceptor sends through the same `Dio` have that
  /// boundary too, so they throw [error] and not a [DioException]. Catch it
  /// there and pass it on with `handler.rejectCustom`.
  ///
  /// Resolves https://github.com/cfug/dio/issues/1950.
  factory DioException.custom(
    Object error, {
    required RequestOptions requestOptions,
    StackTrace? stackTrace,
    Response? response,
    String? message,
  }) =>
      _CustomDioException(
        type: DioExceptionType.unknown,
        requestOptions: requestOptions,
        response: response,
        error: error,
        stackTrace: stackTrace,
        message: message,
      );

  /// The request info for the request that throws exception.
  ///
  /// The info can be empty (e.g. `uri` equals to "")
  /// if the request was never submitted.
  final RequestOptions requestOptions;

  /// Response info, it may be `null` if the request can't reach to the
  /// HTTP server, for example, occurring a DNS error, network is not available.
  final Response? response;

  final DioExceptionType type;

  /// The original error/exception object;
  /// It's usually not null when `type` is [DioExceptionType.unknown].
  final Object? error;

  /// The stacktrace of the original error/exception object;
  /// It's usually not null when `type` is [DioExceptionType.unknown].
  final StackTrace stackTrace;

  /// The error message that throws a [DioException].
  final String? message;

  /// Users can customize the content of [toString] when thrown.
  static DioExceptionReadableStringBuilder readableStringBuilder =
      defaultDioExceptionReadableStringBuilder;

  /// Each exception can be override with a customized builder or fallback to
  /// the default [DioException.readableStringBuilder].
  DioExceptionReadableStringBuilder? stringBuilder;

  /// Generate a new [DioException] by combining given values and original values.
  DioException copyWith({
    RequestOptions? requestOptions,
    Response? response,
    DioExceptionType? type,
    Object? error,
    StackTrace? stackTrace,
    String? message,
  }) {
    final constructor = isCustom ? _CustomDioException.new : DioException.new;
    return constructor(
      requestOptions: requestOptions ?? this.requestOptions,
      response: response ?? this.response,
      type: type ?? this.type,
      error: error ?? this.error,
      stackTrace: stackTrace ?? this.stackTrace,
      message: message ?? this.message,
    );
  }

  @override
  String toString() {
    try {
      return stringBuilder?.call(this) ?? readableStringBuilder(this);
    } catch (e, s) {
      warningLog(e, s);
      return defaultDioExceptionReadableStringBuilder(this);
    }
  }

  /// Because of [ValidateStatus] we need to consider all status codes when
  /// creating a [DioException.badResponse].
  static String _badResponseExceptionMessage(int statusCode) {
    final String message;
    if (statusCode >= 100 && statusCode < 200) {
      message =
          'This is an informational response - the request was received, continuing processing';
    } else if (statusCode >= 200 && statusCode < 300) {
      message =
          'The request was successfully received, understood, and accepted';
    } else if (statusCode >= 300 && statusCode < 400) {
      message =
          'Redirection: further action needs to be taken in order to complete the request';
    } else if (statusCode >= 400 && statusCode < 500) {
      message =
          'Client error - the request contains bad syntax or cannot be fulfilled';
    } else if (statusCode >= 500 && statusCode < 600) {
      message =
          'Server error - the server failed to fulfil an apparently valid request';
    } else {
      message =
          'A response with a status code that is not within the range of inclusive 100 to exclusive 600'
          'is a non-standard response, possibly due to the server\'s software';
    }

    final buffer = StringBuffer();

    buffer.writeln(
      'This exception was thrown because the response has a status code of $statusCode '
      'and RequestOptions.validateStatus was configured to throw for this status code.',
    );
    buffer.writeln(
      'The status code of $statusCode has the following meaning: "$message"',
    );
    buffer.writeln(
      'Read more about status codes at https://developer.mozilla.org/en-US/docs/Web/HTTP/Status',
    );
    buffer.writeln(
      'In order to resolve this exception you typically have either to verify '
      'and fix your request code or you have to fix the server code.',
    );

    return buffer.toString();
  }
}

/// The [DioException] created by [DioException.custom] and by copying one.
///
/// The type itself is the marker behind [DioExceptionCustomExtension.isCustom].
/// A new member on [DioException], or a new parameter on
/// [DioException.copyWith], would break classes that implement or extend
/// [DioException], even if they never use custom exceptions.
class _CustomDioException extends DioException {
  _CustomDioException({
    required super.requestOptions,
    super.response,
    super.type,
    super.error,
    super.stackTrace,
    super.message,
  });
}

/// Identifies the exceptions created by [DioException.custom].
extension DioExceptionCustomExtension on DioException {
  /// Whether the request pipeline rethrows [error] verbatim at the final
  /// boundary of `Dio.fetch`, preserving its runtime type for the caller.
  ///
  /// `true` for exceptions created by [DioException.custom] or by the
  /// `rejectCustom(...)` helpers on interceptor handlers, and for their
  /// [copyWith] copies. `false` for every other [DioException], including
  /// subclasses and implementations, which already reach the caller as they
  /// are.
  bool get isCustom => this is _CustomDioException;
}

/// The readable string builder's signature of
/// [DioException.readableStringBuilder].
typedef DioExceptionReadableStringBuilder = String Function(DioException e);

/// The default implementation of building a readable string of [DioException].
String defaultDioExceptionReadableStringBuilder(DioException e) {
  final buffer = StringBuffer(
    'DioException [${e.type.toPrettyDescription()}]: '
    '${e.message}',
  );
  if (e.error != null) {
    buffer.writeln();
    buffer.write('Error: ${e.error}');
  }
  return buffer.toString();
}
