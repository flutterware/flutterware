import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
// package:pdf draws form XObjects and writes transparency groups, but does
// not export the classes: a translucent layer needs both.
// ignore: implementation_imports
import 'package:pdf/src/pdf/format/array.dart' show PdfArray;
// ignore: implementation_imports
import 'package:pdf/src/pdf/format/dict.dart' show PdfDict;
// ignore: implementation_imports
import 'package:pdf/src/pdf/obj/formxobject.dart' show PdfFormXObject;
// ignore: implementation_imports
import 'package:pdf/src/pdf/obj/graphic_stream.dart' show PdfGraphicStream;
import 'package:vector_math/vector_math_64.dart' show Matrix4;

import 'encoded_images.dart';
import 'glyph_outlines.dart';
import 'model.dart';

/// Replays a [VgRecording] into a single-page PDF via package:pdf's low-level
/// graphics API. Text is real text: the TTFs are embedded and each run is a
/// `drawString` at its measured baseline.
Future<Uint8List> writePdf(
  VgRecording rec,
  Size size,
  List<RenderFont> fonts, {
  CaptureOptions? options,
  List<RenderWarning>? warnings,
}) async {
  var doc = PdfDocument();
  writePdfPage(doc, rec, size, fonts, options: options, warnings: warnings);
  return doc.save();
}

/// What the pages of one document share: each font embedded once, each
/// encoded image stored once.
class _DocumentResources {
  final fonts = <RenderFont, PdfTtfFont?>{};
  final encoded = <Uint8List, PdfImage>{};

  /// Pixel images by a digest of their pixels: the same patch on two pages,
  /// such as one picture behind the same filter, is stored once.
  final pixels = <String, PdfImage>{};

  static final _byDocument = Expando<_DocumentResources>();

  static _DocumentResources of(PdfDocument doc) =>
      _byDocument[doc] ??= _DocumentResources();
}

