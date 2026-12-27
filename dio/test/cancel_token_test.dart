import 'dart:async';
import 'dart:io' show Directory;
import 'dart:typed_data' show Uint8List;

import 'package:dio/dio.dart';
import 'package:dio/src/adapters/io_adapter.dart';
import 'package:dio_test/util.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import 'mock/adapters.dart';
import 'mock/http_mock.mocks.dart';

void main() {
  group(CancelToken, () {
    test('cancel returns the correct DioException', () async {
      final token = CancelToken();
      const reason = 'cancel';

      expectLater(
        token.whenCancel,
        completion(
          matchesDioException(DioExceptionType.cancel),
        ),
      );
      token.requestOptions = RequestOptions();
      token.cancel(reason);
      token.cancel('after cancelled');
      expect(token.cancelError?.error, reason);
    });

    test('cancel without use does not throw (#1765)', () async {
      CancelToken().cancel();
    });

    test('cancels multiple requests', () async {
      final client = MockHttpClient();
      final token = CancelToken();
      const reason = 'cancel';
      final dio = Dio()
        ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => client,
        );

      final requests = <MockHttpClientRequest>[];
      when(client.openUrl(any, any)).thenAnswer((_) async {
        final request = MockHttpClientRequest();
        requests.add(request);
        when(request.close()).thenAnswer((_) async {
          final response = MockHttpClientResponse();
          when(response.headers).thenReturn(MockHttpHeaders());
          when(response.statusCode).thenReturn(200);
          await Future.delayed(const Duration(milliseconds: 200));
          return response;
        });
        return request;
      });

      final futures = [
        dio.get('https://pub.dev', cancelToken: token),
        dio.get('https://pub.dev', cancelToken: token),
      ];

      for (final future in futures) {
        expectLater(
          future,
          throwsDioException(
            DioExceptionType.cancel,
            matcher: isA<DioException>().having(
              (e) => e.error,
              'error',
              reason,
            ),
          ),
        );
      }

      await Future.delayed(const Duration(milliseconds: 100));
      token.cancel(reason);

      expect(requests, hasLength(2));

      try {
        await Future.wait(futures);
      } catch (_) {
        // ignore, just waiting here till all futures are completed.
      }

      for (final request in requests) {
        verify(request.abort()).called(1);
      }
    });

    test('throws if cancelled before making requests', () async {
      final cancelToken = CancelToken();

      bool walkThroughHandlers = false;
      final interceptor = QueuedInterceptorsWrapper(
        onRequest: (options, handler) {
          walkThroughHandlers = true;
          handler.next(options);
        },
      );

      cancelToken.cancel();
      final dio = Dio();
      dio.interceptors.add(interceptor);
      await expectLater(
        () => dio.get('/test', cancelToken: cancelToken),
        throwsDioException(
          DioExceptionType.cancel,
          matcher: isA<DioException>(),
        ),
      );
      expect(walkThroughHandlers, isFalse);
    });

    test('a token installed by an interceptor reports its request', () async {
      final token = CancelToken();
      final entered = Completer<void>();
      final dio = Dio(BaseOptions(baseUrl: 'https://example.com'))
        ..interceptors.addAll([
          InterceptorsWrapper(
            onRequest: (options, handler) {
              options.cancelToken = token;
              handler.next(options);
            },
          ),
          InterceptorsWrapper(
            onRequest: (_, __) => entered.complete(),
          ),
        ]);
      addTearDown(() => dio.close(force: true));

      final result = dio.get<void>('/a');
      await entered.future;
      token.cancel('session ended');

      await expectLater(
        result.timeout(const Duration(seconds: 1)),
        throwsDioException(
          DioExceptionType.cancel,
          matcher: isA<DioException>().having(
            (e) => e.requestOptions.uri.toString(),
            'uri',
            'https://example.com/a',
          ),
        ),
      );
    });

    for (final source in ['caller', 'interceptor']) {
      test('requests sharing a token from the $source report themselves',
          () async {
        const paths = ['/a', '/b'];
        final token = CancelToken();
        final entered = Completer<void>();
        final pendingPaths = <String>[];
        final interceptedPaths = <String>[];
        final dio = Dio(BaseOptions(baseUrl: 'https://example.com'))
          ..interceptors.addAll([
            InterceptorsWrapper(
              onRequest: (options, handler) {
                options.cancelToken = token;
                handler.next(options);
              },
              onError: (error, handler) {
                interceptedPaths.add(error.requestOptions.path);
                handler.next(error);
              },
            ),
            InterceptorsWrapper(
              onRequest: (options, _) {
                pendingPaths.add(options.path);
                if (pendingPaths.length == paths.length) {
                  entered.complete();
                }
              },
            ),
          ]);
        addTearDown(() => dio.close(force: true));

        final errors = Future.wait([
          for (final path in paths)
            dio
                .get<void>(
                  path,
                  cancelToken: source == 'caller' ? token : null,
                )
                .then<Object?>((_) => null, onError: (Object e) => e),
        ]);
        await entered.future;
        token.cancel('session ended');

        expect(
          await errors.timeout(const Duration(seconds: 1)),
          [
            for (final path in paths)
              isA<DioException>()
                  .having((e) => e.type, 'type', DioExceptionType.cancel)
                  .having((e) => e.error, 'error', 'session ended')
                  .having((e) => e.requestOptions.path, 'path', path),
          ],
        );
        expect(interceptedPaths, unorderedEquals(paths));
      });
    }

    test('an in-place replacement token cancels a pending interceptor',
        () async {
      final client = MockHttpClient();
      final replacementToken = CancelToken();
      final entered = Completer<void>();
      final dio = Dio()
        ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => client,
        )
        ..interceptors.addAll([
          InterceptorsWrapper(
            onRequest: (options, handler) {
              options.cancelToken = replacementToken;
              handler.next(options);
            },
          ),
          InterceptorsWrapper(
            onRequest: (_, __) => entered.complete(),
          ),
        ]);
      addTearDown(() => dio.close(force: true));

      final result = dio.get<void>(
        'https://example.com',
        cancelToken: CancelToken(),
      );
      await entered.future;
      replacementToken.cancel('session ended');

      await expectLater(
        result.timeout(const Duration(seconds: 1)),
        throwsA(same(replacementToken.cancelError)),
      );
      verifyNever(client.openUrl(any, any));
    });

    for (final clearToken in [false, true]) {
      test(
        'in-place token ${clearToken ? 'clearing' : 'replacement'} detaches '
        'the caller during dispatch',
        () async {
          final callerToken = CancelToken();
          final adapter = _PendingResponseAdapter();
          final dio = Dio()
            ..httpClientAdapter = adapter
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) {
                  options.cancelToken = clearToken ? null : CancelToken();
                  handler.next(options);
                },
              ),
            );
          addTearDown(() => dio.close(force: true));

          final result = dio.get<String>(
            'https://example.com',
            cancelToken: callerToken,
          );
          await adapter.started.future;
          callerToken.cancel('caller stopped');
          await Future<void>.delayed(Duration.zero);
          adapter.complete();

          expect((await result).data, 'ok');
          expect(adapter.cancelled.isCompleted, isFalse);
        },
      );
    }

    test(
      'in-place token replacement detaches the caller during encoding',
      () async {
        final callerToken = CancelToken();
        final encodingStarted = Completer<void>();
        final encoded = Completer<List<int>>();
        final dio = Dio()
          ..httpClientAdapter = _ResponseAdapter(
            ResponseBody.fromString('ok', 200),
          )
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                options.cancelToken = CancelToken();
                handler.next(options);
              },
            ),
          );
        addTearDown(() => dio.close(force: true));

        final result = dio.post<String>(
          'https://example.com',
          data: 'payload',
          cancelToken: callerToken,
          options: Options(
            requestEncoder: (_, __) {
              encodingStarted.complete();
              return encoded.future;
            },
          ),
        );
        await encodingStarted.future;
        callerToken.cancel();
        encoded.complete([1]);

        expect((await result).data, 'ok');
      },
    );

    for (final cancelCaller in [false, true]) {
      test(
        'copyWith lets the ${cancelCaller ? 'caller' : 'replacement'} '
        'token cancel pending dispatch',
        () async {
          final callerToken = CancelToken();
          final replacementToken = CancelToken();
          final adapter = _PendingResponseAdapter();
          final dio = Dio()
            ..httpClientAdapter = adapter
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) {
                  handler.next(options.copyWith(cancelToken: replacementToken));
                },
              ),
            );
          addTearDown(() => dio.close(force: true));

          final result = dio.get<void>(
            'https://example.com',
            cancelToken: callerToken,
          );
          await adapter.started.future;
          final token = cancelCaller ? callerToken : replacementToken;
          token.cancel('request stopped');

          try {
            await expectLater(
              result.timeout(const Duration(seconds: 1)),
              throwsA(same(token.cancelError)),
            );
            await adapter.cancelled.future.timeout(const Duration(seconds: 1));
          } finally {
            adapter.complete();
          }
        },
      );
    }

    test(
      'caller cancellation survives request interceptor token replacement',
      () async {
        final client = MockHttpClient();
        final callerToken = CancelToken();
        final replacementToken = CancelToken();
        final encodingStarted = Completer<void>();
        final encoded = Completer<List<int>>();
        final dio = Dio()
          ..httpClientAdapter = IOHttpClientAdapter(
            createHttpClient: () => client,
          )
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                handler.next(options.copyWith(cancelToken: replacementToken));
              },
            ),
          );
        addTearDown(() => dio.close(force: true));

        final cancelled = expectLater(
          dio.post<void>(
            'https://example.com',
            data: 'payload',
            cancelToken: callerToken,
            options: Options(
              requestEncoder: (_, __) {
                encodingStarted.complete();
                return encoded.future;
              },
            ),
          ),
          throwsDioException(DioExceptionType.cancel),
        );

        await encodingStarted.future;
        callerToken.cancel();
        await cancelled;
        encoded.complete([1]);
        await Future<void>.delayed(Duration.zero);

        verifyNever(client.openUrl(any, any));
      },
    );

    test('cancelling during request encoding prevents dispatch', () async {
      final client = MockHttpClient();
      final token = CancelToken();
      final encodingStarted = Completer<void>();
      final encoded = Completer<List<int>>();
      final dio = Dio()
        ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => client,
        );
      addTearDown(() => dio.close(force: true));

      final cancelled = expectLater(
        dio.post<void>(
          'https://example.com',
          data: 'payload',
          cancelToken: token,
          options: Options(
            requestEncoder: (_, __) {
              encodingStarted.complete();
              return encoded.future;
            },
          ),
        ),
        throwsDioException(DioExceptionType.cancel),
      );

      await encodingStarted.future;
      token.cancel();
      await cancelled;
      encoded.complete([1]);
      // Let dispatch resume after the encoder completes.
      await Future<void>.delayed(Duration.zero);

      verifyNever(client.openUrl(any, any));
    });

    test('response streams sharing a token report their own request', () async {
      const paths = ['/a', '/b'];
      final token = CancelToken();
      final streams = <Stream<Uint8List>>[];
      for (final path in paths) {
        final source = StreamController<Uint8List>();
        final dio = Dio(BaseOptions(baseUrl: 'https://example.com'))
          ..httpClientAdapter = _ResponseAdapter(
            ResponseBody(source.stream, 200),
          );
        addTearDown(() => dio.close(force: true));
        addTearDown(() {
          unawaited(source.close());
        });
        final response = await dio.get<ResponseBody>(
          path,
          cancelToken: token,
          options: Options(responseType: ResponseType.stream),
        );
        streams.add(response.data!.stream);
      }
      token.cancel('stop reading');

      for (var i = 0; i < paths.length; i++) {
        await expectLater(
          streams[i],
          emitsError(
            isA<DioException>()
                .having((e) => e.error, 'error', 'stop reading')
                .having((e) => e.requestOptions.path, 'path', paths[i]),
          ),
        );
      }
    });

    test(
      'downloads sharing a token report their own request',
      () async {
        const paths = ['/a', '/b'];
        final token = CancelToken();
        final directory = Directory.systemTemp.createTempSync('dio_cancel_');
        addTearDown(() => directory.deleteSync(recursive: true));
        final started = <Future<void>>[];
        final errors = <Future<Object?>>[];
        for (final path in paths) {
          final source = StreamController<Uint8List>()
            ..add(Uint8List.fromList([1]));
          final received = Completer<void>();
          started.add(received.future);
          final dio = Dio(BaseOptions(baseUrl: 'https://example.com'))
            ..httpClientAdapter = _ResponseAdapter(
              ResponseBody(source.stream, 200),
            );
          addTearDown(() => dio.close(force: true));
          addTearDown(() {
            unawaited(source.close());
          });
          errors.add(
            dio
                .download(
                  path,
                  '${directory.path}$path',
                  cancelToken: token,
                  onReceiveProgress: (_, __) => received.complete(),
                )
                .then<Object?>((_) => null, onError: (Object e) => e),
          );
        }
        await Future.wait(started);
        token.cancel('stop downloading');

        expect(
          await Future.wait(errors).timeout(const Duration(seconds: 1)),
          [
            for (final path in paths)
              isA<DioException>()
                  .having((e) => e.error, 'error', 'stop downloading')
                  .having((e) => e.requestOptions.path, 'path', path),
          ],
        );
      },
      testOn: 'vm',
    );

    test(
      'a download replaced with copyWith keeps the token error',
      () async {
        final token = CancelToken();
        final directory = Directory.systemTemp.createTempSync('dio_cancel_');
        addTearDown(() => directory.deleteSync(recursive: true));
        final source = StreamController<Uint8List>()
          ..add(Uint8List.fromList([1]));
        final received = Completer<void>();
        final dio = Dio(BaseOptions(baseUrl: 'https://example.com'))
          ..httpClientAdapter = _ResponseAdapter(
            ResponseBody(source.stream, 200),
          )
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                handler.next(options.copyWith(path: '/renamed'));
              },
            ),
          );
        addTearDown(() => dio.close(force: true));
        addTearDown(() {
          unawaited(source.close());
        });

        final result = dio.download(
          '/original',
          '${directory.path}/file',
          cancelToken: token,
          onReceiveProgress: (_, __) => received.complete(),
        );
        final expectation = expectLater(
          result.timeout(const Duration(seconds: 1)),
          throwsA(
            predicate((e) => identical(e, token.cancelError), 'token error'),
          ),
        );
        await received.future;
        token.cancel('stop downloading');

        await expectation;
        expect(token.cancelError!.requestOptions.path, '/original');
      },
      testOn: 'vm',
    );

    test('an interceptor token does not describe settled requests', () async {
      final token = CancelToken();
      final bodies = <StreamController<Uint8List>>[];
      final dio = Dio(BaseOptions(baseUrl: 'https://example.com'))
        ..httpClientAdapter = _CallbackAdapter((options) {
          if (options.responseType != ResponseType.stream) {
            return ResponseBody.fromString('ok', 200);
          }
          final body = StreamController<Uint8List>();
          bodies.add(body);
          return ResponseBody(body.stream, 200);
        })
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              options.cancelToken = token;
              handler.next(options);
            },
          ),
        );
      addTearDown(() => dio.close(force: true));

      await dio.post<String>('/completed', data: 'payload');
      expect(token.requestOptions, isNull);

      // A streamed request settles with its response body.
      final response = await dio.get<ResponseBody>(
        '/streamed',
        options: Options(responseType: ResponseType.stream),
      );
      expect(token.requestOptions?.path, '/streamed');
      unawaited(bodies.single.close());
      await response.data!.stream.drain<void>();
      await Future<void>.delayed(Duration.zero);
      expect(token.requestOptions, isNull);

      token.cancel('session ended');
      expect(token.cancelError!.requestOptions.path, isEmpty);
      expect(token.cancelError!.requestOptions.data, isNull);
    });

    group('an interceptor token releases a request when', () {
      late CancelToken token;
      late Dio dio;

      setUp(() {
        token = CancelToken();
        dio = Dio(BaseOptions(baseUrl: 'https://example.com'))
          ..httpClientAdapter = _CallbackAdapter(
            (options) => ResponseBody.fromString(
              'ok',
              options.path == '/failed' ? 500 : 200,
            ),
          )
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                options.cancelToken = token;
                handler.next(options);
              },
            ),
          );
      });

      tearDown(() {
        dio.close(force: true);
        // Nothing of the settled request may reach a later cancellation.
        token.cancel();
        expect(token.cancelError!.requestOptions.path, isEmpty);
        expect(token.cancelError!.requestOptions.data, isNull);
      });

      test('its response transformation fails', () async {
        dio.transformer = _FailingTransformer(ResponseType.json);

        await expectLater(
          dio.post<dynamic>('/a', data: 'payload'),
          throwsDioException(DioExceptionType.unknown),
        );
        expect(token.requestOptions, isNull);
      });

      test('an interceptor discards its response stream', () async {
        dio.interceptors.add(
          InterceptorsWrapper(
            onResponse: (response, handler) => handler.reject(
              DioException(requestOptions: response.requestOptions),
            ),
          ),
        );

        await expectLater(
          dio.post<ResponseBody>(
            '/a',
            data: 'payload',
            options: Options(responseType: ResponseType.stream),
          ),
          throwsDioException(DioExceptionType.unknown),
        );
        expect(token.requestOptions, isNull);
      });

      test('the stream of its error response is consumed', () async {
        late DioException error;
        try {
          await dio.get<ResponseBody>(
            '/failed',
            options: Options(responseType: ResponseType.stream),
          );
        } on DioException catch (e) {
          error = e;
        }
        // The caller can still read the body through the exception.
        expect(token.requestOptions, same(error.requestOptions));

        await (error.response!.data as ResponseBody).stream.drain<void>();
        await Future<void>.delayed(Duration.zero);
        expect(token.requestOptions, isNull);
      });

      test(
        'its download cannot be saved',
        () async {
          await expectLater(
            dio.download('/a', (Headers _) => throw StateError('no path')),
            throwsStateError,
          );
          await Future<void>.delayed(Duration.zero);
          expect(token.requestOptions, isNull);

          dio.transformer = _FailingTransformer(ResponseType.json);
          await expectLater(
            dio.download('/failed', 'unused'),
            throwsStateError,
          );
          await Future<void>.delayed(Duration.zero);
          expect(token.requestOptions, isNull);
        },
        testOn: 'vm',
      );
    });

    test('a discarded response keeps the token of a pending request', () async {
      final token = CancelToken();
      final entered = Completer<void>();
      final dio = Dio(BaseOptions(baseUrl: 'https://example.com'))
        ..httpClientAdapter = _CallbackAdapter(
          (_) => ResponseBody.fromString('ok', 200),
        )
        ..transformer = _FailingTransformer(ResponseType.json)
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              options.cancelToken = token;
              handler.next(options);
            },
          ),
        )
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              if (options.path == '/pending') {
                entered.complete();
              } else {
                handler.next(options);
              }
            },
          ),
        );
      addTearDown(() => dio.close(force: true));

      final expectation = expectLater(
        dio.get<dynamic>('/pending'),
        throwsA(predicate((e) => identical(e, token.cancelError))),
      );
      await entered.future;
      await expectLater(
        dio.get<dynamic>('/discarded'),
        throwsDioException(DioExceptionType.unknown),
      );
      expect(token.requestOptions?.path, '/pending');

      token.cancel();
      await expectation;
      expect(token.cancelError!.requestOptions.path, '/pending');
    });

    for (final cancelCaller in [true, false]) {
      test(
        'response stream releases its source when the '
        '${cancelCaller ? 'caller' : 'replacement'} token cancels',
        () async {
          final callerToken = CancelToken();
          final replacementToken = CancelToken();
          final source = StreamController<Uint8List>();
          var closeCount = 0;
          final dio = Dio()
            ..httpClientAdapter = _ResponseAdapter(
              ResponseBody(source.stream, 200, onClose: () => closeCount++),
            )
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) {
                  handler.next(options.copyWith(cancelToken: replacementToken));
                },
              ),
            );
          addTearDown(() => dio.close(force: true));
          addTearDown(() {
            unawaited(source.close());
          });

          final response = await dio.get<ResponseBody>(
            'https://example.com',
            cancelToken: callerToken,
            options: Options(responseType: ResponseType.stream),
          );
          final token = cancelCaller ? callerToken : replacementToken;
          final otherToken = cancelCaller ? replacementToken : callerToken;
          final chunk = Uint8List.fromList([1]);
          source.add(chunk);
          token.cancel('stop reading');
          await Future<void>.delayed(Duration.zero);

          expect(source.hasListener, isFalse);
          await expectLater(
            response.data!.stream,
            emitsInOrder([
              chunk,
              emitsError(same(token.cancelError)),
              emitsDone,
            ]),
          );
          otherToken.cancel();
          await Future<void>.delayed(Duration.zero);
          expect(closeCount, 1);
        },
      );
    }

    for (final decoderFails in [false, true]) {
      test(
        'cancellation wins over a late decoder ${decoderFails ? 'error' : 'result'}',
        () async {
          final token = CancelToken();
          final decodingStarted = Completer<void>();
          final decoded = Completer<String>();
          final errors = <DioException>[];
          final responses = <Response<dynamic>>[];
          final dio = Dio()
            ..options.baseUrl = MockAdapter.mockBase
            ..httpClientAdapter = MockAdapter()
            ..interceptors.add(
              InterceptorsWrapper(
                onResponse: (response, handler) {
                  responses.add(response);
                  handler.next(response);
                },
                onError: (error, handler) {
                  errors.add(error);
                  handler.next(error);
                },
              ),
            );
          addTearDown(() => dio.close(force: true));

          final cancelled = expectLater(
            dio.get<String>(
              '/test',
              cancelToken: token,
              options: Options(
                responseDecoder: (_, __, ___) {
                  decodingStarted.complete();
                  return decoded.future;
                },
              ),
            ),
            throwsDioException(DioExceptionType.cancel),
          );

          await decodingStarted.future;
          token.cancel('cancel during decoding');
          await cancelled;
          if (decoderFails) {
            decoded.completeError(StateError('late decoder error'));
          } else {
            decoded.complete('decoded');
          }
          // Let dispatch finish processing the late decoder outcome.
          await Future<void>.delayed(Duration.zero);

          expect(errors, [same(token.cancelError)]);
          expect(responses, isEmpty);
        },
      );
    }
  });

  test(
    'deallocates completed requests of a cancelled interceptor token',
    () async {
      final token = CancelToken();
      final dio = Dio(BaseOptions(baseUrl: 'https://example.com'))
        ..httpClientAdapter = _CallbackAdapter(
          (_) => ResponseBody.fromString('ok', 200),
        )
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              options.cancelToken = token;
              handler.next(options);
            },
          ),
        );
      Future<WeakReference<Uint8List>> post(int index) async {
        final payload = Uint8List(1024 * 1024);
        await dio.post<String>('/$index', data: payload);
        return WeakReference(payload);
      }

      final payloads = [for (var i = 0; i < 3; i++) await post(i)];
      token.cancel('session ended');
      await Future<void>.delayed(Duration.zero);
      for (var i = 0; i < 3; i++) {
        produceGarbage();
        await Future<void>.delayed(Duration.zero);
      }

      expect(payloads.map((payload) => payload.target), everyElement(isNull));
      expect(token.isCancelled, isTrue);
    },
    tags: ['gc'],
    testOn: 'vm',
  );

  test(
    'deallocates HttpClientRequest',
    () async {
      final client = MockHttpClient();
      final dio = Dio();
      dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () => client,
      );
      final token = CancelToken();
      final requests = <MockHttpClientRequest>{};
      final requestsReferences = <WeakReference<MockHttpClientRequest>>{};
      when(client.openUrl(any, any)).thenAnswer((_) async {
        final request = MockHttpClientRequest();
        requests.add(request);
        requestsReferences.add(WeakReference(request));
        when(request.close()).thenAnswer((_) async {
          final response = MockHttpClientResponse();
          when(response.headers).thenReturn(MockHttpHeaders());
          when(response.statusCode).thenReturn(200);
          when(response.reasonPhrase).thenReturn('OK');
          when(response.isRedirect).thenReturn(false);
          when(response.redirects).thenReturn([]);
          when(response.cast())
              .thenAnswer((_) => const Stream<Uint8List>.empty());
          await Future.delayed(const Duration(milliseconds: 200));
          return response;
        });
        when(request.abort()).thenAnswer((realInvocation) {
          requests.remove(request);
        });
        return request;
      });

      final futures = [
        dio.get('https://does.not.exists', cancelToken: token),
        dio.get('https://does.not.exists', cancelToken: token),
      ];
      for (final future in futures) {
        expectLater(
          future,
          throwsDioException(DioExceptionType.cancel),
        );
      }

      // Opening requests.
      await Future.delayed(const Duration(milliseconds: 100));
      token.cancel();
      // Aborting requests.
      await Future.delayed(const Duration(seconds: 1));
      expect(requests, isEmpty);

      try {
        await Future.wait(futures);
      } catch (_) {
        // Waiting here until all futures are completed.
      }
      expect(requests, isEmpty);
      expect(requestsReferences, hasLength(2));

      // GC.
      produceGarbage();
      await Future.delayed(const Duration(seconds: 1));
      expect(requestsReferences.every((e) => e.target == null), isTrue);
    },
    tags: ['gc'],
    testOn: 'vm',
  );
}

class _ResponseAdapter extends MockAdapter {
  _ResponseAdapter(this.response);

  final ResponseBody response;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      response;
}

class _PendingResponseAdapter extends MockAdapter {
  final started = Completer<void>();
  final cancelled = Completer<void>();
  final _response = Completer<ResponseBody>();

  void complete() => _response.complete(ResponseBody.fromString('ok', 200));

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    cancelFuture?.then((_) => cancelled.complete());
    started.complete();
    return _response.future;
  }
}

class _CallbackAdapter extends MockAdapter {
  _CallbackAdapter(this.respond);

  final ResponseBody Function(RequestOptions options) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      respond(options);
}

class _FailingTransformer extends SyncTransformer {
  _FailingTransformer(this.responseType);

  final ResponseType responseType;

  @override
  Future<dynamic> transformResponse(
    RequestOptions options,
    ResponseBody responseBody,
  ) async {
    if (options.responseType == responseType) {
      throw StateError('transformation failed');
    }
    return super.transformResponse(options, responseBody);
  }
}
