@TestOn('vm')
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:test/test.dart';

import 'local_https_server.dart';

void main() {
  group(
    'pinning:',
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

      test('trusted host allowed with no approver', () async {
        expect((await server.client().get(server.trustedUrl)).data, 'ok');
      });

      test('untrusted host rejected with no approver', () async {
        await expectLater(
          server.client().get(server.mismatchedUrl),
          handshakeFailure,
        );
      });

      test('every certificate tested and rejected', () async {
        final dio = server.client(validateCertificate: (_, __, ___) => false);
        await expectLater(
          dio.get(server.trustedUrl),
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.badCertificate,
            ),
          ),
        );
      });

      test('trusted certificate tested and allowed', () async {
        final dio = server.client(
          validateCertificate: (cert, _, __) =>
              sha256.convert(cert!.der).toString() == server.fingerprint,
        );
        expect((await dio.get(server.trustedUrl)).data, 'ok');
      });

      test('untrusted certificate tested and allowed', () async {
        final dio = server.client(
          badCertificateCallback: (_, __, ___) => true,
          validateCertificate: (cert, _, __) =>
              sha256.convert(cert!.der).toString() == server.fingerprint,
        );
        expect((await dio.get(server.mismatchedUrl)).data, 'ok');
      });

      test('untrusted certificate rejected before validateCertificate',
          () async {
        final dio = server.client(
          validateCertificate: (_, __, ___) => fail('Unexpected approval'),
        );
        await expectLater(dio.get(server.mismatchedUrl), handshakeFailure);
      });

      test('badCertCallback rejects a non-matching pinned fingerprint',
          () async {
        var called = false;
        final wrongPin = sha256.convert([0]);
        final dio = server.client(
          badCertificateCallback: (cert, _, __) {
            called = true;
            return sha256.convert(cert.der) == wrongPin;
          },
        );
        await expectLater(dio.get(server.mismatchedUrl), handshakeFailure);
        expect(called, isTrue);
      });

      test('2 requests == 2 approvals', () async {
        var approvals = 0;
        final dio = server.client(
          validateCertificate: (cert, _, __) {
            approvals++;
            return sha256.convert(cert!.der).toString() == server.fingerprint;
          },
        );
        expect((await dio.get(server.trustedUrl)).data, 'ok');
        expect((await dio.get(server.trustedUrl)).data, 'ok');
        expect(approvals, 2);
      });
    },
    tags: 'tls',
  );

  group(
    'pinning before sending:',
    () {
      // These tests use the adapter's default HttpClient, which only trusts the
      // default context, so LocalHttpsServer cannot be used here. Throwaway
      // self-signed localhost keypairs are generated at runtime so that no
      // private key is committed to the repository.
      //
      // The certificate at [certPath] is added to the default trust store of
      // this test isolate and stands in for a certificate issued by a publicly
      // trusted CA. The one at [untrustedCertPath] stands in for a certificate
      // presented by an attacker, which the default trust store rejects.
      late Directory certDir;
      late String certPath;
      late String keyPath;
      late String untrustedCertPath;
      late String untrustedKeyPath;

      setUpAll(() {
        certDir = Directory.systemTemp.createTempSync('dio_pinning_test_');
        certPath = '${certDir.path}/server_cert.pem';
        keyPath = '${certDir.path}/server_key.pem';
        untrustedCertPath = '${certDir.path}/untrusted_cert.pem';
        untrustedKeyPath = '${certDir.path}/untrusted_key.pem';
        _generateLocalhostCertificate(certPath, keyPath);
        _generateLocalhostCertificate(untrustedCertPath, untrustedKeyPath);
        SecurityContext.defaultContext.setTrustedCertificates(certPath);
      });

      tearDownAll(() {
        if (certDir.existsSync()) {
          certDir.deleteSync(recursive: true);
        }
      });

      group('pre-emission validation:', () {
        late HttpServer secureServer;
        late int bytesReceived;
        late int requestsHandled;

        setUp(() async {
          bytesReceived = 0;
          requestsHandled = 0;
          final ctx = SecurityContext()
            ..useCertificateChain(certPath)
            ..usePrivateKey(keyPath);
          secureServer = await HttpServer.bindSecure('localhost', 0, ctx);
          secureServer.listen((req) async {
            requestsHandled++;
            try {
              await for (final chunk in req) {
                bytesReceived += chunk.length;
              }
            } finally {
              req.response.statusCode = 200;
              req.response.write('ok');
              await req.response.close();
            }
          });
        });

        tearDown(() async {
          await secureServer.close(force: true);
        });

        test('rejection blocks request body emission', () async {
          // Load-bearing regression test for #2418: when validateCertificate
          // returns false, the request body must never reach the server.
          final dio = Dio();
          dio.httpClientAdapter = IOHttpClientAdapter(
            validateCertificate: (cert, host, port) => false,
          );
          DioException? error;
          try {
            await dio.post(
              'https://localhost:${secureServer.port}/leak',
              data: 'SENSITIVE-PAYLOAD',
            );
            fail('did not throw');
          } on DioException catch (e) {
            error = e;
          }
          // Allow any in-flight server activity to settle.
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(error, isNotNull);
          expect(error.type, DioExceptionType.badCertificate);
          expect(bytesReceived, 0);
          expect(requestsHandled, 0);
        });

        test('approval lets the request through', () async {
          final requestsHandledAtValidation = <int>[];
          final dio = Dio();
          dio.httpClientAdapter = IOHttpClientAdapter(
            validateCertificate: (cert, host, port) {
              requestsHandledAtValidation.add(requestsHandled);
              return true;
            },
          );
          final res = await dio.post(
            'https://localhost:${secureServer.port}/echo',
            data: 'hi',
            options: Options(responseType: ResponseType.plain),
          );
          // Called once before the server receives the request and once more
          // when the response headers arrive.
          expect(requestsHandledAtValidation, [0, 1]);
          expect(res.statusCode, 200);
          expect(res.data, 'ok');
          expect(requestsHandled, 1);
        });

        test(
            'two pooled requests: 1 pre-emission + 2 post-response validations',
            () async {
          // Two back-to-back requests within idleTimeout (3s) share one pooled
          // TCP connection, so the connectionFactory pre-emission hook runs
          // once (per connection) while the post-response block runs once per
          // request. The validator is therefore invoked 3 times for 2 requests.
          // This replaces the former network-dependent '2 requests' test with a
          // deterministic local-server assertion.
          int approvals = 0;
          final dio = Dio();
          dio.httpClientAdapter = IOHttpClientAdapter(
            validateCertificate: (cert, host, port) {
              approvals++;
              return true;
            },
          );
          await dio.post(
            'https://localhost:${secureServer.port}/one',
            data: 'a',
            options: Options(responseType: ResponseType.plain),
          );
          await dio.post(
            'https://localhost:${secureServer.port}/two',
            data: 'b',
            options: Options(responseType: ResponseType.plain),
          );
          expect(approvals, 3);
          expect(requestsHandled, 2);
        });

        test('close() during the TLS handshake sends nothing', () async {
          // HttpClient only tracks the connection once the connectionFactory
          // returns it, so the adapter has to cancel the pending handshake.
          final relay =
              _HandshakeRelay(secureServer.address, secureServer.port);
          await relay.start();
          try {
            final dio = Dio()
              ..httpClientAdapter = IOHttpClientAdapter(
                validateCertificate: (cert, host, port) => true,
              );
            final request = dio.post(
              'https://localhost:${relay.port}/leak',
              data: 'SENSITIVE-PAYLOAD',
            );
            await relay.accepted;
            dio.close(force: true);
            relay.release();
            await expectLater(request, throwsA(isA<DioException>()));
            expect(requestsHandled, 0);
          } finally {
            await relay.close();
          }
        });

        test('a handshake that outlives connectTimeout is not validated',
            () async {
          final relay =
              _HandshakeRelay(secureServer.address, secureServer.port);
          await relay.start();
          try {
            int validatorCalls = 0;
            final dio = Dio(
              BaseOptions(connectTimeout: const Duration(milliseconds: 200)),
            )..httpClientAdapter = IOHttpClientAdapter(
                validateCertificate: (cert, host, port) {
                  validatorCalls++;
                  return true;
                },
              );
            await expectLater(
              dio.post(
                'https://localhost:${relay.port}/leak',
                data: 'SENSITIVE-PAYLOAD',
              ),
              throwsA(
                isA<DioException>().having(
                  (e) => e.type,
                  'type',
                  DioExceptionType.connectionTimeout,
                ),
              ),
            );
            // Let the handshake complete after the request has failed. The
            // connection must be dropped instead of validated and kept.
            relay.release();
            await Future<void>.delayed(const Duration(milliseconds: 500));
            expect(validatorCalls, 0);
            expect(requestsHandled, 0);
          } finally {
            await relay.close();
          }
        });
      });

      test(
          'certificates rejected by the default trust store never reach '
          'validateCertificate', () async {
        // Checking before the request is sent must not replace the chain
        // validation: an approving callback (e.g. one that only logs) must not
        // turn a certificate the platform rejects into a trusted connection.
        final ctx = SecurityContext()
          ..useCertificateChain(untrustedCertPath)
          ..usePrivateKey(untrustedKeyPath);
        final server = await HttpServer.bindSecure('localhost', 0, ctx);
        int requestsHandled = 0;
        server.listen((req) async {
          requestsHandled++;
          await req.drain<void>();
          await req.response.close();
        });
        try {
          int validatorCalls = 0;
          final dio = Dio()
            ..httpClientAdapter = IOHttpClientAdapter(
              validateCertificate: (cert, host, port) {
                validatorCalls++;
                return true;
              },
            );
          await expectLater(
            dio.post(
              'https://localhost:${server.port}/leak',
              data: 'SENSITIVE-PAYLOAD',
            ),
            throwsA(
              isA<DioException>().having(
                (e) => e.error,
                'error',
                isA<HandshakeException>(),
              ),
            ),
          );
          expect(validatorCalls, 0);
          expect(requestsHandled, 0);
        } finally {
          await server.close(force: true);
        }
      });

      test('rejected redirect target fails with badCertificate', () async {
        // HttpClient follows the redirect itself and connects to the target
        // through the connectionFactory, so the rejection surfaces from the
        // response future instead of openUrl.
        final ctx = SecurityContext()
          ..useCertificateChain(certPath)
          ..usePrivateKey(keyPath);
        final target = await HttpServer.bindSecure('localhost', 0, ctx);
        int targetRequests = 0;
        target.listen((req) async {
          targetRequests++;
          await req.drain<void>();
          await req.response.close();
        });
        final origin = await HttpServer.bindSecure('localhost', 0, ctx);
        origin.listen((req) async {
          await req.drain<void>();
          await req.response.redirect(
            Uri.parse('https://localhost:${target.port}/landing'),
          );
        });
        try {
          final dio = Dio()
            ..httpClientAdapter = IOHttpClientAdapter(
              validateCertificate: (cert, host, port) => port != target.port,
            );
          await expectLater(
            dio.get('https://localhost:${origin.port}/start'),
            throwsA(
              isA<DioException>().having(
                (e) => e.type,
                'type',
                DioExceptionType.badCertificate,
              ),
            ),
          );
          expect(targetRequests, 0);
        } finally {
          await origin.close(force: true);
          await target.close(force: true);
        }
      });

      test('a throwing validateCertificate closes the connection', () async {
        final ctx = SecurityContext()
          ..useCertificateChain(certPath)
          ..usePrivateKey(keyPath);
        final server = await SecureServerSocket.bind('localhost', 0, ctx);
        final connectionClosed = Completer<void>();
        void markClosed() {
          if (!connectionClosed.isCompleted) {
            connectionClosed.complete();
          }
        }

        int bytesReceived = 0;
        server.listen((socket) {
          socket.listen(
            (data) => bytesReceived += data.length,
            onError: (_) => markClosed(),
            onDone: markClosed,
          );
        });
        try {
          final dio = Dio()
            ..httpClientAdapter = IOHttpClientAdapter(
              validateCertificate: (cert, host, port) =>
                  throw StateError('validator failed'),
            );
          await expectLater(
            dio.get('https://localhost:${server.port}/'),
            throwsA(
              isA<DioException>().having(
                (e) => e.error,
                'error',
                isA<StateError>(),
              ),
            ),
          );
          await connectionClosed.future.timeout(const Duration(seconds: 5));
          expect(bytesReceived, 0);
        } finally {
          await server.close();
        }
      });

      group('customized HttpClient keeps its TLS configuration:', () {
        // The server presents a certificate the default trust store rejects, so
        // a request can only reach it if the badCertificateCallback configured
        // by the user was honored. The connectionFactory used for the
        // pre-emission check cannot see that configuration, so it must not be
        // installed and validateCertificate runs on the response instead.
        late HttpServer server;
        late int requestsHandled;

        setUp(() async {
          requestsHandled = 0;
          final ctx = SecurityContext()
            ..useCertificateChain(untrustedCertPath)
            ..usePrivateKey(untrustedKeyPath);
          server = await HttpServer.bindSecure('localhost', 0, ctx);
          server.listen((req) async {
            requestsHandled++;
            await req.drain<void>();
            await req.response.close();
          });
        });

        tearDown(() => server.close(force: true));

        Future<void> expectValidatedOnResponse(
          IOHttpClientAdapter adapter,
        ) async {
          adapter.validateCertificate = (cert, host, port) => false;
          final dio = Dio()..httpClientAdapter = adapter;
          await expectLater(
            dio.post('https://localhost:${server.port}/', data: 'payload'),
            throwsA(
              isA<DioException>().having(
                (e) => e.type,
                'type',
                DioExceptionType.badCertificate,
              ),
            ),
          );
          expect(requestsHandled, 1);
        }

        test('createHttpClient', () async {
          await expectValidatedOnResponse(
            IOHttpClientAdapter(
              createHttpClient: () => HttpClient()
                ..badCertificateCallback = (cert, host, port) => true,
            ),
          );
        });

        test('onHttpClientCreate', () async {
          await expectValidatedOnResponse(
            IOHttpClientAdapter(
              // ignore: deprecated_member_use_from_same_package
              onHttpClientCreate: (client) =>
                  client..badCertificateCallback = (cert, host, port) => true,
            ),
          );
        });

        test('HttpOverrides', () async {
          await HttpOverrides.runWithHttpOverrides(
            () => expectValidatedOnResponse(IOHttpClientAdapter()),
            _AcceptAllCertificatesOverrides(),
          );
        });
      });

      test('unsupported schemes are rejected before anything is sent',
          () async {
        // HttpClient skips its own scheme check once a connectionFactory is
        // set, so the factory must not treat a URL such as wss:// as plain
        // HTTP and send the request unencrypted.
        final server = await ServerSocket.bind('localhost', 0);
        int bytesReceived = 0;
        server.listen((socket) {
          socket.listen(
            (data) {
              bytesReceived += data.length;
              socket.destroy();
            },
            onError: (_) {},
          );
        });
        try {
          final dio = Dio()
            ..httpClientAdapter = IOHttpClientAdapter(
              validateCertificate: (cert, host, port) => true,
            );
          await expectLater(
            dio.get(
              'wss://localhost:${server.port}/socket',
              options: Options(headers: {'authorization': 'Bearer SECRET'}),
            ),
            throwsA(
              isA<DioException>().having(
                (e) => e.error,
                'error',
                isA<ArgumentError>(),
              ),
            ),
          );
          expect(bytesReceived, 0);
        } finally {
          await server.close();
        }
      });

      group('unsupported schemes cannot reuse a pooled connection:', () {
        // A pooled plain HTTP connection is reused without asking the
        // connectionFactory, so a wss:// URL for the same host and port would
        // go out unencrypted on it.
        late HttpServer server;
        late List<String> paths;
        late Dio dio;

        setUp(() async {
          paths = [];
          server = await HttpServer.bind('localhost', 0);
          server.listen((req) async {
            paths.add(req.uri.path);
            await req.drain<void>();
            if (req.uri.path == '/redirect') {
              req.response.statusCode = HttpStatus.found;
              req.response.headers.set(
                HttpHeaders.locationHeader,
                'wss://localhost:${server.port}/target',
              );
            }
            await req.response.close();
          });
          dio = Dio()
            ..httpClientAdapter = IOHttpClientAdapter(
              validateCertificate: (cert, host, port) => true,
            );
        });

        tearDown(() async {
          dio.close(force: true);
          await server.close(force: true);
        });

        final throwsUnsupportedScheme = throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<ArgumentError>(),
          ),
        );

        test('for a request', () async {
          await dio.get('http://localhost:${server.port}/first');
          await expectLater(
            dio.get(
              'wss://localhost:${server.port}/socket',
              options: Options(headers: {'authorization': 'Bearer SECRET'}),
            ),
            throwsUnsupportedScheme,
          );
          expect(paths, ['/first']);
        });

        test('for a redirect', () async {
          await expectLater(
            dio.get('http://localhost:${server.port}/redirect'),
            throwsUnsupportedScheme,
          );
          expect(paths, ['/redirect']);
        });
      });

      test('plain http skips pre-emission validation', () async {
        // The pre-emission factory short-circuits non-https URLs to
        // [Socket.startConnect] without invoking the validator. The
        // post-response block still fires (with a null cert, as it always
        // has), so the user's callback decides what to do with null — the
        // typical pinning callback rejects it and the request fails.
        final server = await HttpServer.bind('localhost', 0);
        try {
          server.listen((req) {
            req.response.statusCode = 200;
            req.response.write('plain');
            req.response.close();
          });
          final observedCerts = <X509Certificate?>[];
          final dio = Dio();
          dio.httpClientAdapter = IOHttpClientAdapter(
            validateCertificate: (cert, host, port) {
              observedCerts.add(cert);
              return true; // accept the null cert so we can assert observability
            },
          );
          final res = await dio.get(
            'http://localhost:${server.port}/',
            options: Options(responseType: ResponseType.plain),
          );
          expect(res.statusCode, 200);
          expect(res.data, 'plain');
          // Only the post-response call fires (and with null cert because
          // there is no TLS handshake on plain HTTP).
          expect(observedCerts, [isNull]);
        } finally {
          await server.close(force: true);
        }
      });

      test(
          'validateCertificate set after construction still fires (legacy '
          'post-response path)', () async {
        // Late-mutation regression guard: a user who constructs the adapter
        // without validateCertificate and sets it later should still have the
        // callback fire (via the legacy post-response path), even though the
        // pre-emission factory could not be installed.
        final ctx = SecurityContext()
          ..useCertificateChain(certPath)
          ..usePrivateKey(keyPath);
        final server = await HttpServer.bindSecure('localhost', 0, ctx);
        server.listen((req) {
          req.response.statusCode = 200;
          req.response.write('ok');
          req.response.close();
        });
        try {
          final adapter = IOHttpClientAdapter();
          final dio = Dio()..httpClientAdapter = adapter;
          // Warm the cached HttpClient with no validator set.
          final ok = await dio.get(
            'https://localhost:${server.port}/',
            options: Options(responseType: ResponseType.plain),
          );
          expect(ok.statusCode, 200);
          // Now set the validator.
          adapter.validateCertificate = (cert, host, port) => false;
          await expectLater(
            dio.get('https://localhost:${server.port}/'),
            throwsA(
              allOf([
                isA<DioException>(),
                (DioException e) => e.type == DioExceptionType.badCertificate,
              ]),
            ),
          );
        } finally {
          await server.close(force: true);
        }
      });

      group('through a CONNECT proxy (post-response validation):', () {
        late HttpServer secureBackend;
        late ServerSocket proxy;
        late _StubProxy proxyState;

        setUp(() async {
          final ctx = SecurityContext()
            ..useCertificateChain(certPath)
            ..usePrivateKey(keyPath);
          secureBackend = await HttpServer.bindSecure('localhost', 0, ctx);
          secureBackend.listen((req) async {
            req.response.statusCode = 200;
            req.response.write('ok');
            await req.response.close();
          });
          proxyState = _StubProxy();
          proxy = await proxyState.bind('localhost');
        });

        tearDown(() async {
          await proxy.close();
          await secureBackend.close(force: true);
        });

        // A direct request creates the adapter's HttpClient first, so the
        // pre-emission connectionFactory is installed. Overriding
        // findProxyFromEnvironment afterwards routes the default
        // HttpClient.findProxy through the stub proxy, as an https_proxy
        // environment variable would.
        Future<T> throughProxy<T>(Future<T> Function() request) {
          return HttpOverrides.runWithHttpOverrides(
            request,
            _ProxyOverrides('localhost:${proxy.port}'),
          );
        }

        test('validateCertificate runs (post-response) through proxy',
            () async {
          final validatedPorts = <int>[];
          final adapter = IOHttpClientAdapter(
            validateCertificate: (cert, host, port) {
              expect(host, 'localhost');
              validatedPorts.add(port);
              return true;
            },
          );
          final dio = Dio()..httpClientAdapter = adapter;
          final url = 'https://localhost:${secureBackend.port}/';
          final options = Options(responseType: ResponseType.plain);
          await dio.get(url, options: options);
          expect(proxyState.connectCount, 0);
          validatedPorts.clear();

          final res = await throughProxy(() => dio.get(url, options: options));
          expect(res.statusCode, 200);
          expect(res.data, 'ok');
          expect(proxyState.connectCount, 1);
          // Only the response check runs for the tunneled connection.
          expect(validatedPorts, [secureBackend.port]);
        });

        test(
            'rejection through proxy raises badCertificate '
            '(post-response, not pre-emission)', () async {
          bool reject = false;
          final adapter = IOHttpClientAdapter(
            validateCertificate: (cert, host, port) => !reject,
          );
          final dio = Dio()..httpClientAdapter = adapter;
          await dio.get('https://localhost:${secureBackend.port}/');
          reject = true;
          await expectLater(
            throughProxy(
              () => dio.post(
                'https://localhost:${secureBackend.port}/leak',
                data: 'SENSITIVE-PAYLOAD',
              ),
            ),
            throwsA(
              allOf([
                isA<DioException>(),
                (DioException e) => e.type == DioExceptionType.badCertificate,
              ]),
            ),
          );
          // The proxy was reached, the tunnel was established, the request
          // was forwarded to the backend (post-response path leaks the body
          // — documented limitation of the proxy path).
          expect(proxyState.connectCount, 1);
        });
      });
    },
    tags: 'tls',
  );
}

