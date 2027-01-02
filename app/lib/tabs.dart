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

/// The names of the tabs, each with something small next to it if needed. All
/// have the same share of the width, if the text is not large. Otherwise, tabs
/// that do not fit are reached by scrolling.
class TabRow extends StatelessWidget {
  const TabRow({required this.tabs, super.key});

  final List<(String, Widget?)> tabs;

  @override
  Widget build(BuildContext context) {
    final text = MediaQuery.textScalerOf(context);
    final fill = text.scale(1) <= 1.3;
    // Large text needs a higher row.
    final height = max(Sizes.tab, text.scale(Sizes.tab / 2));
    return TabBar(
      isScrollable: !fill,
      tabAlignment: fill ? TabAlignment.fill : TabAlignment.center,
      tabs: [
        for (final (name, extra) in tabs)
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
