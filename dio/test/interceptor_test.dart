import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/src/dio_mixin.dart';
import 'package:dio/src/interceptors/imply_content_type.dart';
import 'package:test/test.dart';

import 'mock/adapters.dart';

class MyInterceptor extends Interceptor {
  int requestCount = 0;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    requestCount++;
    return super.onRequest(options, handler);
  }
}

class _MyApiException implements Exception {
  _MyApiException(this.code);

  final String code;

  @override
  String toString() => '_MyApiException($code)';
}

void main() {
  const duplicateCompletionMessage = 'The `handler` has already been called, '
      'make sure each handler gets called only once.';

  test('Throws precise StateError for duplicate calls', () async {
    final duplicateRequestCallsDio = Dio()
      ..options.baseUrl = MockAdapter.mockBase
      ..httpClientAdapter = MockAdapter()
      ..interceptors.addAll([
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler
                .next(options.copyWith(method: 'POST', path: '/replacement'));
          },
        ),
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.next(options);
            handler.next(options);
          },
        ),
      ]);
    final duplicateResponseCalls = Dio()
      ..options.baseUrl = MockAdapter.mockBase
      ..httpClientAdapter = MockAdapter()
      ..interceptors.add(
        InterceptorsWrapper(
          onResponse: (response, handler) {
            handler.resolve(response);
            handler.resolve(response);
          },
        ),
      );
    final duplicateErrorCalls = Dio()
      ..options.baseUrl = MockAdapter.mockBase
      ..httpClientAdapter = MockAdapter()
      ..interceptors.add(
        InterceptorsWrapper(
          onError: (error, handler) {
            handler.resolve(Response(requestOptions: error.requestOptions));
            handler.resolve(Response(requestOptions: error.requestOptions));
          },
        ),
      );
    await expectLater(
      duplicateRequestCallsDio.get('/test'),
      throwsA(
        allOf([
          isA<DioException>(),
          (DioException e) => e.error is StateError,
          (DioException e) =>
              (e.error as StateError).message ==
              '$duplicateCompletionMessage (POST /replacement)',
        ]),
      ),
    );
    await expectLater(
      duplicateResponseCalls.get('/test'),
      throwsA(
        allOf([
          isA<DioException>(),
          (DioException e) => e.error is StateError,
          (DioException e) =>
              (e.error as StateError).message ==
              '$duplicateCompletionMessage (GET /test)',
        ]),
      ),
    );
    await expectLater(
      duplicateErrorCalls.get('/'),
      throwsA(
        allOf([
          isA<DioException>(),
          (DioException e) => e.error is StateError,
          (DioException e) =>
              (e.error as StateError).message ==
              '$duplicateCompletionMessage (GET /)',
        ]),
      ),
    );
  });

  test(
    'Async duplicate completion reports the error interceptor request',
    () async {
      final releaseCallback = Completer<void>();
      final uncaughtError = Completer<Object>();
      final options = RequestOptions(
        method: 'POST',
        path: 'https://user:password@mockserver/retry?token=secret#fragment',
        queryParameters: {'apiKey': 'another-secret'},
      );
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.addAll([
          InterceptorsWrapper(
            onError: (error, handler) {
              handler.next(DioException(requestOptions: options));
            },
          ),
          InterceptorsWrapper(
            onError: (error, handler) async {
              handler.resolve(
                Response(requestOptions: error.requestOptions, data: 'retried'),
              );
              await releaseCallback.future;
              handler.reject(error);
            },
          ),
        ]);

      final response = await runZonedGuarded(
        () => dio.get<String>('/test-not-found'),
        (error, _) => uncaughtError.complete(error),
      );
      expect(response?.data, 'retried');
      releaseCallback.complete();
      expect(
        await uncaughtError.future.timeout(const Duration(seconds: 1)),
        isA<StateError>().having(
          (error) => error.message,
          'message',
          '$duplicateCompletionMessage (POST /retry)',
        ),
      );
    },
  );

  group('InterceptorState', () {
    test('toString()', () {
      final data = DioException(requestOptions: RequestOptions());
      final state = InterceptorState<DioException>(data);
      expect(
        state.toString(),
        'InterceptorState<DioException>('
        'type: InterceptorResultType.next, '
        'data: DioException [unknown]: null'
        ')',
      );
    });
  });

  group('Request Interceptor', () {
    test('interceptor chain', () async {
      final dio = Dio();
      dio.options.baseUrl = EchoAdapter.mockBase;
      dio.httpClientAdapter = EchoAdapter();
      dio.interceptors
        ..add(
          InterceptorsWrapper(
            onRequest: (reqOpt, handler) {
              switch (reqOpt.path) {
                case '/resolve':
                  handler.resolve(Response(requestOptions: reqOpt, data: 1));
                  break;
                case '/resolve-next':
                  handler.resolve(
                    Response(requestOptions: reqOpt, data: 2),
                    true,
                  );
                  break;
                case '/resolve-next/always':
                  handler.resolve(
                    Response(requestOptions: reqOpt, data: 2),
                    true,
                  );
                  break;
                case '/resolve-next/reject':
                  handler.resolve(
                    Response(requestOptions: reqOpt, data: 2),
                    true,
                  );
                  break;
                case '/resolve-next/reject-next':
                  handler.resolve(
                    Response(requestOptions: reqOpt, data: 2),
                    true,
                  );
                  break;
                case '/reject':
                  handler
                      .reject(DioException(requestOptions: reqOpt, error: 3));
                  break;
                case '/reject-next':
                  handler.reject(
                    DioException(requestOptions: reqOpt, error: 4),
                    true,
                  );
                  break;
                case '/reject-next/reject':
                  handler.reject(
                    DioException(requestOptions: reqOpt, error: 5),
                    true,
                  );
                  break;
                case '/reject-next-response':
                  handler.reject(
                    DioException(requestOptions: reqOpt, error: 5),
                    true,
                  );
                  break;
                default:
                  handler.next(reqOpt); //continue
              }
            },
            onResponse: (response, ResponseInterceptorHandler handler) {
              final options = response.requestOptions;
              switch (options.path) {
                case '/resolve':
                  throw 'unexpected1';
                case '/resolve-next':
                  response.data++;
                  handler.resolve(response); //3
                  break;
                case '/resolve-next/always':
                  response.data++;
                  handler.next(response); //3
                  break;
                case '/resolve-next/reject':
                  handler.reject(
                    DioException(
                      requestOptions: options,
                      error: '/resolve-next/reject',
                    ),
                  );
                  break;
                case '/resolve-next/reject-next':
                  handler.reject(
                    DioException(requestOptions: options, error: ''),
                    true,
                  );
                  break;
                default:
                  handler.next(response); //continue
              }
            },
            onError: (error, handler) {
              if (error.requestOptions.path == '/reject-next-response') {
                handler.resolve(
                  Response(
                    requestOptions: error.requestOptions,
                    data: 100,
                  ),
                );
              } else if (error.requestOptions.path ==
                  '/resolve-next/reject-next') {
                handler.next(error.copyWith(error: 1));
              } else {
                if (error.requestOptions.path == '/reject-next/reject') {
                  handler.reject(error);
                } else {
                  int count = error.error as int;
                  count++;
                  handler.next(error.copyWith(error: count));
                }
              }
            },
          ),
        )
        ..add(
          InterceptorsWrapper(
            onRequest: (options, handler) => handler.next(options),
            onResponse: (response, handler) {
              final options = response.requestOptions;
              switch (options.path) {
                case '/resolve-next/always':
                  response.data++;
                  handler.next(response); //4
                  break;
                default:
                  handler.next(response); //continue
              }
            },
            onError: (error, handler) {
              if (error.requestOptions.path == '/resolve-next/reject-next') {
                int count = error.error as int;
                count++;
                handler.next(error.copyWith(error: count));
              } else {
                int count = error.error as int;
                count++;
                handler.next(error.copyWith(error: count));
              }
            },
          ),
        );
      Response response = await dio.get('/resolve');
      expect(response.data, 1);
      response = await dio.get('/resolve-next');

      expect(response.data, 3);

      response = await dio.get('/resolve-next/always');
      expect(response.data, 4);

      response = await dio.post('/post', data: 'xxx');
      expect(response.data, 'xxx');

      response = await dio.get('/reject-next-response');
      expect(response.data, 100);

      expect(
        dio.get('/reject').catchError((e) => throw e.error as num),
        throwsA(3),
      );

      expect(
        dio.get('/reject-next').catchError((e) => throw e.error as num),
        throwsA(6),
      );

      expect(
        dio.get('/reject-next/reject').catchError((e) => throw e.error as num),
        throwsA(5),
      );

      expect(
        dio
            .get('/resolve-next/reject')
            .catchError((e) => throw e.error as Object),
        throwsA('/resolve-next/reject'),
      );

      expect(
        dio
            .get('/resolve-next/reject-next')
            .catchError((e) => throw e.error as num),
        throwsA(2),
      );
    });

    test('unexpected error', () async {
      final dio = Dio();
      dio.options.baseUrl = EchoAdapter.mockBase;
      dio.httpClientAdapter = EchoAdapter();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (reqOpt, handler) {
            if (reqOpt.path == '/error') {
              throw 'unexpected';
            }
            handler.next(reqOpt.copyWith(path: '/xxx'));
          },
          onError: (error, handler) {
            handler.next(error.copyWith(error: 'unexpected error'));
          },
        ),
      );

      expect(
        dio.get('/error').catchError((e) => throw e.error as String),
        throwsA('unexpected error'),
      );

      expect(
        dio.get('/').then((e) => throw e.requestOptions.path),
        throwsA('/xxx'),
      );
    });

    test('request interceptor', () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (
            RequestOptions options,
            RequestInterceptorHandler handler,
          ) {
            switch (options.path) {
              case '/fakepath1':
                handler.resolve(
                  Response(
                    requestOptions: options,
                    data: 'fake data',
                  ),
                );
                break;
              case '/fakepath2':
                dio
                    .get('/test')
                    .then(handler.resolve)
                    .catchError((e) => handler.reject(e as DioException));
                break;
              case '/fakepath3':
                handler.reject(
                  DioException(
                    requestOptions: options,
                    error: 'test error',
                  ),
                );
                break;
              case '/fakepath4':
                handler.reject(
                  DioException(
                    requestOptions: options,
                    error: 'test error',
                  ),
                );
                break;
              case '/test?tag=1':
                dio.get('/token').then((response) {
                  options.headers['token'] = response.data['data']['token'];
                  handler.next(options);
                });
                break;
              default:
                handler.next(options); //continue
            }
          },
        ),
      );

      Response response = await dio.get('/fakepath1');
      expect(response.data, 'fake data');

      response = await dio.get('/fakepath2');
      expect(response.data['errCode'], 0);

      expect(
        dio.get('/fakepath3'),
        throwsA(
          isA<DioException>()
              .having((e) => e.message, 'message', null)
              .having((e) => e.type, 'error type', DioExceptionType.unknown),
        ),
      );
      expect(
        dio.get('/fakepath4'),
        throwsA(
          isA<DioException>()
              .having((e) => e.message, 'message', null)
              .having((e) => e.type, 'error type', DioExceptionType.unknown),
        ),
      );

      response = await dio.get('/test');
      expect(response.data['errCode'], 0);
      response = await dio.get('/test?tag=1');
      expect(response.data['errCode'], 0);
    });

    test('Caught exceptions before handler called', () async {
      final dio = Dio();
      const errorMsg = 'interceptor error';
      dio.interceptors.add(
        InterceptorsWrapper(
          // TODO(EVERYONE): Remove the ignorance once we migrated to a higher version of Dart.
          // ignore: void_checks
          onRequest: (response, handler) {
            throw UnsupportedError(errorMsg);
          },
        ),
      );
      expect(
        dio.get('https://www.cloudflare.com'),
        throwsA(
          isA<DioException>().having(
            (dioException) => dioException.error,
            'Exception',
            isA<UnsupportedError>()
                .having((e) => e.message, 'message', errorMsg),
          ),
        ),
      );
    });

    test('Async interceptor error does not hang the request', () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter();
      const errorMsg = 'async interceptor error';
      dio.interceptors.add(
        InterceptorsWrapper(
          // ignore: void_checks
          onRequest: (options, handler) async {
            await Future<void>.value();
            throw UnsupportedError(errorMsg);
          },
        ),
      );
      await expectLater(
        dio.get('/test'),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<UnsupportedError>()
                .having((e) => e.message, 'message', errorMsg),
          ),
        ),
      );
    });

    test('Async interceptor subclass error does not hang the request',
        () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_AsyncRequestErrorInterceptor());

      await expectLater(
        dio.get('/test'),
        throwsA(
          isA<DioException>().having(
            (error) => error.error,
            'error',
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'Async interceptor subclass error',
            ),
          ),
        ),
      );
    });

    test('Async response interceptor subclass error does not hang the request',
        () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_AsyncResponseErrorInterceptor());

      await expectLater(
        dio.get<Object?>('/test'),
        throwsA(
          isA<DioException>().having(
            (error) => error.error,
            'error',
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'Async response interceptor subclass error',
            ),
          ),
        ),
      );
    });

    test('Async error interceptor subclass error does not hang the request',
        () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_AsyncErrorInterceptor());

      await expectLater(
        dio.get<Object?>('/test-not-found'),
        throwsA(
          isA<DioException>().having(
            (error) => error.error,
            'error',
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'Async error interceptor subclass error',
            ),
          ),
        ),
      );
    });

    test('Async onResponse error does not hang the request', () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter();
      const errorMsg = 'async response error';
      dio.interceptors.add(
        InterceptorsWrapper(
          // ignore: void_checks
          onResponse: (response, handler) async {
            await Future<void>.value();
            throw UnsupportedError(errorMsg);
          },
        ),
      );
      await expectLater(
        dio.get('/test'),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<UnsupportedError>()
                .having((e) => e.message, 'message', errorMsg),
          ),
        ),
      );
    });

    test('Async onError interceptor error does not hang', () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter();
      const errorMsg = 'async error interceptor error';
      dio.interceptors.add(
        InterceptorsWrapper(
          // ignore: void_checks
          onError: (err, handler) async {
            await Future<void>.value();
            throw UnsupportedError(errorMsg);
          },
        ),
      );
      await expectLater(
        dio.get('/test-not-found'),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<UnsupportedError>()
                .having((e) => e.message, 'message', errorMsg),
          ),
        ),
      );
    });

    test('Async error interceptor is not awaited after calling next', () async {
      final callbackRelease = Completer<void>();
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(
          InterceptorsWrapper(
            onError: (error, handler) async {
              await Future<void>.value();
              handler.next(error);
              await callbackRelease.future;
            },
          ),
        )
        ..interceptors.add(
          InterceptorsWrapper(
            onError: (error, handler) {
              handler.resolve(
                Response<Object?>(
                  requestOptions: error.requestOptions,
                  data: 'recovered',
                ),
              );
            },
          ),
        );

      final response = await dio.get<Object?>('/test-not-found').timeout(
        const Duration(seconds: 1),
        onTimeout: () {
          callbackRelease.complete();
          throw StateError('The interceptor callback was awaited.');
        },
      );
      callbackRelease.complete();

      expect(response.data, 'recovered');
    });

    test('Async error after handler completion reaches the callback zone',
        () async {
      final lateError = StateError('Late interceptor error');
      final uncaughtErrors = <Object>[];
      final errorObserved = Completer<void>();
      final zoneCompleted = Completer<void>();
      Response<Object?>? response;
      var timedOut = false;
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) async {
              handler.next(options);
              await Future<void>.value();
              throw lateError;
            },
          ),
        );

      runZonedGuarded(
        () async {
          try {
            response = await dio.get<Object?>('/test');
            await errorObserved.future.timeout(const Duration(seconds: 1));
          } on TimeoutException {
            timedOut = true;
          } finally {
            zoneCompleted.complete();
          }
        },
        (error, stackTrace) {
          uncaughtErrors.add(error);
          if (!errorObserved.isCompleted) {
            errorObserved.complete();
          }
        },
      );

      await zoneCompleted.future;

      expect(timedOut, isFalse);
      expect(response?.statusCode, 200);
      expect(uncaughtErrors, [same(lateError)]);
    });

    test('InterceptorsWrapper subclass invokes on* overrides', () async {
      final events = <String>[];
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_SubclassedInterceptorsWrapper(events));

      final response = await dio.get<Object?>('/test');
      expect(response.statusCode, 200);
      await expectLater(
        dio.get<Object?>('/test-not-found'),
        throwsA(isA<DioException>()),
      );

      expect(events, ['request', 'response', 'request', 'error']);
    });

    test('InterceptorsWrapper subclass observes async callback errors',
        () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_AsyncSubclassedInterceptorsWrapper());

      await expectLater(
        dio.get<Object?>('/test'),
        throwsA(
          isA<DioException>().having(
            (error) => error.error,
            'error',
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'Async wrapper subclass error',
            ),
          ),
        ),
      );
    });

    test('QueuedInterceptorsWrapper subclass invokes on* overrides', () async {
      final events = <String>[];
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_SubclassedQueuedInterceptorsWrapper(events));

      final response = await dio.get<Object?>('/test');
      expect(response.statusCode, 200);
      await expectLater(
        dio.get<Object?>('/test-not-found'),
        throwsA(isA<DioException>()),
      );

      expect(events, ['request', 'response', 'request', 'error']);
    });

    test('QueuedInterceptorsWrapper subclass observes async callback errors',
        () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_AsyncSubclassedQueuedInterceptorsWrapper());

      await expectLater(
        dio.get<Object?>('/test'),
        throwsA(
          isA<DioException>().having(
            (error) => error.error,
            'error',
            isA<StateError>().having(
              (error) => error.message,
              'message',
              'Async queued wrapper subclass error',
            ),
          ),
        ),
      );
    });

    test('#2565 shares adapter errors between concurrent requests', () async {
      final adapter = _ImmediateErrorAdapter();
      final interceptor = _DeduplicatingInterceptor();
      final dio = Dio()
        ..httpClientAdapter = adapter
        ..interceptors.add(interceptor);
      final errors = <DioException>[];
      final uncaughtErrors = <Object>[];
      final zoneCompleted = Completer<void>();
      var timedOut = false;

      runZonedGuarded(
        () async {
          try {
            errors.addAll(
              await Future.wait<DioException>([
                dio.get<Object?>('https://example.com/shared').then(
                      (_) => throw StateError('The adapter should fail.'),
                      onError: (Object error, StackTrace stackTrace) =>
                          error as DioException,
                    ),
                dio.get<Object?>('https://example.com/shared').then(
                      (_) => throw StateError('The adapter should fail.'),
                      onError: (Object error, StackTrace stackTrace) =>
                          error as DioException,
                    ),
              ]).timeout(const Duration(seconds: 1)),
            );
          } on TimeoutException {
            timedOut = true;
          } finally {
            zoneCompleted.complete();
          }
        },
        (error, stackTrace) => uncaughtErrors.add(error),
      );

      await zoneCompleted.future;

      expect(
        timedOut,
        isFalse,
        reason: 'requests=${interceptor.requestCount}, '
            'fetches=${adapter.fetchCount}, errors=${errors.length}, '
            'uncaught=${uncaughtErrors.length}, pending=${interceptor.pending.length}',
      );
      expect(interceptor.requestCount, 2);
      expect(adapter.fetchCount, 1);
      expect(errors, hasLength(2));
      expect(errors, everyElement(same(adapter.error)));
      expect(uncaughtErrors, isEmpty);
      expect(interceptor.pending, isEmpty);
    });

    group(ImplyContentTypeInterceptor, () {
      Dio createDio() {
        final dio = Dio();
        dio.options.baseUrl = EchoAdapter.mockBase;
        dio.httpClientAdapter = EchoAdapter();
        return dio;
      }

      test('is enabled by default', () async {
        final dio = createDio();
        expect(
          dio.interceptors.whereType<ImplyContentTypeInterceptor>(),
          isNotEmpty,
        );
      });

      test('can be removed with the helper method', () async {
        final dio = createDio();
        dio.interceptors.removeImplyContentTypeInterceptor();
        expect(
          dio.interceptors.whereType<ImplyContentTypeInterceptor>(),
          isEmpty,
        );
      });

      test('ignores null data', () async {
        final dio = createDio();
        final response = await dio.get('/echo');
        expect(response.requestOptions.contentType, isNull);
      });

      test('does not override existing content type', () async {
        final dio = createDio();
        final response = await dio.get(
          '/echo',
          data: 'hello',
          options: Options(headers: {'Content-Type': 'text/plain'}),
        );
        expect(response.requestOptions.contentType, 'text/plain');
      });

      test('ignores unsupported data type', () async {
        final dio = createDio();
        final response = await dio.get('/echo', data: 42);
        expect(response.requestOptions.contentType, isNull);
      });

      test('sets application/json for String instances', () async {
        final dio = createDio();
        final response = await dio.get('/echo', data: 'hello');
        expect(response.requestOptions.contentType, 'application/json');
      });

      test('sets application/json for Map instances', () async {
        final dio = createDio();
        final response = await dio.get('/echo', data: {'hello': 'there'});
        expect(response.requestOptions.contentType, 'application/json');
      });

      test('sets application/json for List<Map> instances', () async {
        final dio = createDio();
        final response = await dio.get(
          '/echo',
          data: [
            {'hello': 'here'},
            {'hello': 'there'},
          ],
        );
        expect(response.requestOptions.contentType, 'application/json');
      });

      test('sets multipart/form-data for FormData instances', () async {
        final dio = createDio();
        final response = await dio.get(
          '/echo',
          data: FormData.fromMap({'hello': 'there'}),
        );
        expect(
          response.requestOptions.contentType?.split(';').first,
          'multipart/form-data',
        );
      });
    });
  });

  group('Response interceptor', () {
    Dio dio;
    test('Response Interceptor', () async {
      const urlNotFound = '/404/';
      const urlNotFound1 = '${urlNotFound}1';
      const urlNotFound2 = '${urlNotFound}2';
      const urlNotFound3 = '${urlNotFound}3';

      dio = Dio();
      dio.httpClientAdapter = MockAdapter();
      dio.options.baseUrl = MockAdapter.mockBase;

      dio.interceptors.add(
        InterceptorsWrapper(
          onResponse: (response, handler) {
            response.data = response.data['data'];
            handler.next(response);
          },
          onError: (DioException error, ErrorInterceptorHandler handler) {
            final response = error.response;
            if (response != null) {
              switch (response.requestOptions.path) {
                case urlNotFound:
                  return handler.next(error);
                case urlNotFound1:
                  return handler.resolve(
                    Response(
                      requestOptions: error.requestOptions,
                      data: 'fake data',
                    ),
                  );
                case urlNotFound2:
                  return handler.resolve(
                    Response(
                      data: 'fake data',
                      requestOptions: error.requestOptions,
                    ),
                  );
                case urlNotFound3:
                  return handler.next(
                    error.copyWith(
                      error: 'custom error info [${response.statusCode}]',
                    ),
                  );
              }
            }
            handler.next(error);
          },
        ),
      );
      Response response = await dio.get('/test');
      expect(response.data['path'], '/test');
      expect(
        dio
            .get(urlNotFound)
            .catchError((e) => throw (e as DioException).response!.statusCode!),
        throwsA(404),
      );
      response = await dio.get('${urlNotFound}1');
      expect(response.data, 'fake data');
      response = await dio.get('${urlNotFound}2');
      expect(response.data, 'fake data');
      expect(
        dio.get('${urlNotFound}3').catchError((e) => throw e as DioException),
        throwsA(isA<DioException>()),
      );
    });
    test('multi response interceptor', () async {
      dio = Dio();
      dio.httpClientAdapter = MockAdapter();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.interceptors
        ..add(
          InterceptorsWrapper(
            onResponse: (resp, handler) {
              resp.data = resp.data['data'];
              handler.next(resp);
            },
          ),
        )
        ..add(
          InterceptorsWrapper(
            onResponse: (resp, handler) {
              resp.data['extra_1'] = 'extra';
              handler.next(resp);
            },
          ),
        )
        ..add(
          InterceptorsWrapper(
            onResponse: (resp, handler) {
              resp.data['extra_2'] = 'extra';
              handler.next(resp);
            },
          ),
        );
      final resp = await dio.get('/test');
      expect(resp.data['path'], '/test');
      expect(resp.data['extra_1'], 'extra');
      expect(resp.data['extra_2'], 'extra');
    });
  });

  group('Error Interceptor', () {
    test('handled when request cancelled', () async {
      final cancelToken = CancelToken();
      DioException? iError, qError;
      final dio = Dio()
        ..httpClientAdapter = MockAdapter()
        ..options.baseUrl = MockAdapter.mockBase
        ..interceptors.add(
          InterceptorsWrapper(
            onError: (DioException error, ErrorInterceptorHandler handler) {
              iError = error;
              handler.next(error);
            },
          ),
        )
        ..interceptors.add(
          QueuedInterceptorsWrapper(
            onError: (DioException error, ErrorInterceptorHandler handler) {
              qError = error;
              handler.next(error);
            },
          ),
        );
      Future.delayed(const Duration(seconds: 1)).then((_) {
        cancelToken.cancel('test');
      });
      await dio
          .get('/test-timeout', cancelToken: cancelToken)
          .then((_) {}, onError: (_) {});
      expect(iError, isA<DioException>());
      expect(qError, isA<DioException>());
    });
  });

  group('QueuedInterceptor', () {
    test('requests ', () async {
      String? csrfToken;
      final dio = Dio();
      int tokenRequestCounts = 0;
      // dio instance to request token
      final tokenDio = Dio();
      dio.options.baseUrl = tokenDio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = tokenDio.httpClientAdapter = MockAdapter();
      final myInter = MyInterceptor();
      dio.interceptors.add(myInter);
      dio.interceptors.add(
        QueuedInterceptorsWrapper(
          onRequest: (options, handler) {
            if (csrfToken == null) {
              tokenRequestCounts++;
              tokenDio.get('/token').then((d) {
                options.headers['csrfToken'] =
                    csrfToken = d.data['data']['token'] as String;
                handler.next(options);
              }).catchError((e) {
                handler.reject(e as DioException, true);
              });
            } else {
              options.headers['csrfToken'] = csrfToken;
              handler.next(options);
            }
          },
        ),
      );

      int result = 0;
      void onResult(d) {
        if (tokenRequestCounts > 0) {
          ++result;
        }
      }

      await Future.wait([
        dio.get('/test?tag=1').then(onResult),
        dio.get('/test?tag=2').then(onResult),
        dio.get('/test?tag=3').then(onResult),
      ]);
      expect(tokenRequestCounts, 1);
      expect(result, 3);
      expect(myInter.requestCount, predicate((int e) => e > 0));
      // The `ImplyContentTypeInterceptor` will be replaced.
      dio.interceptors[0] = myInter;
      dio.interceptors.clear();
      expect(dio.interceptors.isEmpty, true);
    });

    test('error', () async {
      String? csrfToken;
      final dio = Dio();
      int tokenRequestCounts = 0;
      // dio instance to request token
      final tokenDio = Dio();
      dio.options.baseUrl = tokenDio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = tokenDio.httpClientAdapter = MockAdapter();
      dio.interceptors.add(
        QueuedInterceptorsWrapper(
          onRequest: (opt, handler) {
            opt.headers['csrfToken'] = csrfToken;
            handler.next(opt);
          },
          onError: (error, handler) {
            // Assume 401 stands for token expired
            if (error.response?.statusCode == 401) {
              final options = error.response!.requestOptions;
              // If the token has been updated, repeat directly.
              if (csrfToken != options.headers['csrfToken']) {
                options.headers['csrfToken'] = csrfToken;
                //repeat
                dio
                    .fetch(options)
                    .then(handler.resolve)
                    .catchError((e) => handler.reject(e as DioException));
                return;
              }
              // update token and repeat
              tokenRequestCounts++;
              tokenDio.get('/token').then((d) {
                //update csrfToken
                options.headers['csrfToken'] =
                    csrfToken = d.data['data']['token'] as String;
              }).then((e) {
                //repeat
                dio
                    .fetch(options)
                    .then(handler.resolve)
                    .catchError((e) => handler.reject(e as DioException));
              });
            } else {
              handler.next(error);
            }
          },
        ),
      );

      int result = 0;
      void onResult(d) {
        if (tokenRequestCounts > 0) {
          ++result;
        }
      }

      await Future.wait([
        dio.get('/test-auth?tag=1').then(onResult),
        dio.get('/test-auth?tag=2').then(onResult),
        dio.get('/test-auth?tag=3').then(onResult),
      ]);
      expect(tokenRequestCounts, 1);
      expect(result, 3);
    });

    test(
      'error interceptor reject with callFollowingErrorInterceptor continues',
      () async {
        final dio = Dio()
          ..options.baseUrl = MockAdapter.mockBase
          ..httpClientAdapter = MockAdapter();

        dio.interceptors
          ..add(
            QueuedInterceptorsWrapper(
              onError: (error, handler) {
                handler.reject(error.copyWith(error: 1), true);
              },
            ),
          )
          ..add(
            QueuedInterceptorsWrapper(
              onError: (error, handler) {
                final count = error.error as int;
                handler.next(error.copyWith(error: count + 1));
              },
            ),
          );

        expect(
          dio
              .get('/test-not-found')
              .catchError((e) => throw (e as DioException).error as int),
          throwsA(2),
        );
      },
    );
  });

  group('LogInterceptor', () {
    test('logs response maps that JSON cannot encode', () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();

      final data = {'createdAt': DateTime.utc(2026)};
      final logs = <String>[];
      dio.interceptors
        ..add(
          InterceptorsWrapper(
            onResponse: (response, handler) {
              response.data = data;
              handler.next(response);
            },
          ),
        )
        ..add(
          LogInterceptor(
            responseBody: true,
            logPrint: (o) => logs.add(o.toString()),
          ),
        );

      final response = await dio.get('/test');

      expect(response.data, same(data));
      expect(logs, contains(data.toString()));
    });

    test('keeps the original error when its response map is unencodable',
        () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();

      final data = {'expiredAt': DateTime.utc(2026)};
      final logs = <String>[];
      late final DioException original;
      dio.interceptors
        ..add(
          InterceptorsWrapper(
            onError: (error, handler) {
              original = error;
              error.response!.data = data;
              handler.next(error);
            },
          ),
        )
        ..add(
          LogInterceptor(
            responseBody: true,
            logPrint: (o) => logs.add(o.toString()),
          ),
        );

      await expectLater(
        dio.get('/test-auth'),
        throwsA(
          isA<DioException>()
              .having((e) => identical(e, original), 'is original', isTrue)
              .having((e) => e.type, 'type', DioExceptionType.badResponse)
              .having((e) => e.response?.statusCode, 'statusCode', 401)
              .having((e) => e.response?.data, 'data', same(data)),
        ),
      );
      expect(logs, contains(data.toString()));
    });

    test('requestUrl controls URL logging in requests', () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();

      final logs = <String>[];
      dio.interceptors.add(
        LogInterceptor(
          requestUrl: true,
          requestHeader: false,
          requestBody: false,
          request: false,
          responseUrl: false,
          responseHeader: false,
          responseBody: false,
          logPrint: (o) => logs.add(o.toString()),
        ),
      );

      await dio.get('/test');

      expect(logs.any((log) => log.contains('*** Request ***')), true);
      expect(logs.any((log) => log.contains('uri:')), true);
      expect(logs.any((log) => log.contains('/test')), true);
    });

    test('requestUrl=false prevents URL logging in requests', () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();

      final logs = <String>[];
      dio.interceptors.add(
        LogInterceptor(
          requestUrl: false,
          requestHeader: false,
          requestBody: false,
          request: false,
          responseUrl: false,
          responseHeader: false,
          responseBody: false,
          logPrint: (o) => logs.add(o.toString()),
        ),
      );

      await dio.get('/test');

      expect(logs.any((log) => log.contains('*** Request ***')), false);
      expect(logs.any((log) => log.contains('uri:')), false);
    });

    test('responseUrl controls URL logging in responses', () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();

      final logs = <String>[];
      dio.interceptors.add(
        LogInterceptor(
          requestUrl: false,
          requestHeader: false,
          requestBody: false,
          request: false,
          responseUrl: true,
          responseHeader: false,
          responseBody: false,
          logPrint: (o) => logs.add(o.toString()),
        ),
      );

      await dio.get('/test');

      expect(logs.any((log) => log.contains('*** Response ***')), true);
      expect(logs.any((log) => log.contains('uri:')), true);
      expect(logs.any((log) => log.contains('/test')), true);
    });

    test('responseUrl=false prevents URL logging in responses', () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();

      final logs = <String>[];
      dio.interceptors.add(
        LogInterceptor(
          requestUrl: false,
          requestHeader: false,
          requestBody: false,
          request: false,
          responseUrl: false,
          responseHeader: false,
          responseBody: false,
          logPrint: (o) => logs.add(o.toString()),
        ),
      );

      await dio.get('/test');

      expect(logs.any((log) => log.contains('*** Response ***')), false);
    });

    test('requestUrl and responseUrl work independently', () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();

      // Test: requestUrl=true, responseUrl=false
      final logs1 = <String>[];
      dio.interceptors.clear();
      dio.interceptors.add(
        LogInterceptor(
          requestUrl: true,
          requestHeader: false,
          requestBody: false,
          request: false,
          responseUrl: false,
          responseHeader: false,
          responseBody: false,
          logPrint: (o) => logs1.add(o.toString()),
        ),
      );

      await dio.get('/test');

      expect(logs1.any((log) => log.contains('*** Request ***')), true);
      expect(logs1.any((log) => log.contains('*** Response ***')), false);

      // Test: requestUrl=false, responseUrl=true
      final logs2 = <String>[];
      dio.interceptors.clear();
      dio.interceptors.add(
        LogInterceptor(
          requestUrl: false,
          requestHeader: false,
          requestBody: false,
          request: false,
          responseUrl: true,
          responseHeader: false,
          responseBody: false,
          logPrint: (o) => logs2.add(o.toString()),
        ),
      );

      await dio.get('/test');

      expect(logs2.any((log) => log.contains('*** Request ***')), false);
      expect(logs2.any((log) => log.contains('*** Response ***')), true);
    });

    test('requestUrl can be combined with other request flags', () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();

      final logs = <String>[];
      dio.interceptors.add(
        LogInterceptor(
          requestUrl: true,
          requestHeader: true,
          requestBody: true,
          request: true,
          responseUrl: false,
          responseHeader: false,
          responseBody: false,
          logPrint: (o) => logs.add(o.toString()),
        ),
      );

      await dio.get('/test');

      expect(logs.any((log) => log.contains('*** Request ***')), true);
      expect(logs.any((log) => log.contains('uri:')), true);
      expect(logs.any((log) => log.contains('method:')), true);
      expect(logs.any((log) => log.contains('headers:')), true);
    });

    test('responseUrl can be combined with other response flags', () async {
      final dio = Dio();
      dio.options.baseUrl = MockAdapter.mockBase;
      dio.httpClientAdapter = MockAdapter();

      final logs = <String>[];
      dio.interceptors.add(
        LogInterceptor(
          requestUrl: false,
          requestHeader: false,
          requestBody: false,
          request: false,
          responseUrl: true,
          responseHeader: true,
          responseBody: true,
          logPrint: (o) => logs.add(o.toString()),
        ),
      );

      await dio.get('/test');

      expect(logs.any((log) => log.contains('*** Response ***')), true);
      expect(logs.any((log) => log.contains('uri:')), true);
      expect(logs.any((log) => log.contains('statusCode:')), true);
      expect(logs.any((log) => log.contains('headers:')), true);
    });

    test('default values enable requestUrl and responseUrl', () {
      final interceptor = LogInterceptor();
      expect(interceptor.requestUrl, true);
      expect(interceptor.responseUrl, true);
    });
  });

  group('Custom exception unwrapping (#1950)', () {
    test(
      'handler.rejectCustom from onError propagates inner type',
      () async {
        final dio = Dio()
          ..options.baseUrl = MockAdapter.mockBase
          ..httpClientAdapter = MockAdapter()
          ..interceptors.add(
            InterceptorsWrapper(
              onError: (err, handler) {
                if (err.response?.statusCode == 401) {
                  handler.rejectCustom(
                    _MyApiException('unauthorized'),
                    err.requestOptions,
                  );
                  return;
                }
                handler.next(err);
              },
            ),
          );
        // The default `validateStatus` rejects the 401 from /test-auth and the
        // 404 from /404/, so both reach `onError` and not `onResponse`.
        await expectLater(
          dio.get('/test-auth'),
          throwsA(
            isA<_MyApiException>()
                .having((e) => e.code, 'code', 'unauthorized'),
          ),
        );
        await expectLater(
          dio.get('/404/'),
          throwsA(
            isA<DioException>()
                .having((e) => e.response?.statusCode, 'statusCode', 404),
          ),
        );
      },
    );

    for (final stage in ['onRequest', 'onResponse', 'onError']) {
      for (final callFollowing in [false, true]) {
        test(
          'handler.rejectCustom from $stage with '
          'callFollowingErrorInterceptor: $callFollowing',
          () async {
            final error = _MyApiException(stage);
            final received = <DioException>[];
            final dio = Dio()
              ..options.baseUrl = MockAdapter.mockBase
              ..httpClientAdapter = MockAdapter()
              ..interceptors.addAll([
                InterceptorsWrapper(
                  onRequest: stage != 'onRequest'
                      ? null
                      : (options, handler) => handler.rejectCustom(
                            error,
                            options,
                            callFollowing,
                          ),
                  onResponse: stage != 'onResponse'
                      ? null
                      : (response, handler) => handler.rejectCustom(
                            error,
                            response.requestOptions,
                            callFollowing,
                          ),
                  onError: stage != 'onError'
                      ? null
                      : (err, handler) => handler.rejectCustom(
                            error,
                            err.requestOptions,
                            callFollowing,
                          ),
                ),
                InterceptorsWrapper(
                  onError: (err, handler) {
                    received.add(err);
                    handler.next(err);
                  },
                ),
              ]);
            await expectLater(
              dio.get(stage == 'onError' ? '/404/' : '/test'),
              throwsA(same(error)),
            );
            expect(
              received.map((e) => e.error),
              callFollowing ? [same(error)] : isEmpty,
            );
          },
        );
      }
    }

    for (final type in [
      InterceptorResultType.next,
      InterceptorResultType.rejectCallFollowing,
      InterceptorResultType.reject,
    ]) {
      test(
        'cancellation replaced by a custom exception (${type.name})',
        () async {
          final error = _MyApiException('cancelled');
          final received = <DioException>[];
          final cancelToken = CancelToken();
          final dio = Dio()
            ..options.baseUrl = MockAdapter.mockBase
            ..httpClientAdapter = MockAdapter()
            ..interceptors.addAll([
              InterceptorsWrapper(
                onError: (err, handler) {
                  if (err.type != DioExceptionType.cancel) {
                    handler.next(err);
                    return;
                  }
                  final custom = DioException.custom(
                    error,
                    requestOptions: err.requestOptions,
                  );
                  if (type == InterceptorResultType.next) {
                    handler.next(custom);
                  } else {
                    handler.reject(
                      custom,
                      type == InterceptorResultType.rejectCallFollowing,
                    );
                  }
                },
              ),
              InterceptorsWrapper(
                onError: (err, handler) {
                  received.add(err);
                  handler.next(err);
                },
              ),
              // The exception has to survive more than one interceptor.
              InterceptorsWrapper(),
            ]);
          final request = dio.get('/test-auth', cancelToken: cancelToken);
          Future<void>.delayed(
            const Duration(milliseconds: 50),
            cancelToken.cancel,
          );
          await expectLater(request, throwsA(same(error)));
          expect(
            received.map((e) => e.error),
            type == InterceptorResultType.reject ? isEmpty : [same(error)],
          );
        },
      );
    }

    test(
      'throw DioException.custom directly from interceptor propagates inner type',
      () async {
        final dio = Dio()
          ..options.baseUrl = MockAdapter.mockBase
          ..httpClientAdapter = MockAdapter()
          ..interceptors.add(
            InterceptorsWrapper(
              // ignore: void_checks
              onResponse: (response, handler) {
                throw DioException.custom(
                  _MyApiException('thrown-direct'),
                  requestOptions: response.requestOptions,
                );
              },
            ),
          );
        await expectLater(
          dio.get('/test'),
          throwsA(
            isA<_MyApiException>()
                .having((e) => e.code, 'code', 'thrown-direct'),
          ),
        );
      },
    );

    test(
      'async throw DioException.custom propagates inner type',
      () async {
        final dio = Dio()
          ..options.baseUrl = MockAdapter.mockBase
          ..httpClientAdapter = MockAdapter()
          ..interceptors.add(
            InterceptorsWrapper(
              // ignore: void_checks
              onResponse: (response, handler) async {
                // Throws without ever calling the handler. The pipeline
                // observes the returned Future and passes the exception on.
                await Future<void>.value();
                throw DioException.custom(
                  _MyApiException('async-thrown'),
                  requestOptions: response.requestOptions,
                );
              },
            ),
          );
        await expectLater(
          dio.get('/test'),
          throwsA(
            isA<_MyApiException>()
                .having((e) => e.code, 'code', 'async-thrown'),
          ),
        );
      },
    );

    test(
      'unmarked DioException(error: customEx) still wraps (regression sentinel)',
      () async {
        final dio = Dio()
          ..options.baseUrl = MockAdapter.mockBase
          ..httpClientAdapter = MockAdapter()
          ..interceptors.add(
            InterceptorsWrapper(
              onResponse: (response, handler) {
                handler.reject(
                  DioException(
                    requestOptions: response.requestOptions,
                    error: _MyApiException('wrapped'),
                  ),
                );
              },
            ),
          );
        await expectLater(
          dio.get('/test'),
          throwsA(
            isA<DioException>()
                .having((e) => e.error, 'error', isA<_MyApiException>())
                .having((e) => e.isCustom, 'isCustom', isFalse),
          ),
        );
      },
    );

    test(
      'copyWith preserves isCustom through onError chain',
      () async {
        final error = _MyApiException('original');
        final received = <DioException>[];
        final dio = Dio()
          ..options.baseUrl = MockAdapter.mockBase
          ..httpClientAdapter = MockAdapter()
          ..interceptors.addAll([
            InterceptorsWrapper(
              onResponse: (response, handler) {
                handler.rejectCustom(
                  error,
                  response.requestOptions,
                  true, // callFollowingErrorInterceptor
                );
              },
              onError: (err, handler) {
                // Downstream interceptor enriches but must preserve marker.
                handler.next(err.copyWith(message: 'enriched'));
              },
            ),
            QueuedInterceptorsWrapper(
              onError: (err, handler) {
                handler.next(
                  err.copyWith(type: DioExceptionType.badResponse),
                );
              },
            ),
            InterceptorsWrapper(
              onError: (err, handler) {
                received.add(err);
                handler.next(err);
              },
            ),
          ]);
        await expectLater(dio.get('/test'), throwsA(same(error)));
        expect(received.single.isCustom, isTrue);
        expect(received.single.error, same(error));
        expect(received.single.message, 'enriched');
        expect(received.single.type, DioExceptionType.badResponse);
      },
    );

    test('subclasses overriding copyWith keep their own type', () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(
          InterceptorsWrapper(
            onResponse: (response, handler) {
              handler.reject(
                _OverridesCopyWithException(
                  requestOptions: response.requestOptions,
                  error: _MyApiException('wrapped'),
                ),
                true,
              );
            },
            onError: (err, handler) {
              handler.next(err.copyWith(message: 'enriched'));
            },
          ),
        );
      await expectLater(
        dio.get('/test'),
        throwsA(
          isA<_OverridesCopyWithException>()
              .having((e) => e.isCustom, 'isCustom', isFalse)
              .having((e) => e.error, 'error', isA<_MyApiException>())
              .having((e) => e.message, 'message', 'enriched'),
        ),
      );
    });

    test('classes implementing the handlers support rejectCustom', () {
      final fake = _ImplementsHandlers();
      final RequestInterceptorHandler requestHandler = fake;
      final ResponseInterceptorHandler responseHandler = fake;
      final ErrorInterceptorHandler errorHandler = fake;
      final options = RequestOptions();
      requestHandler.rejectCustom('request', options, true);
      responseHandler.rejectCustom('response', options);
      errorHandler.rejectCustom('error', options, true);
      expect(
        fake.rejected.map((e) => e.error),
        ['request', 'response', 'error'],
      );
      expect(fake.rejected.map((e) => e.isCustom), everyElement(isTrue));
      expect(fake.callFollowing, [true, false, true]);
    });

    test('classes implementing DioException are not unwrapped', () async {
      final error = _ImplementsDioException(_MyApiException('wrapped'));
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(
          InterceptorsWrapper(
            onResponse: (response, handler) => handler.reject(error, true),
          ),
        );
      await expectLater(dio.get('/test'), throwsA(same(error)));
      expect(error.isCustom, isFalse);
    });

    test('rejectCustom works inside QueuedInterceptor', () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(
          QueuedInterceptorsWrapper(
            onResponse: (response, handler) {
              handler.rejectCustom(
                _MyApiException('queued'),
                response.requestOptions,
              );
            },
          ),
        );
      await expectLater(
        dio.get('/test'),
        throwsA(
          isA<_MyApiException>().having((e) => e.code, 'code', 'queued'),
        ),
      );
    });

    test('DioException.custom factory keeps every argument', () {
      final error = _MyApiException('x');
      final requestOptions = RequestOptions();
      final response = Response<dynamic>(requestOptions: requestOptions);
      final stackTrace = StackTrace.current;
      final ex = DioException.custom(
        error,
        requestOptions: requestOptions,
        response: response,
        message: 'message',
        stackTrace: stackTrace,
      );
      expect(ex.isCustom, isTrue);
      expect(ex.type, DioExceptionType.unknown);
      expect(ex.error, same(error));
      expect(ex.requestOptions, same(requestOptions));
      expect(ex.response, same(response));
      expect(ex.message, 'message');
      expect(ex.stackTrace, same(stackTrace));
    });

    test('the caller receives the stack trace of the exception', () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) => handler.reject(
              DioException.custom(
                _MyApiException('traced'),
                requestOptions: options,
                stackTrace: StackTrace.fromString('original stack trace'),
              ),
            ),
          ),
        );
      StackTrace? received;
      try {
        await dio.get('/test');
      } on _MyApiException catch (_, stackTrace) {
        received = stackTrace;
      }
      expect(received.toString(), contains('original stack trace'));
    });

    test('requests sent by an interceptor are unwrapped too', () async {
      final error = _MyApiException('unauthorized');
      final caught = <Object>[];
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            if (options.path == '/test-auth') {
              handler.next(options);
              return;
            }
            try {
              handler.resolve(await dio.get('/test-auth'));
            } on _MyApiException catch (e) {
              caught.add(e);
              handler.rejectCustom(e, options);
            }
          },
          onError: (err, handler) =>
              handler.rejectCustom(error, err.requestOptions),
        ),
      );
      await expectLater(dio.get('/test'), throwsA(same(error)));
      expect(caught, [same(error)]);
    });
  });

  test('Size of Interceptors', () {
    final interceptors1 = Dio().interceptors;
    expect(interceptors1.length, equals(1));
    expect(interceptors1, isNotEmpty);
    interceptors1.add(InterceptorsWrapper());
    expect(interceptors1.length, equals(2));
    expect(interceptors1, isNotEmpty);
    interceptors1.clear();
    expect(interceptors1.length, equals(1));
    expect(interceptors1.single, isA<ImplyContentTypeInterceptor>());
    interceptors1.clear(keepImplyContentTypeInterceptor: false);
    expect(interceptors1.length, equals(0));
    expect(interceptors1, isEmpty);

    final interceptors2 = Interceptors()..add(LogInterceptor());
    expect(interceptors2.length, equals(2));
    expect(interceptors2.last, isA<LogInterceptor>());

    final interceptors3 = Interceptors(initialInterceptors: [LogInterceptor()]);
    expect(interceptors3.length, equals(2));
    expect(interceptors2.last, isA<LogInterceptor>());
  });

  group('Interceptor implemented via implements', () {
    test('synchronous callbacks pass through all stages', () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_ImplementsInterceptor());

      final response = await dio.get<dynamic>('/test');
      expect(response.data, isNotNull);
    });

    test('error stage is reached on a failing response', () async {
      final errors = <DioException>[];
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_ImplementsInterceptor(onErrorCallback: errors.add));

      await expectLater(
        dio.get<dynamic>('/unknown'),
        throwsA(isA<DioException>()),
      );
      expect(errors, hasLength(1));
    });

    test('async callbacks are observed for errors', () async {
      final dio = Dio()
        ..options.baseUrl = MockAdapter.mockBase
        ..httpClientAdapter = MockAdapter()
        ..interceptors.add(_AsyncImplementsInterceptor());

      await expectLater(
        dio.get<dynamic>('/test'),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<StateError>()
                .having((e) => e.message, 'message', 'async implements error'),
          ),
        ),
      );
    });
  });
}

