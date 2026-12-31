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
    final aRelease = Completer<void>();

    dio.interceptors.add(
      QueuedInterceptorsWrapper(
        onRequest: (options, handler) async {
          // Simulate an async step (e.g. refreshing auth) that has NOT yet
          // called handler.next when the request is cancelled.
          if (options.path.contains('reqA')) {
            aOnRequestStarted.complete();
            await aRelease.future;
            // Return without completing the handler: cancellation already
            // completed the request future, and the queue must still move on.
            return;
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

    // Cancel A while it is the active queued task, then let its callback
    // return without completing the handler.
    tokenA.cancel('cancel A');
    aRelease.complete();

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
    final aRelease = Completer<void>();

    dio.interceptors.add(
      QueuedInterceptorsWrapper(
        onResponse: (response, handler) async {
          if (response.requestOptions.path.contains('reqA')) {
            aOnResponseStarted.complete();
            await aRelease.future;
            // Return without completing the handler; see the request-queue
            // test above.
            return;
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
    aRelease.complete();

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

  test(
      'QueuedInterceptor does not start the next callback before the '
      'cancelled active callback completes', () async {
    final dio = Dio();
    dio.httpClientAdapter = _UnauthorizedMockAdapter();

    final tokenA = CancelToken();
    final aOnErrorStarted = Completer<void>();
    final releaseA = Completer<void>();
    var aCallbackFinished = false;
    var bCallbackStarted = false;

    dio.interceptors.add(
      QueuedInterceptorsWrapper(
        onError: (error, handler) async {
          if (error.requestOptions.path.contains('/a')) {
            aOnErrorStarted.complete();
            // Simulate a token refresh that is still in flight when the
            // request is cancelled.
            await releaseA.future;
            aCallbackFinished = true;
          } else if (error.requestOptions.path.contains('/b')) {
            bCallbackStarted = true;
          }
          handler.next(error);
        },
      ),
    );

    final futureA = dio.get('https://example.com/a', cancelToken: tokenA);
    final aRejected = expectLater(
      futureA,
      throwsA(
        isA<DioException>()
            .having((e) => e.type, 'type', DioExceptionType.cancel),
      ),
    );

    await aOnErrorStarted.future;

    final futureB = dio.get('https://example.com/b');
    final bRejected = expectLater(futureB, throwsA(isA<DioException>()));

    // Let B reach the queued error interceptor behind A.
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // Cancel A while its onError callback is still awaiting the refresh.
    tokenA.cancel('cancel A');

    // Give an incorrectly released queue time to start B's callback.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      bCallbackStarted,
      isFalse,
      reason: 'The next queued callback started while the cancelled active '
          'callback was still running.',
    );
    expect(aCallbackFinished, isFalse);

    releaseA.complete();
    await Future.wait([aRejected, bRejected]);
    expect(bCallbackStarted, isTrue);
  });

  // A direct subclass returns its Future to the queue, unlike
  // QueuedInterceptorsWrapper, whose callbacks are typed `void`.
  group('direct QueuedInterceptor subclass with an async override', () {
    late Dio dio;
    late _RefreshInterceptor interceptor;
    late CancelToken tokenA;
    late Future<void> aRejected;
    late Future<void> bRejected;

    Future<void> cancelWhileRefreshing({required bool completeHandler}) async {
      interceptor = _RefreshInterceptor(completeHandler: completeHandler);
      dio = Dio()
        ..httpClientAdapter = _UnauthorizedMockAdapter()
        ..interceptors.add(interceptor);
      tokenA = CancelToken();

      aRejected = expectLater(
        dio.get('https://example.com/a', cancelToken: tokenA),
        throwsA(
          isA<DioException>()
              .having((e) => e.type, 'type', DioExceptionType.cancel),
        ),
      );
      await interceptor.refreshStarted.future;

      bRejected = expectLater(
        dio.get('https://example.com/b'),
        throwsA(isA<DioException>()),
      );
      // Let B reach the queue behind A, then cancel A mid-refresh.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      tokenA.cancel('cancel A');
      // Give an incorrectly released queue time to start B's callback.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    test('does not start the next callback while the cancelled one is awaiting',
        () async {
      await cancelWhileRefreshing(completeHandler: true);
      expect(interceptor.events, ['start /a']);

      interceptor.releaseRefresh.complete();
      await Future.wait([aRejected, bRejected]);
      expect(interceptor.events, ['start /a', 'end /a', 'start /b']);
    });

    test(
        'advances once the cancelled callback returns without completing '
        'its handler', () async {
      await cancelWhileRefreshing(completeHandler: false);
      expect(interceptor.events, ['start /a']);

      interceptor.releaseRefresh.complete();
      // B must complete promptly; if the queue stalled this times out.
      await Future.wait([aRejected, bRejected])
          .timeout(const Duration(seconds: 2));
      expect(interceptor.events, ['start /a', 'end /a', 'start /b']);
    });
  });
}

class _RefreshInterceptor extends QueuedInterceptor {
  _RefreshInterceptor({required this.completeHandler});

  /// Whether the callback for `/a` completes its handler after the refresh.
  final bool completeHandler;
  final events = <String>[];
  final refreshStarted = Completer<void>();
  final releaseRefresh = Completer<void>();

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final path = err.requestOptions.uri.path;
    events.add('start $path');
    if (path == '/a') {
      refreshStarted.complete();
      await releaseRefresh.future;
      events.add('end $path');
      if (!completeHandler) {
        return;
      }
    }
    handler.next(err);
  }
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

class _UnauthorizedMockAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      '{}',
      401,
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