/// Replays a [VgRecording] as a new page of [doc], after the pages it has.
///
/// The recording is [size] logical pixels; the page is [pageFormat], and the
/// content is scaled to fit it, centred. Without [pageFormat], one logical
/// pixel is one point. Fonts and encoded images already in [doc] are reused.
///
/// The op stream is in Flutter coordinates (y down); PDF is y up. One global
/// flip on the CTM maps all geometry, and the two op kinds that would come
/// out mirrored under it — glyphs and images — each un-flip locally.
void writePdfPage(
  PdfDocument doc,
  VgRecording rec,
  Size size,
  List<RenderFont> fonts, {
  PdfPageFormat? pageFormat,
  CaptureOptions? options,
  List<RenderWarning>? warnings,
}) {
  var opts = options ?? CaptureOptions();
  var warningSink = warnings ?? [];
  var format = pageFormat ?? PdfPageFormat(size.width, size.height);
  var page = PdfPage(doc, pageFormat: format);
  var g = page.getGraphics();
  var resources = _DocumentResources.of(doc);

  PdfTtfFont? embedded(RenderFont face) =>
      resources.fonts.putIfAbsent(face, () {
        try {
          return PdfTtfFont(doc, face.bytes.buffer.asByteData());
        } catch (e) {
          // A face the parser cannot take (e.g. CFF-flavored OTF) loses its
          // runs to the fallback font rather than the whole export.
          return null;
        }
      });

  PdfTtfFont? fontFor(TextRun run) {
    var best = matchRenderFont(
      fonts,
      family: run.fontFamily,
      weight: run.fontWeight.value,
      italic: run.fontStyle == FontStyle.italic,
    );
    if (best != null) {
      if (embedded(best) case var font?) return font;
    }
    for (var face in fonts) {
      if (face.weight == 400 && !face.italic) {
        if (embedded(face) case var font?) return font;
      }
    }
    return null;
  }

  PdfColor color(Color c) => PdfColor(c.r, c.g, c.b, c.a);

  // Base-14 faces for TextPolicy.systemFont: nothing embedded, the viewer's
  // own Helvetica renders the string.
  var base14 = <String, PdfFont>{};
  PdfFont helveticaFor(TextRun run) {
    var bold = run.fontWeight.value >= FontWeight.w600.value;
    var italic = run.fontStyle == FontStyle.italic;
    return base14.putIfAbsent('$bold-$italic', () {
      if (bold && italic) return PdfFont.helveticaBoldOblique(doc);
      if (bold) return PdfFont.helveticaBold(doc);
      if (italic) return PdfFont.helveticaOblique(doc);
      return PdfFont.helvetica(doc);
    });
  }

  /// An opaque image is stored as a JPEG, at [jpegQuality]; one with
  /// transparency keeps every pixel, losslessly.
  PdfImage pixelImage(Uint8List rgba, int width, int height) {
    var digest = '${sha1.convert(rgba)}-$width';
    return resources.pixels.putIfAbsent(digest, () {
      if (_isOpaque(rgba)) {
        var jpeg = img.encodeJpg(
          img.Image.fromBytes(
            width: width,
            height: height,
            bytes: rgba.buffer,
            bytesOffset: rgba.offsetInBytes,
            numChannels: 4,
          ),
          quality: jpegQuality,
        );
        return PdfImage.jpeg(doc, image: jpeg);
      }
      return PdfImage(doc, image: rgba, width: width, height: height);
    });
  }

  // The opacity layers around an op multiply, where PDF's own opacity
  // replaces the one before it: each draw sets the product itself.
  var layerOpacity = 1.0;
  var savedOpacities = <double>[];
  void pushOpacity(double factor) {
    savedOpacities.add(layerOpacity);
    layerOpacity *= factor;
  }

  void popOpacity() {
    if (savedOpacities.isNotEmpty) layerOpacity = savedOpacities.removeLast();
  }

  /// Opens a context drawing at [alpha] within the layers' opacity, when
  /// that is less than opaque. True when one was opened, to restore.
  bool openAlpha(double alpha) {
    var effective = alpha * layerOpacity;
    if (effective >= 1) return false;
    g.saveContext();
    g.setGraphicState(
      PdfGraphicState(fillOpacity: effective, strokeOpacity: effective),
    );
    return true;
  }

  var rasterImages = <int, PdfImage>{};
  bool drawRaster(int? rasterId, {BlendMode? blend}) {
    if (rasterId == null) return false;
    var bounds = rec.rasterRects[rasterId];
    var image = rec.images[rasterId];
    var rgba = rec.imageRgba[rasterId];
    if (bounds == null || image == null || rgba == null) return false;
    var pdfImage = rasterImages.putIfAbsent(
      rasterId,
      () => pixelImage(rgba, image.width, image.height),
    );
    g.saveContext();
    if (layerOpacity < 1) {
      g.setGraphicState(PdfGraphicState(opacity: layerOpacity));
    }
    if (documentBlendModes.containsKey(blend)) {
      // PDF spells the modes it shares with Flutter the way Flutter does.
      g.setGraphicState(
        PdfGraphicState(blendMode: PdfBlendMode.values.byName(blend!.name)),
      );
    }
    g.setTransform(
      Matrix4.translationValues(bounds.left, bounds.bottom, 0)
        ..multiply(Matrix4.diagonal3Values(1, -1, 1)),
    );
    g.drawImage(pdfImage, 0, 0, bounds.width, bounds.height);
    g.restoreContext();
    return true;
  }

  /// Applies the unsupported-op policy to a shader the capture could not
  /// see through. True when the op is fully dealt with; false to draw the
  /// flat-color stand-in.
  bool tookUnsupported(VgPaint paint, int? rasterId) {
    if (!paint.hadUnresolvedShader) return false;
    return switch (opts.unsupported) {
      UnsupportedPolicy.rasterize => drawRaster(rasterId),
      UnsupportedPolicy.flatten => false,
      UnsupportedPolicy.skip => true,
    };
  }

  var glyphSources = <RenderFont, GlyphSource?>{};

  /// Draws a run as glyph outlines read from the font file — the road for
  /// text the embedded-font machinery cannot take (CFF faces, unencodable
  /// code points). Geometry is in Flutter coordinates like every other op;
  /// the global flip maps it, so unlike drawString no local transform is
  /// needed.
  bool drawRunAsOutlines(TextRun run) {
    var clusters = run.clusters;
    if (clusters == null) return false;
    var source = glyphSourceForRun(fonts, run, glyphSources);
    if (source == null) return false;
    var scale = run.fontSize / source.unitsPerEm;
    var drewAnything = false;
    var opened = openAlpha(run.color.a);
    for (var cluster in clusters) {
      var outline = source.outlineForChar(cluster.text.runes.first);
      if (outline == null) return false;
      for (var contour in outline) {
        double px(double v) => cluster.x + v * scale;
        double py(double v) => run.baseline - v * scale;
        var x = px(contour.start.dx);
        var y = py(contour.start.dy);
        g.moveTo(x, y);
        for (var segment in contour.segments) {
          switch (segment) {
            case GlyphLine(:var to):
              x = px(to.dx);
              y = py(to.dy);
              g.lineTo(x, y);
            case GlyphQuad(:var control, :var to):
              // PDF has no quadratics; elevate to a cubic.
              var cx = px(control.dx), cy = py(control.dy);
              var tx = px(to.dx), ty = py(to.dy);
              g.curveTo(
                x + 2 / 3 * (cx - x),
                y + 2 / 3 * (cy - y),
                tx + 2 / 3 * (cx - tx),
                ty + 2 / 3 * (cy - ty),
                tx,
                ty,
              );
              x = tx;
              y = ty;
            case GlyphCubic(:var control1, :var control2, :var to):
              x = px(to.dx);
              y = py(to.dy);
              g.curveTo(
                px(control1.dx),
                py(control1.dy),
                px(control2.dx),
                py(control2.dy),
                x,
                y,
              );
          }
        }
        g.closePath();
        drewAnything = true;
      }
    }
    if (drewAnything) {
      g.setFillColor(color(run.color));
      g.fillPath();
    }
    if (opened) g.restoreContext();
    return true;
  }

  void emitPath(VgPathData path) {
    for (var contour in path.contours) {
      if (contour.points.isEmpty) continue;
      g.moveTo(contour.points.first.dx, contour.points.first.dy);
      for (var point in contour.points.skip(1)) {
        g.lineTo(point.dx, point.dy);
      }
      if (contour.closed) g.closePath();
    }
  }

  void emitRRect(RRect rrect) {
    // Radii larger than the box are scaled down together, as Flutter draws
    // them: a pill's radius is often given as 999.
    var r = rrect.scaleRadii();
    const k = 0.5522847498;
    g.moveTo(r.left + r.tlRadiusX, r.top);
    g.lineTo(r.right - r.trRadiusX, r.top);
    g.curveTo(
      r.right - r.trRadiusX * (1 - k),
      r.top,
      r.right,
      r.top + r.trRadiusY * (1 - k),
      r.right,
      r.top + r.trRadiusY,
    );
    g.lineTo(r.right, r.bottom - r.brRadiusY);
    g.curveTo(
      r.right,
      r.bottom - r.brRadiusY * (1 - k),
      r.right - r.brRadiusX * (1 - k),
      r.bottom,
      r.right - r.brRadiusX,
      r.bottom,
    );
    g.lineTo(r.left + r.blRadiusX, r.bottom);
    g.curveTo(
      r.left + r.blRadiusX * (1 - k),
      r.bottom,
      r.left,
      r.bottom - r.blRadiusY * (1 - k),
      r.left,
      r.bottom - r.blRadiusY,
    );
    g.lineTo(r.left, r.top + r.tlRadiusY);
    g.curveTo(
      r.left,
      r.top + r.tlRadiusY * (1 - k),
      r.left + r.tlRadiusX * (1 - k),
      r.top,
      r.left + r.tlRadiusX,
      r.top,
    );
    g.closePath();
  }

  void finish(VgPaint p, {bool evenOdd = false}) {
    if (p.style == PaintingStyle.fill) {
      // PDF has no per-path gradient fill op at this API level without a
      // shading pattern; the spike fills with the mean gradient color.
      var c = p.gradient != null ? _average(p.gradient!.colors) : p.color;
      g.setFillColor(color(c));
      g.fillPath(evenOdd: evenOdd);
    } else {
      g.setStrokeColor(color(p.color));
      g.setLineWidth(p.strokeWidth);
      g.setLineCap(switch (p.strokeCap) {
        StrokeCap.butt => PdfLineCap.butt,
        StrokeCap.round => PdfLineCap.round,
        StrokeCap.square => PdfLineCap.square,
      });
      g.setLineJoin(switch (p.strokeJoin) {
        StrokeJoin.miter => PdfLineJoin.miter,
        StrokeJoin.round => PdfLineJoin.round,
        StrokeJoin.bevel => PdfLineJoin.bevel,
      });
      g.strokePath();
    }
  }

  /// Emits a shape's path with [emit] and paints it, at its paint's alpha.
  void paintShape(VgPaint p, void Function() emit, {bool evenOdd = false}) {
    var alpha = p.style == PaintingStyle.fill && p.gradient != null
        ? _average(p.gradient!.colors).a
        : p.color.a;
    var opened = openAlpha(alpha);
    emit();
    finish(p, evenOdd: evenOdd);
    if (opened) g.restoreContext();
  }

  /// A JPEG the image was decoded from goes in as it is; any other image as
  /// its pixels.
  PdfImage? imageFor(int imageId, Image image) {
    if (encodedImages.bytesOf(image) case var bytes?) {
      return resources.encoded.putIfAbsent(
        bytes,
        () => PdfImage.jpeg(doc, image: bytes),
      );
    }
    var rgba = rec.imageRgba[imageId];
    if (rgba == null) return null;
    return pixelImage(rgba, image.width, image.height);
  }

  var scale = math.min(format.width / size.width, format.height / size.height);
  g.saveContext();
  g.setTransform(
    Matrix4.translationValues(
      (format.width - size.width * scale) / 2,
      format.height - (format.height - size.height * scale) / 2,
      0,
    )..multiply(Matrix4.diagonal3Values(scale, -scale, 1)),
  );

  // Per open save, the transparency group it opened, if it opened one.
  var saves =
      <
        ({
          PdfGraphics parent,
          PdfGraphicStream parentStream,
          _TransparencyGroup group,
          double opacity,
        })?
      >[];
  PdfGraphicStream stream = page;

  // An effect span whose patch is placed — or that the policy leaves out —
  // must not also paint its child ops; skipDepth swallows the span.
  var skipDepth = 0;
  for (var op in rec.ops) {
    if (skipDepth > 0) {
      if (op is VgBeginEffect) skipDepth++;
      if (op is VgEndEffect) skipDepth--;
      continue;
    }
    switch (op) {
      case VgBeginEffect begin:
        if (begin.clippedOut ||
            opts.unsupported == UnsupportedPolicy.skip ||
            (opts.unsupported == UnsupportedPolicy.rasterize &&
                drawRaster(begin.rasterId, blend: begin.documentBlend))) {
          skipDepth = 1;
          break;
        }
        // Otherwise the effect is dropped and its child paints plain,
        // flagged by the warnings channel — in a context of its own, since a
        // layer's child may transform without a save of its own, and keeping
        // a layer's opacity, which needs no patch.
        g.saveContext();
        pushOpacity(begin.kind == VgEffectKind.layer ? begin.opacity : 1);
      case VgEndEffect():
        g.restoreContext();
        popOpacity();
      case VgSave():
        g.saveContext();
        pushOpacity(1);
        saves.add(null);
      case VgSaveLayer(:var opacity) when opacity < 1:
        // A translucent layer is one transparency group, drawn at the
        // layer's opacity once its content is complete: where two of its
        // shapes overlap, they do not darken each other.
        var group = _TransparencyGroup(doc);
        saves.add((
          parent: g,
          parentStream: stream,
          group: group,
          opacity: opacity,
        ));
        pushOpacity(1);
        g = PdfGraphics(group, group.buf);
        stream = group;
      case VgSaveLayer():
        g.saveContext();
        pushOpacity(1);
        saves.add(null);
      case VgRestore():
        popOpacity();
        var closed = saves.isEmpty ? null : saves.removeLast();
        if (closed == null) {
          g.restoreContext();
          break;
        }
        g = closed.parent;
        stream = closed.parentStream;
        g.saveContext();
        g.setGraphicState(
          PdfGraphicState(opacity: closed.opacity * layerOpacity),
        );
        g.drawXObject(closed.group, 0, 0);
        g.restoreContext();
        // package:pdf files a form under its bare name, where a resource
        // name needs its slash; the content stream already says `/X<n> Do`.
        var name = closed.group.name;
        if (!name.startsWith('/')) {
          if (stream.xObjects.remove(name) case var group?) {
            stream.xObjects['/$name'] = group;
          }
        }
      case VgTransform(:var matrix):
        g.setTransform(Matrix4.fromFloat64List(matrix));
      case VgClipRect(:var rect):
        g.moveTo(rect.left, rect.top);
        g.lineTo(rect.right, rect.top);
        g.lineTo(rect.right, rect.bottom);
        g.lineTo(rect.left, rect.bottom);
        g.closePath();
        g.clipPath();
      case VgClipRRect(:var rrect):
        emitRRect(rrect);
        g.clipPath();
      case VgClipPath(:var path):
        emitPath(path);
        g.clipPath(evenOdd: path.evenOdd);
      case VgDrawRect(:var rect, :var paint, :var rasterId):
        if (tookUnsupported(paint, rasterId)) break;
        var r = rect == Rect.largest
            ? Rect.fromLTWH(0, 0, size.width, size.height)
            : rect;
        paintShape(paint, () {
          g.moveTo(r.left, r.top);
          g.lineTo(r.right, r.top);
          g.lineTo(r.right, r.bottom);
          g.lineTo(r.left, r.bottom);
          g.closePath();
        });
      case VgDrawRRect(:var rrect, :var paint, :var rasterId):
        if (tookUnsupported(paint, rasterId)) break;
        paintShape(paint, () => emitRRect(rrect));
      case VgDrawDRRect(:var outer, :var inner, :var paint):
        paintShape(paint, () {
          emitRRect(outer);
          emitRRect(inner);
        }, evenOdd: true);
      case VgDrawCircle(:var center, :var radius, :var paint, :var rasterId):
        if (tookUnsupported(paint, rasterId)) break;
        var rect = Rect.fromCircle(center: center, radius: radius);
        paintShape(
          paint,
          () => emitRRect(RRect.fromRectXY(rect, radius, radius)),
        );
      case VgDrawOval(:var rect, :var paint, :var rasterId):
        if (tookUnsupported(paint, rasterId)) break;
        paintShape(
          paint,
          () => emitRRect(
            RRect.fromRectXY(rect, rect.width / 2, rect.height / 2),
          ),
        );
      case VgDrawLine(:var a, :var b, :var paint):
        paintShape(
          VgPaint(
            color: paint.color,
            style: PaintingStyle.stroke,
            strokeWidth: paint.strokeWidth,
            strokeCap: paint.strokeCap,
            strokeJoin: paint.strokeJoin,
          ),
          () {
            g.moveTo(a.dx, a.dy);
            g.lineTo(b.dx, b.dy);
          },
        );
      case VgDrawPath(:var path, :var paint, :var rasterId):
        if (tookUnsupported(paint, rasterId)) break;
        paintShape(paint, () => emitPath(path), evenOdd: path.evenOdd);
      case VgDrawShadow(:var rasterId):
        if (opts.unsupported == UnsupportedPolicy.rasterize) {
          drawRaster(rasterId);
        }
      case VgDrawImageRect(:var imageId, :var src, :var dst):
        var image = rec.images[imageId]!;
        var pdfImage = imageFor(imageId, image);
        if (pdfImage == null) break;
        // The whole image is placed so that [src] lands on [dst], and the
        // rest is clipped away.
        var sx = dst.width / src.width;
        var sy = dst.height / src.height;
        var whole = Rect.fromLTWH(
          dst.left - src.left * sx,
          dst.top - src.top * sy,
          image.width * sx,
          image.height * sy,
        );
        g.saveContext();
        if (layerOpacity < 1) {
          g.setGraphicState(PdfGraphicState(opacity: layerOpacity));
        }
        if (whole != dst) {
          g.moveTo(dst.left, dst.top);
          g.lineTo(dst.right, dst.top);
          g.lineTo(dst.right, dst.bottom);
          g.lineTo(dst.left, dst.bottom);
          g.closePath();
          g.clipPath();
        }
        g.setTransform(
          Matrix4.translationValues(whole.left, whole.bottom, 0)
            ..multiply(Matrix4.diagonal3Values(1, -1, 1)),
        );
        g.drawImage(pdfImage, 0, 0, whole.width, whole.height);
        g.restoreContext();
      case VgDrawText(:var runs):
        for (var run in runs) {
          var mode = opts.text(run);
          if (mode == TextPolicy.vectorize && drawRunAsOutlines(run)) {
            continue;
          }
          // A failed drawString leaves a half-written text object in the
          // content stream, so encodability is checked before writing: the
          // glyphs must exist, and a non-unicode font (base-14 or a
          // CFF-flavored OTF) can only take Latin-1.
          PdfFont? font;
          if (mode == TextPolicy.systemFont) {
            var helvetica = helveticaFor(run);
            if (run.text.runes.every((r) => r < 256)) font = helvetica;
          } else {
            var ttf = fontFor(run);
            if (ttf != null &&
                run.text.runes.every(ttf.isRuneSupported) &&
                (ttf.font.unicode || run.text.runes.every((r) => r < 256))) {
              font = ttf;
            }
          }
          if (font == null) {
            if (!drawRunAsOutlines(run)) {
              warningSink.add(
                RenderWarning(
                  RenderWarningKind.droppedText,
                  'text run "${run.text}" dropped: no available font can '
                  'write it',
                ),
              );
            }
            continue;
          }
          g.saveContext();
          g.setTransform(
            Matrix4.translationValues(run.x, run.baseline, 0)
              ..multiply(Matrix4.diagonal3Values(1, -1, 1)),
          );
          if (run.color.a * layerOpacity < 1) {
            g.setGraphicState(
              PdfGraphicState(fillOpacity: run.color.a * layerOpacity),
            );
          }
          g.setFillColor(color(run.color));
          for (var (x, text) in placedChunks(font, run)) {
            g.drawString(
              font,
              run.fontSize,
              text,
              x - run.x,
              0,
              charSpace: run.letterSpacing ?? 0,
            );
          }
          g.restoreContext();
        }
      case VgDrawUnknownParagraph(:var bounds, :var rasterId):
        if (opts.unsupported == UnsupportedPolicy.rasterize &&
            drawRaster(rasterId)) {
          break;
        }
        if (opts.unsupported == UnsupportedPolicy.skip) break;
        g.moveTo(bounds.left, bounds.top);
        g.lineTo(bounds.right, bounds.top);
        g.lineTo(bounds.right, bounds.bottom);
        g.lineTo(bounds.left, bounds.bottom);
        g.closePath();
        g.setFillColor(const PdfColor(1, 0, 1, 0.3));
        g.fillPath();
    }
  }
  g.restoreContext();
}