class _DeduplicatingInterceptor extends Interceptor {
  final pending = <Uri, Completer<Response<Object?>>>{};
  int requestCount = 0;

  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) {
    requestCount++;
    final completer = pending[options.uri];
    if (completer == null) {
      pending[options.uri] = Completer<Response<Object?>>();
      handler.next(options);
      return;
    }
    completer.future.then(
      handler.resolve,
      onError: (Object error, StackTrace stackTrace) {
        handler.reject(error as DioException);
      },
    );
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final completer = pending.remove(err.requestOptions.uri);
    if (completer != null) {
      completer.completeError(err, err.stackTrace);
    }
    handler.next(err);
  }
}

class _ImmediateErrorAdapter implements HttpClientAdapter {
  int fetchCount = 0;
  DioException? error;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    fetchCount++;
    error = DioException(
      requestOptions: options,
      message: 'Immediate adapter failure',
    );
    throw error!;
  }

  @override
  void close({bool force = false}) {}
}

class _AsyncRequestErrorInterceptor extends Interceptor {
  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    await Future<void>.value();
    throw StateError('Async interceptor subclass error');
  }
}

class _AsyncResponseErrorInterceptor extends Interceptor {
  @override
  Future<void> onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) async {
    await Future<void>.value();
    throw StateError('Async response interceptor subclass error');
  }
}

