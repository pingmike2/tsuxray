// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Apart from the widget tests: under their binding every HTTP request is
// answered 400 without leaving the process.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamabiko_trial/main.dart';

/// A proxy as the core's is: it takes CONNECT, opens the tunnel, and answers
/// anything else 501. [refuse], when set, is what it answers a CONNECT instead.
/// [asked] gets the first line of each request.
Future<ServerSocket> connectOnlyProxy(
  List<String> asked, {
  int refuse = 0,
}) async {
  final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  proxy.listen((client) {
    final head = <int>[];
    Socket? tunnel;
    client.listen(
      (chunk) async {
        if (tunnel != null) {
          tunnel!.add(chunk);
          return;
        }
        head.addAll(chunk);
        final text = ascii.decode(head, allowInvalid: true);
        if (!text.contains('\r\n\r\n')) return;
        final line = text.split('\r\n').first;
        asked.add(line);
        final words = line.split(' ');
        if (words.first != 'CONNECT' || refuse != 0) {
          client.write('HTTP/1.1 ${refuse != 0 ? refuse : 501} no\r\n\r\n');
          await client.close();
          return;
        }
        final target = words[1].split(':');
        final t = tunnel = await Socket.connect(
          target[0],
          int.parse(target[1]),
        );
        t.listen(
          client.add,
          onDone: client.close,
          onError: (_) => client.destroy(),
        );
        client.write('HTTP/1.1 200 Connection established\r\n\r\n');
      },
      onError: (_) {},
      onDone: () => tunnel?.destroy(),
    );
  });
  return proxy;
}

void main() {
  test(
    'an http address is fetched through a tunnel the proxy is asked for',
    () async {
      final site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final paths = <String>[];
      site.listen((request) async {
        paths.add(request.uri.toString());
        request.response
          ..statusCode = 200
          ..contentLength = 5000
          ..add(List<int>.filled(5000, 120));
        await request.response.close();
      });
      final asked = <String>[];
      final port = site.port;
      final proxy = await connectOnlyProxy(asked);
      final got = await fetchThrough(
        '127.0.0.1:${proxy.port}',
        Uri.parse('http://127.0.0.1:$port/page?n=1'),
      );
      await proxy.close();
      await site.close(force: true);
      expect(got.status, 200);
      expect(got.bytes, 5000);
      expect(asked, ['CONNECT 127.0.0.1:$port HTTP/1.1']);
      expect(paths, ['/page?n=1']);
    },
  );

  test('a tunnel the proxy refuses is told with what it answered', () async {
    final asked = <String>[];
    final proxy = await connectOnlyProxy(asked, refuse: 502);
    final got = await fetchThrough(
      '127.0.0.1:${proxy.port}',
      Uri.parse('http://site.invalid/'),
    );
    await proxy.close();
    expect(got.status, 502);
    expect(got.bytes, 0);
  });
}
