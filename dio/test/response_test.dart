import 'package:dio/dio.dart';
import 'package:test/test.dart';

void main() {
  group('Response.toString', () {
    String stringify(Object? data) => Response(
          requestOptions: RequestOptions(),
          data: data,
        ).toString();

    test('encodes maps as JSON', () {
      expect(stringify({'a': 1, 'b': null}), '{"a":1,"b":null}');
    });

    test('falls back when a map value is not encodable', () {
      final data = {'createdAt': DateTime.utc(2026)};
      expect(stringify(data), data.toString());
    });

    test('falls back when a map key is not a string', () {
      expect(stringify({1: 'a'}), '{1: a}');
    });
  });
}
