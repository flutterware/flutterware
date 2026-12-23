import 'dart:ui' as ui;

/// Waits for what the frame just drawn gave the GPU, before a picture of it.
///
/// Since Flutter 3.52 `CommandBuffer.submit` posts its work to the raster
/// thread. In `flutter_tester` that is the thread Dart runs on, where
/// `toImage` rasterizes at once: called straight after a pump, it overtakes the
/// work posted by that pump, and a `flutter_gpu` texture shows an earlier
/// frame.
///
/// So the event loop turns first, which runs what was posted. Twice, because
/// zero timers share one wake-up: the first may ride on one asked for before
/// the frame. Then one pixel is read back, which the GPU answers once it is
/// through what it was given before; without it, one picture in ten or so was
/// still of an earlier frame.
///
/// Real time only: under a fake clock the turns never come, so call it inside
/// `runAsync`.
Future<void> gpuSubmissionsDone() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
  var recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(const ui.Rect.fromLTWH(0, 0, 1, 1), ui.Paint());
  var picture = recorder.endRecording();
  var pixel = await picture.toImage(1, 1);
  await pixel.toByteData();
  pixel.dispose();
  picture.dispose();
}
