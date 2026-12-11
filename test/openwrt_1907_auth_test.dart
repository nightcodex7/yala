// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';

class _CapturedRequest {
  final String scheme;
  final String path;
  final String method;
  final bool followRedirects;
  final Map<String, dynamic> headers;
  final dynamic data;

  _CapturedRequest({
    required this.scheme,
    required this.path,
    required this.method,
    required this.followRedirects,
    required this.headers,
    required this.data,
  });
}

class _LocalMockHttpAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _LocalMockHttpAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Map<String, dynamic> payload, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

ResponseBody _textBody(
  String body, {
  required int statusCode,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    body,
    statusCode,
    headers:
        headers ??
        {
          Headers.contentTypeHeader: ['text/html'],
        },
  );
}

RealApiService _createTestApiService(
  List<_CapturedRequest> captured,
  FutureOr<ResponseBody> Function(RequestOptions options) responder,
) {
  return RealApiService(
    httpClientFactory: (useHttps, hostWithPort) {
      final dio = Dio(BaseOptions(followRedirects: true));
      dio.httpClientAdapter = _LocalMockHttpAdapter((options) async {
        captured.add(
          _CapturedRequest(
            scheme: options.uri.scheme,
            path: options.uri.path,
            method: options.method,
            followRedirects: options.followRedirects,
            headers: Map<String, dynamic>.from(options.headers),
            data: options.data,
          ),
        );
        return await responder(options);
      });
      return dio;
    },
  );
}

