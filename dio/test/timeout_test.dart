import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:dio_test/util.dart';
import 'package:test/test.dart';

void main() {
  late Dio dio;

  setUp(() {
    dio = Dio();
    dio.options.baseUrl = httpbunBaseUrl;
  });

  group('Timeout exception of', () {
    group('connectTimeout', () {
      test(
        'update between calls',
        () async {
          final client = HttpClient();
          final dio = Dio()
            ..options.baseUrl = nonRoutableUrl
            ..httpClientAdapter = IOHttpClientAdapter(
              createHttpClient: () => client,
            );

          dio.options.connectTimeout = const Duration(milliseconds: 5);
          await dio
              .get('/')
              .catchError((e) => Response(requestOptions: RequestOptions()));
          expect(client.connectionTimeout, dio.options.connectTimeout);
          dio.options.connectTimeout = const Duration(milliseconds: 10);
          await dio
              .get('/')
              .catchError((e) => Response(requestOptions: RequestOptions()));
          expect(client.connectionTimeout, dio.options.connectTimeout);
        },
        testOn: 'vm',
      );

      test(
        'releases the connection of a request that timed out while queued',
        () async {
          // Holds the first request until released, answers the rest at once.
          final firstRequestReceived = Completer<void>();
          final releaseFirstRequest = Completer<void>();
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));
          server.listen((request) async {
            if (!firstRequestReceived.isCompleted) {
              firstRequestReceived.complete();
              await releaseFirstRequest.future;
            }
            await request.response.close();
          });

          final client = HttpClient()..maxConnectionsPerHost = 1;
          addTearDown(() => client.close(force: true));
          final dio = Dio()
            ..options.baseUrl =
                'http://${server.address.address}:${server.port}'
            ..httpClientAdapter = IOHttpClientAdapter(
              createHttpClient: () => client,
            );

          // Occupies the only connection.
          final first = dio.get('/');
          await firstRequestReceived.future;

          // Waits for the connection and times out before getting one.
          await expectLater(
            dio.get(
              '/',
              options: Options(
                connectTimeout: const Duration(milliseconds: 100),
              ),
            ),
            throwsDioException(DioExceptionType.connectionTimeout),
          );

          // The connection is handed to the request that has timed out.
          releaseFirstRequest.complete();
          await first;

          // It must be released again, otherwise this request never gets one.
          final response = await dio.get(
            '/',
            options: Options(connectTimeout: const Duration(seconds: 5)),
          );
          expect(response.statusCode, 200);
        },
        testOn: 'vm',
      );
    });
  });
}
