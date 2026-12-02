import 'package:flutter/material.dart';

bool hasTvFocus(Set<WidgetState> states) =>
    states.contains(WidgetState.focused) && !states.contains(WidgetState.disabled);

ButtonStyle tvFocusStyle(ColorScheme colors, {bool animate = false}) => ButtonStyle(
  animationDuration: animate ? null : Duration.zero,
  backgroundColor: WidgetStateProperty.resolveWith((states) => hasTvFocus(states) ? colors.primaryContainer : null),
  foregroundColor: WidgetStateProperty.resolveWith((states) => hasTvFocus(states) ? colors.onPrimaryContainer : null),
  side: WidgetStateProperty.resolveWith(
    (states) => hasTvFocus(states) ? BorderSide(color: colors.onSurface, width: 3) : null,
  ),
);

class TvFocusRegion extends StatefulWidget {
  const TvFocusRegion({super.key, required this.child});

  final Widget child;

  @override
  State<TvFocusRegion> createState() => _TvFocusRegionState();
}

class _TvFocusRegionState extends State<TvFocusRegion> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (mounted) setState(() => _focused = focused);
      },
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          color: _focused ? colors.primary.withValues(alpha: 0.12) : null,
          border: _focused ? Border.all(color: colors.onSurface, width: 3) : null,
          borderRadius: BorderRadius.circular(8),
        ),
        child: widget.child,
      ),
    );
  }
}
