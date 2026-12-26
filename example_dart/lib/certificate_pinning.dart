import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';

void main() async {
  final dio = Dio();

  // TODO: always update to the latest fingerprint.
  // openssl s_client -servername pinning-test.badssl.com \
  //    -connect pinning-test.badssl.com:443 < /dev/null 2>/dev/null \
  //    | openssl x509 -noout -fingerprint -sha256
  final fingerprint =
      // 'update-with-latest-sha256-hex-8deab52f11b0c14fbb23e1691adb30d6ed';
      // should look like this:
      '8deab52f11b0c14fbb23e1691adb30d6ed63c0fec5071c903b92c99fe4ad7138';

  // Without createHttpClient, validateCertificate is called after the TLS
  // handshake and before the request is sent, so a rejected certificate never
  // receives the request. The default trust store must accept the
  // certificate chain first.
  dio.httpClientAdapter = IOHttpClientAdapter(
    validateCertificate: (cert, host, port) {
      // Check that the cert fingerprint matches the one we expect.
      // We definitely require _some_ certificate.
      if (cert == null) {
        return false;
      }
      // Validate it any way you want. Here we only check that
      // the fingerprint matches the OpenSSL SHA256.
      final f = sha256.convert(cert.der).toString();
      print(f);
      return fingerprint == f;
    },
  );

  try {
    // The certificate is trusted, so this succeeds while `fingerprint` above
    // matches it. Certificates are renewed, so update it if this fails.
    final response = await dio.get('https://sha256.badssl.com/');
    print(response.data);
  } on DioException catch (e) {
    print(e.message);
  }

  try {
    // The certificate is trusted, but its fingerprint doesn't match, so the
    // connection is closed before the request is sent.
    await dio.get('https://example.com/');
  } on DioException catch (e) {
    print(e.message);
  }

  try {
    // The certificate doesn't cover this host, so the handshake fails before
    // validateCertificate is called.
    await dio.get('https://wrong.host.badssl.com/');
  } on DioException catch (e) {
    print(e.message);
  }

  dio.close(force: true);
}
