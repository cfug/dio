@TestOn('vm')
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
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
}
