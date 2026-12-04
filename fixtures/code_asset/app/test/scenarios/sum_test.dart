import 'package:code_asset_library/code_asset_library.dart';
import 'package:flutter/widgets.dart';
import 'package:flutterware/flutter_test.dart';

void main() {
  scenario('Sum', (s) async {
    await s.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            Text('Bound: ${addBound(2, 3)}'),
            Text('Opened: ${addOpened(2, 3)}'),
          ],
        ),
      ),
    );
    expect(find.text('Bound: 5'), findsOneWidget);
    expect(find.text('Opened: 5'), findsOneWidget);
  });
}
