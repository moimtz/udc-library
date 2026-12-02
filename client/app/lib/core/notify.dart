import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'i18n.dart';
import 'uploads.dart';

/// Android: the uploads in the phone's notifications, so they can be followed with the phone locked.
///
/// One group of notifications while a batch of files uploads:
/// - its header, pinned on top of the group: "Uploading 3 files · 1 of 3 ready · about 2 min". It is the
///   notification of a foreground service, which keeps the app alive with the screen off (without it,
///   Android may stop the app and the upload);
/// - under it, one notification per file, always in the order the files were chosen, each with its progress
///   bar. A file that finishes stays there as "Uploaded" (bar full) until the whole batch is done.
/// When the batch ends the group goes away; if the app is in the background (phone locked), a last
/// notification says the files are ready ("open the app to finish adding them").
///
/// Android orders the notifications of a group by their time ("when"): each one gets a fixed time, so they
/// do not move while they are updated.
///
/// Windows: nothing (the forms already show the progress).
class UploadNotifier with WidgetsBindingObserver {
  final Uploads uploads;
  UploadNotifier(this.uploads);

  static const _serviceId = 7100; // the foreground service = the header of the group
  static const _doneId = 7101; // "files uploaded"
  static const _fileBase = 7200; // one per file: _fileBase + its place in the batch
  static const _group = 'local.udclibrary.uploads';

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _asked = false;
  bool _service = false;
  bool _background = false;
  int _last = 0;
  int _batchStart = 0; // ms; the fixed times of the batch's notifications count from here
  final Set<int> _shown = {};
  List<UploadJob> _batch = [];

  static bool get supported => !kIsWeb && Platform.isAndroid;

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  Future<void> start() async {
    if (!supported) return;
    try {
      await _plugin.initialize(
          settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
      _ready = true;
      WidgetsBinding.instance.addObserver(this);
      uploads.addListener(_changed);
    } catch (e) {
      debugPrint('Notifications not available: $e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _background = state != AppLifecycleState.resumed;
    if (!_background) unawaited(_cancel(_doneId)); // back in the app: "files uploaded" is no longer news
  }

  AndroidNotificationDetails _details({
    required int percent,
    required int when,
    bool summary = false,
    bool ongoing = true,
    bool indeterminate = false,
    String? subText,
  }) =>
      AndroidNotificationDetails(
        'uploads',
        tr('Uploads'),
        channelDescription: tr('Progress of the files being uploaded'),
        importance: Importance.low,
        priority: Priority.low,
        playSound: false,
        enableVibration: false,
        onlyAlertOnce: true,
        ongoing: ongoing,
        autoCancel: false,
        showProgress: true,
        maxProgress: 100,
        progress: percent,
        indeterminate: indeterminate,
        groupKey: _group,
        setAsGroupSummary: summary,
        groupAlertBehavior: GroupAlertBehavior.summary,
        when: when,
        showWhen: false,
        subText: subText,
      );

  void _changed() {
    if (!_ready) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final busy = uploads.busy;
    if (busy && _service && now - _last < 1000) return; // at most once a second
    _last = now;
    unawaited(busy ? _showBusy() : _showFinished());
  }

  Future<void> _showBusy() async {
    try {
      if (_batch.isEmpty) _batchStart = DateTime.now().millisecondsSinceEpoch;
      for (final j in uploads.activeJobs) {
        if (!_batch.contains(j)) _batch.add(j);
      }
      if (!_asked) {
        _asked = true;
        await _android?.requestNotificationsPermission(); // Android 13+: asked once, the first time
      }
      final files = [for (final j in _batch) if (j.status != UploadStatus.cancelled) j];
      final ready = files.where((j) => j.status == UploadStatus.done).length;
      final total = files.fold<int>(0, (a, j) => a + j.bytes);
      final sent = files.fold<int>(0, (a, j) => a + (j.status == UploadStatus.done ? j.bytes : j.sent));
      final left = uploads.remainingAll();
      final percent = total == 0 ? 0 : (sent * 100 ~/ total);
      final title = tr(files.length == 1 ? 'Uploading 1 file' : 'Uploading {n} files', {'n': files.length});
      final body = [
        tr('{a} of {b} ready', {'a': ready, 'b': files.length}),
        left == null ? tr('Calculating the time...') : formatRemaining(left),
      ].join(' · ');

      // the header of the group (the newest "when" of the batch, so it stays on top)
      await _android?.startForegroundService(
        id: _serviceId,
        title: title,
        body: body,
        notificationDetails: _details(percent: percent, when: _batchStart + 1000, summary: true, subText: body),
        foregroundServiceTypes: {AndroidServiceForegroundType.foregroundServiceTypeDataSync},
      );
      _service = true;

      // one per file, in the order they were chosen: file 1 has the newest "when", so it is the first one
      for (var i = 0; i < _batch.length; i++) {
        final j = _batch[i];
        final id = _fileBase + i;
        if (j.status == UploadStatus.cancelled) {
          if (_shown.remove(id)) await _cancel(id);
          continue;
        }
        final fileLeft = uploads.remaining(j);
        final text = switch (j.status) {
          UploadStatus.queued => tr('Waiting') + (fileLeft == null ? '' : ' · ${formatRemaining(fileLeft)}'),
          UploadStatus.uploading =>
            '${(j.fraction * 100).round()}% · ${fileLeft == null ? tr('Calculating the time...') : formatRemaining(fileLeft)}',
          UploadStatus.processing => tr('The server is reading the file...'),
          UploadStatus.done => tr('Uploaded'),
          _ => j.error ?? tr('The file could not be uploaded.'),
        };
        final finished = j.status == UploadStatus.done || j.status == UploadStatus.failed;
        await _plugin.show(
          id: id,
          title: j.name,
          body: text,
          notificationDetails: NotificationDetails(
            android: _details(
              percent: j.status == UploadStatus.done ? 100 : (j.fraction * 100).round(),
              when: _batchStart - i * 1000,
              ongoing: !finished,
              indeterminate: j.status == UploadStatus.processing,
            ),
          ),
        );
        _shown.add(id);
      }
    } catch (e) {
      debugPrint('Upload notification: $e');
    }
  }

  Future<void> _showFinished() async {
    if (!_service) return;
    try {
      _service = false;
      await _android?.stopForegroundService();
      for (final id in _shown.toList()) {
        await _cancel(id);
      }
      _shown.clear();
      final ok = _batch.where((j) => j.status == UploadStatus.done).length;
      final failed = _batch.where((j) => j.status == UploadStatus.failed).length;
      _batch = [];
      if (_background && ok + failed > 0) {
        await _plugin.show(
          id: _doneId,
          title: failed == 0 ? tr('Upload complete') : tr('Upload finished with errors'),
          body: failed == 0
              ? tr(ok == 1 ? '1 file is ready. Open the app to finish adding it.' : '{n} files are ready. Open the app to finish adding them.', {'n': ok})
              : tr('{ok} uploaded, {bad} failed. Open the app to see them.', {'ok': ok, 'bad': failed}),
          notificationDetails: NotificationDetails(
            android: AndroidNotificationDetails('uploads_done', tr('Finished uploads'),
                channelDescription: tr('When the files you added are uploaded'),
                importance: Importance.defaultImportance),
          ),
        );
      }
    } catch (e) {
      debugPrint('Upload notification: $e');
    }
  }

  Future<void> _cancel(int id) async {
    try {
      await _plugin.cancel(id: id);
    } catch (_) {}
  }
}
