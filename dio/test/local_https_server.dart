import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:test/test.dart';

/// Generates a private test CA. Nothing is installed in the system trust store.
class LocalHttpsServer {
  LocalHttpsServer._(this._dir);

  final Directory _dir;
  final SecurityContext trustedContext = SecurityContext();
  late final int _port;
  late final String fingerprint;

  String get trustedUrl => 'https://localhost:$_port/';
  String get mismatchedUrl => 'https://127.0.0.1:$_port/';

  Dio client({
    ValidateCertificate? validateCertificate,
    bool Function(X509Certificate, String, int)? badCertificateCallback,
  }) {
    final dio = Dio()
      ..httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () => HttpClient(context: trustedContext)
          ..badCertificateCallback = badCertificateCallback
          ..findProxy = (_) => 'DIRECT',
        validateCertificate: validateCertificate,
      );
    addTearDown(() => dio.close(force: true));
    return dio;
  }

  static Future<LocalHttpsServer> start() async {
    final dir = await Directory.systemTemp.createTemp('dio-https-');
    addTearDown(() => dir.delete(recursive: true));
    final fixture = LocalHttpsServer._(dir);
    await fixture._openssl('req -new -x509 -newkey rsa:2048 -nodes -days 1 '
        '-subj /CN=Dio-Test-CA -addext basicConstraints=critical,CA:TRUE '
        '-keyout ca.key -out ca.pem');
    await fixture._openssl('req -new -newkey rsa:2048 -nodes '
        '-subj /CN=localhost -keyout leaf.key -out leaf.csr');
    await fixture._file('extensions').writeAsString(
          'subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\n',
        );
    await fixture._openssl('x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key '
        '-set_serial 1 -days 1 -extfile extensions -out leaf.pem');
    fixture.trustedContext.setTrustedCertificates(fixture._file('ca.pem').path);
    final pem = await fixture._file('leaf.pem').readAsLines();
    final der =
        base64.decode(pem.where((line) => !line.startsWith('-')).join());
    fixture.fingerprint = sha256.convert(der).toString();
    fixture._port = await fixture._serve('leaf.pem');
    return fixture;
  }

  Future<String> serveSelfSigned() async {
    await _openssl('x509 -req -in leaf.csr -signkey leaf.key -days 1 '
        '-extfile extensions -out self.pem');
    return 'https://localhost:${await _serve('self.pem')}/';
  }

  Future<String> serveExpired() async {
    // Explicit past validity dates avoid a race with the test machine's clock.
    await _file('ca.cnf').writeAsString('''
[ca]
default_ca = test_ca
[test_ca]
database = index
serial = serial
new_certs_dir = .
default_md = sha256
policy = policy
x509_extensions = leaf
[policy]
commonName = supplied
[leaf]
subjectAltName = DNS:localhost
extendedKeyUsage = serverAuth
''');
    await _file('index').create();
    await _file('serial').writeAsString('02\n');
    await _openssl('ca -batch -notext -config ca.cnf -cert ca.pem '
        '-keyfile ca.key -in leaf.csr -out expired.pem '
        '-startdate 200101000000Z -enddate 200102000000Z');
    return 'https://localhost:${await _serve('expired.pem')}/';
  }

  File _file(String name) => File('${_dir.path}/$name');

  Future<void> _openssl(String command) async {
    final args = command.split(' ');
    final result =
        await Process.run('openssl', args, workingDirectory: _dir.path);
    if (result.exitCode != 0) {
      throw ProcessException(
        'openssl',
        args,
        '${result.stderr}',
        result.exitCode,
      );
    }
  }

  Future<int> _serve(String cert) async {
    final context = SecurityContext()
      ..useCertificateChain(_file(cert).path)
      ..usePrivateKey(_file('leaf.key').path);
    final server =
        await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response.write('ok');
      request.response.close();
    });
    return server.port;
  }
}
