import 'package:dio/dio.dart';

/// What the callers of `dio` catch instead of a [DioException].
class UnauthorizedException implements Exception {
  UnauthorizedException(this.uri);

  final Uri uri;

  @override
  String toString() => 'UnauthorizedException: $uri';
}

void main() async {
  final dio = Dio();
  dio.options.baseUrl = 'https://httpbin.org/';
  dio.interceptors.add(
    InterceptorsWrapper(
      onError: (error, handler) {
        // The default `validateStatus` only accepts 2xx status codes,
        // so a 401 response reaches `onError` instead of `onResponse`.
        if (error.response?.statusCode == 401) {
          return handler.rejectCustom(
            UnauthorizedException(error.requestOptions.uri),
            error.requestOptions,
          );
        }
        handler.next(error);
      },
    ),
  );

  try {
    await dio.get('/status/401');
  } on UnauthorizedException catch (e) {
    print(e);
  }

  // Errors that no interceptor customizes are still `DioException`s.
  try {
    await dio.get('/status/404');
  } on DioException catch (e) {
    assert(e.response!.statusCode == 404);
    print(e);
  }
}
