import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

/// Scrollbar for the reader's browsing surfaces.
///
/// The thumb lives in a trailing gutter reserved to the right of the scroll
/// view, so it never covers the row actions. It stays visible at rest, keeps
/// its rounded ends clear of the viewport edges, and widens and darkens while
/// the pointer is over it or while it is being dragged.
///
/// Desktop scroll views add a [Scrollbar] of their own by default. This widget
/// turns that automatic bar off inside [child] so the surface paints exactly
/// one scrollbar: the one styled here with [InkColors.scrollbar].
class LeafScrollbar extends StatelessWidget {
  const LeafScrollbar({
    super.key,
    required this.controller,
    required this.colors,
    required this.child,
  });

  /// Width reserved at the trailing edge for the thumb and its hover area.
  static const double gutter = 24;

  final ScrollController controller;
  final InkColors colors;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        scrollbarTheme: ScrollbarThemeData(
          thumbVisibility: const WidgetStatePropertyAll(true),
          interactive: true,
          radius: const Radius.circular(8),
          crossAxisMargin: 6,
          mainAxisMargin: 10,
          thickness: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.dragged)
                ? 10.0
                : 8.0,
          ),
          thumbColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.dragged)) {
              return colors.text.withValues(alpha: .58);
            }
            if (states.contains(WidgetState.hovered)) {
              return colors.text.withValues(alpha: .42);
            }
            return colors.scrollbar;
          }),
        ),
      ),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: Scrollbar(
          controller: controller,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(end: gutter),
            child: child,
          ),
        ),
      ),
    );
  }
}
