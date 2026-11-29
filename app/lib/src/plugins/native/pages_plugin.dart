import 'package:flutterware/plugins.dart';
import 'package:material_ui/material_ui.dart';

import '../../ui/empty_state.dart';
import '../../ui/field_row.dart';
import '../../ui/panel_header.dart';
import '../../ui/theme.dart';
import '../native_plugin.dart';
import 'pages_core.dart';

export 'pages_core.dart' show PagesCore;

class PagesPlugin extends NativePlugin<PagesCore> {
  PagesPlugin(super.core);

  @override
  Widget buildPanel(BuildContext context) => _PagesPanel(core: core);
}

class _PagesPanel extends StatelessWidget {
  const _PagesPanel({required this.core});

  final PagesCore core;

  @override
  Widget build(BuildContext context) {
    var packages = core.packages;
    return ListView(
      children: [
        const FwPanelHeader(
          'Pages',
          subtitle: ['Compared on the Changes screen, on both sides'],
        ),
        if (packages.isEmpty)
          const EmptyState(
            icon: Icons.web_outlined,
            title: 'No packages',
            message: 'Add one to `Pages` in tool/flutterware.dart.',
          ),
        for (var package in packages)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              panelGutter,
              0,
              panelGutter,
              FwSpacing.xl,
            ),
            child: _Package(package: package, core: core),
          ),
      ],
    );
  }
}

class _Package extends StatelessWidget {
  const _Package({required this.package, required this.core});

  final String package;
  final PagesCore core;

  @override
  Widget build(BuildContext context) {
    var spec = core.specFor(package);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(package == '.' ? 'root' : package, style: context.type.bodyStrong),
        const Gap(FwSpacing.sm),
        FieldRow('Serves with', PagesCore.described(spec?.serve)),
        if (spec != null && spec.inputs.isNotEmpty)
          FieldRow('Also reads', spec.inputs.join(', ')),
        FieldRow(
          'Viewports',
          [
            for (var viewport in spec?.viewports ?? PageViewport.defaults)
              '${viewport.name} ${viewport.width}×${viewport.height}',
          ].join(', '),
        ),
      ],
    );
  }
}
