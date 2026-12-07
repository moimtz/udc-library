import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'cache.dart';
import 'i18n.dart';
import 'models.dart';
import 'notify.dart';
import 'query.dart';
import 'theme.dart';
import 'udc_edit.dart';
import 'udc_notation.dart';
import 'uploads.dart';

class AppState extends ChangeNotifier {
  AppState() {
    cache.addListener(notifyListeners);
  }

  /// Files being uploaded ("Add files", supplementary files), one after the other, with their progress.
  late final Uploads uploads = Uploads(() => api);

  late SharedPreferences prefs;
  final FileCache cache = FileCache();
  ApiClient api = ApiClient('');

  bool booting = true;
  UserInfo? user;
  bool get loggedIn => user != null;
  bool offline = false;

  // settings
  String serverUrl = '';
  ThemeMode themeMode = ThemeMode.system;
  AppPalette palette = defaultPalette; // Settings > Palette (theme.dart, kPalettes)

  /// Interface language, also used for the UDC class names and Zotero's labels (Settings > Language).
  String get udcLang => uiLang;

  /// Width in pixels of the search + tree pane on wide screens, once the divider has been dragged.
  /// null = the width of the search panel itself (SearchPanel.naturalWidth). Double-click the divider to go back.
  double? treeWidth;

  /// The search panel folded down to its title (the fold / unfold button next to (?)).
  bool searchCollapsed = false;

  // server data
  SchemaInfo schema = SchemaInfo.empty();
  UdcIndex udc = UdcIndex.empty();
  // Cancelled notations not in the current tree; loaded the first time the tree is filtered.
  List<CancelledEntry>? cancelledIndex;
  bool _loadingCancelled = false;
  Map<String, dynamic>? stats;
  final Set<String> expanded = {};

  // query (search panel). Searching with every box empty shows the whole library.
  final TextEditingController udcController = TextEditingController(); // "UDC number" box
  bool udcExact = false;
  bool includeCancelled = false;
  final TextEditingController searchController = TextEditingController(); // "Text" box
  bool textExact = false;
  final Set<String> fields = {}; // fields searched by the text box; empty = all
  bool unclassified = false; // "Unclassified" chosen in the tree
  String? treeSelection; // class highlighted in the tree (the last one clicked)
  String sort = 'title';
  bool ascending = true;
  bool downloadedMode = false;

  // results
  List<Item> results = [];
  int total = 0;

  /// The chips above the results: one per alternative of the ORs of the text searched ([searchedAlternatives]),
  /// with how many of the results match it. [textChip]: the one chosen (null = all); then only its results are
  /// listed and only its terms painted.
  List<QueryNode> searchedAlternatives = const [];
  int? textChip;
  bool loading = false;
  String? error;
  String? searchError;
  int? expandedItemId;
  int _ticket = 0;

  /// Items ticked in the results (check boxes), for the actions of the selection bar.
  final Set<int> selectedIds = {};

  // ------------------------------------------------------------------ startup / session
  String? startupError;

  Future<void> init() async {
    try {
      prefs = await SharedPreferences.getInstance();
      serverUrl = prefs.getString('server_url') ?? '';
      final themeName = prefs.getString('theme');
      themeMode = ThemeMode.values.firstWhere((m) => m.name == themeName,
          orElse: () => ThemeMode.system);
      palette = paletteById(prefs.getString('palette'));
      // up to v0.1 the language was 'udc_lang' (tree only). The first time, the system's language when the app has
      // it, else English; the person can choose another one in Settings.
      setUiLang(prefs.getString('ui_lang') ?? prefs.getString('udc_lang') ?? _systemLang());
      treeWidth = prefs.getDouble('tree_width');
      searchCollapsed = prefs.getBool('search_collapsed') ?? false;
      await cache.init();
      unawaited(UploadNotifier(uploads).start()); // Android: uploads in the notifications
      cache.limitGb = prefs.getDouble('cache_gb') ?? 2;

      final token = prefs.getString('token');
      api = ApiClient(serverUrl, token);
      if (token != null && serverUrl.isNotEmpty) {
        // Optimistic start: the main screen shows at once, with the user of the last session, the tree and
        // the schema saved on this device and the files kept offline. "Offline" stays up until the server
        // answers ([_connect], retried in the background).
        user = UserInfo(prefs.getInt('user_id') ?? 0, prefs.getString('user_name') ?? '',
            prefs.getString('user_role') ?? 'viewer', false);
        offline = true;
        _showCached();
        unawaited(_loadSnapshot());
        unawaited(_connect());
      }
    } catch (e, st) {
      startupError = '${tr('The app could not start.')}\n\n$e\n\n$st';
      debugPrint('Startup error: $e\n$st');
    } finally {
      booting = false;
      notifyListeners();
    }
  }

