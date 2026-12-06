import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Full-bleed backdrop: deep ink gradient, three soft aurora glows drifting
/// slowly, and a faint dot grid. Static when the OS asks for reduced motion.
class AuroraBackground extends StatefulWidget {
  const AuroraBackground({super.key, required this.child});

  final Widget child;

  @override
  State<AuroraBackground> createState() => _AuroraBackgroundState();
}

class _AuroraBackgroundState extends State<AuroraBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drift = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 28),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.reduceMotion) {
      _drift.stop();
    } else if (!_drift.isAnimating) {
      _drift.repeat();
    }
  }

  @override
  void dispose() {
    _drift.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [t.background, t.backgroundDeep],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: AnimatedBuilder(
              animation: _drift,
              builder: (context, _) => CustomPaint(
                painter: _AuroraPainter(
                  colors: t.aurora,
                  phase: _drift.value * 2 * math.pi,
                  strength: t.isDark ? 0.55 : 0.6,
                ),
              ),
            ),
          ),
          RepaintBoundary(
            child: CustomPaint(
              painter: _DotGridPainter(
                color: t.textPrimary.withValues(alpha: t.isDark ? 0.05 : 0.06),
              ),
            ),
          ),
          widget.child,
        ],
      ),
    );
  }
}

class _AuroraPainter extends CustomPainter {
  _AuroraPainter({
    required this.colors,
    required this.phase,
    required this.strength,
  });

  final List<Color> colors;
  final double phase;
  final double strength;

  @override
  void paint(Canvas canvas, Size size) {
    // Three glows anchored near the top, each orbiting a little.
    final anchors = [
      Offset(size.width * 0.18, size.height * 0.05),
      Offset(size.width * 0.78, size.height * 0.0),
      Offset(size.width * 0.55, size.height * 0.42),
    ];
    final radii = [0.55, 0.5, 0.42];
    for (var i = 0; i < anchors.length; i++) {
      final p = phase + i * 2.1;
      final c = anchors[i] +
          Offset(
            math.cos(p) * size.width * 0.04,
            math.sin(p) * size.height * 0.03,
          );
      final r = math.max(size.width, 700.0) * radii[i];
      final alpha = (i == 2 ? 0.45 : 1.0) * strength;
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            colors[i % colors.length].withValues(alpha: alpha),
            colors[i % colors.length].withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: c, radius: r));
      canvas.drawCircle(c, r, paint);
    }
  }

  @override
  bool shouldRepaint(_AuroraPainter old) =>
      old.phase != phase || old.colors != colors || old.strength != strength;
}

class _DotGridPainter extends CustomPainter {
  _DotGridPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const gap = 28.0;
    final paint = Paint()..color = color;
    for (var y = gap / 2; y < size.height; y += gap) {
      for (var x = gap / 2; x < size.width; x += gap) {
        canvas.drawCircle(Offset(x, y), 0.9, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotGridPainter old) => old.color != color;
}
