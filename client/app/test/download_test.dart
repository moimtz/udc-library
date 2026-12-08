// Downloads against a small local server that sends the PDF slowly: a whole download, and one cancelled halfway.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:udc_library/core/api.dart';

void main() {
  late HttpServer server;
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('download_test');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    // 10 chunks of 1 KB, one every 50 ms
    server.listen((req) async {
      req.response.contentLength = 10 * 1024;
      for (var i = 0; i < 10; i++) {
        req.response.add(List.filled(1024, 37));
        await req.response.flush();
        await Future.delayed(const Duration(milliseconds: 50));
      }
      await req.response.close().catchError((_) => null);
    }, onError: (_) {});
  });

  tearDown(() async {
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  test('a whole download ends in the file', () async {
    final api = ApiClient('http://127.0.0.1:${server.port}');
    final dest = File('${dir.path}/a.pdf');
    await api.download(1, dest, cancel: DownloadCancel());
    expect(await dest.length(), 10 * 1024);
  });

  test('a cancelled download stops halfway and leaves nothing on disk', () async {
    final api = ApiClient('http://127.0.0.1:${server.port}');
    final dest = File('${dir.path}/b.pdf');
    final cancel = DownloadCancel();
    final done = api.download(1, dest, cancel: cancel, onProgress: (got, _) {
      if (got >= 2048) cancel.cancel();
    });
    await expectLater(done, throwsA(isA<DownloadCancelled>()));
    expect(await dest.exists(), isFalse);
    expect(await File('${dest.path}.part').exists(), isFalse);
  });
}
