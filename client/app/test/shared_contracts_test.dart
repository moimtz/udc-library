// The app's ports of udc_core against the cases shared with Python (shared/contracts/*.json): the UDC analyzer
// (core/udc_notation.dart) and the query parser with its folding (core/query.dart). The syntax cases are in
// ui_test.dart.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:udc_library/core/query.dart';
import 'package:udc_library/core/udc_notation.dart';

/// A file of shared/contracts (the repository root is a few folders up: client/app or client/build).
Map<String, dynamic> contract(String name) {
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    final f = File('${dir.path}/shared/contracts/$name');
    if (f.existsSync()) return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    dir = dir.parent;
  }
  throw StateError('shared/contracts/$name not found');
}

void main() {
  group('UDC analyzer (shared/contracts/udc_analysis_cases.json)', () {
    final c = contract('udc_analysis_cases.json');
    final tree = (c['tree'] as List).cast<String>().toSet();
    final cancelled = {
      for (final e in (c['cancelled'] as Map<String, dynamic>).entries)
        e.key: UdcCancelInfo((e.value['year'] as num?)?.toInt(), (e.value['replaced_by'] as List).cast<String>())
    };
    final cases = (c['cases'] as List).cast<Map<String, dynamic>>();

    test('the parts of every case', () {
      for (final k in cases) {
        final got = [for (final p in analyzeUdc(k['text'] as String, tree.contains, cancelled: cancelled)) p.toJson()];
        expect(got, k['parts'], reason: k['text'] as String);
      }
    });

    test('the tree nodes of every case', () {
      for (final k in cases) {
        expect(udcNodesFor(k['text'] as String, tree.contains), k['nodes'], reason: k['text'] as String);
      }
    });

    test('the same version of the nodes as Python', () {
      expect(c['nodes_version'], kUdcNodesVersion);
    });

    test('every code of the tree is itself', () {
      for (final code in tree.difference({'+', '/', ':', '::', '[]', '*', 'A/Z'})) {
        final parts = analyzeUdc(code, tree.contains);
        expect([for (final p in parts) '${p.code} ${p.status.name}'], ['$code exact'], reason: code);
      }
    });

    test('points every three digits', () {
      for (final good in ['5', '51', '517', '517.2', '821.134.2', '004.8', '53.08', '025.4.01', '0.021.2', '621.039']) {
        expect(udcPointsOk(good), isTrue, reason: good);
      }
      for (final bad in ['5.1888888', '51.7', '5171', '517.', '517..2', '821.1342']) {
        expect(udcPointsOk(bad), isFalse, reason: bad);
      }
    });

    test('ranges are completed without the tree', () {
      expect([for (final p in lexUdc('517.2/.3')) p.value], ['517.2', '/', '517.3']);
      expect(lexUdc('622.341.1/.2').last.value, '622.341.2');
    });
  });

  group('query parser (shared/contracts/query_cases.json)', () {
    final c = contract('query_cases.json');

    test('every query is read as in Python', () {
      for (final k in (c['parse'] as List).cast<Map<String, dynamic>>()) {
        final q = parseQuery(k['query'] as String, exact: k['exact'] as bool);
        expect(q.toJson(), k['expr'], reason: k['query'] as String);
        expect(q.describe(), k['describe'], reason: k['query'] as String);
      }
    });

    test('the alternatives of the ORs (the chips) are those of Python', () {
      for (final k in (c['alternatives'] as List).cast<Map<String, dynamic>>()) {
        final q = parseQuery(k['query'] as String, exact: k['exact'] as bool);
        expect([for (final a in q.alternatives) a.describe()], k['alternatives'], reason: k['query'] as String);
      }
    });

    test('fold gives the same text, of the same length', () {
      for (final k in (c['fold'] as List).cast<Map<String, dynamic>>()) {
        final text = k['text'] as String;
        expect(foldText(text), k['folded'], reason: text);
        expect(foldText(text).length, text.length, reason: text);
      }
    });

    test('the patterns of the terms', () {
      QueryTerm one(String q, {bool exact = false}) => parseQuery(q, exact: exact).terms().single;
      final isbn = one('978-84-291-4340-9').regExp;
      expect(isbn.hasMatch('isbn 9788429143409'), isTrue);
      expect(isbn.hasMatch('978 84 291 4340 9'), isTrue);
      final wild = one('electr*').regExp;
      expect(wild.hasMatch('electronica'), isTrue);
      expect(wild.firstMatch('electrónica')?.group(0), 'electrónica'); // * takes every letter, as Python's \w
      expect(wild.firstMatch('electr-ica')?.group(0), 'electr');
      final whole = one('red', exact: true).regExp;
      expect(whole.hasMatch('una red neuronal'), isTrue);
      expect(whole.hasMatch('redes'), isFalse);
      expect(whole.hasMatch('añored'), isFalse); // ñ is a letter (Python's \w), not a word boundary
      final phrase = one('"redes neuronales"').regExp;
      expect(phrase.hasMatch('redes   neuronales'), isTrue);
      expect(parseQuery('a.b [d]').terms().map((t) => t.regExp.hasMatch('a.b [d]')), everyElement(isTrue));
      // whole words (the tree): chemist is not chemistry; chemist* is
      expect(one('chemist').wordRegExp.hasMatch('chemistry'), isFalse);
      expect(one('chemist').wordRegExp.hasMatch('the chemist'), isTrue);
      expect(one('chemist*').wordRegExp.hasMatch('chemistry'), isTrue);
      expect(one('quimica').wordRegExp.hasMatch(foldText('Química analítica')), isTrue);
    });

    test('the logic: NOT, then AND, then OR', () {
      bool has(String q, Set<String> words) => parseQuery(q).evaluate((t) => words.contains(t.text));
      expect(has('metallurgy AND process OR chip', {'chip'}), isTrue);
      expect(has('metallurgy AND process OR chip', {'metallurgy'}), isFalse);
      expect(has('metallurgy (process OR chip)', {'metallurgy', 'chip'}), isTrue);
      expect(has('-(a OR b) c', {'a', 'c'}), isFalse);
      expect(parseQuery('a b OR c').alternatives.map((x) => x.describe()), ['a b', 'c']);
    });
  });
}
