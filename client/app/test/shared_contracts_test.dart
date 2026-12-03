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
        final got = parseQuery(k['query'] as String, exact: k['exact'] as bool).toJson();
        expect(got, {'groups': k['groups'], 'excluded': k['excluded']}, reason: k['query'] as String);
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
      final isbn = parseQuery('978-84-291-4340-9').groups[0][0].regExp;
      expect(isbn.hasMatch('isbn 9788429143409'), isTrue);
      expect(isbn.hasMatch('978 84 291 4340 9'), isTrue);
      final wild = parseQuery('electr*').groups[0][0].regExp;
      expect(wild.hasMatch('electronica'), isTrue);
      expect(wild.firstMatch('electrónica')?.group(0), 'electrónica'); // * takes every letter, as Python's \w
      expect(wild.firstMatch('electr-ica')?.group(0), 'electr');
      final whole = parseQuery('red', exact: true).groups[0][0].regExp;
      expect(whole.hasMatch('una red neuronal'), isTrue);
      expect(whole.hasMatch('redes'), isFalse);
      expect(whole.hasMatch('añored'), isFalse); // ñ is a letter (Python's \w), not a word boundary
      final phrase = parseQuery('"redes neuronales"').groups[0][0].regExp;
      expect(phrase.hasMatch('redes   neuronales'), isTrue);
      expect(parseQuery('a.b (c) [d]').groups.map((g) => g[0].regExp.hasMatch('a.b (c) [d]')), everyElement(isTrue));
    });
  });
}
