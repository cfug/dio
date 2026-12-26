import 'dart:async';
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

    test(
      'caller cancellation survives in-place request token replacement',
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
                options.cancelToken = replacementToken;
                handler.next(options);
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