void main() {
  group('OpenWrt 19.07 Authentication & Protocol Fallback Tests', () {
    test(
      'OpenWrt 21.02+ succeeds on /ubus directly without endpoint caching regression',
      () async {
        final requests = <_CapturedRequest>[];
        final api = _createTestApiService(requests, (options) {
          if (options.uri.path == '/ubus') {
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'ubus_rpc_session': 'sid_modern_2102_0000000000000001'},
              ],
            });
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final res = await api.authenticate('192.168.1.1', 'root', 'pw', false);
        expect(res.isSuccess, isTrue);
        expect(res.token, equals('sid_modern_2102_0000000000000001'));
        expect(res.actualUseHttps, isFalse);
        expect(requests.map((r) => r.path), equals(['/ubus']));
        expect(
          api.getPreferredUbusEndpointForTesting('192.168.1.1', false),
          isNull,
        );
      },
    );

    test(
      'Stock OpenWrt 19.07 falls back from /ubus (404) to /cgi-bin/luci/admin/ubus and caches preferred endpoint',
      () async {
        final requests = <_CapturedRequest>[];
        final api = _createTestApiService(requests, (options) {
          final path = options.uri.path;
          if (path == '/ubus') {
            return _textBody('Not Found', statusCode: 404);
          }
          if (path == '/cgi-bin/luci/admin/ubus') {
            final body = jsonDecode(options.data as String) as Map;
            final params = body['params'] as List;
            if (params[1] == 'session' && params[2] == 'login') {
              return _jsonBody({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'ubus_rpc_session': 'sid_1907_stock_0000000000000001'},
                ],
              });
            }
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'hostname': 'OpenWrt1907'},
              ],
            });
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final auth = await api.authenticate('192.168.1.1', 'root', 'pw', false);
        expect(auth.isSuccess, isTrue);
        expect(auth.token, equals('sid_1907_stock_0000000000000001'));
        expect(
          api.getPreferredUbusEndpointForTesting('192.168.1.1', false),
          equals('/cgi-bin/luci/admin/ubus'),
        );

        requests.clear();
        final board = await api.callWithContext(
          '192.168.1.1',
          auth.token!,
          false,
          object: 'system',
          method: 'board',
        );
        expect(board, isA<List>());
        expect(
          requests.map((r) => r.path),
          equals(['/cgi-bin/luci/admin/ubus']),
        );
      },
    );

    test(
      'OpenWrt 19.07 HTTP->HTTPS redirect stops cleanly with httpsRequired without auto-upgrading or sending HTTP form login',
      () async {
        final requests = <_CapturedRequest>[];
        final api = _createTestApiService(requests, (options) {
          if (options.uri.scheme == 'http') {
            return _textBody(
              '',
              statusCode: 302,
              headers: {
                'location': ['https://192.168.1.1${options.uri.path}'],
              },
            );
          }

          if (options.uri.path == '/ubus') {
            return _textBody('Not Found', statusCode: 404);
          }
          if (options.uri.path == '/cgi-bin/luci/admin/ubus') {
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'ubus_rpc_session': 'sid_1907_https_0000000000000002'},
              ],
            });
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final httpAuth = await api.authenticate(
          '192.168.1.1',
          'root',
          'pw',
          false,
        );
        expect(httpAuth.status, equals(AuthStatus.unreachable));
        expect(httpAuth.failureCause, equals(AuthFailureCause.httpsRequired));
        expect(httpAuth.errorHint, equals(AuthErrorHint.httpsRedirectRequired));
        expect(
          httpAuth.sanitizedTechnicalDetail,
          equals('HTTPS_REQUIRED_REDIRECT'),
        );

        // Should stop HTTP pass immediately on /ubus 302->https:// redirect without plaintext Step 2 CGI POST or silent HTTPS auto-upgrade
        expect(
          requests.where(
            (r) => r.scheme == 'http' && r.path.contains('/cgi-bin/luci'),
          ),
          isEmpty,
        );
        expect(requests.where((r) => r.scheme == 'https'), isEmpty);

        // Explicit HTTPS selection succeeds normally
        final httpsAuth = await api.authenticate(
          '192.168.1.1',
          'root',
          'pw',
          true,
        );
        expect(httpsAuth.isSuccess, isTrue);
        expect(httpsAuth.actualUseHttps, isTrue);
        expect(httpsAuth.token, equals('sid_1907_https_0000000000000002'));
        expect(
          requests.where((r) => r.scheme == 'https').map((r) => r.path),
          equals(['/ubus', '/cgi-bin/luci/admin/ubus']),
        );
      },
    );

    test(
      'OpenWrt 19.07 CGI Form Login captures Set-Cookie sysauth directly from 302 with followRedirects: false',
      () async {
        final requests = <_CapturedRequest>[];
        const sid = 'a1b2c3d4e5f60718293a4b5c6d7e8f90';

        final api = _createTestApiService(requests, (options) {
          final path = options.uri.path;
          if (path == '/ubus') {
            return _textBody('Not Found', statusCode: 404);
          }
          if (path == '/cgi-bin/luci/admin/ubus') {
            final body = jsonDecode(options.data as String) as Map;
            final params = body['params'] as List;
            if (params[1] == 'session' && params[2] == 'login') {
              // Simulate Step 1 ubus login unavailable so Step 2 CGI form login runs
              return _textBody('Forbidden', statusCode: 403);
            }
            // Verify token call in verifyToken succeeds when Cookie / sid matches
            final cookie = options.headers['Cookie']?.toString() ?? '';
            if (params[0] == sid && cookie.contains('sysauth=$sid')) {
              return _jsonBody({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'hostname': 'OpenWrt-19.07'},
                ],
              });
            }
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'error': {'code': -32002, 'message': 'Access denied'},
            });
          }
          if (path == '/cgi-bin/luci/') {
            return _textBody(
              '',
              statusCode: 302,
              headers: {
                'location': ['/cgi-bin/luci/'],
                'set-cookie': [
                  'sysauth=$sid; path=/cgi-bin/luci/; SameSite=Strict; HttpOnly',
                ],
              },
            );
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final auth = await api.authenticate('192.168.1.1', 'root', 'pw', true);
        expect(auth.isSuccess, isTrue);
        expect(auth.token, equals(sid));
        expect(auth.actualUseHttps, isTrue);

        final cgiReq = requests.firstWhere((r) => r.path == '/cgi-bin/luci/');
        expect(cgiReq.followRedirects, isFalse);
        expect(
          api.getPreferredUbusEndpointForTesting('192.168.1.1', true),
          equals('/cgi-bin/luci/admin/ubus'),
        );
      },
    );

    test(
      'OpenWrt 18.06 Location ;stok=<sid> redirect continues extracting token cleanly with followRedirects: false',
      () async {
        const legacyStok = '0123456789abcdef0123456789abcdef';
        final requests = <_CapturedRequest>[];

        final api = _createTestApiService(requests, (options) {
          final path = options.uri.path;
          if (path == '/ubus') {
            return _textBody('Not Found', statusCode: 404);
          }
          if (path == '/cgi-bin/luci/admin/ubus') {
            final body = jsonDecode(options.data as String) as Map;
            final params = body['params'] as List;
            if (params[1] == 'session' && params[2] == 'login') {
              return _textBody('Not Found', statusCode: 404);
            }
            if (params[0] == legacyStok) {
              return _jsonBody({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'hostname': 'OpenWrt-18.06'},
                ],
              });
            }
          }
          if (path == '/cgi-bin/luci/') {
            return _textBody(
              '',
              statusCode: 302,
              headers: {
                'location': [
                  'http://192.168.1.1/cgi-bin/luci/;stok=$legacyStok',
                ],
              },
            );
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final auth = await api.authenticate('192.168.1.1', 'root', 'pw', false);
        expect(auth.isSuccess, isTrue);
        expect(auth.token, equals(legacyStok));
        expect(auth.actualUseHttps, isFalse);
      },
    );

    test(
      'HTTP port closed (ECONNREFUSED) reports connectionRefused without auto-upgrading to HTTPS',
      () async {
        final requests = <_CapturedRequest>[];
        final api = _createTestApiService(requests, (options) {
          if (options.uri.scheme == 'http') {
            throw DioException.connectionError(
              requestOptions: options,
              reason: 'Connection failed',
              error: const SocketException(
                'Connection refused',
                osError: OSError('Connection refused', 111),
              ),
            );
          }
          if (options.uri.path == '/ubus') {
            return _textBody('Not Found', statusCode: 404);
          }
          if (options.uri.path == '/cgi-bin/luci/admin/ubus') {
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'ubus_rpc_session': 'sid_https_only_0000000000000001'},
              ],
            });
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final httpAuth = await api.authenticate(
          '192.168.1.1',
          'root',
          'pw',
          false,
        );
        expect(httpAuth.status, equals(AuthStatus.unreachable));
        expect(httpAuth.failureCause, equals(AuthFailureCause.hostUnreachable));
        expect(httpAuth.errorHint, equals(AuthErrorHint.connectionRefused));
        expect(httpAuth.sanitizedTechnicalDetail, equals('ECONNREFUSED'));
        expect(requests.where((r) => r.scheme == 'https'), isEmpty);

        // Explicit HTTPS connection still works
        final httpsAuth = await api.authenticate(
          '192.168.1.1',
          'root',
          'pw',
          true,
        );
        expect(httpsAuth.isSuccess, isTrue);
        expect(httpsAuth.actualUseHttps, isTrue);
        expect(httpsAuth.token, equals('sid_https_only_0000000000000001'));
      },
    );

    test(
      'Offline host (connectionTimeout) fails fast without triggering Step 4 double-timeout',
      () async {
        final requests = <_CapturedRequest>[];
        final api = _createTestApiService(requests, (options) {
          throw DioException.connectionTimeout(
            timeout: const Duration(seconds: 5),
            requestOptions: options,
          );
        });

        final auth = await api.authenticate(
          '192.168.1.99',
          'root',
          'pw',
          false,
        );
        expect(auth.status, equals(AuthStatus.unreachable));
        // Only HTTP pass should have executed; never HTTPS replay
        expect(requests.every((r) => r.scheme == 'http'), isTrue);
      },
    );

    test(
      'Preferred endpoint cache survives single transient 404 and evicts after two consecutive 404 failures',
      () async {
        final requests = <_CapturedRequest>[];
        bool luciShould404 = false;

        final api = _createTestApiService(requests, (options) {
          final path = options.uri.path;
          if (path == '/ubus') {
            return _textBody('Not Found', statusCode: 404);
          }
          if (path == '/cgi-bin/luci/admin/ubus') {
            if (luciShould404) {
              return _textBody('Not Found', statusCode: 404);
            }
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'ok': true},
              ],
            });
          }
          return _textBody('Not Found', statusCode: 404);
        });

        // Warm up cache: /ubus 404 -> /cgi-bin/luci/admin/ubus 200
        await api.callWithContext(
          '192.168.1.1',
          'sid',
          false,
          object: 'system',
          method: 'info',
        );
        expect(
          api.getPreferredUbusEndpointForTesting('192.168.1.1', false),
          equals('/cgi-bin/luci/admin/ubus'),
        );

        // Failure #1 (transient): should retry alternate /ubus in same call, but NOT evict cache
        luciShould404 = true;
        requests.clear();
        await expectLater(
          () => api.callWithContext(
            '192.168.1.1',
            'sid',
            false,
            object: 'system',
            method: 'info',
          ),
          throwsException,
        );
        expect(
          requests.map((r) => r.path),
          equals(['/cgi-bin/luci/admin/ubus', '/ubus']),
        );
        expect(
          api.getPreferredUbusEndpointForTesting('192.168.1.1', false),
          equals('/cgi-bin/luci/admin/ubus'),
        );

        // Failure #2 (consecutive): should evict cache after second failure
        requests.clear();
        await expectLater(
          () => api.callWithContext(
            '192.168.1.1',
            'sid',
            false,
            object: 'system',
            method: 'info',
          ),
          throwsException,
        );
        expect(
          api.getPreferredUbusEndpointForTesting('192.168.1.1', false),
          isNull,
        );

        // Next call starts from default /ubus again
        luciShould404 = false;
        requests.clear();
        await api.callWithContext(
          '192.168.1.1',
          'sid',
          false,
          object: 'system',
          method: 'info',
        );
        expect(
          requests.map((r) => r.path),
          equals(['/ubus', '/cgi-bin/luci/admin/ubus']),
        );
      },
    );

    test(
      '405 Method Not Allowed on /ubus triggers fallback to /cgi-bin/luci/admin/ubus and caches it',
      () async {
        final requests = <_CapturedRequest>[];
        final api = _createTestApiService(requests, (options) {
          if (options.uri.path == '/ubus') {
            return _textBody('Method Not Allowed', statusCode: 405);
          }
          if (options.uri.path == '/cgi-bin/luci/admin/ubus') {
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'board_name': 'test'},
              ],
            });
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final res = await api.callWithContext(
          '192.168.1.1',
          'sid',
          false,
          object: 'system',
          method: 'board',
        );
        expect(res, isA<List>());
        expect(res[0], equals(0));
        expect(
          requests.map((r) => r.path),
          equals(['/ubus', '/cgi-bin/luci/admin/ubus']),
        );
        expect(
          api.getPreferredUbusEndpointForTesting('192.168.1.1', false),
          equals('/cgi-bin/luci/admin/ubus'),
        );
      },
    );
  });
}
