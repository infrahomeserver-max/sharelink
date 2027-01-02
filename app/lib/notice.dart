import 'package:material_ui/material_ui.dart';

import 'compact.dart';
import 'theme.dart';

/// Everything the app tells by itself, as one slim line: a short text, at most
/// a button or two, and a small icon that closes it. Longer texts wrap, since
/// cutting them off would hide why something failed.
class NoticeLine extends StatelessWidget {
  const NoticeLine({
    required this.text,
    this.actions = const [],
    this.onClose,
    this.closeLabel = 'Close',
    this.progress,
    this.progressLabel = '',
    this.isError = false,
    this.announce = true,
    this.bare = false,
    super.key,
  });

  final String text;
  final List<Widget> actions;

  /// Without it, the line has no icon to close it.
  final VoidCallback? onClose;
  final String closeLabel;

  /// From 0 to 1. No bar if it is null.
  final double? progress;
  final String progressLabel;
  final bool isError;

  /// Whether a screen reader says it at once. Not for numbers that run.
  final bool announce;

  /// Without a background of its own, for a line on a card.
  final bool bare;

  Widget _line(BuildContext context, BoxConstraints size) {
    final colors = Theme.of(context).colorScheme;
    final words = Expanded(
      child: Semantics(
        container: true,
        liveRegion: announce,
        child: Text(
          text,
          style: TextStyle(color: isError ? colors.error : colors.onSurface),
        ),
      ),
    );
    final close = onClose == null
        ? null
        : IconButton(
            tooltip: closeLabel,
            icon: const Icon(Icons.close, size: Sizes.smallIcon),
            onPressed: onClose,
          );
    final below =
        actions.isNotEmpty &&
        (shortLines(context) == null ||
            (actions.length > 1 && size.maxWidth < Sizes.twoActions));
    if (!below) {
      return Row(spacing: Gap.small, children: [words, ...actions, ?close]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(spacing: Gap.small, children: [words, ?close]),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Gap.small,
          children: actions,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final progress = this.progress;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: Sizes.button),
          child: LayoutBuilder(builder: _line),
        ),
        if (progress != null)
          LinearProgressIndicator(
            value: progress,
            minHeight: Sizes.thinBar,
            borderRadius: BorderRadius.circular(Sizes.thinBar / 2),
            semanticsLabel: progressLabel,
          ),
      ],
    );
    if (bare) return content;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      // With large text on a small screen, it scrolls and leaves room for the
      // rest.
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height / 2,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            Gap.medium,
            Gap.tiny,
            Gap.small,
            Gap.tiny,
          ),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Sizes.page),
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}