/// Generates a self-signed certificate for `localhost` that carries the
/// subjectAltName and serverAuth extended key usage platform verifiers
/// require from a TLS server certificate.
void _generateLocalhostCertificate(String certPath, String keyPath) {
  final result = Process.runSync('openssl', [
    'req',
    '-x509',
    '-newkey',
    'rsa:2048',
    '-nodes',
    '-keyout',
    keyPath,
    '-out',
    certPath,
    '-days',
    '1',
    '-subj',
    '/CN=localhost',
    '-addext',
    'subjectAltName=DNS:localhost',
    '-addext',
    'extendedKeyUsage=serverAuth',
  ]);
  if (result.exitCode != 0) {
    throw StateError(
      'Failed to generate a self-signed test certificate with openssl '
      '(exit ${result.exitCode}). openssl must be installed to run the '
      'pinning tests.\n${result.stderr}',
    );
  }
}

/// Configures every [HttpClient] it creates to accept any certificate, like
/// the `HttpOverrides.global` setups apps use for development servers.
class _AcceptAllCertificatesOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..badCertificateCallback = (cert, host, port) => true;
  }
}

/// Resolves every request to [proxy], like an `https_proxy` environment
/// variable does for the default [HttpClient.findProxy].
class _ProxyOverrides extends HttpOverrides {
  _ProxyOverrides(this.proxy);

