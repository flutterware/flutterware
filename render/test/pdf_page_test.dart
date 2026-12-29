import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutterware_render/flutterware_render.dart';
import 'package:flutterware_render/src/capture.dart';
import 'package:flutterware_render/src/model.dart';
import 'package:flutterware_render/src/pdf_writer.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';

/// What a PDF page carries of a widget's paint pass: its text in the face
/// and at the place Flutter chose, its photos as they were encoded, its
/// translucency, and only as much raster as shows.
final _key = GlobalKey();

const _fonts = '../app/lib/src/utils/fonts/Roboto';

final _faces = {
  300: File('$_fonts/Roboto-Light.ttf').readAsBytesSync(),
  400: File('$_fonts/Roboto-Regular.ttf').readAsBytesSync(),
  500: File('$_fonts/Roboto-Medium.ttf').readAsBytesSync(),
  700: File('$_fonts/Roboto-Bold.ttf').readAsBytesSync(),
};

final _renderFonts = [
  for (var MapEntry(key: weight, value: bytes) in _faces.entries)
    RenderFont(family: 'Roboto', bytes: bytes, weight: weight),
];

Future<void> _loadRoboto(WidgetTester tester) => tester.runAsync(() async {
  var loader = FontLoader('Roboto');
  for (var bytes in _faces.values) {
    loader.addFont(Future.value(bytes.buffer.asByteData()));
  }
  await loader.load();
});

Widget _host(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: Align(
    alignment: Alignment.topLeft,
    child: RepaintBoundary(
      key: _key,
      child: SizedBox(width: 200, height: 100, child: child),
    ),
  ),
);

RenderRepaintBoundary _boundary(WidgetTester tester) =>
    tester.renderObject(find.byKey(_key)) as RenderRepaintBoundary;

/// The document as text: dictionaries and, uncompressed, content streams.
String _text(Uint8List pdf) => latin1.decode(pdf);

int _count(String text, String pattern) =>
    RegExp(pattern).allMatches(text).length;

Uint8List _jpeg() => img.encodeJpg(
  img.Image(width: 64, height: 48)..clear(img.ColorRgb8(200, 120, 90)),
);

