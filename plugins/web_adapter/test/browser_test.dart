@TestOn('browser')
import 'dart:async';
import 'dart:typed_data';

import 'package:dio/browser.dart';
import 'package:dio/dio.dart';
import 'package:test/test.dart';

void main() {
  test('with credentials', () async {
    final browserAdapter = BrowserHttpClientAdapter(withCredentials: true);
    final opts = RequestOptions();
    final testStream = Stream<Uint8List>.periodic(
      const Duration(seconds: 1),
      (x) => Uint8List(x),
    );
    final cancelFuture = opts.cancelToken?.whenCancel;

    browserAdapter.fetch(opts, testStream, cancelFuture);
    expect(browserAdapter.xhrs.every((e) => e.withCredentials == true), isTrue);
  });

  group('while reading the request body', () {
    late BrowserHttpClientAdapter adapter;
    late StreamController<Uint8List> body;
    late RequestOptions options;

    setUp(() {
      adapter = BrowserHttpClientAdapter();
      body = StreamController<Uint8List>();
      options = RequestOptions(method: 'POST', path: '/upload');
      addTearDown(body.close);
    });

    test('cancellation completes fetch before the stream closes', () async {
      final token = CancelToken();
      final response = adapter.fetch(options, body.stream, token.whenCancel);
      expect(body.hasListener, isTrue);

      token.cancel();

      await expectLater(
        response,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(body.hasListener, isFalse);
      expect(adapter.xhrs, isEmpty);
    });

    test('a connection timeout stops reading the body', () async {
      options.connectTimeout = const Duration(milliseconds: 10);
      await expectLater(
        adapter.fetch(options, body.stream, null),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.connectionTimeout,
          ),
        ),
      );
      expect(body.hasListener, isFalse);
      expect(adapter.xhrs, isEmpty);
    });

    test('a stream error reaches the caller and releases the XHR', () async {
      final error = StateError('failed to read body');
      final response = adapter.fetch(options, body.stream, null);
      body.addError(error);

      await expectLater(response, throwsA(same(error)));
      expect(adapter.xhrs, isEmpty);
    });
  });
}
