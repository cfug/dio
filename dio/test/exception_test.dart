@TestOn('vm')
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:test/test.dart';

import 'local_https_server.dart';

void main() {
  /// https://github.com/cfug/diox/issues/66
  test('Ensure DioException is an Exception', () {
    final error = DioException(requestOptions: RequestOptions());
    expect(error, isA<Exception>());
  });

  test('DioExceptionType keeps existing enum indices stable', () {
    expect(DioExceptionType.connectionTimeout.index, 0);
    expect(DioExceptionType.sendTimeout.index, 1);
    expect(DioExceptionType.receiveTimeout.index, 2);
    expect(DioExceptionType.badCertificate.index, 3);
    expect(DioExceptionType.badResponse.index, 4);
    expect(DioExceptionType.cancel.index, 5);
    expect(DioExceptionType.connectionError.index, 6);
    expect(DioExceptionType.unknown.index, 7);
    expect(DioExceptionType.transformTimeout.index, 8);
  });

  group(
    'TLS',
    () {
      late LocalHttpsServer server;
      setUpAll(() async => server = await LocalHttpsServer.start());
      final handshakeFailure = throwsA(
        isA<DioException>().having(
          (e) => e.error,
          'cause',
          isA<HandshakeException>(),
        ),
      );

      test('catch DioException: hostname mismatch', () async {
        final dio = server.client();
        expect((await dio.get(server.trustedUrl)).statusCode, 200);
        await expectLater(dio.get(server.mismatchedUrl), handshakeFailure);
      });

      test('allow invalid certificates with explicit approval', () async {
        final strict = server.client();
        final approving =
            server.client(badCertificateCallback: (_, __, ___) => true);
        for (final url in [
          server.mismatchedUrl,
          await server.serveExpired(),
          await server.serveSelfSigned(),
        ]) {
          await expectLater(strict.get(url), handshakeFailure);
          expect((await approving.get(url)).statusCode, 200);
        }
      });
    },
    tags: 'tls',
  );

  test('DioExceptionReadableStringBuilder', () {
    final requestOptions = RequestOptions(path: 'just/a/test', method: 'POST');
    final exception = DioException(
      requestOptions: requestOptions,
      response: Response(requestOptions: requestOptions),
      error: 'test',
      message: 'test message',
      stackTrace: StackTrace.current,
    );
    DioException.readableStringBuilder = (e) => 'Hey, Dio throws an exception: '
        '${e.requestOptions.path}, '
        '${e.requestOptions.method}, '
        '${e.type}, '
        '${e.error}, '
        '${e.stackTrace}, '
        '${e.message}';
    expect(
      exception.toString(),
      'Hey, Dio throws an exception: '
      'just/a/test, '
      'POST, '
      'DioExceptionType.unknown, '
      'test, '
      '${exception.stackTrace}, '
      'test message',
    );
    exception.stringBuilder = (e) => 'Locally override: ${e.message}';
    expect(exception.toString(), 'Locally override: test message');
  });
}
