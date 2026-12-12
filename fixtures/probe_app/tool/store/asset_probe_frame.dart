/// A store frame that draws pictures of every kind a real one does, one per
/// shot, so `app/test/store/frame_runner_test.dart` can compose them in a real
/// `flutter_tester`. No `StoreShots` declares it.
library;

import 'dart:async';

import 'package:flutterware/store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vector_graphics/vector_graphics.dart';

final storeFrame = _frame;

StoreFrame _frame(StoreShot shot) => AssetProbeFrame(shot);

class AssetProbeFrame extends StoreFrame {
  const AssetProbeFrame(super.shot, {super.key});

  static const _logo = 'assets/images/logo.png';

  @override
  Widget build(BuildContext context) => switch (shot.slug) {
    'asset' => Image.asset(_logo, fit: BoxFit.fill),
    // The second read of one shot finds the asset manifest already loaded, so
    // it waits at another point than the first.
    'two-assets' => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: Image.asset(_logo, fit: BoxFit.fill)),
        Expanded(
          child: Image.asset('assets/images/wordmark.png', fit: BoxFit.fill),
        ),
      ],
    ),
    'background' => const DecoratedBox(
      decoration: BoxDecoration(
        image: DecorationImage(image: AssetImage(_logo), fit: BoxFit.fill),
      ),
    ),
    'vector' => const VectorGraphic(
      loader: AssetBytesLoader('assets/icons/illustration.svg'),
      fit: BoxFit.fill,
    ),
    'missing' => Image.asset('assets/images/not_there.png'),
    'stuck' => const Image(image: _NeverLoads()),
    _ => const ColoredBox(color: Color(0xFF00FF00)),
  };
}

/// An image whose bytes never arrive.
class _NeverLoads extends ImageProvider<_NeverLoads> {
  const _NeverLoads();

  @override
  Future<_NeverLoads> obtainKey(ImageConfiguration configuration) =>
      Completer<_NeverLoads>().future;

  @override
  String toString() => 'NeverLoads';
}