  /// The language of the system when the app has it (es-MX -> es), else English.
  static String _systemLang() {
    final l = WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    return uiLanguages.containsKey(l) ? l : 'en';
  }

  Future<void> login(String url, String username, String password) async {
    final client = ApiClient(ApiClient.normalize(url));
    final res = await client.login(username.trim(), password);
    client.token = res['token'] as String;
    final u = Map<String, dynamic>.from(res['user'] as Map);
    api = client;
    serverUrl = client.baseUrl;
    user = UserInfo((u['id'] as num).toInt(), u['username'] as String, u['role'] as String, false);
    await prefs.setString('server_url', serverUrl);
    await prefs.setString('token', client.token!);
    await prefs.setInt('user_id', user!.id);
    await prefs.setString('user_name', user!.username);
    await prefs.setString('user_role', user!.role);
    offline = false;
    await _loadAll();
    notifyListeners();
  }

  /// Back to the sign-in screen at once; the server is told in the background (with the old token), so an
  /// unreachable server does not hold the screen for the seconds of its timeout.
  Future<void> logout() async {
    final old = api;
    api = ApiClient(old.baseUrl);
    await _clearSession();
    notifyListeners();
    unawaited(old.logout());
  }

  Future<void> _clearSession() async {
    _retry?.cancel();
    _synced = false;
    await prefs.remove('token');
    api.token = null;
    user = null;
    results = [];
    udc = UdcIndex.empty();
    cancelledIndex = null;
    clearSearchFields();
  }

  Future<void> _loadAll() async {
    await _fetchSchema();
    await _fetchTree();
    try {
      stats = await api.stats();
    } catch (_) {}
    offline = false;
    _synced = true;
    _retryDelay = 0;
    await runQuery();
  }

  // ------------------------------------------------------------------ connection and saved copies
  // The tree (~11 MB of JSON) and the schema are saved on the device each time they arrive, so the next start
  // shows them before the server answers. The tree is decoded in another isolate: on a phone, doing it on
  // the screen's thread froze the app for several seconds.
  bool _synced = false; // tree, schema and stats loaded from the server in this session
  bool _connecting = false;
  int _retryDelay = 0;
  Timer? _retry;

  /// True while the app is trying to reach the server (the "Offline" button shows a spinner).
  bool get connecting => _connecting;