void main() {
  test('a run takes the face a browser would pick for its weight', () {
    RenderFont? pick(int weight, {List<int>? weights, bool italic = false}) =>
        matchRenderFont(
          [
            for (var w in weights ?? [200, 300, 400, 500, 700])
              RenderFont(family: 'F', bytes: Uint8List(0), weight: w),
            RenderFont(
              family: 'F',
              bytes: Uint8List(0),
              weight: 400,
              italic: true,
            ),
          ],
          family: 'F',
          weight: weight,
          italic: italic,
        );

    expect(pick(300)!.weight, 300);
    // Light weights look lighter first, bold ones heavier first, and the
    // weights between 400 and 500 look up to 500 first.
    expect(pick(350, weights: [300, 400])!.weight, 300);
    expect(pick(600, weights: [500, 700])!.weight, 700);
    expect(pick(450, weights: [400, 500])!.weight, 500);
    expect(pick(800, weights: [400, 500])!.weight, 500);
    expect(pick(400, italic: true)!.italic, isTrue);
    expect(pick(400)!.italic, isFalse);
    expect(
      matchRenderFont(
        _renderFonts,
        family: 'Other',
        weight: 400,
        italic: false,
      ),
      isNull,
    );
  });

  testWidgets('each run is written in the face of its own weight', (
    tester,
  ) async {
    await _loadRoboto(tester);
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            for (var weight in [
              FontWeight.w300,
              FontWeight.w400,
              FontWeight.w500,
              FontWeight.w700,
            ])
              Text(
                'Weight',
                style: TextStyle(fontFamily: 'Roboto', fontWeight: weight),
              ),
          ],
        ),
      ),
    );
    await tester.runAsync(() async {
      var doc = PdfDocument(compress: false);
      await capturePdfPage(doc, _boundary(tester), fonts: _renderFonts);
      var text = _text(await doc.save());
      for (var face in ['Light', 'Regular', 'Medium', 'Bold']) {
        expect(text, matches(RegExp('/BaseFont\\s*/Roboto-$face\\b')));
      }
    });
  });

  testWidgets('the pages of one document share their fonts and are '
      'scaled to their format', (tester) async {
    await _loadRoboto(tester);
    await tester.pumpWidget(
      _host(const Text('Page', style: TextStyle(fontFamily: 'Roboto'))),
    );
    await tester.runAsync(() async {
      Future<String> document(int pages) async {
        var doc = PdfDocument(compress: false);
        for (var i = 0; i < pages; i++) {
          await capturePdfPage(
            doc,
            _boundary(tester),
            fonts: _renderFonts,
            pageFormat: PdfPageFormat.a4,
          );
        }
        return _text(await doc.save());
      }

      var one = await document(1);
      var two = await document(2);
      expect(_count(two, r'/Type\s*/Page\b'), 2);
      expect(_count(two, '/FontFile2'), _count(one, '/FontFile2'));
      expect(two, matches(RegExp(r'/MediaBox\s*\[0 0 595\.27')));
    });
  });

  testWidgets('a JPEG goes in as its own bytes, once for every page that '
      'shows it', (tester) async {
    var jpeg = _jpeg();
    await tester.runAsync(() async {
      var doc = PdfDocument(compress: false);
      for (var i = 0; i < 2; i++) {
        var warnings = await captureWidgetPdfPage(
          doc,
          Image(image: EncodedMemoryImage(jpeg), fit: BoxFit.cover),
          size: const Size(64, 48),
        );
        expect(warnings, isEmpty);
      }
      var pdf = await doc.save();
      expect(_count(_text(pdf), '/DCTDecode'), 1);
      expect(_indexOf(pdf, jpeg), isNonNegative);
    });
  });

  testWidgets('an image still loading is waited for', (tester) async {
    var png = img.encodePng(
      img.Image(width: 8, height: 8)..clear(img.ColorRgb8(10, 200, 10)),
    );
    await tester.runAsync(() async {
      var result = await captureWidgetPdf(
        Image(image: MemoryImage(png)),
        size: const Size(8, 8),
      );
      expect(result.warnings, isEmpty);
      expect(_text(result.bytes), matches(RegExp(r'/Subtype\s*/Image')));
    });
  });

  testWidgets('a translucent colour keeps its alpha', (tester) async {
    await tester.pumpWidget(
      _host(
        Container(
          margin: const EdgeInsets.all(20),
          color: const Color.fromRGBO(255, 0, 0, 0.5),
        ),
      ),
    );
    await tester.runAsync(() async {
      var doc = PdfDocument(compress: false);
      await capturePdfPage(doc, _boundary(tester));
      expect(_text(await doc.save()), matches(RegExp(r'/ca\s*0\.5\b')));
    });
  });

  testWidgets('a translucent picture keeps its colours', (tester) async {
    // Half see-through orange: were its colours already darkened by its
    // transparency, the page would apply that twice.
    var picture = await tester.runAsync(() async {
      var recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 8, 8),
        Paint()..color = const Color.fromRGBO(255, 128, 0, 0.5),
      );
      return recorder.endRecording().toImage(8, 8);
    });
    await tester.pumpWidget(_host(RawImage(image: picture)));
    await tester.runAsync(() async {
      var recording = captureVector(_boundary(tester));
      await recording.encodeImages(png: false);
      var pixel = recording.imageRgba.values.single.sublist(0, 4);
      expect(pixel, [255, closeTo(128, 1), 0, closeTo(128, 1)]);
    });
  });

  testWidgets('a translucent layer is one transparency group, so its '
      'shapes do not darken where they overlap', (tester) async {
    await tester.pumpWidget(
      _host(
        const Opacity(
          opacity: 0.5,
          child: Stack(
            children: [
              Positioned(
                left: 10,
                top: 10,
                width: 60,
                height: 60,
                child: ColoredBox(color: Colors.red),
              ),
              Positioned(
                left: 40,
                top: 40,
                width: 60,
                height: 60,
                child: ColoredBox(color: Colors.red),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      var doc = PdfDocument(compress: false);
      await capturePdfPage(doc, _boundary(tester));
      var text = _text(await doc.save());
      expect(
        _count(text, r'/Subtype\s*/Form/'),
        1,
        reason: 'one form for the layer',
      );
      expect(
        text,
        matches(RegExp(r'/Form.*/Group\s*<<[^>]*/S\s*/Transparency')),
      );
      expect(text, matches(RegExp(r'/X\d+ Do')));
      // The page names the group the way its content stream calls it.
      expect(text, matches(RegExp(r'/XObject\s*<<\s*/X\d+ \d+ 0 R')));
    });
  });

  testWidgets('a pill keeps its curves within its box', (tester) async {
    await tester.pumpWidget(
      _host(
        Padding(
          padding: const EdgeInsets.fromLTRB(50, 40, 50, 40),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.blue,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      var doc = PdfDocument(compress: false);
      await capturePdfPage(doc, _boundary(tester));
      var text = _text(await doc.save());
      var curves = RegExp(
        r'(-?[\d.]+) (-?[\d.]+) (-?[\d.]+) (-?[\d.]+) (-?[\d.]+) (-?[\d.]+) c\b',
      ).allMatches(text).toList();
      expect(curves, isNotEmpty);
      for (var curve in curves) {
        for (var i = 1; i <= 6; i += 2) {
          var x = double.parse(curve[i]!);
          var y = double.parse(curve[i + 1]!);
          expect(x, inInclusiveRange(50, 150));
          expect(y, inInclusiveRange(40, 60));
        }
      }
    });
  });

  testWidgets('an effect seen through a small clip is rendered at the size '
      'it shows, and stored as a JPEG when opaque', (tester) async {
    await tester.pumpWidget(
      _host(
        Align(
          alignment: Alignment.topLeft,
          child: ClipRect(
            child: SizedBox(
              width: 50,
              height: 50,
              child: OverflowBox(
                alignment: Alignment.topLeft,
                maxWidth: 1000,
                maxHeight: 1000,
                child: ColorFiltered(
                  colorFilter: const ColorFilter.matrix([
                    0.3, 0.6, 0.1, 0, 0, //
                    0.3, 0.6, 0.1, 0, 0, //
                    0.3, 0.6, 0.1, 0, 0, //
                    0, 0, 0, 1, 0,
                  ]),
                  child: Container(
                    width: 1000,
                    height: 1000,
                    color: Colors.orange,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    var boundary = _boundary(tester);
    await tester.runAsync(() async {
      var recording = captureVector(boundary);
      await recording.rasterizeUnsupported();
      var patch = recording.rasterRects.values.single;
      expect(patch.width, lessThanOrEqualTo(50));
      expect(patch.height, lessThanOrEqualTo(50));

      var doc = PdfDocument(compress: false);
      await capturePdfPage(doc, boundary);
      var text = _text(await doc.save());
      expect(text, contains('/DCTDecode'));
      expect(text, isNot(contains('/SMask')));
    });
  });

  testWidgets('text is placed where Flutter placed each character, kerning '
      'included', (tester) async {
    await _loadRoboto(tester);
    await tester.pumpWidget(
      _host(
        const Text(
          'AVAVAVAV',
          style: TextStyle(fontFamily: 'Roboto', fontSize: 30),
        ),
      ),
    );
    var recording = captureVector(_boundary(tester));
    var run = recording.ops.whereType<VgDrawText>().single.runs.single;
    var font = PdfTtfFont(PdfDocument(), _faces[400]!.buffer.asByteData());
    var chunks = placedChunks(font, run);
    // The font's own advances ignore the kerning between A and V: the run
    // is cut there, and every piece starts where Flutter put it.
    expect(chunks.length, greaterThan(1));
    var starts = {for (var cluster in run.clusters!) cluster.x};
    for (var (x, _) in chunks) {
      expect(starts, contains(x));
    }
    expect(chunks.map((c) => c.$2).join(), run.text);
  });
}

int _indexOf(Uint8List haystack, Uint8List needle) {
  outer:
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}
