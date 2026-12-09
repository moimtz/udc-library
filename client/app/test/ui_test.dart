// Widget tests without a server: the screens are drawn with sample data at laptop and phone sizes, in English
// and Spanish. Any overflow (the red stripes) or exception fails the test.
//
// Run inside client/build after client/setup.ps1:  flutter test
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:udc_library/core/api.dart';
import 'package:udc_library/core/app_state.dart';
import 'package:udc_library/core/i18n.dart';
import 'package:udc_library/core/keyboard.dart';
import 'package:udc_library/core/models.dart';
import 'package:udc_library/core/query.dart';
import 'package:udc_library/core/tree_search.dart';
import 'package:udc_library/core/udc_edit.dart';
import 'package:udc_library/core/theme.dart';
import 'package:udc_library/core/udc_notation.dart';
import 'package:udc_library/core/udc_syntax.dart';
import 'package:udc_library/core/uploads.dart';
import 'package:udc_library/screens/home.dart';
import 'package:udc_library/screens/item_form.dart';
import 'package:udc_library/screens/login.dart';
import 'package:udc_library/screens/settings.dart';
import 'package:udc_library/screens/trash.dart';
import 'package:udc_library/widgets/highlight_text.dart';
import 'package:udc_library/widgets/item_tile.dart';
import 'package:udc_library/widgets/rich_note.dart';
import 'package:udc_library/widgets/search_panel.dart';
import 'package:udc_library/widgets/compact_dropdown.dart';
import 'package:udc_library/widgets/udc_breakdown.dart';
import 'package:udc_library/widgets/udc_builder.dart';
import 'package:udc_library/widgets/udc_help.dart';
import 'package:udc_library/widgets/udc_tree_view.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

UdcNode node(String code, String? parent, String en, {String? es, int ord = 0, String? type, bool info = false}) =>
    UdcNode(code, parent, {'en': en, if (es != null) 'es': es}, ord, 0, 0, type: type, hasInfo: info);

UdcIndex sampleTree() {
  final nodes = <UdcNode>[
    node('0', null, 'Science and knowledge. Organization. Computer science. Information. Documentation', es: 'Ciencia', ord: 1),
    node('00', '0', 'Prolegomena. Fundamentals of knowledge and culture', ord: 2),
    node('004', '00', 'Computer science and technology. Computing', ord: 3, info: true),
    node('004.8', '004', 'Artificial intelligence', es: 'Inteligencia artificial', ord: 4),
    node('6', null, 'Applied sciences. Medicine. Technology', ord: 5),
    node('61', '6', 'Medical sciences', es: 'Ciencias médicas', ord: 6),
    node('62', '6', 'Engineering. Technology in general', ord: 7),
    node('62-1', '62', 'General characteristics of machines', ord: 8),
    node('(4)', null, 'Europe', ord: 9),
    node('(46)', '(4)', 'Iberian Peninsula', ord: 10),
    node('(460)', '(46)', 'Spain', es: 'España', ord: 11),
    node(':', null, 'Simple relation', ord: 12),
    node('=1', null, 'Indo-European languages', ord: 14),
    node('=...-23', null, 'Living languages', ord: 15),
    node('+, /', null, 'Table 1a - Connecting symbols. Coordination. Extension', ord: 13),
  ];
  // a very deep branch with long names (narrow panes used to overflow)
  var parent = '62';
  for (var i = 1; i <= 14; i++) {
    final code = '62${'1' * i}';
    nodes.add(node(code, parent, 'A very long class name number $i that does not fit in a narrow pane at all', ord: 20 + i));
    parent = code;
  }
  return UdcIndex(nodes);
}

/// The sample tree plus classes for the analyzer: a pre-composed class and a range.
UdcIndex builderTree() => UdcIndex([
      ...sampleTree().byCode.values,
      node('5', null, 'Mathematics. Natural sciences', ord: 40),
      node('51', '5', 'Mathematics', ord: 41),
      node('517', '51', 'Analysis', ord: 42),
      node('517.2', '517', 'Differential calculus', ord: 43),
      node('517.3', '517', 'Integral calculus', ord: 44),
      node('517.9', '517', 'Calculus of variations', ord: 45),
      node('517.95', '517', 'Disarmament. Permanent, durable peace. Limitation of weapons: atomic; biological; '
          'zeppelinic. Nonproliferation. Limitation of strategic arms', ord: 45),
      node('59', '5', 'Zoology', ord: 46),
      node('592', '59', 'Invertebrates', ord: 47),
      node('593', '59', 'Protozoa', ord: 48),
      node('594', '59', 'Mollusca', ord: 49),
      node('599', '59', 'Mammalia', ord: 49),
      node('8', null, 'Language. Linguistics. Literature', ord: 50),
      node('82', '8', 'Literature', ord: 51),
      node('821', '82', 'Literatures of individual languages', ord: 52),
      node('821.134.2', '821', 'Spanish literature', ord: 53),
      node('821.134.2(720)', '821.134.2', 'Spanish literature in Mexico', ord: 54),
      node('(7)', null, 'North and Central America', ord: 55),
      node('(72)', '(7)', 'Mexico (region)', ord: 56),
      node('(720)', '(72)', 'Mexico', ord: 57),
    ]);

Item sampleItem(int id, {bool manyAuthors = false}) => Item.fromJson({
      'id': id,
      'citekey': 'k$id',
      'item_type': 'book',
      'title': 'A rather long title about neural networks and their use in medicine, with a subtitle that goes on $id',
      'year': 2010,
      'fields': {'title': 'Neural networks $id', 'publisher': 'UNAM'},
      'creators': [
        for (var i = 0; i < (manyAuthors ? 9 : 1); i++)
          {'creator_type': 'author', 'first_name': 'Ana', 'last_name': 'Pérez-González $i', 'confirmed': true}
      ],
      'creators_text': manyAuthors ? 'Many authors' : 'Pérez-González 0, Ana',
      'udc': [
        {'notation': '004.8:61(460)=134.2', 'source': 'manual', 'confirmed': true}
      ],
      'udc_text': '004.8:61(460)=134.2',
      'attachments': [
        {'id': id * 10, 'role': 'main', 'filename': 'perez2010neural.pdf', 'size': 123456, 'pages': 300},
        {'id': id * 10 + 1, 'role': 'supplementary', 'label': 'Solutions manual with a long label', 'size': 1000, 'pages': 2},
      ],
      'notes': [
        {'id': 1, 'body': 'Chapter 3 is the important one.'}
      ],
      'added_at': '2026-11-25T14:03:00Z',
    });

Future<AppState> makeState() async {
  SharedPreferences.setMockInitialValues({});
  final s = AppState();
  s.prefs = await SharedPreferences.getInstance();
  s.user = UserInfo(1, 'ed', 'editor', false);
  s.udc = sampleTree();
  s.results = [sampleItem(1, manyAuthors: true), sampleItem(2), sampleItem(3)];
  s.total = 3;
  s.booting = false;
  return s;
}

Widget app(AppState s, Widget home, {List<NavigatorObserver> observers = const []}) =>
    ChangeNotifierProvider.value(
      value: s,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: home,
        navigatorObservers: observers,
        builder: (context, child) => TapOutsideClosesKeyboard(child: child!), // as in main.dart
      ),
    );

Future<void> setSize(WidgetTester t, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
}

/// A server that never answers the sign-out.
class _SilentLogoutApi extends ApiClient {
  _SilentLogoutApi() : super('http://fake', 'abc');
  bool asked = false;

  @override
  Future<void> logout() {
    asked = true;
    return Completer<void>().future;
  }
}

/// A server whose uploads advance only when the test says so (no real time involved).
class StepUploadApi extends ApiClient {
  StepUploadApi() : super('http://fake');
  final List<String> started = [];
  void Function(int sent, int total)? _progress;
  Completer<Map<String, dynamic>>? _answer;
  UploadCancel? _cancel;

  @override
  Future<Map<String, dynamic>> upload(String path, String filename,
      {void Function(int sent, int total)? onProgress, UploadCancel? cancel}) {
    started.add(filename);
    _progress = onProgress;
    _cancel = cancel;
    _answer = Completer();
    return _answer!.future;
  }

  void send(int sent) => _progress?.call(sent, 1000000);
  void finish() => _answer!.complete({'temp_id': 't-${started.last}'});
  bool get cancelled => _cancel?.cancelled ?? false;
}