  Future<Directory> _snapshotDir() async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}snapshot');
    if (!d.existsSync()) await d.create(recursive: true);
    return d;
  }

  Future<File> _snapshotFile(String name) async => File('${(await _snapshotDir()).path}${Platform.pathSeparator}$name');

  Future<void> _loadSnapshot() async {
    try {
      final t = await _snapshotFile('udc_tree.json');
      if (udc.isEmpty && t.existsSync()) {
        final bytes = await t.readAsBytes();
        final tree = await Isolate.run(() => parseUdcTree(bytes));
        if (udc.isEmpty) udc = tree; // the server's may have arrived first
      }
      final f = await _snapshotFile('schema_$zoteroLocale.json');
      if (schema.types.isEmpty && f.existsSync()) schema = parseSchema(await f.readAsBytes());
    } catch (e) {
      debugPrint('Saved tree / schema not readable: $e'); // they come again from the server
    }
    notifyListeners();
  }

  Future<void> _fetchTree() async {
    final bytes = await api.udcTreeBytes();
    udc = await Isolate.run(() => parseUdcTree(bytes));
    notifyListeners();
    unawaited(_snapshotFile('udc_tree.json').then((f) => f.writeAsBytes(bytes)).catchError((_) => File('')));
  }

  Future<void> _fetchSchema() async {
    final bytes = await api.schemaBytes(lang: zoteroLocale);
    schema = parseSchema(bytes);
    unawaited(_snapshotFile('schema_$zoteroLocale.json').then((f) => f.writeAsBytes(bytes)).catchError((_) => File('')));
  }

  /// Checks the session and loads everything from the server. While the server cannot be reached, it tries
  /// again in the background: after 5 s, 10 s, 20 s... up to every minute ("Offline - reconnect" retries now).
  Future<void> _connect() async {
    if (_connecting || user == null) return;
    _connecting = true;
    _retry?.cancel();
    notifyListeners();
    try {
      user = await api.me();
      await prefs.setString('user_role', user!.role);
      await _loadAll();
    } on ApiException catch (e) {
      if (e.status == 401) {
        await _clearSession();
      } else {
        offline = true;
        if (!e.isNetwork) error = tr(e.message);
        _scheduleRetry();
      }
    } catch (e) {
      offline = true;
      _scheduleRetry();
    } finally {
      _connecting = false;
      notifyListeners();
    }
  }

  void _scheduleRetry() {
    if (user == null) return;
    _retryDelay = _retryDelay == 0 ? 5 : math.min(_retryDelay * 2, 60);
    _retry?.cancel();
    _retry = Timer(Duration(seconds: _retryDelay), _connect);
  }

  Map<String, UdcCancelInfo>? _udcCancelled;
  List<CancelledEntry>? _udcCancelledFrom;

  /// The cancelled notations (not in the current tree) as the UDC analyzer wants them; empty until
  /// [ensureCancelledIndex] has loaded them.
  Map<String, UdcCancelInfo> get udcCancelled {
    final list = cancelledIndex;
    if (list == null) return const {};
    if (!identical(list, _udcCancelledFrom)) {
      _udcCancelled = {for (final e in list) e.code: UdcCancelInfo(e.year, e.replacedBy, label: e.label)};
      _udcCancelledFrom = list;
    }
    return _udcCancelled!;
  }

  /// Loads the cancelled-notation index once (used by the tree filter and the UDC analyzer). Fails silently when
  /// offline.
  void ensureCancelledIndex() {
    if (cancelledIndex != null || _loadingCancelled || offline) return;
    _loadingCancelled = true;
    api.udcCancelledIndex().then((v) {
      cancelledIndex = v;
      notifyListeners();
    }).catchError((_) {}).whenComplete(() => _loadingCancelled = false);
  }

  Future<void> refreshAfterChange() async {
    try {
      await _fetchTree();
      stats = await api.stats();
    } catch (_) {}
    await runQuery();
  }

  // ------------------------------------------------------------------ query
  Map<String, String> _params() {
    final q = searchController.text;
    final u = udcController.text;
    return {
      if (q.trim().isNotEmpty) ...{
        'q': q,
        'text_exact': '$textExact',
        if (fields.isNotEmpty) 'fields': fields.join(','),
      },
      if (u.trim().isNotEmpty) ...{
        'udc_q': u,
        'udc_exact': '$udcExact',
        'udc_cancelled': '$includeCancelled',
      },
      if (unclassified) 'udc': 'none',
      'sort': sort,
      'order': ascending ? 'asc' : 'desc',
    };
  }

  Future<void> runQuery() async {
    if (downloadedMode) {
      _showCached();
      notifyListeners();
      return;
    }
    final ticket = ++_ticket;
    final q = searchController.text;
    final alternatives = q.trim().isEmpty ? const <QueryNode>[] : parseQuery(q, exact: textExact).alternatives;
    loading = true;
    error = null;
    searchError = null;
    notifyListeners();
    try {
      final page = await api.items(_params());
      if (ticket != _ticket) return;
      results = page.items;
      total = page.total;
      searchedAlternatives = alternatives;
      textChip = null;
      selectedIds.removeWhere((id) => !results.any((r) => r.id == id));
      offline = false;
      if (!_synced) unawaited(_connect());
    } on ApiException catch (e) {
      if (ticket != _ticket) return;
      if (e.status == 400) {
        searchError = tr(e.message);
      } else if (e.isNetwork) {
        offline = true;
        _showCached();
      } else if (e.status == 401) {
        await _clearSession();
      } else {
        error = tr(e.message);
      }
    }
    if (ticket == _ticket) loading = false;
    notifyListeners();
  }

  /// Offline: a simple filter of the files saved on this device (every word of the text box; the UDC box as
  /// part of the item's number).
  void _showCached() {
    var list = cache.items;
    final words = foldText(searchController.text.trim()).split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final u = udcController.text.replaceAll(' ', '').replaceAll('*', '');
    list = list.where((i) {
      final hay = foldText('${i.title} ${i.creatorsText} ${i.udcText}');
      if (!words.every(hay.contains)) return false;
      if (u.isEmpty) return true;
      return udcExact ? i.udc.any((x) => x.notation.replaceAll(' ', '') == u) : i.udcText.contains(u);
    }).toList();
    list.sort((a, b) => foldText(a.title).compareTo(foldText(b.title)));
    results = list;
    total = list.length;
    loading = false;
  }

  /// A class clicked in the tree while the search panel is folded goes to the "UDC number" box (free search: it
  /// includes its subdivisions) and the search runs. 'none' = items without UDC. Panel open: [putNodeInBox].
  void selectNode(String code) {
    downloadedMode = false;
    expandedItemId = null;
    treeSelection = code;
    if (code == 'none') {
      unclassified = true;
      udcController.clear();
    } else {
      unclassified = false;
      udcController.text = code;
      udcExact = false;
    }
    runQuery();
  }

  /// A class clicked in the tree while the search panel is open: it goes into the "UDC number" box where the person
  /// left the cursor, with the rules of the Number builder (core/udc_edit.dart: one class per term, a sign typed
  /// before it makes room for another one); nothing is searched until "Search".
  void putNodeInBox(String code) {
    final v = udcController.value;
    final n = v.text.length;
    final c = v.selection.isValid && v.selection.extentOffset <= n ? v.selection.extentOffset : n;
    final e = udcClickNode(v.text, c, code);
    treeSelection = code;
    unclassified = false;
    udcController.value = TextEditingValue(
      text: e.text,
      selection: e.selectEnd == null
          ? TextSelection.collapsed(offset: e.cursor)
          : TextSelection(baseOffset: e.cursor, extentOffset: e.selectEnd!),
    );
    notifyListeners();
  }

  void clearUnclassified() {
    unclassified = false;
    if (treeSelection == 'none') treeSelection = null;
    runQuery();
  }

  /// "Search" button or Enter.
  void submitSearch() {
    downloadedMode = false;
    expandedItemId = null;
    unclassified = false;
    final u = udcController.text.trim();
    treeSelection = udc.byCode.containsKey(u) ? u : null;
    runQuery();
  }

  /// Empties every box and option of the search panel (does not search).
  void clearSearchFields() {
    udcController.clear();
    searchController.clear();
    udcExact = false;
    includeCancelled = false;
    textExact = false;
    fields.clear();
    unclassified = false;
    treeSelection = null;
  }

  /// The "clear" button of the search panel header: empties the boxes and options (does not search).
  void resetSearch() {
    clearSearchFields();
    searchError = null;
    notifyListeners();
  }

  void setSearchOption({bool? udcExact, bool? includeCancelled, bool? textExact}) {
    if (udcExact != null) this.udcExact = udcExact;
    if (includeCancelled != null) this.includeCancelled = includeCancelled;
    if (textExact != null) this.textExact = textExact;
    notifyListeners();
  }

  void setFields(Set<String> f) {
    fields
      ..clear()
      ..addAll(f);
    notifyListeners();
  }

  void setSort(String s, bool asc) {
    sort = s;
    ascending = asc;
    runQuery();
  }

  void showDownloaded() {
    downloadedMode = true;
    clearSearchFields();
    runQuery();
  }

  /// Menu > Library: the whole library again.
  void showLibrary() {
    downloadedMode = false;
    clearSearchFields();
    runQuery();
  }

  void toggleItem(int id) {
    expandedItemId = expandedItemId == id ? null : id;
    notifyListeners();
  }

  // ------------------------------------------------------------------ selection (check boxes)
  void toggleSelected(int id) {
    if (!selectedIds.remove(id)) selectedIds.add(id);
    notifyListeners();
  }

  void selectAll(bool on) {
    selectedIds.clear();
    if (on) selectedIds.addAll(shownResults.map((r) => r.id));
    notifyListeners();
  }

  // ------------------------------------------------------------------ chips of the text searched
  /// The chips are shown: the server said which alternatives each result matches (not offline, nor on this device).
  bool get hasTextChips =>
      !downloadedMode && searchedAlternatives.isNotEmpty && results.isNotEmpty && results.any((r) => r.alts.isNotEmpty);

  /// The results listed: all, or those of the chip chosen.
  List<Item> get shownResults {
    final k = textChip;
    if (k == null || !hasTextChips) return results;
    return [for (final r in results) if (r.alts.contains(k)) r];
  }

  /// How many of the results match chip [k] (counted on the results loaded: every one, up to the server's limit).
  int chipCount(int k) => results.where((r) => r.alts.contains(k)).length;

  /// A chip: only its results; the same chip again: all of them.
  void chooseTextChip(int? k) {
    textChip = textChip == k ? null : k;
    notifyListeners();
  }

  /// The matches of [field] to paint in [text]: with a chip chosen, only those of its terms (the box's UDC matches
  /// stay).
  Spans? spansFor(Item item, String field, String text) {
    final spans = item.matches[field];
    final k = textChip;
    if (spans == null || k == null || field == 'udc' || !hasTextChips || k >= searchedAlternatives.length) {
      return spans;
    }
    final terms = searchedAlternatives[k].terms();
    final folded = foldText(text);
    return [
      for (final sp in spans)
        if (terms.any((t) => t.regExp.matchAsPrefix(folded, sp[0].clamp(0, folded.length))?.end == sp[1])) sp
    ];
  }

  List<Item> get selectedItems => [for (final r in results) if (selectedIds.contains(r.id)) r];

  /// "Offline - reconnect": try now, without waiting for the next automatic attempt.
  Future<void> reconnect() async {
    downloadedMode = false;
    _retryDelay = 0;
    await _connect();
  }

  Future<void> refreshSchema() async {
    await _fetchSchema();
    notifyListeners();
  }

  // ------------------------------------------------------------------ tree
  void toggleExpanded(String code) {
    if (!expanded.remove(code)) expanded.add(code);
    notifyListeners();
  }

  void collapseAll() {
    expanded.clear();
    notifyListeners();
  }

  // ------------------------------------------------------------------ item changes
  void itemUpdated(Item item) {
    final i = results.indexWhere((r) => r.id == item.id);
    if (i >= 0) results[i] = item;
    cache.updateMeta(item);
    notifyListeners();
  }

  /// Optimistic removal: the items leave the results at once. Returns what [putBack] needs to undo it.
  List<(int, Item)> takeOut(Iterable<int> ids) {
    final want = ids.toSet();
    final taken = <(int, Item)>[
      for (var i = 0; i < results.length; i++)
        if (want.contains(results[i].id)) (i, results[i])
    ];
    results.removeWhere((r) => want.contains(r.id));
    selectedIds.removeAll(want);
    if (want.contains(expandedItemId)) expandedItemId = null;
    total -= taken.length;
    notifyListeners();
    return taken;
  }

  /// Undoes [takeOut] (the server refused): the items go back to their places.
  void putBack(List<(int, Item)> taken) {
    for (final (i, item) in taken) {
      if (results.any((r) => r.id == item.id)) continue;
      results.insert(i.clamp(0, results.length), item);
      total++;
    }
    notifyListeners();
  }

  Future<void> itemTrashed(int id, {bool refresh = true}) async {
    results.removeWhere((r) => r.id == id);
    selectedIds.remove(id);
    total = results.length;
    await cache.removeItem(id);
    if (refresh) await refreshAfterChange();
  }

  /// Storage figures and tree after adding or removing files, without reloading the results list
  /// (reloading it while a card is open made the card jump).
  Future<void> refreshStats() async {
    try {
      stats = await api.stats();
      notifyListeners();
    } catch (_) {}
  }

  // ------------------------------------------------------------------ settings
  Future<void> setPalette(AppPalette p) async {
    palette = p;
    notifyListeners();
    await prefs.setString('palette', p.id);
  }

  Future<void> setTheme(ThemeMode m) async {
    themeMode = m;
    await prefs.setString('theme', m.name);
    notifyListeners();
  }

  /// Changes the language of the whole interface (also the UDC tree and Zotero's labels).
  Future<void> changeLanguage(String l) async {
    setUiLang(l);
    await prefs.setString('ui_lang', l);
    notifyListeners();
    try {
      await _fetchSchema();
      notifyListeners();
    } catch (_) {} // offline: Zotero's labels change on the next start
  }

  /// While the divider is dragged (saved by [setTreeWidth] when the drag ends).
  void previewTreeWidth(double w) {
    treeWidth = w;
    notifyListeners();
  }

  /// Saves the width; null = back to the width of the search panel.
  Future<void> setTreeWidth(double? w) async {
    treeWidth = w;
    notifyListeners();
    w == null ? await prefs.remove('tree_width') : await prefs.setDouble('tree_width', w);
  }

  /// Folds the search panel down to its title, or opens it again.
  Future<void> setSearchCollapsed(bool v) async {
    searchCollapsed = v;
    notifyListeners();
    await prefs.setBool('search_collapsed', v);
  }

  Future<void> setCacheGb(double gb) async {
    await prefs.setDouble('cache_gb', gb);
    await cache.applyLimit(gb);
  }

  String typeLabel(String code) => schema.typeLabel(code);

  @override
  void dispose() {
    _retry?.cancel();
    uploads.dispose();
    searchController.dispose();
    udcController.dispose();
    super.dispose();
  }
}
