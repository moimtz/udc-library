// Draws the app icon from the login screen's symbol (Icons.local_library_outlined in the primary colour of
// the default palette) into client/app/assets/icon:
//   app_icon.png             1024 px, the symbol on a white rounded square (Windows, older Android)
//   app_icon_foreground.png  1024 px, the symbol alone, inside Android's safe zone (adaptive icon; the
//                            white background is adaptive_icon_background in pubspec.yaml)
// client/setup.ps1 then turns them into the .ico and the Android icons (flutter_launcher_icons).
//
// Only needed when the icon changes. It runs as a test, because it uses Flutter to draw:
//   cd client\build
//   copy ..\app\tool\make_icon.dart test\make_icon_test.dart
//   flutter test test\make_icon_test.dart
//   (then run client\setup.ps1 again)
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _primary = Color(0xFF2F5D62); // theme.dart, defaultPalette (Library): primary
const _size = 1024.0;

/// The Material icon font from the Flutter SDK (in tests, icons are drawn as boxes unless it is loaded).
Future<void> _loadIconFont() async {
  // flutter_tester.exe lives in <flutter>/bin/cache/artifacts/engine/<platform>/
  final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
  final font = File('${artifacts.path}/material_fonts/MaterialIcons-Regular.otf');
  final loader = FontLoader('MaterialIcons')..addFont(font.readAsBytes().then((b) => ByteData.sublistView(b)));
  await loader.load();
}

Future<void> _save(WidgetTester t, Widget picture, String name) async {
  final key = GlobalKey();
  await t.pumpWidget(Directionality(
    textDirection: TextDirection.ltr,
    child: Center(child: RepaintBoundary(key: key, child: SizedBox.square(dimension: _size, child: picture))),
  ));
  await t.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory('../app/assets/icon')..createSync(recursive: true);
    File('${dir.path}/$name').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

void main() {
  testWidgets('draw the app icon', (t) async {
    t.view.physicalSize = const Size(_size, _size);
    t.view.devicePixelRatio = 1;
    await t.runAsync(_loadIconFont);
    await _save(
      t,
      Container(
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(_size * 0.22)),
        alignment: Alignment.center,
        child: const Icon(Icons.local_library_outlined, size: _size * 0.72, color: _primary),
      ),
      'app_icon.png',
    );
    // Android crops the adaptive icon to a circle or a squircle: the symbol stays within the middle 60 %
    await _save(
      t,
      const Center(child: Icon(Icons.local_library_outlined, size: _size * 0.56, color: _primary)),
      'app_icon_foreground.png',
    );
  });
}