class _AsyncErrorInterceptor extends Interceptor {
  @override
  Future<void> onError(
    DioException error,
    ErrorInterceptorHandler handler,
  ) async {
    await Future<void>.value();
    throw StateError('Async error interceptor subclass error');
  }
}

class _SubclassedInterceptorsWrapper extends InterceptorsWrapper {
  _SubclassedInterceptorsWrapper(this.events);

  final List<String> events;

  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) {
    events.add('request');
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    events.add('response');
    handler.next(response);
  }

  @override
  void onError(
    DioException error,
    ErrorInterceptorHandler handler,
  ) {
    events.add('error');
    handler.next(error);
  }
}

class _AsyncSubclassedInterceptorsWrapper extends InterceptorsWrapper {
  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    await Future<void>.value();
    throw StateError('Async wrapper subclass error');
  }
}

class _SubclassedQueuedInterceptorsWrapper extends QueuedInterceptorsWrapper {
  _SubclassedQueuedInterceptorsWrapper(this.events);

  final List<String> events;

  @override
  void onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) {
    events.add('request');
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    events.add('response');
    handler.next(response);
  }

  @override
  void onError(
    DioException error,
    ErrorInterceptorHandler handler,
  ) {
    events.add('error');
    handler.next(error);
  }
}

class _AsyncSubclassedQueuedInterceptorsWrapper
    extends QueuedInterceptorsWrapper {
  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    await Future<void>.value();
    throw StateError('Async queued wrapper subclass error');
  }
}