  final String proxy;

  @override
  String findProxyFromEnvironment(Uri url, Map<String, String>? environment) {
    return 'PROXY $proxy';
  }
}

/// Accepts TCP connections but only forwards them to [targetAddress] and
/// [targetPort] once [release] is called, holding the TLS handshake of a
/// client open. Connecting to the address the target is bound to avoids
/// resolving `localhost` again, which made the connection fail
/// intermittently with a reset on Dart 2.18.
class _HandshakeRelay {
  _HandshakeRelay(this.targetAddress, this.targetPort);

  final InternetAddress targetAddress;
  final int targetPort;
  final _accepted = Completer<void>();
  final _released = Completer<void>();
  final _sockets = <Socket>[];
  late final ServerSocket _server;

  int get port => _server.port;

  /// Completes once a client has connected.
  Future<void> get accepted => _accepted.future;

  Future<void> start() async {
    _server = await ServerSocket.bind('localhost', 0);
    _server.listen(_relay);
  }

  Future<void> _relay(Socket client) async {
    _sockets.add(client);
    // The code under test may tear down either side mid-handshake, so write
    // errors on the other side are expected and must not fail the test.
    client.done.catchError((_) {});
    if (!_accepted.isCompleted) {
      _accepted.complete();
    }
    final buffered = <List<int>>[];
    Socket? target;
    bool clientClosed = false;
    void onClientClosed() {
      clientClosed = true;
      target?.destroy();
    }

    client.listen(
      (data) {
        final forwardTo = target;
        if (forwardTo == null) {
          buffered.add(data);
        } else {
          forwardTo.add(data);
        }
      },
      onError: (_) => onClientClosed(),
      onDone: onClientClosed,
    );
    await _released.future;
    if (clientClosed) {
      return;
    }
    final forwardTo = await Socket.connect(targetAddress, targetPort);
    _sockets.add(forwardTo);
    forwardTo.done.catchError((_) {});
    buffered.forEach(forwardTo.add);
    target = forwardTo;
    forwardTo.listen(
      client.add,
      onError: (_) => client.destroy(),
      onDone: () => client.destroy(),
    );
  }

