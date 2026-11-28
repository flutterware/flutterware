import 'package:material_ui/material_ui.dart';

import '../../ui/theme.dart';
import '../entry_name.dart';

export '../entry_name.dart';

/// A pane's heading: the name, and the file under it.
class ComparedTitle extends StatelessWidget {
  const ComparedTitle(this.id, {super.key, this.label, this.detail});

  final String id;
  final String? label;

  /// Said after the file on the second line — a step's place in its flow.
  final String? detail;

  @override
  Widget build(BuildContext context) {
    var colors = context.colors;
    var (:name, :file) = comparedName(id, label: label);
    var second = [if (file.isNotEmpty) file, ?detail].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          name,
          style: context.type.bodyStrong,
          overflow: TextOverflow.ellipsis,
        ),
        if (second.isNotEmpty)
          SelectableText(
            second,
            maxLines: 1,
            style: context.type.micro.copyWith(color: colors.mut),
          ),
      ],
    );
  }
}
