import 'dart:async';
import 'package:dio/dio.dart';
import 'package:test/test.dart';

void main() {
  test(
      'QueuedInterceptor should catch synchronous errors in onRequest and reject handler',
      () async {
    final dio = Dio();
    dio.interceptors.add(
      QueuedInterceptorsWrapper(
        onRequest: (options, handler) {
          throw Exception('Oops');
        },
      ),
    );
    dio.httpClientAdapter = _MockAdapter();

    try {
      await dio.get('https://example.com').timeout(const Duration(seconds: 1));
      fail('Should have failed');
    } on DioException catch (e) {
      expect(e.error, isA<Exception>());
      expect(e.error.toString(), contains('Oops'));
    } catch (e) {
      fail('Thrown unexpected error: $e');
    }
  });

  test(
      'QueuedInterceptor should catch synchronous errors in onResponse and reject handler',
      () async {
    final dio = Dio();
    dio.interceptors.add(
      QueuedInterceptorsWrapper(
        onResponse: (response, handler) {
          throw Exception('Oops in Response');
        },
      ),
    );
    dio.httpClientAdapter = _MockAdapter();

    try {
      await dio.get('https://example.com').timeout(const Duration(seconds: 1));
      fail('Should have failed');
    } on DioException catch (e) {
      expect(e.error, isA<Exception>());
      expect(e.error.toString(), contains('Oops in Response'));
    } catch (e) {
      fail('Thrown unexpected error: $e');
    }
  });

  test(
      'QueuedInterceptor should catch synchronous errors in onError and pass to next handler',
      () async {
    final dio = Dio();
    dio.interceptors.add(
      QueuedInterceptorsWrapper(
        onError: (error, handler) {
          throw Exception('Oops in Error Handler');
        },
      ),
    );
    dio.httpClientAdapter = _FailingMockAdapter();

    try {
      await dio.get('https://example.com').timeout(const Duration(seconds: 1));
      fail('Should have failed');
    } on DioException catch (e) {
      expect(e.error, isA<Exception>());
      expect(e.error.toString(), contains('Oops in Error Handler'));
    } catch (e) {
      fail('Thrown unexpected error: $e');
    }
  });

  test(
      'QueuedInterceptor should catch asynchronous errors in onRequest and release the queue',
      () async {
    final dio = Dio()
      ..httpClientAdapter = _MockAdapter()
      ..interceptors.add(_AsyncRequestErrorQueuedInterceptor());

    final firstRequest = dio.get('https://example.com/first');
    final firstFailure = expectLater(
      firstRequest,
      throwsA(
        isA<DioException>().having(
          (error) => error.error,
          'error',
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'Async request error',
          ),
        ),
      ),
    );
    final secondResponse = await dio
        .get('https://example.com/second')
        .timeout(const Duration(seconds: 1));

    expect(secondResponse.statusCode, 200);
    await firstFailure;
  });

  test(
      'QueuedInterceptor should catch asynchronous errors in onResponse and release the queue',
      () async {
    var responseCount = 0;
    final dio = Dio()
      ..httpClientAdapter = _MockAdapter()
      ..interceptors.add(
        QueuedInterceptorsWrapper(
          onResponse: (response, handler) async {
            responseCount++;
            await Future<void>.value();
            if (responseCount == 1) {
              throw StateError('Async response error');
            }
            handler.next(response);
          },
        ),
      );

    final firstRequest = dio.get('https://example.com/first');
    final firstFailure = expectLater(
      firstRequest,
      throwsA(
        isA<DioException>().having(
          (error) => error.error,
          'error',
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'Async response error',
          ),
        ),
      ),
    );
    final secondResponse = await dio
        .get('https://example.com/second')
        .timeout(const Duration(seconds: 1));

    expect(secondResponse.statusCode, 200);
    expect(responseCount, 2);
    await firstFailure;
  });

  test(
      'QueuedInterceptor should catch asynchronous errors in onError and release the queue',
      () async {
    var errorCount = 0;
    final dio = Dio()
      ..httpClientAdapter = _FailingMockAdapter()
      ..interceptors.add(
        QueuedInterceptorsWrapper(
          onError: (error, handler) async {
            errorCount++;
            await Future<void>.value();
            if (errorCount == 1) {
              throw StateError('Async error interceptor error');
            }
            handler.next(error);
          },
        ),
      );

    final firstRequest = dio.get('https://example.com/first');
    final firstFailure = expectLater(
      firstRequest,
      throwsA(
        isA<DioException>().having(
          (error) => error.error,
          'error',
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'Async error interceptor error',
          ),
        ),
      ),
    );
    final secondRequest = dio.get('https://example.com/second');
    final secondFailure = expectLater(
      secondRequest.timeout(const Duration(seconds: 1)),
      throwsA(
        isA<DioException>().having(
          (error) => error.message,
          'message',
          'Mock request failed',
        ),
      ),
    );

    await Future.wait([firstFailure, secondFailure]);
    expect(errorCount, 2);
  });

  test('implements QueuedInterceptor sees a successful request', () async {
    final interceptor = _ImplementsQueuedInterceptor();
    final dio = Dio()
      ..httpClientAdapter = _MockAdapter()
      ..interceptors.add(interceptor);

    final response = await dio.get<dynamic>('https://example.com/a');

    expect(response.statusCode, 200);
    expect(interceptor.events, ['request /a', 'response /a']);
  });

  test('implements QueuedInterceptor sees a failed request', () async {
    final interceptor = _ImplementsQueuedInterceptor();
    final dio = Dio()
      ..httpClientAdapter = _FailingMockAdapter()
      ..interceptors.add(interceptor);

    await expectLater(
      dio.get<dynamic>('https://example.com/a'),
      throwsA(
        isA<DioException>()
            .having((e) => e.message, 'message', 'Mock request failed'),
      ),
    );
    expect(interceptor.events, ['request /a', 'error /a']);
  });

  test('implements QueuedInterceptor runs concurrent callbacks one at a time',
      () async {
    final firstStarted = Completer<void>();
    final releaseFirst = Completer<void>();
    final interceptor = _ImplementsQueuedInterceptor(
      beforeRequest: (options) async {
        if (options.uri.path == '/a') {
          firstStarted.complete();
          await releaseFirst.future;
        }
      },
    );
    final dio = Dio()
      ..httpClientAdapter = _MockAdapter()
      ..interceptors.add(interceptor);

    final first = dio.get<dynamic>('https://example.com/a');
    await firstStarted.future;
    final second = dio.get<dynamic>('https://example.com/b');
    // Long enough for the second request to reach the interceptor.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(interceptor.events, ['request /a']);

    releaseFirst.complete();
    await Future.wait([first, second]);
    expect(
      interceptor.events.where((e) => e.startsWith('request')),
      ['request /a', 'request /b'],
    );
  });

  test('Reproduces issue #2138 scenario with QueuedInterceptor', () async {
    final dio = Dio();

    dio.interceptors.add(_QueuedInterceptorWithError());
    dio.httpClientAdapter = _MockAdapter();

    try {
      await dio.get('https://google.com').timeout(const Duration(seconds: 1));
      fail('Should have failed');
    } on DioException catch (e) {
      expect(e.error, isA<Exception>());
      expect(e.error.toString(), contains('some error'));
    } catch (e) {
      fail('Thrown unexpected error: $e');
    }
  });

  test(
      'QueuedInterceptor should not stall the queue when the active request is '
      'cancelled mid-callback', () async {
    final dio = Dio();
    dio.httpClientAdapter = _MockAdapter();

    final tokenA = CancelToken();
    final aOnRequestStarted = Completer<void>();

    dio.interceptors.add(
      QueuedInterceptorsWrapper(
        onRequest: (options, handler) async {
          // Simulate a slow async step (e.g. refreshing auth) that has NOT yet
          // called handler.next when the request is cancelled.
          if (options.path.contains('reqA')) {
            aOnRequestStarted.complete();
            await Future.delayed(const Duration(seconds: 5));
          }
          handler.next(options);
        },
      ),
    );

    // A becomes the active queued task; it is expected to be cancelled.
    final futureA = dio.get(
      'https://example.com/test?reqA',
      cancelToken: tokenA,
    );
    // Install the rejection expectation up-front so its error listener is
    // attached to [futureA] before the cancellation propagates. Without this
    // the unawaited rejection would leak as an unhandled async error into
    // subsequent tests; the returned future is awaited at the end of the
    // test so the assertion is actually verified.
    final aRejected = expectLater(
      futureA,
      throwsA(
        isA<DioException>()
            .having((e) => e.type, 'type', DioExceptionType.cancel),
      ),
    );

    await aOnRequestStarted.future;

    // B is an independent request with NO cancel token, queued behind A on the
    // same QueuedInterceptor.
    final futureB = dio.get('https://example.com/test?reqB');

    // Cancel A while it is the active queued task.
    tokenA.cancel('cancel A');

    // B must complete promptly; if the queue stalled this times out.
    final response = await futureB.timeout(
      const Duration(seconds: 2),
      onTimeout: () => throw StateError(
        'Queue stalled: a non-cancelled request never ran after the active '
        'queued task was cancelled.',
      ),
    );
    expect(response.statusCode, 200);

    await aRejected;
  });

  test(
      'QueuedInterceptor should not stall the response queue when the active '
      'response is cancelled mid-callback', () async {
    final dio = Dio();
    dio.httpClientAdapter = _MockAdapter();

    final tokenA = CancelToken();
    final aOnResponseStarted = Completer<void>();

    dio.interceptors.add(
      QueuedInterceptorsWrapper(
        onResponse: (response, handler) async {
          if (response.requestOptions.path.contains('reqA')) {
            aOnResponseStarted.complete();
            await Future.delayed(const Duration(seconds: 5));
          }
          handler.next(response);
        },
      ),
    );

    final futureA = dio.get(
      'https://example.com/test?reqA',
      cancelToken: tokenA,
    );
    // See test above: install the rejection assertion up-front so its
    // listener is attached before cancellation, then await it at the end.
    final aRejected = expectLater(
      futureA,
      throwsA(
        isA<DioException>()
            .having((e) => e.type, 'type', DioExceptionType.cancel),
      ),
    );

    await aOnResponseStarted.future;

    final futureB = dio.get('https://example.com/test?reqB');
    tokenA.cancel('cancel A');

    final response = await futureB.timeout(
      const Duration(seconds: 2),
      onTimeout: () => throw StateError(
        'Response queue stalled: a non-cancelled request never ran after the '
        'active queued response task was cancelled.',
      ),
    );
    expect(response.statusCode, 200);

    await aRejected;
  });
}