/// A class that **implements** [Interceptor] rather than extending it.
///
/// Regression guard for https://github.com/cfug/dio/issues/2590: the pipeline
/// must only call public [Interceptor] methods, never private ones that only
/// exist via inheritance.
class _ImplementsInterceptor implements Interceptor {
  _ImplementsInterceptor({this.onErrorCallback});

  final void Function(DioException)? onErrorCallback;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    onErrorCallback?.call(err);
    handler.next(err);
  }
}

/// An async [Interceptor] **implemented** via `implements`, verifying that
/// dynamic dispatch captures the returned [Future] even for non-extending
/// classes.
class _AsyncImplementsInterceptor implements Interceptor {
  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    await Future<void>.value();
    throw StateError('async implements error');
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    handler.next(err);
  }
}

/// Overrides [copyWith] with the signature it had before
/// https://github.com/cfug/dio/issues/1950.
///
/// Adding a parameter to [DioException.copyWith] makes this class an invalid
/// override, which stops this file from compiling.
class _OverridesCopyWithException extends DioException {
  _OverridesCopyWithException({
    required super.requestOptions,
    super.error,
    super.message,
  });

  @override
  DioException copyWith({
    RequestOptions? requestOptions,
    Response? response,
    DioExceptionType? type,
    Object? error,
    StackTrace? stackTrace,
    String? message,
  }) {
    return _OverridesCopyWithException(
      requestOptions: requestOptions ?? this.requestOptions,
      error: error ?? this.error,
      message: message ?? this.message,
    );
  }
}