/// A server that answers from memory: restore works (after a short wait), delete fails.
class FakeApi extends ApiClient {
  FakeApi() : super('http://fake');
  @override
  Future<List<Item>> trash() async => [sampleItem(7), sampleItem(8)];
  @override
  Future<void> restore(int id) => Future.delayed(const Duration(milliseconds: 100));
  @override
  Future<void> deleteForever(int id) async => throw ApiException(500, 'The server is on fire.');
  @override
  Future<Uint8List> udcTreeBytes() async => Uint8List.fromList(utf8.encode('{"nodes": [], "unclassified": 0}'));
  @override
  Future<Map<String, dynamic>> stats() async => {};
  @override
  Future<ItemsPage> items(Map<String, String> q) async => ItemsPage(0, []);
}

/// Counts the searches.
class _CountingApi extends FakeApi {
  int searches = 0;
  @override
  Future<UserInfo> me() => Completer<UserInfo>().future; // the session check after a search never ends
  @override
  Future<ItemsPage> items(Map<String, String> q) async {
    searches++;
    return ItemsPage(0, []);
  }
}

/// Answers a search for "neural OR medicine" as the server does: which alternatives each item matches, and the
/// matches of both terms in the title.
class _ChipsApi extends _CountingApi {
  @override
  Future<ItemsPage> items(Map<String, String> q) async {
    searches++;
    Item one(int id, List<int> alts) {
      final j = Map<String, dynamic>.from(sampleItem(id).raw);
      final title = j['title'] as String;
      final n = title.indexOf('neural'), m = title.indexOf('medicine');
      j['alts'] = alts;
      j['matches'] = {
        'title': [
          if (alts.contains(0)) [n, n + 6],
          if (alts.contains(1)) [m, m + 8],
        ]
      };
      return Item.fromJson(j);
    }

    return ItemsPage(3, [one(1, [0]), one(2, [1]), one(3, [0, 1])]);
  }
}

/// A row of the UDC tree by its code.
Finder treeRow(String code) =>
    find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().startsWith('$code  ')).first;

/// Opens a class of the tree with its [+] (a click on the row only chooses it).
Future<void> openRow(WidgetTester t, String code) async {
  await t.tap(find.descendant(
      of: find.ancestor(of: treeRow(code), matching: find.byType(InkWell)).first, matching: find.byTooltip('Expand')));
  await t.pump();
}

