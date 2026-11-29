import 'package:flutterware/plugins.dart';

const site = Pkg('.');

void main() => Flutterware.configure((fw) {
  fw.use(
    Pages(
      packages: [
        .new(
          site,
          serve: StackRun.script('tool/pages_server.dart'),
          inputs: ['web/'],
        ),
      ],
    ),
  );
});
