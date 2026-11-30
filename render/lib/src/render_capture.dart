import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
// ignore: implementation_imports
import 'package:flutterware/src/render/offscreen.dart';
import 'package:pdf/pdf.dart';

import 'capture.dart';
import 'model.dart';
import 'pdf_writer.dart';
import 'svg_writer.dart';

/// Captures [render]'s painted content as a self-contained SVG.
///
/// [render] must be laid out — typically a [RenderRepaintBoundary] found
/// through a [GlobalKey], in a test or a running app. [size] defaults to the
/// box's own size. The result's warnings say what the vector output does not
/// carry exactly (raster patches, dropped effects, unrecovered text).
Future<SvgResult> captureSvg(
  RenderObject render, {
  Size? size,
  List<RenderFont> fonts = const [],
  CaptureOptions? options,
}) async {
  var opts = options ?? CaptureOptions();
  var recording = await _capture(render, opts, forPdf: false);
  var svg = writeSvg(recording, size ?? _sizeOf(render), fonts, options: opts);
  recording.disposeRasters();
  return SvgResult(svg, recording.collectWarnings(opts));
}

/// Captures [render]'s painted content as a single-page PDF.
Future<PdfResult> capturePdf(
  RenderObject render, {
  Size? size,
  List<RenderFont> fonts = const [],
  CaptureOptions? options,
}) async {
  var opts = options ?? CaptureOptions();
  var recording = await _capture(render, opts, forPdf: true);
  var warnings = recording.collectWarnings(opts);
  var bytes = await writePdf(
    recording,
    size ?? _sizeOf(render),
    fonts,
    options: opts,
    warnings: warnings,
  );
  recording.disposeRasters();
  return PdfResult(bytes, warnings);
}

/// Captures [render]'s painted content as a new page of [document], after
/// the pages it has: [size] logical pixels scaled to [pageFormat]. The
/// pages of one document share their fonts and their encoded images.
Future<List<RenderWarning>> capturePdfPage(
  PdfDocument document,
  RenderObject render, {
  Size? size,
  PdfPageFormat? pageFormat,
  List<RenderFont> fonts = const [],
  CaptureOptions? options,
}) async {
  var opts = options ?? CaptureOptions();
  var recording = await _capture(render, opts, forPdf: true);
  var warnings = recording.collectWarnings(opts);
  writePdfPage(
    document,
    recording,
    size ?? _sizeOf(render),
    fonts,
    pageFormat: pageFormat,
    options: opts,
    warnings: warnings,
  );
  recording.disposeRasters();
  return warnings;
}

Future<VgRecording> _capture(
  RenderObject render,
  CaptureOptions opts, {
  required bool forPdf,
}) async {
  var recording = captureVector(render);
  if (opts.unsupported == UnsupportedPolicy.rasterize) {
    await recording.rasterizeUnsupported(pixelRatio: opts.rasterScale);
  }
  await recording.encodeImages(png: !forPdf, rgba: forPdf);
  return recording;
}

Size _sizeOf(RenderObject render) {
  if (render is RenderBox && render.hasSize) return render.size;
  throw ArgumentError(
    'size is required when the render object is not a laid-out RenderBox',
  );
}

/// Renders [widget] offscreen at [size] and captures it as SVG — the
/// widget-first door for widgets that are not part of any running tree.
Future<SvgResult> captureWidgetSvg(
  Widget widget, {
  required Size size,
  List<RenderFont> fonts = const [],
  CaptureOptions? options,
}) async {
  var mounted = OffscreenWidget.mount(widget, size: size);
  try {
    await mounted.settle();
    var result = await captureSvg(
      mounted.boundary,
      size: size,
      fonts: fonts,
      options: options,
    );
    return SvgResult(result.text, [
      ..._buildWarnings(mounted),
      ...result.warnings,
    ]);
  } finally {
    mounted.dispose();
  }
}

/// Renders [widget] offscreen at [size] and captures it as a single-page
/// PDF.
Future<PdfResult> captureWidgetPdf(
  Widget widget, {
  required Size size,
  List<RenderFont> fonts = const [],
  CaptureOptions? options,
}) async {
  var mounted = OffscreenWidget.mount(widget, size: size);
  try {
    await mounted.settle();
    var result = await capturePdf(
      mounted.boundary,
      size: size,
      fonts: fonts,
      options: options,
    );
    return PdfResult(result.bytes, [
      ..._buildWarnings(mounted),
      ...result.warnings,
    ]);
  } finally {
    mounted.dispose();
  }
}

/// Renders [widget] offscreen at [size] and adds it to [document] as a new
/// page of [pageFormat], after the pages it has.
Future<List<RenderWarning>> captureWidgetPdfPage(
  PdfDocument document,
  Widget widget, {
  required Size size,
  PdfPageFormat? pageFormat,
  List<RenderFont> fonts = const [],
  CaptureOptions? options,
}) async {
  var mounted = OffscreenWidget.mount(widget, size: size);
  try {
    await mounted.settle();
    var warnings = await capturePdfPage(
      document,
      mounted.boundary,
      size: size,
      pageFormat: pageFormat,
      fonts: fonts,
      options: options,
    );
    return [..._buildWarnings(mounted), ...warnings];
  } finally {
    mounted.dispose();
  }
}

/// Renders [widget] offscreen at [size] and rasterizes it — the camera
/// lane, so its only possible warning is the widget throwing on the way to
/// the picture.
Future<PngResult> captureWidgetPng(
  Widget widget, {
  required Size size,
  double pixelRatio = 3,
}) async {
  var mounted = OffscreenWidget.mount(widget, size: size);
  try {
    await mounted.settle();
    var image = await mounted.boundary.toImage(pixelRatio: pixelRatio);
    var png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return PngResult(png!.buffer.asUint8List(), _buildWarnings(mounted));
  } finally {
    mounted.dispose();
  }
}

/// The framework caught an exception during the offscreen pass: the output
/// carries an error box where the widget should be, and pretending
/// otherwise would be the one lie this pipeline promised not to tell.
List<RenderWarning> _buildWarnings(OffscreenWidget mounted) => [
  for (var details in mounted.flutterErrors)
    RenderWarning(
      RenderWarningKind.buildError,
      'the widget threw while rendering: ${details.exception}',
    ),
  if (mounted.imagesPending > 0)
    RenderWarning(
      RenderWarningKind.imageNotReady,
      '${mounted.imagesPending} image(s) still loading when the widget was '
      'captured: they are missing from the output',
    ),
];