Color _average(List<Color> colors) {
  var r = 0.0, g = 0.0, b = 0.0, a = 0.0;
  for (var c in colors) {
    r += c.r;
    g += c.g;
    b += c.b;
    a += c.a;
  }
  var n = colors.length;
  return Color.from(alpha: a / n, red: r / n, green: g / n, blue: b / n);
}

/// The quality opaque pixel images are stored at: no visible loss on paper.
const jpegQuality = 92;

bool _isOpaque(Uint8List rgba) {
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] != 255) return false;
  }
  return true;
}

/// A run split where the font's own advances stop matching where Flutter
/// placed each character: at kerning pairs and ligatures, which a PDF string
/// does not apply. Each chunk starts at Flutter's position for its first
/// character, so a line ends where it ended on screen and never overflows
/// the box it wrapped in.
@visibleForTesting
List<(double, String)> placedChunks(PdfFont font, TextRun run) {
  var clusters = run.clusters;
  if (clusters == null || clusters.isEmpty) return [(run.x, run.text)];
  var spacing = run.letterSpacing ?? 0;
  double advance(String text) =>
      font.stringMetrics(text).advanceWidth * run.fontSize +
      spacing * text.runes.length;
  var chunks = <(double, String)>[];
  var start = clusters.first.x;
  var text = StringBuffer(clusters.first.text);
  var expected = start + advance(clusters.first.text);
  for (var cluster in clusters.skip(1)) {
    if ((cluster.x - expected).abs() > _placementTolerance) {
      chunks.add((start, text.toString()));
      start = cluster.x;
      text = StringBuffer();
      expected = cluster.x;
    }
    text.write(cluster.text);
    expected += advance(cluster.text);
  }
  chunks.add((start, text.toString()));
  return chunks;
}

/// How far, in logical pixels, a character may land from Flutter's position
/// for it before a new chunk starts.
const _placementTolerance = 0.05;

/// A form whose content composites as one transparency group before it is
/// drawn, as a Flutter layer does.
class _TransparencyGroup extends PdfFormXObject with PdfGraphicStream {
  _TransparencyGroup(super.pdfDocument) {
    // Large enough for anything a layer draws; the page and its clips crop
    // it.
    params['/BBox'] = PdfArray.fromNum(const [-1e5, -1e5, 1e5, 1e5]);
    params['/Group'] = PdfDict.values({
      '/Type': const PdfName('/Group'),
      '/S': const PdfName('/Transparency'),
      '/CS': const PdfName('/DeviceRGB'),
    });
  }
}