/// A class that **implements** [DioException] rather than extending it, with
/// the members it had before https://github.com/cfug/dio/issues/1950.
///
/// Adding a public member to [DioException] stops this file from compiling,
/// and reading a private one from the pipeline throws a [NoSuchMethodError].
class _ImplementsDioException implements DioException {
  _ImplementsDioException(this.error);

  @override
  final Object? error;

  @override
  RequestOptions get requestOptions => RequestOptions();

  @override
  Response? get response => null;

  @override
  DioExceptionType get type => DioExceptionType.unknown;

  @override
  StackTrace get stackTrace => StackTrace.empty;

  @override
  String? get message => null;

  @override
  DioExceptionReadableStringBuilder? stringBuilder;

  @override
  DioException copyWith({
    RequestOptions? requestOptions,
    Response? response,
    DioExceptionType? type,
    Object? error,
    StackTrace? stackTrace,
    String? message,
  }) {
    return _ImplementsDioException(error ?? this.error);
  }
}

/// A class that **implements** the interceptor handlers, as handwritten test
/// fakes do. A new member on any of them stops this file from compiling.
class _ImplementsHandlers
    implements
        RequestInterceptorHandler,
        ResponseInterceptorHandler,
        ErrorInterceptorHandler {
  final rejected = <DioException>[];
  final callFollowing = <bool>[];

  @override
  Future<InterceptorState> get future => throw UnimplementedError();

  @override
  bool get isCompleted => rejected.isNotEmpty;

  @override
  void next(Object data) => throw UnimplementedError();

  @override
  void resolve(
    Response response, [
    bool callFollowingResponseInterceptor = false,
  ]) =>
      throw UnimplementedError();

  @override
  void reject(
    DioException error, [
    bool callFollowingErrorInterceptor = false,
  ]) {
    rejected.add(error);
    callFollowing.add(callFollowingErrorInterceptor);
  }
}
