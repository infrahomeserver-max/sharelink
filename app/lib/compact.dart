import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// A card for one thing in a list: what it is, and its buttons next to it. With
/// large text or little room, the buttons are below.
class CompactCard extends StatelessWidget {
  const CompactCard({
    required this.main,
    required this.actions,
    this.below = const [],
    super.key,
  });

  final Widget main;
  final Widget actions;

  /// Across the whole card.
  final List<Widget> below;

  @override
  Widget build(BuildContext context) => Card(
    // Each part is read by itself.
    semanticContainer: false,
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        Gap.medium,
        below.isEmpty ? Gap.hair : Gap.tiny,
        Gap.small,
        below.isEmpty ? Gap.hair : Gap.tiny,
      ),
      child: LayoutBuilder(
        builder: (context, size) {
          final needed = MediaQuery.textScalerOf(context)
              .scale(Sizes.sideBySide);
          // A mouse needs less room than a finger.
          final fingers =
              Theme.of(context).materialTapTargetSize ==
              MaterialTapTargetSize.padded;
          final first = ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: fingers ? Sizes.touch : Sizes.button,
            ),
            child: main,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (size.maxWidth >= needed)
                Row(
                  spacing: Gap.small,
                  children: [
                    Expanded(child: first),
                    actions,
                  ],
                )
              else ...[
                first,
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: actions,
                ),
              ],
              ...below,
            ],
          );
        },
      ),
    ),
  );
}

/// Whether one line is still enough for a short text. Large letters may need
/// more, and cutting them off would hide what they say.
int? shortLines(BuildContext context, [int lines = 1]) =>
    MediaQuery.textScalerOf(context).scale(1) > 1.3 ? null : lines;