void main() {
  test('UDC numbers are split and explained', () {
    final parts = lexUdc('004.8:61(460)=134.2"18"62-1');
    expect(parts.map((p) => p.text), ['004.8', ':', '61', '(460)', '=134.2', '"18"', '62', '-1']);
    final m = explainUdc(sampleTree(), '004.8:61(460.1)', 'en');
    expect(m[0].label, 'Artificial intelligence');
    expect(m[1].label, 'Simple relation');
    expect(m[3].code, '(460)');
    expect(m[3].status, UdcStatus.notInTables); // (460.1) is not in the tree: the meaning of (460), with a warning
    final r = explainUdc(builderTree(), '517.2/.3', 'en');
    expect([for (final x in r) '${x.shown} ${x.label}'], ['517.2 Differential calculus', '/.3 Integral calculus']);
    expect(r[1].range, '517.2 to 517.3');
    expect(explainUdc(builderTree(), '821.134.2(720)', 'en').single.label, 'Spanish literature in Mexico');
  });

  /// The lines under a UDC box, top to bottom: (icon, text).
  List<(IconData, String)> messageLines(WidgetTester t) {
    final rows = find.descendant(of: find.byType(UdcMessages), matching: find.byType(Row));
    final out = <(IconData, String, double)>[];
    for (final e in rows.evaluate()) {
      final icon = find.descendant(of: find.byWidget(e.widget), matching: find.byType(Icon)).evaluate().first.widget as Icon;
      final text = find.descendant(of: find.byWidget(e.widget), matching: find.byType(Text)).evaluate().first.widget as Text;
      out.add((icon.icon!, text.data!, t.getTopLeft(find.byWidget(e.widget)).dy));
    }
    out.sort((a, b) => a.$3.compareTo(b.$3));
    return [for (final x in out) (x.$1, x.$2)];
  }

  for (final lang in ['en', 'es']) {
    for (final size in [const Size(1366, 768), const Size(390, 844)]) {
      final name = '$lang ${size.width.toInt()}';
      testWidgets('number builder: pre-composed classes and ranges in one line each, $name', (t) async {
        setUiLang(lang);
        addTearDown(() => setUiLang('en'));
        await setSize(t, size);
        final s = await makeState();
        s.udc = builderTree();
        await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder(initial: '821.134.2(720):517.2/.3'))));
        await t.pump();
        final rows = find.byType(UdcBreakdown);
        Finder inRows(String x) => find.descendant(of: rows, matching: find.text(x));
        expect(inRows('821.134.2(720)'), findsOneWidget);
        expect(inRows('Spanish literature in Mexico'), findsOneWidget);
        expect(inRows('(720)'), findsNothing); // not split
        expect(inRows('/.3'), findsOneWidget);
        expect(inRows('Integral calculus'), findsOneWidget);
        expect(inRows('/'), findsNothing); // the sign goes with the end of the range
        expect(find.byType(UdcMessages), findsOneWidget);
        expect(messageLines(t), isEmpty); // all real classes
        expect(t.takeException(), isNull);
      });

      testWidgets('number builder: malformed in red, not in the tables in amber, errors first, $name', (t) async {
        setUiLang(lang);
        addTearDown(() => setUiLang('en'));
        await setSize(t, size);
        final s = await makeState();
        s.udc = builderTree();
        await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder(initial: '517.99:5.1888888'))));
        await t.pump();
        final lines = messageLines(t);
        expect(lines.map((l) => l.$1), [Icons.error_outline, Icons.warning_amber]);
        expect(lines[0].$2, startsWith(lang == 'es' ? '5.1888888: notación CDU no válida' : '5.1888888: not valid UDC'));
        expect(lines[1].$2, contains(lang == 'es' ? 'no está en las tablas' : 'not in the UDC tables'));
        expect(lines[1].$2, contains('517.9')); // the nearest class
        // the parts are marked in the breakdown too (the icon, not only the colour)
        final marks = find.descendant(of: find.byType(UdcBreakdown), matching: find.byType(Icon));
        expect(marks.evaluate().map((e) => (e.widget as Icon).icon).toSet(), {Icons.error_outline, Icons.warning_amber});
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('number builder: a syntax error is shown alone; a cancelled notation says what replaces it', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    s.udc = builderTree();
    s.cancelledIndex = [CancelledEntry('517.4', 2005, 'Old calculus', ['517.3'])];
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder(initial: '517(460'))));
    await t.pump();
    expect(messageLines(t).map((l) => l.$1), [Icons.error_outline]);
    expect(messageLines(t).single.$2, contains('never closed'));
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder(key: ValueKey(2), initial: '517.4'))));
    await t.pump();
    expect(messageLines(t), [(Icons.warning_amber, '517.4: cancelled in UDC (2005); use 517.3')]);
    expect(find.text('Old calculus'), findsOneWidget); // its old meaning, struck through
    expect(t.takeException(), isNull);
  });

  testWidgets('item form: the UDC field warns without blocking; the card marks the part', (t) async {
    await setSize(t, const Size(1366, 900));
    final s = await makeState();
    s.udc = builderTree();
    await t.pumpWidget(app(s, Scaffold(body: ItemFormDialog(item: sampleItem(1)))));
    await t.pump();
    final field = find.widgetWithText(TextField, 'UDC notation');
    await t.ensureVisible(field);
    await t.enterText(field, '517.99 ; 517.2');
    await t.pump();
    expect(messageLines(t), [(Icons.warning_amber, '517.99: not in the UDC tables; meaning of the nearest class: 517.9 Calculus of variations')]);
    await t.enterText(field, '517(');
    await t.pump();
    expect(messageLines(t), isEmpty); // the syntax error is the field's own (red, in the box)
    await t.pumpWidget(app(s, const Scaffold(body: SingleChildScrollView(child: UdcBreakdown('517.99')))));
    await t.pump();
    expect(find.byIcon(Icons.warning_amber), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  test('UDC syntax: the cases shared with the server (shared/contracts/udc_syntax_cases.json)', () {
    // the repository root is a few folders up (client/app or client/build)
    var dir = Directory.current;
    File? file;
    for (var i = 0; i < 6 && file == null; i++) {
      final f = File('${dir.path}/shared/contracts/udc_syntax_cases.json');
      if (f.existsSync()) file = f;
      dir = dir.parent;
    }
    expect(file, isNotNull, reason: 'shared/contracts/udc_syntax_cases.json not found');
    final cases = jsonDecode(file!.readAsStringSync()) as Map<String, dynamic>;
    for (final g in (cases['good'] as List).cast<String>()) {
      expect(checkUdcSyntax(g), isNull, reason: '$g: ${checkUdcSyntax(g)?.message}');
    }
    for (final c in (cases['bad'] as List).cast<Map<String, dynamic>>()) {
      final e = checkUdcSyntax(c['text'] as String);
      expect(e?.start, c['start'], reason: c['text'] as String);
      expect(e?.message, c['message'], reason: c['text'] as String);
    }
    final l = cases['list'] as Map<String, dynamic>;
    expect(checkUdcList(l['text'] as String)?.start, l['start']);
  });

  testWidgets('search: a badly written UDC number shows the error under the box', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    s.udcController.text = '61(460';
    await t.pump();
    expect(find.text('The "(" is never closed (character 3)'), findsOneWidget);
    s.udcController.text = '61(460)';
    await t.pump();
    expect(find.textContaining('never closed'), findsNothing);
  });

  for (final lang in ['en', 'es']) {
    for (final size in [const Size(1366, 768), const Size(1000, 700), const Size(390, 844), const Size(320, 640)]) {
      testWidgets('home $lang ${size.width.toInt()}x${size.height.toInt()}', (t) async {
        setUiLang(lang);
        await setSize(t, size);
        final s = await makeState();
        s.expanded.addAll(s.udc.expandable);
        await t.pumpWidget(app(s, const HomeScreen()));
        await t.pump();
        if (size.width >= kWideLayout) {
          // open a card with its UDC breakdown, supplementary file, notes and buttons
          s.toggleItem(1);
          await t.pump(const Duration(milliseconds: 300));
          s.selectAll(true);
          await t.pump();
          expect(find.textContaining(lang == 'es' ? 'seleccionado' : 'selected'), findsWidgets);
          // drag the divider
          s.previewTreeWidth(600);
          await t.pump();
        }
        expect(t.takeException(), isNull);
        setUiLang('en');
      });
    }
  }

  for (final pal in kPalettes) {
    for (final b in Brightness.values) {
      testWidgets('palette ${pal.id} ${b.name}', (t) async {
        await setSize(t, const Size(1366, 768));
        final s = await makeState();
        s.toggleItem(1);
        await t.pumpWidget(ChangeNotifierProvider.value(
            value: s, child: MaterialApp(theme: buildTheme(b, pal), home: const HomeScreen())));
        await t.pump(const Duration(milliseconds: 300));
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('search panel: boxes of the same height, text centred', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    s.searchController.text = 'redes';
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    final panel = find.byType(SearchPanel);
    final fields = find.descendant(of: panel, matching: find.byType(TextField));
    expect(fields, findsNWidgets(2));
    for (final f in fields.evaluate()) {
      // the frame drawn around the field (a Container of kControlHeight)
      final box = t.getRect(find.ancestor(of: find.byWidget(f.widget), matching: find.byType(Container)).first);
      expect(box.height, kControlHeight);
      final text = t.getRect(find.descendant(of: find.byWidget(f.widget), matching: find.byType(EditableText)));
      expect((text.center.dy - box.center.dy).abs(), lessThan(1.5), reason: 'text centred in its box');
    }
    final picker = t.getRect(find.ancestor(of: find.text('All fields'), matching: find.byType(Container)).first);
    expect(picker.height, kControlHeight); // "Field" as high as the search boxes
    final udcBox = t.getRect(find.ancestor(of: fields.first, matching: find.byType(Container)).first);
    final checks = find.descendant(of: panel, matching: find.byType(SmallCheckbox));
    expect(t.getSize(checks.first).height, lessThan(udcBox.height));
    expect(t.takeException(), isNull);
  });

  testWidgets('trash: spinner, then the result; errors offer to try again', (t) async {
    await setSize(t, const Size(1000, 700));
    final s = await makeState();
    s.api = FakeApi();
    await t.pumpWidget(app(s, const TrashScreen()));
    await t.pump();
    await t.pump();
    expect(find.text('Restore'), findsNWidgets(2));
    await t.tap(find.text('Restore').first);
    await t.pump(const Duration(milliseconds: 30));
    expect(find.text('Restoring...'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await t.pump(const Duration(milliseconds: 150));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('Restored'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 1500));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Restore'), findsOneWidget); // the restored row folded away
    // permanent delete: confirmation, then the server's error and "Try again" in the row
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete permanently').last);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('The server is on fire.'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('tree: "Table 1a" in grey bold, no dash', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    final rich = t
        .widgetList<RichText>(find.byType(RichText))
        .map((r) => r.text.toPlainText())
        .where((x) => x.contains('Table 1a'));
    expect(rich, isNotEmpty);
    expect(rich.first, contains('Table 1a  Connecting symbols')); // two spaces where the dash was
    expect(rich.first, isNot(contains(' - ')));
  });

  testWidgets('search panel: "Text" next to the tree button on a laptop', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    final tree = t.getRect(find.byIcon(Icons.account_tree_outlined).first);
    final text = t.getRect(find.text('Text'));
    expect((text.center.dy - tree.center.dy).abs(), lessThan(2)); // same row
    expect(text.left - tree.right, lessThan(80)); // close to it
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows)); // a computer (Android: halves)

  testWidgets('left pane as wide as the search panel, same margin on both sides', (t) async {
    await setSize(t, const Size(1600, 900));
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    final pane = t.getRect(find.byType(SearchPanel));
    final label = t.getRect(find.text('UDC number'));
    final button = t.getRect(find.widgetWithText(FilledButton, 'Search'));
    expect((label.left - pane.left - SearchPanel.margin).abs(), lessThan(1.5));
    expect((pane.right - button.right - SearchPanel.margin).abs(), lessThan(1.5));
    expect(t.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows)); // a computer (Android: halves)

  testWidgets('Android turned sideways: tree and results in halves, again after every turn', (t) async {
    await setSize(t, const Size(1600, 900));
    final s = await makeState();
    s.treeWidth = 500; // a width saved on a computer is not used
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    expect(t.getRect(find.byType(SearchPanel)).width, closeTo(800, 1));
    await t.drag(
        find.byWidgetPredicate((w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn),
        const Offset(-100, 0));
    await t.pump();
    final dragged = t.getRect(find.byType(SearchPanel)).width;
    expect(dragged, lessThan(790));
    await setSize(t, const Size(1200, 800)); // turned (another size): halves again
    await t.pump();
    expect(t.getRect(find.byType(SearchPanel)).width, closeTo(600, 1));
    await t.pump(const Duration(seconds: 1)); // the divider's double-click timer
    expect(t.takeException(), isNull);
  });

  testWidgets('number builder: a long code pushes the meanings, all in one column', (t) async {
    await setSize(t, const Size(1200, 900));
    final s = await makeState();
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder())));
    await t.pump();
    final number = t.widget<SearchBox>(find.byType(SearchBox).first).controller;
    number.text = '888888888888888:61';
    await t.pump();
    final long = t.getRect(find.text('888888888888888'));
    final meaning = t.getRect(find.text('Medical sciences'));
    // the meanings start after the whole code (15 characters of the test font, as wide as its size) and a space
    expect(meaning.left - long.left, greaterThanOrEqualTo(16 * kFsSmall));
    expect(t.takeException(), isNull);
  });

  testWidgets('sign in: the three boxes and the button have the same height', (t) async {
    await setSize(t, const Size(1000, 800));
    final s = await makeState();
    await t.pumpWidget(app(s, const LoginScreen()));
    await t.pump();
    final heights = [
      for (final f in find.byType(OnBorderLabel).evaluate()) t.getSize(find.byWidget(f.widget)).height,
      t.getSize(find.byType(FilledButton)).height,
    ];
    expect(heights.length, 4);
    expect(heights.toSet().length, 1, reason: 'heights: $heights');
    expect(heights.first, 44);
  });

  testWidgets('sign in: a touch anywhere in a box gives it the cursor (phone)', (t) async {
    await setSize(t, const Size(390, 844));
    final s = await makeState();
    await t.pumpWidget(app(s, const LoginScreen()));
    await t.pump();
    final fields = find.byType(EditableText);
    bool focused(int i) => t.widget<EditableText>(fields.at(i)).focusNode.hasFocus;
    await t.tap(fields.at(1)); // username
    await t.pump();
    expect(focused(1), isTrue);
    // the margin of the password box, above and left of its line of text: before, that touch was "outside",
    // took the cursor away and closed the keyboard
    final box = t.getRect(find.ancestor(of: fields.at(2), matching: find.byType(Container)).first);
    await t.tapAt(box.topLeft + const Offset(5, 5));
    await t.pump();
    expect(focused(2), isTrue);
    expect(focused(1), isFalse);
    // the eye keeps its own job and the cursor
    await t.tap(find.byIcon(Icons.visibility));
    await t.pump();
    expect(find.byIcon(Icons.visibility_off), findsOneWidget);
    expect(focused(2), isTrue);
  });

  test('UDC search box: a final * always, and wildcards with exact search', () {
    expect(checkUdcSearch('61*', exact: false), isNull);
    expect(checkUdcSearch('616*', exact: true), isNull);
    expect(checkUdcSearch('61?.1', exact: true), isNull);
    expect(checkUdcSearch('61*(460)', exact: true), isNull);
    expect(checkUdcSearch('622.341*Fe2O3', exact: false), isNull); // a non-UDC notation, not a wildcard
    expect(checkUdcSearch('61?.1', exact: false), isNotNull);
    expect(checkUdcSearch('61((', exact: true), isNotNull);
  });

  for (final (w, h) in [(1366.0, 900.0), (390.0, 844.0)]) {
    testWidgets('help: the windows, their examples and their links, $w', (t) async {
      await setSize(t, Size(w, h));
      final s = await makeState();
      s.udc = builderTree();
      await t.pumpWidget(app(s, Builder(builder: (c) {
        return Scaffold(
          body: Center(child: TextButton(onPressed: () => showHelp(c, HelpTopic.library), child: const Text('open'))),
        );
      })));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('Searching the library'), findsOneWidget);
      // the examples: the app's own boxes, and what is found (green tick) or not (red minus)
      expect(find.byType(SearchBox), findsWidgets);
      expect(find.byIcon(Icons.check_circle_outline), findsWidgets);
      expect(find.byIcon(Icons.remove_circle_outline), findsWidgets);
      expect(find.text('Exact search'), findsWidgets);
      // `code` is drawn as code, not with its backticks
      expect(find.byType(InlineCode), findsWidgets);
      expect(find.textContaining('`'), findsNothing);
      // at the foot, only the UDC window
      expect(find.text('Searching the tree'), findsNothing);
      final list = find.descendant(of: find.byType(Dialog), matching: find.byType(Scrollable)).first;
      await t.scrollUntilVisible(find.text('UDC numbers'), 300, scrollable: list);
      await t.tap(find.text('UDC numbers').last);
      await t.pumpAndSettle();
      expect(find.descendant(of: find.byType(Dialog), matching: find.text('UDC numbers')), findsOneWidget);
      expect(find.byType(UdcBreakdown), findsWidgets);
      // "see Auxiliaries" goes down to its section
      final scroll = t.state<ScrollableState>(find.descendant(of: find.byType(Dialog), matching: find.byType(Scrollable)).first);
      expect(scroll.position.pixels, 0);
      await t.tap(find.text('Auxiliaries').first);
      await t.pumpAndSettle();
      expect(scroll.position.pixels, greaterThan(0));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('notes: signs, notations and tables as code and links', (t) async {
    final s = await makeState();
    final opened = <String>[];
    const note = 'joined by the plus sign (+), the stroke (/) or the colon (:) to 517.2, as in Table 1e. Examples: a';
    await t.pumpWidget(app(
        s,
        Scaffold(
          body: Builder(
              builder: (c) => richLine(c, note,
                  exists: (code) => {'+', '/', ':', '517.2', '(1/9)'}.contains(code), onCode: opened.add)),
        )));
    for (final c in ['+', '/', ':', '517.2']) {
      expect(find.widgetWithText(InlineCode, c), findsOneWidget, reason: c);
      await t.tap(find.widgetWithText(InlineCode, c));
    }
    await t.tap(find.text('Table 1e'));
    expect(opened, ['+', '/', ':', '517.2', '(1/9)']);
    expect(find.widgetWithText(InlineCode, 'Examples:'), findsNothing); // the colon of a word is not a sign
  });

  testWidgets('sign out: at once, even when the server does not answer', (t) async {
    final s = await makeState();
    final api = _SilentLogoutApi();
    s.api = api;
    await s.prefs.setString('token', 'abc');
    await s.logout(); // the server's answer never comes
    expect(s.user, isNull);
    expect(s.prefs.getString('token'), isNull);
    expect(api.asked, isTrue);
    expect(api.token, 'abc'); // told with its own session
    expect(s.api.token, isNull);
  });

  testWidgets('phone search panel: stacked, full width, Search across', (t) async {
    await setSize(t, const Size(390, 844));
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    final panel = t.getRect(find.byType(SearchPanel));
    final boxes = find.descendant(of: find.byType(SearchPanel), matching: find.byType(SearchBox));
    expect(boxes, findsNWidgets(2));
    final udc = t.getRect(boxes.first);
    final text = t.getRect(boxes.last);
    final tree = t.getRect(find.byIcon(Icons.account_tree_outlined).first.evaluate().isEmpty
        ? find.byType(SquareIconButton)
        : find.ancestor(of: find.byIcon(Icons.account_tree_outlined).first, matching: find.byType(SquareIconButton)));
    expect(udc.height, kPhoneSearchBoxHeight);
    expect(tree.height, kPhoneSearchBoxHeight);
    expect(text.top, greaterThan(udc.bottom)); // stacked
    expect((panel.right - 12 - text.right).abs(), lessThan(1)); // full width
    final button = t.getRect(find.widgetWithText(FilledButton, 'Search'));
    expect(button.width, closeTo(panel.width - 24, 1));
    expect(find.text('UDC number'), findsOneWidget); // name on the border
    expect(t.takeException(), isNull);
  });

  testWidgets('main tree: with the search panel open a click builds the number; folded, it searches', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    final api = _CountingApi();
    s.api = api;
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    await t.tap(treeRow('6'));
    await t.pump();
    expect(s.udcController.text, '6');
    expect(find.textContaining('61  ', findRichText: true), findsNothing); // not opened
    await openRow(t, '6');
    await t.tap(treeRow('61'));
    await t.pump();
    expect(s.udcController.text, '61'); // one class per term: replaced
    s.udcController.value = const TextEditingValue(text: '61:', selection: TextSelection.collapsed(offset: 3));
    await t.tap(treeRow('62'));
    await t.pump();
    expect(s.udcController.text, '61:62'); // a sign typed before makes room for another class
    expect(api.searches, 0);

    s.setSearchCollapsed(true);
    await t.pumpAndSettle();
    await t.tap(treeRow('61'));
    await t.pump();
    expect(s.udcController.text, '61');
    expect(api.searches, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets('results: one chip per alternative of the OR, with its count; a chip lists only its results', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    s.api = _ChipsApi();
    await t.pumpWidget(app(s, const HomeScreen()));
    s.searchController.text = 'neural OR Medicine';
    s.submitSearch();
    await t.pump();
    await t.pump();
    expect(find.textContaining('All  3', findRichText: true), findsOneWidget);
    expect(find.textContaining('neural  2', findRichText: true), findsOneWidget);
    expect(find.textContaining('Medicine  2', findRichText: true), findsOneWidget); // as typed
    expect(find.byType(ItemTile), findsNWidgets(3));
    await t.tap(find.textContaining('Medicine  2', findRichText: true));
    await t.pump();
    expect(find.byType(ItemTile), findsNWidgets(2));
    final item = s.shownResults.last;
    expect(s.spansFor(item, 'title', item.title), [item.matches['title']!.last]); // only "medicine" painted
    await t.tap(find.textContaining('Medicine  2', findRichText: true)); // again: all
    await t.pump();
    expect(find.byType(ItemTile), findsNWidgets(3));
    s.searchController.text = 'neural';
    s.submitSearch();
    await t.pump();
    await t.pump();
    expect(find.textContaining('All  3', findRichText: true), findsNothing); // no OR, no chips
    expect(t.takeException(), isNull);
  });

  testWidgets('narrow results: the chips above the selection buttons, a thin line between them', (t) async {
    await setSize(t, const Size(800, 700)); // halves (Android): the results pane is too narrow for the buttons inline
    final s = await makeState();
    s.api = _ChipsApi();
    await t.pumpWidget(app(s, const HomeScreen()));
    s.searchController.text = 'neural OR medicine';
    s.submitSearch();
    await t.pump();
    await t.pump();
    s.toggleSelected(s.results.first.id);
    await t.pump();
    final chip = t.getRect(find.textContaining('All  3', findRichText: true));
    final line = t.getRect(find.byType(Divider).first);
    final button = t.getRect(find.text('Keep offline'));
    expect(chip.bottom, lessThan(line.top));
    expect(line.bottom, lessThan(button.top));
    // kResultsLineWidth of the whole results pane (the header padding included), centered on it
    final pane = t.getRect(find.ancestor(
        of: find.byType(Divider).first,
        matching: find.byWidgetPredicate((w) => w is Padding && w.padding == const EdgeInsets.fromLTRB(16, 6, 10, 4))));
    expect(line.width, closeTo(pane.width * kResultsLineWidth, 1));
    expect(line.left - pane.left, closeTo(pane.right - line.right, 1));
    expect(t.takeException(), isNull);
  });

  testWidgets('number builder: groups such as "+, /" cannot be chosen', (t) async {
    await setSize(t, const Size(1200, 900));
    final s = await makeState();
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder())));
    await t.pump();
    await t.tap(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().startsWith('+, /  ')).first);
    await t.pump();
    expect(t.widget<SearchBox>(find.byType(SearchBox).first).controller.text, '');
    expect(t.takeException(), isNull);
  });

  testWidgets('number builder: "=...-23" completes the language already in the number', (t) async {
    await setSize(t, const Size(1200, 900));
    final s = await makeState();
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder())));
    await t.pump();
    final number = t.widget<SearchBox>(find.byType(SearchBox).first).controller;
    Future<void> tapCode(String code) async {
      await t.tap(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().startsWith('$code  ')).first);
      await t.pump();
    }

    await tapCode('=...-23'); // no language yet: the whole pattern, with "..." selected to type over it
    expect(number.text, '=...-23');
    expect(number.selection, const TextSelection(baseOffset: 1, extentOffset: 4));
    number.clear();
    await t.pump();
    await tapCode('6');
    await openRow(t, '6');
    await tapCode('61');
    await tapCode('=1');
    await tapCode('=...-23');
    expect(number.text, '61=1-23');
  });

  testWidgets('search box: the example can be read with the arrows and is replaced by typing', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    final textBox = find.byType(SearchBox).last;
    final field = find.descendant(of: textBox, matching: find.byType(TextField));
    final inner = t.widget<TextField>(field).controller!;
    expect(inner.text, isNotEmpty); // the example, inside the box
    expect(s.searchController.text, ''); // the search does not see it
    await t.tap(field);
    await t.pump();
    final at = inner.selection.baseOffset; // where the click left the cursor
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(inner.selection.baseOffset, at - 2); // moving through the example
    expect(s.searchController.text, '');
    await t.enterText(field, '${inner.text.substring(0, 2)}x${inner.text.substring(2)}'); // type one letter
    await t.pump();
    expect(s.searchController.text, 'x'); // only what was typed stays
    expect(inner.text, 'x');
    final style = t.widget<TextField>(field).style!;
    expect(style.color, Theme.of(t.element(field)).colorScheme.onSurface); // typed text: full colour, not grey
  });

  testWidgets('edit fields: one-line boxes and dropdowns all of the same height', (t) async {
    await setSize(t, const Size(1200, 900));
    final s = await makeState();
    s.api = FakeApi();
    s.schema = SchemaInfo.fromJson({
      'types': [
        {
          'code': 'book', 'label': 'Book', 'enabled': true,
          'fields': [
            {'code': 'title', 'label': 'Title', 'kind': 'text'},
            {'code': 'publisher', 'label': 'Publisher', 'kind': 'text', 'help': 'Who published it'},
            {'code': 'date', 'label': 'Date', 'kind': 'date'},
          ],
          'creator_types': [
            {'code': 'author', 'label': 'Author', 'primary': true}
          ],
        }
      ]
    });
    await t.pumpWidget(app(s, Scaffold(body: ItemFormDialog(item: sampleItem(1)))));
    await t.pump();
    final heights = <double>{};
    for (final e in find.byType(TextField).evaluate()) {
      final f = e.widget as TextField;
      if (f.maxLines == 1 && f.decoration?.labelText != null) heights.add(t.getSize(find.byWidget(f)).height);
    }
    for (final e in find.byType(CompactDropdown<String>).evaluate()) {
      heights.add(t.getSize(find.byWidget(e.widget)).height);
    }
    expect(heights.length, 1, reason: 'heights: $heights');
    expect(find.text('* required field'), findsOneWidget); // under the Title box
    // page of the cover: the number centred in its small box
    final page = find.byWidgetPredicate((w) => w is TextField && w.textAlign == TextAlign.center);
    final pageBox = t.getRect(find.ancestor(of: page, matching: find.byType(Container)).first);
    final pageText = t.getRect(find.descendant(of: page, matching: find.byType(EditableText)));
    expect(pageBox.width, 34);
    expect((pageText.center.dy - pageBox.center.dy).abs(), lessThan(1.5));
    expect(t.takeException(), isNull);
  });

  testWidgets('selection: the bar a fixed distance after "n selected", buttons at the right', (t) async {
    await setSize(t, const Size(2600, 900)); // the test font is wide: room for the buttons on one line
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    s.selectAll(true);
    await t.pump();
    final label = t.getRect(find.text('3 selected'));
    final first = t.getRect(find.widgetWithText(OutlinedButton, 'Keep offline'));
    final bar = t.getRect(find
        .byWidgetPredicate((w) => w is Container && w.constraints?.maxWidth == 1 && w.constraints?.maxHeight == 22)
        .first);
    final check = t.getRect(find.byWidgetPredicate((w) => w is SmallCheckbox && w.tristate));
    expect(label.left - check.right, lessThan(16)); // "n selected" stays next to the check box
    // buttons as high as kButtonHeight (the compact density used to take 8 px off)
    expect(t.getSize(find.widgetWithText(OutlinedButton, 'Keep offline')).height, kButtonHeight);
    expect(bar.left - label.right, closeTo(kSelectionBarGap, 1)); // a fixed distance after "n selected"
    expect(first.left, greaterThan(bar.right + kSelectionBarGap)); // then empty space up to the buttons
    expect(t.takeException(), isNull);
  });

  testWidgets('selection: the buttons jump to the next line only when the bar-button space gets below the gap',
      (t) async {
    final s = await makeState();
    double? lastGap;
    for (var w = 2600.0; w > 900; w -= 10) {
      await setSize(t, Size(w, 900));
      await t.pumpWidget(app(s, const HomeScreen()));
      s.selectAll(true);
      await t.pump();
      final bars = find.byWidgetPredicate(
          (x) => x is Container && x.constraints?.maxWidth == 1 && x.constraints?.maxHeight == 22);
      if (bars.evaluate().isEmpty) break; // jumped to the next line
      final bar = t.getRect(bars.first);
      final first = t.getRect(find.widgetWithText(OutlinedButton, 'Keep offline'));
      lastGap = first.left - bar.right;
      expect(t.takeException(), isNull, reason: 'width $w');
    }
    expect(lastGap, isNotNull);
    expect(lastGap!, greaterThanOrEqualTo(kSelectionBarGap - 0.5));
    expect(lastGap, lessThan(kSelectionBarGap + 12)); // it did not jump too early
  });

  testWidgets('settings: on a phone the palette box shows only its colours', (t) async {
    final s = await makeState();
    for (final (w, name) in [(390.0, false), (1366.0, true)]) {
      await setSize(t, Size(w, 844));
      await t.pumpWidget(app(s, const SettingsScreen()));
      await t.pump();
      expect(find.text('Library (petrol and green)'), name ? findsOneWidget : findsNothing, reason: 'width $w');
      expect(find.byType(PaletteSwatch), findsOneWidget);
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('add file on a phone: the buttons centred', (t) async {
    final s = await makeState();
    s.api = FakeApi();
    for (final (w, align) in [(390.0, WrapAlignment.center), (1200.0, WrapAlignment.end)]) {
      await setSize(t, Size(w, 844));
      await t.pumpWidget(app(s, Scaffold(body: ItemFormDialog(item: sampleItem(1)))));
      await t.pump();
      final wrap = t.widget<Wrap>(find.ancestor(of: find.text('Analyze'), matching: find.byType(Wrap)).first);
      expect(wrap.alignment, align, reason: 'width $w');
    }
  });

  testWidgets('number builder headers as high as the main screen ones', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    final main = t.getSize(find.byType(PaneHeader).first).height;
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder())));
    await t.pump();
    for (final e in find.byType(PaneHeader).evaluate()) {
      expect(t.getSize(find.byWidget(e.widget)).height, main);
    }
  });

  testWidgets('phone: search slides to the results, card opens', (t) async {
    await setSize(t, const Size(360, 740));
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    openResultsPage(t.element(find.byType(HomeScreen)));
    await t.pumpAndSettle(const Duration(milliseconds: 50));
    s.toggleItem(1);
    await t.pump(const Duration(milliseconds: 300));
    expect(t.takeException(), isNull);
  });

  for (final lang in ['en', 'es']) {
    for (final size in [const Size(1366, 768), const Size(390, 844)]) {
      testWidgets('search panel folds smoothly and opens with the same button, $lang ${size.width.toInt()}',
          (t) async {
        setUiLang(lang);
        addTearDown(() => setUiLang('en'));
        await setSize(t, size);
        final s = await makeState();
        await t.pumpWidget(app(s, const HomeScreen()));
        await t.pump();
        final collapse = find.byTooltip(tr('Collapse the search panel'));
        final expand = find.byTooltip(tr('Expand the search panel'));
        final clear = find.byTooltip(tr('Clear the search boxes'));
        final help = find.byTooltip(tr('How to search'));
        double bodyHeight() => t.getSize(find.byType(SearchPanel)).height;
        expect(find.byType(SearchBox), findsNWidgets(2));
        expect(clear, findsOneWidget);
        expect(help, findsOneWidget);
        final open = bodyHeight();

        await t.tap(collapse);
        await t.pump();
        await t.pump(const Duration(milliseconds: 100)); // half way: still there, shorter
        expect(find.byType(SearchBox), findsNWidgets(2));
        expect(bodyHeight(), lessThan(open));
        expect(bodyHeight(), greaterThan(30));
        await t.pumpAndSettle();
        expect(find.byType(SearchBox), findsNothing); // only the header
        expect(clear, findsNothing);
        expect(help, findsNothing);
        expect(collapse, findsNothing);
        expect(expand, findsOneWidget); // the same button, the other icon
        expect(find.byIcon(Icons.unfold_more), findsOneWidget);
        expect(bodyHeight(), 30);
        expect(s.prefs.getBool('search_collapsed'), isTrue); // remembered

        await t.tap(find.text(tr('Search panel').toUpperCase())); // the title does nothing now
        await t.pumpAndSettle();
        expect(find.byType(SearchBox), findsNothing);

        await t.tap(expand);
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));
        expect(find.byType(SearchBox), findsNWidgets(2));
        expect(bodyHeight(), lessThan(open));
        await t.pumpAndSettle();
        expect(bodyHeight(), open);
        expect(clear, findsOneWidget);
        expect(help, findsOneWidget);
        expect(collapse, findsOneWidget);
        expect(s.prefs.getBool('search_collapsed'), isFalse);
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('search panel: "reduce motion" folds at once', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: s,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        builder: (context, child) =>
            MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
        home: const HomeScreen(),
      ),
    ));
    await t.pump();
    await t.tap(find.byTooltip('Collapse the search panel'));
    await t.pump();
    expect(find.byType(SearchBox), findsNothing);
    expect(find.byTooltip('Clear the search boxes'), findsNothing);
    await t.tap(find.byTooltip('Expand the search panel'));
    await t.pump();
    expect(find.byType(SearchBox), findsNWidgets(2));
    expect(t.takeException(), isNull);
  });

  testWidgets('search panel starts folded when it was left folded', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    s.searchCollapsed = true;
    await t.pumpWidget(app(s, const HomeScreen()));
    await t.pump();
    expect(find.byType(SearchBox), findsNothing);
    expect(find.byTooltip('Expand the search panel'), findsOneWidget);
  });

  Future<bool> keyboardBackAfterResults(WidgetTester t, List<NavigatorObserver> observers) async {
    await setSize(t, const Size(360, 740));
    final s = await makeState();
    await t.pumpWidget(app(s, const HomeScreen(), observers: observers));
    await t.pump();
    await t.tap(find.byType(EditableText).first); // the cursor (and the keyboard) in "UDC number"
    await t.pump();
    expect(t.widget<EditableText>(find.byType(EditableText).first).focusNode.hasFocus, isTrue);
    openResultsPage(t.element(find.byType(HomeScreen)));
    await t.pumpAndSettle();
    t.state<NavigatorState>(find.byType(Navigator)).pop();
    await t.pumpAndSettle();
    return t.widgetList<EditableText>(find.byType(EditableText)).any((e) => e.focusNode.hasFocus);
  }

  testWidgets('phone: coming back from the results does not bring the keyboard back', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      expect(await keyboardBackAfterResults(t, [KeyboardStaysDown()]), isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('uploads: one file after the other, with the time left; a cancelled one never starts', () async {
    final api = StepUploadApi();
    var now = 0; // the queue's clock, in ms
    final up = Uploads(() => api, clock: () => now);
    Future<void> settle() => Future<void>.delayed(Duration.zero);
    final jobs = up.add([('a.pdf', 'a.pdf', 1000000), ('b.pdf', 'b.pdf', 1000000), ('c.pdf', 'c.pdf', 1000000)]);
    up.cancel(jobs[2]);
    await expectLater(jobs[2].done, throwsA(isA<UploadCancelled>()));
    await settle();
    expect(jobs[0].status, UploadStatus.uploading);
    expect(jobs[1].status, UploadStatus.queued); // waits for the first one
    // 100 KB every 200 ms = 500 KB/s
    for (var i = 1; i <= 6; i++) {
      now += 200;
      api.send(i * 100000);
    }
    final left0 = up.remaining(jobs[0])!; // 400 KB left
    final left1 = up.remaining(jobs[1])!; // 400 KB + its own 1 MB
    expect(left0.inMilliseconds, closeTo(800, 50));
    expect(left1.inMilliseconds, closeTo(2800, 100));
    api.finish();
    expect((await jobs[0].done)['temp_id'], 't-a.pdf');
    await settle();
    expect(jobs[1].status, UploadStatus.uploading);
    up.cancel(jobs[1]); // stopping a file halfway closes its connection
    expect(api.cancelled, isTrue);
    expect(api.started, ['a.pdf', 'b.pdf']); // c.pdf never started
    expect(formatRemaining(const Duration(seconds: 83)), 'about 1 min 20 s');
  });

  testWidgets('phone: touching the tree closes the keyboard', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await setSize(t, const Size(360, 740));
      final s = await makeState();
      await t.pumpWidget(app(s, const HomeScreen()));
      await t.pump();
      await t.tap(find.byType(EditableText).first);
      await t.pump();
      expect(t.widget<EditableText>(find.byType(EditableText).first).focusNode.hasFocus, isTrue);
      await t.drag(find.byType(UdcTreeView), const Offset(0, -80)); // scrolling the tree
      await t.pump();
      expect(t.widgetList<EditableText>(find.byType(EditableText)).any((e) => e.focusNode.hasFocus), isFalse);
      expect(t.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('number builder: clicks and signs', (t) async {
    await setSize(t, const Size(1200, 900));
    final s = await makeState();
    s.udc = sampleTree();
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder())));
    await t.pump();
    Future<void> tapCode(String code) async {
      await t.tap(treeRow(code));
      await t.pump();
    }

    String box() => t.widget<SearchBox>(find.byType(SearchBox).first).controller.text;
    await tapCode('0');
    expect(find.textContaining('00  ', findRichText: true), findsNothing); // a click does not open the class
    await openRow(t, '0');
    await tapCode('00');
    await openRow(t, '00');
    await tapCode('004');
    expect(box(), '004'); // going down replaces
    await openRow(t, '004');
    await tapCode('004.8');
    await t.tap(find.text(':'));
    await t.pump();
    await tapCode('6');
    await openRow(t, '6');
    await tapCode('61');
    expect(box(), '004.8:61');
    await tapCode('(4)');
    await openRow(t, '(4)');
    await tapCode('(46)');
    expect(box(), '004.8:61(46)'); // an auxiliary is added, then refined
    await t.tap(find.byIcon(Icons.backspace_outlined));
    await t.pump();
    expect(box(), '004.8:61');
    expect(t.takeException(), isNull);
  });

  group('Number builder: the cursor decides where a click goes', () {
    String ins(String t, int c, String code) => udcInsertClass(t, c, code).text;
    test('auxiliaries go in the citation order of their term', () {
      expect(ins('622=111', 5, '(075)'), '622(075)=111'); // the cursor inside =111
      expect(ins('622=111', 7, '(075)'), '622(075)=111'); // at the end
      expect(ins('94"19"', 6, '(460)'), '94(460)"19"');
      expect(ins('616', 3, '(460)'), '616(460)');
      expect(ins('61(46)', 6, '(460)'), '61(460)'); // the same table: replaced
      expect(ins('61(460)', 2, '(075)'), '61(460)(075)');
    });
    test('a main class replaces the class of the term at the cursor and keeps its auxiliaries', () {
      final e = udcInsertClass('61(460)"19":53', 1, '62');
      expect(e.text, '62(460)"19":53');
      expect(e.cursor, 2);
      expect(ins('61(460):53', 10, '54'), '61(460):54');
      expect(ins('62', 2, '62-1'), '62-1'); // a special listed under its class: only the special
      expect(ins('621.3', 5, '62-1'), '621.3-1');
      expect(ins('531', 3, '53.08'), '531.08');
    });
    test('signs and empty places', () {
      final a = udcInsertSign('61:62', 2, '+');
      expect((a.text, a.cursor), ('61+:62', 3));
      expect(udcEmptySlot(a.text, a.cursor), isTrue);
      expect(ins(a.text, a.cursor, '63'), '61+63:62');
      expect(udcInsertSign('61+', 3, ':').text, '61:'); // a sign right after another one replaces it
      expect(udcInsertSign('61:62', 5, '[').text, '61:[62');
      expect(udcEmptySlot('61+62', 3), isFalse);
    });
    test('one class per term: another class replaces it, a sign makes room for one more', () {
      expect(ins('561.231.1', 9, '562.1'), '562.1');
      expect(ins('561.231.1', 0, '562.1'), '562.1');
      expect(ins('561.231.1', 4, '562.1'), '562.1');
      expect(ins('561.231.1+', 10, '562.1'), '561.231.1+562.1');
    });
    test('the end of a range is shortened as UDC writes it', () {
      expect(ins('111.1/', 6, '111.8'), '111.1/.8');
      expect(ins('561.231.1/', 10, '561.231.8'), '561.231.1/.8');
      expect(ins('561.231.1/', 10, '561.232'), '561.231.1/561.232'); // no shorter form reads back as 561.232
      expect(ins('52-1/', 5, '52-8'), '52-1/-8');
      expect(ins('1/', 2, '9'), '1/9');
      expect(ins('61:111.1/', 9, '111.8'), '61:111.1/.8');
      expect(udcClickNode('111.1', 5, '/').text, '111.1/'); // a sign node of the tree
    });
    test('remove the part at the cursor; patterns', () {
      expect(udcBackspace('517.2/.3', 8).text, '517.2/');
      expect(udcBackspace('61(460)=134.2', 4).text, '61=134.2');
      expect(udcInsertPattern('811=134.2', 9, '=...-23').text, '811=134.2-23');
      final p = udcInsertPattern('811', 3, '=...-23');
      expect((p.text, p.cursor, p.selectEnd), ('811=...-23', 4, 7));
    });
  });

  group('tree search (core/tree_search.dart)', () {
    final tree = builderTree();
    List<String> find(String q, {Set<String> scope = const {}}) => searchTree(tree, q, 'en', scope: scope).order;
    test('words, exclusions, phrases, OR, in tree order', () {
      expect(find('calculus'), ['517.2', '517.3', '517.9']);
      expect(find('Cálculus -integral'), ['517.2', '517.9']);
      expect(find('"literature in mexico"'), ['821.134.2(720)']);
      final r = searchTree(tree, 'integral | spain', 'en');
      expect(r.order, ['(460)', '517.3']);
      expect([for (var k = 0; k < r.chips.length; k++) '${r.chips[k]} ${r.chipCounts[k]}'], ['integral 1', 'spain 1']);
      expect(r.walk(1), ['(460)']);
      expect(searchTree(tree, 'calculus', 'en').chips, isEmpty); // no OR, no chips
    });
    test('chips for the ORs inside an AND, written as typed', () {
      final r = searchTree(tree, '(Differential OR Integral) -variations', 'en');
      expect(r.chips, ['Differential', 'Integral']);
      expect(r.chipCounts, [1, 1]);
      expect(parseQuery('(Metalurgia OR Química) -aleación*').alternatives.map((x) => x.label()), ['Metalurgia', 'Química']);
      expect(parseQuery('(a OR b) (c OR d) -(e OR f)').alternatives.map((x) => x.label()), ['a', 'b', 'c', 'd']);
    });
    test('AND before OR, parentheses, whole words', () {
      expect(find('differential calculus OR spain'), ['(460)', '517.2']); // (differential AND calculus) OR spain
      expect(find('(differential OR integral) calculus'), ['517.2', '517.3']);
      expect(find('calculus -(differential OR integral)'), ['517.9']);
      expect(find('calcul'), isEmpty); // whole words only
      expect(find('calcul*'), ['517.2', '517.3', '517.9']);
      final r = searchTree(tree, 'differential calculus OR spain', 'en');
      expect(r.chips, ['differential calculus', 'spain']);
      expect(r.chipCounts, [1, 1]);
    });
    test('numbers: by code, through the analyzer', () {
      expect(find('517.2/.3'), ['517.2', '517.3']);
      expect(find('821.134.2(720)'), ['821.134.2(720)']);
      expect(find('59'), ['59', '592', '593', '594', '599']);
      final hit = searchTree(tree, '51', 'en').hits['517']!;
      expect(hit.code, [[0, 2]]);
    });
    test('the funnel limits the search to the subdivisions of the classes chosen', () {
      expect(find('calculus', scope: {'51'}), ['517.2', '517.3', '517.9']);
      expect(find('calculus', scope: {'8'}), isEmpty);
      expect(find('a', scope: {'517'}).every((c) => c.startsWith('517.')), isTrue);
    });
  });

  testWidgets('number builder search: opens only the way to the match it is on, x of N, keys, chips, funnel',
      (t) async {
    await setSize(t, const Size(1366, 900));
    final s = await makeState();
    s.udc = builderTree();
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder())));
    await t.pump();
    final box = find.byType(EditableText).at(1); // the second box: the tree search
    await t.enterText(box, 'calculus');
    await t.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget);
    expect(find.textContaining('Differential calculus', findRichText: true), findsOneWidget);
    expect(find.textContaining('Mathematics', findRichText: true), findsWidgets); // 5 and 51 open: the way down
    expect(find.textContaining('Zoology', findRichText: true), findsOneWidget); // siblings stay visible
    expect(find.textContaining('Spanish literature', findRichText: true), findsNothing); // not filtered, only closed
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();
    expect(find.text('3 of 3'), findsOneWidget); // back from the first: the last

    // OR: one chip per term; the ways visited stay open
    await t.enterText(box, 'integral | spain');
    await t.pumpAndSettle();
    expect(find.text('1 of 2'), findsOneWidget);
    expect(find.textContaining('Iberian Peninsula', findRichText: true), findsOneWidget); // the way to (460)
    expect(find.textContaining('Integral calculus', findRichText: true), findsNothing); // not visited yet
    await t.tap(find.byTooltip('Next match (Enter)'));
    await t.pumpAndSettle();
    expect(find.textContaining('Integral calculus', findRichText: true), findsOneWidget);
    expect(find.textContaining('Iberian Peninsula', findRichText: true), findsOneWidget); // still open
    await t.tap(find.textContaining('spain', findRichText: true).last);
    await t.pumpAndSettle();
    expect(find.text('1 of 1'), findsOneWidget);

    // funnel: choose 8, the search is limited to it
    await t.tap(find.byTooltip('Collapse all'));
    await t.tap(find.byTooltip('Search only inside classes you choose'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Language. Linguistics', findRichText: true));
    await t.tap(find.byTooltip('Done choosing classes'));
    await t.pumpAndSettle();
    await t.enterText(box, 'calculus');
    await t.pumpAndSettle();
    expect(find.text('No matches'), findsOneWidget);
    expect(find.byIcon(Icons.filter_alt), findsWidgets); // the class chosen is marked in the tree
    await t.tap(find.descendant(of: find.byType(SearchBox).at(1), matching: find.byIcon(Icons.close)).first);
    await t.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget); // the whole tree again
    expect(t.takeException(), isNull);
  });

  testWidgets('breakdown: the classes a range goes through, faint; dates and forms after "+"', (t) async {
    await setSize(t, const Size(1366, 768));
    final s = await makeState();
    s.udc = builderTree();
    await t.pumpWidget(app(s, const Scaffold(body: SingleChildScrollView(child: UdcBreakdown('592/599')))));
    await t.pump();
    expect(find.text('593'), findsOneWidget);
    expect(find.text('Mollusca'), findsOneWidget);
    expect(find.text('/599'), findsOneWidget);
    final m = explainUdc(s.udc, '94"19999999"', 'en');
    expect(m.last.message(s.udc, 'en'), startsWith('"19999999": not a valid date'));
    final f = explainUdc(s.udc, '61+(4)', 'en'); // a place: fine
    expect(f.last.status, UdcStatus.exact);
    final g = explainUdc(UdcIndex([...s.udc.byCode.values, node('(075)', null, 'Textbooks', ord: 90)]), '61+(075)', 'en');
    expect(g.last.message(s.udc, 'en'), '(075) after "+" is left without a class; did you mean 61(075)?');
  });

  testWidgets('number builder search: keys after a chip, the funnel keeps the place, one click to type', (t) async {
    await setSize(t, const Size(1366, 900));
    final s = await makeState();
    s.udc = builderTree();
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder())));
    await t.pump();
    final box = find.byType(EditableText).at(1);
    await t.enterText(box, 'calculus OR mathematics');
    await t.pumpAndSettle();
    expect(find.text('1 of 5'), findsOneWidget); // 5, 51, 517.2, 517.3, 517.9
    await t.tap(find.textContaining('calculus  3', findRichText: true)); // the chip
    await t.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown); // the focus is not in the box any more
    await t.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);
    await t.tap(find.textContaining('All  5', findRichText: true));
    await t.pumpAndSettle();
    expect(find.text('4 of 5'), findsOneWidget); // still on 517.3

    // choosing classes with the funnel does not send the walk back to the first match
    await t.tap(find.byTooltip('Search only inside classes you choose'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Analysis', findRichText: true));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Done choosing classes'));
    await t.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget); // 517.2, 517.3, 517.9: still on 517.3

    // one click in the box (its long text cut with "...") is enough to type * and "
    await t.enterText(box, List.filled(30, 'calculus').join(' '));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Collapse all')); // the focus goes out of the box
    await t.pumpAndSettle();
    expect(find.descendant(of: find.byType(SearchBox).at(1), matching: find.byType(Opacity)).evaluate()
        .any((e) => (e.widget as Opacity).opacity == 0), isTrue); // cut: the text drawn with "..." on top
    await t.pumpAndSettle();
    await t.tap(box);
    await t.pump();
    expect(t.widget<EditableText>(box).focusNode.hasFocus, isTrue);
    t.testTextInput.enterText('calc* "integral calculus"');
    await t.pumpAndSettle();
    expect(t.widget<EditableText>(box).controller.text, 'calc* "integral calculus"');
    expect(find.text('1 of 1'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('the class window paints the terms of the search it was opened from', (t) async {
    final s = await makeState();
    await t.pumpWidget(app(
        s,
        Scaffold(
          body: SearchMarks(
            patterns: [for (final x in parseQuery('quimica OR "estado solido"').terms()) x.wordRegExp],
            child: Builder(builder: (context) => richLine(context, 'Química del estado sólido; químicas aparte.')),
          ),
        )));
    await t.pump();
    final rich = t.widget<RichText>(find.byType(RichText).first);
    final painted = <String>[];
    rich.text.visitChildren((span) {
      if (span is TextSpan && span.style?.backgroundColor != null) painted.add(span.text ?? '');
      return true;
    });
    expect(painted, ['Química', 'estado sólido']); // whole words: not "químicas"
  });

  for (final size in [const Size(1366, 900), const Size(390, 844)])
  testWidgets('tree search: the current match is shown even at the end of a long name, ${size.width.toInt()}',
      (t) async {
    await setSize(t, size);
    final s = await makeState();
    s.udc = builderTree();
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder())));
    await t.pump();
    await t.enterText(find.byType(EditableText).at(1), 'zeppelinic');
    await t.pumpAndSettle();
    expect(find.text('1 of 1'), findsOneWidget);
    final row = find.textContaining('…', findRichText: true);
    expect(row, findsOneWidget);
    // the name as usual until almost the end of the row, then "…" and the word found
    final plain = t.widget<RichText>(row).text.toPlainText();
    expect(plain, startsWith(size.width > 1000 ? '517.95  Disarmament. Permanent, durable peace' : '517.95  D'));
    expect(plain, endsWith('… zeppelinic'));
    final painted = <String>[];
    t.widget<RichText>(row).text.visitChildren((span) {
      if (span is TextSpan && span.style?.backgroundColor != null) painted.add(span.text ?? '');
      return true;
    });
    expect(painted, ['zeppelinic']);
    expect(t.takeException(), isNull);
  });

  testWidgets('phone: "x of N" and the arrows on the line of the chips, on the right', (t) async {
    await setSize(t, const Size(390, 844));
    final s = await makeState();
    s.udc = builderTree();
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder())));
    await t.pump();
    await t.enterText(find.byType(EditableText).at(1), 'integral OR spain OR zoology OR mammalia OR mollusca');
    await t.pumpAndSettle();
    final counter = find.text('1 of 5');
    final all = find.textContaining('All  5', findRichText: true);
    expect(t.getTopLeft(counter).dy, closeTo(t.getTopLeft(all).dy, 8)); // the first line of the chips
    expect(t.getTopLeft(counter).dx, greaterThan(t.getTopLeft(all).dx));
    expect(t.getTopRight(find.byTooltip('Next match (Enter)')).dx, closeTo(390 - 10, 4)); // at the right margin
    final box = t.getSize(find.byType(SearchBox).at(1)).width;
    expect(box, closeTo(390 - 20, 1)); // the box keeps the whole width
    expect(t.takeException(), isNull);
  });

  testWidgets('the first time the app opens in the language of the system, if it has it', (t) async {
    addTearDown(t.platformDispatcher.clearLocaleTestValue);
    Future<String> firstStart(Locale system, [Map<String, Object> saved = const {}]) async {
      t.platformDispatcher.localeTestValue = system;
      SharedPreferences.setMockInitialValues(saved);
      setUiLang('en');
      await t.runAsync(AppState().init);
      return uiLang;
    }

    expect(await firstStart(const Locale('es', 'MX')), 'es');
    expect(await firstStart(const Locale('de', 'DE')), 'en'); // not translated: English
    expect(await firstStart(const Locale('es', 'MX'), {'ui_lang': 'en'}), 'en'); // chosen in Settings: kept
    setUiLang('en');
  });

  for (final size in [const Size(1366, 900), const Size(390, 844)])
  testWidgets('search box icons evenly spaced; "x of N" centred with its arrows, ${size.width.toInt()}', (t) async {
    await setSize(t, size);
    final s = await makeState();
    s.udc = builderTree();
    await t.pumpWidget(app(s, const Scaffold(body: UdcBuilder(initial: '61('))));
    await t.pump();
    await t.enterText(find.byType(EditableText).at(1), 'calculus');
    await t.pumpAndSettle();
    // the arrows and "1 of 3" share their centre line
    final mid = t.getCenter(find.text('1 of 3')).dy;
    expect(t.getCenter(find.byIcon(Icons.keyboard_arrow_up)).dy, closeTo(mid, 1));
    expect(t.getCenter(find.byIcon(Icons.keyboard_arrow_down)).dy, closeTo(mid, 1));
    // the funnel and the clear button of the tree search: the same gap between them as to the edge of the box
    final box = find.byType(SearchBox).at(1);
    final funnel = t.getRect(find.descendant(of: box, matching: find.byIcon(Icons.filter_alt_outlined)));
    final clear = t.getRect(find.descendant(of: box, matching: find.byIcon(Icons.clear)));
    final edge = t.getRect(box).right - 1; // inside the border
    expect(clear.left - funnel.right, closeTo(edge - clear.right, 1.5));
    // the number box: the error mark and clear, evenly spaced on a computer; on a phone the mark (not a button)
    // sits closer to the x
    final number = find.byType(SearchBox).first;
    final err = t.getRect(find.descendant(of: number, matching: find.byIcon(Icons.error_outline)));
    final x = t.getRect(find.descendant(of: number, matching: find.byIcon(Icons.clear)));
    final gap = x.left - err.right, edgeGap = t.getRect(number).right - 1 - x.right;
    if (size.width < kWideLayout) {
      expect(gap, lessThan(edgeGap - 3));
    } else {
      expect(gap, closeTo(edgeGap, 1.5));
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('result marks evenly spaced, like the icons of a search box', (t) async {
    await setSize(t, const Size(1366, 900));
    final s = await makeState();
    final j = Map<String, dynamic>.from(sampleItem(1).raw);
    j['udc'] = [
      {'notation': '004.8', 'source': 'ai', 'confirmed': false}
    ];
    await t.pumpWidget(app(s, Scaffold(body: ItemTile(item: Item.fromJson(j)))));
    await t.pump();
    final star = t.getRect(find.byIcon(Icons.auto_awesome));
    final arrow = t.getRect(find.byIcon(Icons.expand_more));
    final edge = t.getRect(find.byType(InkWell).first).right; // the card's visible edge (its margin is outside)
    expect(star.size, arrow.size);
    expect(arrow.left - star.right, closeTo(edge - arrow.right, 1));
    expect(t.takeException(), isNull);
  });
}
