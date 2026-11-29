import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutterware/flutter_test.dart';

var setUps = 0;

void main() {
  setUpAll(() => setUps++);
  tearDownAll(() {
    // Written where the test can find it: the harness outlives the run, so a
    // tear-down that never ran would otherwise leave no trace either way.
    File('/var/folders/1y/b7dnr7vn4cg7_nm24j35jh_40000gn/T/scenario_run50LAXz/teardown.txt').writeAsStringSync('torn down');
  });

  scenario('Seeded', (s) async {
    await s.pumpWidget(
      MaterialApp(home: Scaffold(body: Text('setUpAll:$setUps'))),
    );
  });

  scenario('Also seeded', (s) async {
    await s.pumpWidget(
      MaterialApp(home: Scaffold(body: Text('setUpAll:$setUps'))),
    );
  });
}
