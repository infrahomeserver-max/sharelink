import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Holds which tab is open, for a [TabRow] and a [TabBarView] inside. Tabs
/// change at once if animations are off.
class Tabs extends StatelessWidget {
  const Tabs({required this.count, required this.child, super.key});

  final int count;
  final Widget child;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: count,
    animationDuration: Motion.of(context, Motion.move),
    child: child,
  );
}

/// The names of the tabs, each with something small next to it if needed.
class TabRow extends StatefulWidget {
  const TabRow({required this.tabs, this.fill = false, super.key});

  final List<(String, Widget?)> tabs;

  /// Gives all tabs the same share of the width, if the text is not large.
  /// Otherwise, tabs that do not fit are reached by scrolling.
  final bool fill;

  @override
  State<TabRow> createState() => _TabRowState();
}

class _TabRowState extends State<TabRow> {
  TabController? _tabs;
  int _open = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tabs = DefaultTabController.of(context);
    if (tabs == _tabs) return;
    // An old controller is gone already, with its listeners.
    _tabs = tabs..addListener(_changed);
    _open = tabs.index;
  }

  /// The keyboard of a phone must not stay for a field that is out of sight.
  /// This also saves the name in the settings.
  void _changed() {
    final index = _tabs!.index;
    if (index == _open) return;
    _open = index;
    final focus = FocusManager.instance.primaryFocus;
    final inField =
        focus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;
    if (inField) focus!.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final text = MediaQuery.textScalerOf(context);
    final fill = widget.fill && text.scale(1) <= 1.15;
    // Large text needs a higher row.
    final height = max(Sizes.tab, text.scale(Sizes.tab / 2));
    return TabBar(
      isScrollable: !fill,
      tabAlignment: fill ? TabAlignment.fill : TabAlignment.center,
      tabs: [
        for (final (name, extra) in widget.tabs)
          Tab(
            height: height,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: Gap.tiny,
              children: [
                Flexible(
                  child: Text(name, maxLines: 1, overflow: TextOverflow.fade),
                ),
                ?extra,
              ],
            ),
          ),
      ],
    );
  }
}
