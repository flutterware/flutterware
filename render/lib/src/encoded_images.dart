import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// A [MemoryImage] whose bytes a PDF capture embeds as they are, rather than
/// decoding them and storing every pixel: a JPEG photo keeps its quality and
/// its size. Anything but a JPEG is drawn like any other image.
class EncodedMemoryImage extends MemoryImage {
  const EncodedMemoryImage(super.bytes, {super.scale});

  @override
  ImageStreamCompleter loadImage(MemoryImage key, ImageDecoderCallback decode) {
    var completer = super.loadImage(key, decode);
    if (!isJpeg(bytes)) return completer;
    late ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      encodedImages.register(info.image, bytes);
      completer.removeListener(listener);
    }, onError: (_, _) => completer.removeListener(listener));
    completer.addListener(listener);
    return completer;
  }
}

bool isJpeg(Uint8List bytes) =>
    bytes.length > 3 &&
    bytes[0] == 0xFF &&
    bytes[1] == 0xD8 &&
    bytes[2] == 0xFF;

/// The decoded images whose encoded bytes are known, so that a capture can
/// tell, for any image it meets, whether it came from them.
final encodedImages = EncodedImageRegistry();

class EncodedImageRegistry {
  EncodedImageRegistry({this.capacity = 32});

  /// How many images are remembered; the oldest is let go past it. Each one
  /// holds its decoded pixels alive.
  final int capacity;

  final _entries = <(ui.Image, Uint8List)>[];

  /// Takes ownership of [image], a handle of its own.
  void register(ui.Image image, Uint8List bytes) {
    _entries.add((image, bytes));
    while (_entries.length > capacity) {
      _entries.removeAt(0).$1.dispose();
    }
  }

  /// Lets every registered image go.
  void clear() {
    for (var (image, _) in _entries) {
      image.dispose();
    }
    _entries.clear();
  }

  /// The bytes [image] was decoded from, when it was registered.
  Uint8List? bytesOf(ui.Image image) {
    for (var (handle, bytes) in _entries) {
      if (handle.isCloneOf(image)) return bytes;
    }
    return null;
  }
}