class _MockAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      '{}',
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FailingMockAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future? cancelFuture,
  ) async {
    throw DioException(
      requestOptions: options,
      message: 'Mock request failed',
    );
  }

  @override
  void close({bool force = false}) {}
}

class _QueuedInterceptorWithError extends QueuedInterceptor {
  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) {
    throw Exception('some error');
  }

  @override
  void onResponse(
    Response response,
    ResponseInterceptorHandler handler,
  ) {
    handler.next(response);
  }

  @override
  void onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) {
    handler.next(err);
  }
}

class _AsyncRequestErrorQueuedInterceptor extends QueuedInterceptor {
  int requestCount = 0;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    requestCount++;
    await Future<void>.value();
    if (requestCount == 1) {
      throw StateError('Async request error');
    }
    handler.next(options);
  }
}

/// A class that **implements** [QueuedInterceptor] rather than extending it,
/// so it has none of the class's private members.
///
/// Regression guard for https://github.com/cfug/dio/issues/2663.
class _ImplementsQueuedInterceptor implements QueuedInterceptor {
  _ImplementsQueuedInterceptor({this.beforeRequest});

  final Future<void> Function(RequestOptions options)? beforeRequest;
  final events = <String>[];

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    events.add('request ${options.uri.path}');
    await beforeRequest?.call(options);
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    events.add('response ${response.requestOptions.uri.path}');
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    events.add('error ${err.requestOptions.uri.path}');
    handler.next(err);
  }
}