  void release() => _released.complete();

  Future<void> close() async {
    await _server.close();
    for (final socket in _sockets) {
      socket.destroy();
    }
  }
}

/// Stub HTTP/1.1 CONNECT proxy for tests. Accepts `CONNECT host:port` and
/// opens a TCP tunnel to the target, forwarding bytes both directions.
class _StubProxy {
  int connectCount = 0;

  Future<ServerSocket> bind(String address) async {
    final server = await ServerSocket.bind(address, 0);
    server.listen(_handleClient);
    return server;
  }

  void _handleClient(Socket client) {
    final headerBuffer = BytesBuilder(copy: false);
    Socket? backend;
    bool tunneled = false;

    client.listen(
      (chunk) async {
        if (tunneled) {
          backend?.add(chunk);
          return;
        }
        headerBuffer.add(chunk);
        final decoded =
            ascii.decode(headerBuffer.toBytes(), allowInvalid: true);
        final end = decoded.indexOf('\r\n\r\n');
        if (end < 0) {
          return;
        }
        final requestLine = decoded.substring(0, decoded.indexOf('\r\n'));
        final match = RegExp(r'^CONNECT (\S+):(\d+)').firstMatch(requestLine);
        if (match == null) {
          client.write('HTTP/1.1 400 Bad Request\r\n\r\n');
          await client.close();
          return;
        }
        connectCount++;
        try {
          backend =
              await Socket.connect(match.group(1)!, int.parse(match.group(2)!));
        } catch (_) {
          client.write('HTTP/1.1 502 Bad Gateway\r\n\r\n');
          await client.close();
          return;
        }
        client.write('HTTP/1.1 200 Connection established\r\n\r\n');
        tunneled = true;
        backend!.listen(
          client.add,
          onError: (_) => client.destroy(),
          onDone: () => client.destroy(),
        );
      },
      onError: (_) => backend?.destroy(),
      onDone: () => backend?.destroy(),
    );
  }
}
