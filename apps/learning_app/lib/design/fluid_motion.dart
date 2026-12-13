import 'package:cupertino_ui/cupertino_ui.dart';

/// Timing curves and motion primitives following Apple HIG & Emil Kowalski's UI principles:
/// crisp ease-out entrances, immediate pointer-down response, and full Reduce Motion support.
class FluidMotion {
  FluidMotion._();

  static const Curve easeOut = Cubic(0.23, 1.0, 0.32, 1.0);
  static const Duration pressDuration = Duration(milliseconds: 120);
  static const Duration popoverEnter = Duration(milliseconds: 200);
  static const Duration popoverExit = Duration(milliseconds: 140);
  static const Duration panelDuration = Duration(milliseconds: 300);
}

/// Gives any interactive button tactile scale(0.97) feedback on pointer-down without
/// interfering with CupertinoButton or GestureDetector semantics.
class FluidPressable extends StatefulWidget {
  const FluidPressable({
    super.key,
    required this.child,
    this.enabled = true,
    this.pressedScale = 0.97,
  });

  final Widget child;
  final bool enabled;
  final double pressedScale;

  @override
  State<FluidPressable> createState() => _FluidPressableState();
}

class _FluidPressableState extends State<FluidPressable> {
  bool _pressed = false;

  void _setPressed(bool next) {
    if (_pressed == next) return;
    setState(() => _pressed = next);
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    final scale = (!reduce && widget.enabled && _pressed) ? widget.pressedScale : 1.0;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: widget.enabled ? (_) => _setPressed(true) : null,
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: scale,
        duration: reduce ? Duration.zero : FluidMotion.pressDuration,
        curve: FluidMotion.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// Origin-aware entrance wrapper for popovers and floating action bars (never scales from 0).
class OriginPopover extends StatefulWidget {
  const OriginPopover({
    super.key,
    required this.child,
    this.alignment = Alignment.topCenter,
  });

  final Widget child;
  final Alignment alignment;

  @override
  State<OriginPopover> createState() => _OriginPopoverState();
}

class _OriginPopoverState extends State<OriginPopover> with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
    vsync: this,
    duration: FluidMotion.popoverEnter,
    reverseDuration: FluidMotion.popoverExit,
  )..forward();

  @override
  void dispose() {
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return widget.child;
    final curved = CurvedAnimation(parent: _ac, curve: FluidMotion.easeOut);
    return FadeTransition(
      opacity: Tween<double>(begin: 0.5, end: 1.0).animate(curved),
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
        alignment: widget.alignment,
        child: widget.child,
      ),
    );
  }
}
