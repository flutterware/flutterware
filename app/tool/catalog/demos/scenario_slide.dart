import 'package:material_ui/material_ui.dart';
import 'package:flutter/widget_previews.dart';
import 'package:flutterware/devices.dart';
import 'package:flutterware/scenarios_report.dart';
import 'package:flutterware_app/src/scenarios/beat_view.dart';

import 'app_theme.dart';

/// A scenario's `s.slide(…)`, as the flow draws it: a blank screen with the
/// slide's name, in the place a screen would be. A store frame draws what the
/// slide shows, so the flow has only the name to show.
@Preview(name: 'Slide beat', group: 'Scenarios', wrapper: wrapInAppTheme)
Widget scenarioSlide() => const _Slide();

@Preview(
  name: 'Slide beat · dark',
  group: 'Scenarios',
  wrapper: wrapInDarkTheme,
)
Widget scenarioSlideDark() => const _Slide();

class _Slide extends StatelessWidget {
  const _Slide();

  @override
  Widget build(BuildContext context) => Center(
    child: FittedBox(
      child: ScenarioBeatShot(
        step: ScenarioRunStep(
          index: 1,
          position: '#1',
          auto: false,
          name: 'Opening',
          tags: const ['store'],
          kind: ScenarioStepKind.slide,
          verb: 'slide',
        ),
        background: null,
        device: Devices.iphone16,
        statusFallback: Brightness.dark,
      ),
    ),
  );
}
