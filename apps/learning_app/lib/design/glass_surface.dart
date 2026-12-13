import 'dart:ui' show ImageFilter;

import 'package:cupertino_ui/cupertino_ui.dart';

import 'tokens.dart';

/// Frosted Apple-grade translucent surface with hairline border and soft elevation.
/// Automatically falls back to opaque high-contrast surfaces when Increase Contrast
/// is enabled in iPadOS Accessibility settings.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = 16,
    this.padding,
    this.blurSigma = 20,
    this.shadows = const [
      BoxShadow(color: Color(0x18000000), blurRadius: 18, offset: Offset(0, 6)),
      BoxShadow(color: Color(0x0A000000), blurRadius: 4, offset: Offset(0, 1)),
    ],
  });

  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final double blurSigma;
  final List<BoxShadow> shadows;

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    final radius = BorderRadius.circular(borderRadius);
    final bg = highContrast
        ? CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context)
        : Tokens.glassBackground.resolveFrom(context);
    final border = highContrast
        ? CupertinoColors.separator.resolveFrom(context)
        : Tokens.glassBorder.resolveFrom(context);

    final decorated = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: radius,
        border: Border.all(color: border, width: highContrast ? 1.2 : 0.8),
      ),
      child: child,
    );

    return Container(
      decoration: BoxDecoration(borderRadius: radius, boxShadow: shadows),
      child: ClipRRect(
        borderRadius: radius,
        child: highContrast
            ? decorated
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
                child: decorated,
              ),
      ),
    );
  }
}
