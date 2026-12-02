import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'i18n.dart';

/// Where an upload is.
enum UploadStatus { queued, uploading, processing, done, failed, cancelled }

/// One file being uploaded (step 1 of adding it). The form of the file waits for [done].
class UploadJob {
  final String path;
  final String name;
  final int size; // bytes (0 = unknown until it starts)
  UploadJob(this.path, this.name, this.size) {
    _done.future.ignore(); // nobody may be waiting yet: an error must not be "unhandled"
  }

  UploadStatus status = UploadStatus.queued;
  int sent = 0;
  int total = 0;
  String? error;
  final _done = Completer<Map<String, dynamic>>();
  final _cancel = UploadCancel();

  /// The server's answer (temp_id, pages, guess, duplicates), or an [ApiException] / [UploadCancelled].
  Future<Map<String, dynamic>> get done => _done.future;

  bool get active => status == UploadStatus.queued || status == UploadStatus.uploading || status == UploadStatus.processing;
  int get bytes => total > 0 ? total : size;
  double get fraction => bytes == 0 ? 0 : (sent / bytes).clamp(0, 1).toDouble();
}

/// The upload queue: every file chosen in "Add files" starts uploading at once, one after the other, while
/// the person fills in the form of the first one. Keeps the speed of the connection to say how long each
/// file still needs ([remaining]). UploadNotifier (core/notify.dart) shows it in the phone's notifications.
class Uploads extends ChangeNotifier {
  final ApiClient Function() api;
  Uploads(this.api, {int Function()? clock}) : _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// Milliseconds now (the tests give their own clock).
  final int Function() _clock;

  final List<UploadJob> jobs = [];
  bool _running = false;

  // speed: bytes sent in the last seconds (a moving window, so a slow start or a pause soon stops counting)
  final List<(int, int)> _samples = []; // (milliseconds, total bytes sent so far)
  int _sentTotal = 0;
  double? _speed; // bytes per second; kept between files, so the next file has an estimate at once
  int _lastNotify = 0;

  static const _window = 6000; // ms

  /// Bytes per second, once there is enough to say (null before that).
  double? get speed => _speed;

  bool get busy => jobs.any((j) => j.active);
  List<UploadJob> get activeJobs => [for (final j in jobs) if (j.active) j];

  /// Adds files to the queue (path, name, size) and starts uploading them.
  List<UploadJob> add(List<(String, String, int)> files) {
    final added = [for (final f in files) UploadJob(f.$1, f.$2, f.$3)];
    jobs.removeWhere((j) => !j.active); // the finished ones of earlier batches
    jobs.addAll(added);
    notifyListeners();
    unawaited(_pump());
    return added;
  }

  /// Stops an upload (or takes it out of the queue). Nothing happens to one that already finished.
  void cancel(UploadJob j) {
    if (!j.active) return;
    j._cancel.cancel();
    if (j.status == UploadStatus.queued) _finish(j, UploadStatus.cancelled, error: UploadCancelled());
    notifyListeners();
  }

  void cancelAll(Iterable<UploadJob> list) {
    for (final j in list.toList()) {
      cancel(j);
    }
  }

  /// About how long until [j] is uploaded: its own bytes plus, if it is waiting, those of the files before
  /// it. null = not known yet (the first seconds) or not uploading any more.
  Duration? remaining(UploadJob j) {
    final v = _speed;
    if (v == null || v <= 0 || !(j.status == UploadStatus.queued || j.status == UploadStatus.uploading)) return null;
    var left = 0;
    for (final o in jobs) {
      if (o.status == UploadStatus.uploading || o.status == UploadStatus.queued) left += math.max(0, o.bytes - o.sent);
      if (identical(o, j)) break;
    }
    return Duration(milliseconds: (left / v * 1000).round());
  }

  /// About how long until every file is uploaded.
  Duration? remainingAll() {
    final waiting = [for (final j in jobs) if (j.status == UploadStatus.queued || j.status == UploadStatus.uploading) j];
    return waiting.isEmpty ? null : remaining(waiting.last);
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    try {
      while (true) {
        final j = jobs.where((j) => j.status == UploadStatus.queued).firstOrNull;
        if (j == null) break;
        j.status = UploadStatus.uploading;
        notifyListeners();
        try {
          final r = await api().upload(j.path, j.name, cancel: j._cancel, onProgress: (sent, total) {
            _progress(j, sent, total);
          });
          _finish(j, UploadStatus.done, result: r);
        } on UploadCancelled catch (e) {
          _finish(j, UploadStatus.cancelled, error: e);
        } on ApiException catch (e) {
          _finish(j, UploadStatus.failed, error: e);
        } catch (e) {
          _finish(j, UploadStatus.failed, error: ApiException(null, '$e'));
        }
      }
    } finally {
      _running = false;
    }
  }

  void _progress(UploadJob j, int sent, int total) {
    _sentTotal += sent - j.sent;
    j.sent = sent;
    j.total = total;
    final now = _clock();
    _samples.add((now, _sentTotal));
    while (_samples.length > 2 && now - _samples.first.$1 > _window) {
      _samples.removeAt(0);
    }
    final dt = now - _samples.first.$1;
    if (dt >= 1000) _speed = (_sentTotal - _samples.first.$2) / dt * 1000;
    if (sent >= total && j.status == UploadStatus.uploading) {
      j.status = UploadStatus.processing; // every byte sent: the server is reading the file
      _lastNotify = 0;
    }
    if (now - _lastNotify >= 250) {
      _lastNotify = now;
      notifyListeners();
    }
  }

  void _finish(UploadJob j, UploadStatus st, {Map<String, dynamic>? result, Object? error}) {
    if (j._done.isCompleted) return;
    j.status = st;
    if (result != null) {
      j.sent = j.bytes;
      j._done.complete(result);
    } else {
      j.error = error is ApiException ? tr(error.message) : null;
      j._done.completeError(error ?? UploadCancelled());
    }
    notifyListeners();
  }
}

/// "about 1 min 20 s" / "about 40 s" / "a few seconds".
String formatRemaining(Duration d) {
  final s = d.inSeconds;
  if (s < 5) return tr('a few seconds');
  if (s < 60) return tr('about {s} s', {'s': (s / 5).round() * 5});
  if (s < 3600) {
    final m = s ~/ 60;
    final r = ((s % 60) / 10).round() * 10;
    return r == 0 || r == 60
        ? tr('about {m} min', {'m': r == 60 ? m + 1 : m})
        : tr('about {m} min {s} s', {'m': m, 's': r});
  }
  return tr('about {h} h {m} min', {'h': s ~/ 3600, 'm': (s % 3600) ~/ 60});
}

/// "12.3 of 45.6 MB".
String formatSent(int sent, int total) {
  String mb(int b) => (b / (1024 * 1024)).toStringAsFixed(b < 10 * 1024 * 1024 ? 1 : 0);
  return tr('{a} of {b} MB', {'a': mb(sent), 'b': mb(total)});
}
