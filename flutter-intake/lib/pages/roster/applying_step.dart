import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/roster_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_shell.dart' show ZtLogoMark;
import '../../widgets/zt_widgets.dart';
import 'review_step.dart' show estimateApplySeconds;

/// Shown while `mode=apply` runs. The call is synchronous (one HTTP request,
/// no per-row progress), so progress is an estimate from the measured timings.
class ApplyingStep extends ConsumerStatefulWidget {
  const ApplyingStep({super.key});

  @override
  ConsumerState<ApplyingStep> createState() => _ApplyingStepState();
}

class _ApplyingStepState extends ConsumerState<ApplyingStep> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final state = ref.watch(rosterProvider);
    final s = state.plan!.summary;
    final started = state.applyStartedAt ?? DateTime.now();
    final elapsed = DateTime.now().difference(started).inSeconds;
    final estimate = math.max(estimateApplySeconds(s), 5);
    // Eases toward 95%: never claims done before the server says so.
    final progress = math.min(0.95, 1 - math.exp(-1.4 * elapsed / estimate));

    String mmss(int sec) =>
        '${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')}';

    final lanes = [
      if (s.join > 0)
        (
          t.join,
          Icons.person_add_alt_1_rounded,
          '${s.join} joiner${s.join == 1 ? '' : 's'}',
          'create · license · groups · manager'
        ),
      if (s.move > 0)
        (
          t.move,
          Icons.swap_horiz_rounded,
          '${s.move} mover${s.move == 1 ? '' : 's'}',
          'profile · manager · access'
        ),
      if (s.leave > 0)
        (
          t.leave,
          Icons.person_remove_alt_1_rounded,
          '${s.leave} leaver${s.leave == 1 ? '' : 's'}',
          'disable · revoke · reclaim · strip'
        ),
    ];

    return GlassCard(
      glow: t.accent,
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
      child: Column(
        children: [
          const _Orbit(size: 132),
          const SizedBox(height: 28),
          Text(
            'Applying ${s.actionCount} action${s.actionCount == 1 ? '' : 's'} to Entra ID',
            textAlign: TextAlign.center,
            style: context.text.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.4),
          ),
          const SizedBox(height: 8),
          Text(
            'Joiners first, then movers, then leavers. Keep this tab open.',
            textAlign: TextAlign.center,
            style: context.text.bodyMedium?.copyWith(color: t.textMuted),
          ),
          const SizedBox(height: 26),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              children: [
                TweenAnimationBuilder<double>(
                  tween: Tween(end: progress),
                  duration: const Duration(milliseconds: 900),
                  builder: (context, v, _) => ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: v,
                      minHeight: 6,
                      color: t.accent,
                      backgroundColor: t.glassBorder,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '${mmss(elapsed)} elapsed',
                      style: t.mono.copyWith(fontSize: 12, color: t.textMuted),
                    ),
                    Text(
                      'about ${mmss(estimate)}',
                      style: t.mono.copyWith(fontSize: 12, color: t.textMuted),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                for (final l in lanes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        color: l.$1.withValues(alpha: 0.07),
                        border: Border.all(color: l.$1.withValues(alpha: 0.25)),
                      ),
                      child: Row(
                        children: [
                          Icon(l.$2, size: 18, color: l.$1),
                          const SizedBox(width: 10),
                          Text(
                            l.$3,
                            style: context.text.labelLarge
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              l.$4,
                              textAlign: TextAlign.end,
                              overflow: TextOverflow.ellipsis,
                              style: t.mono
                                  .copyWith(fontSize: 11.5, color: t.textMuted),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Logo mark with a rotating comet arc and expanding pulse rings.
class _Orbit extends StatefulWidget {
  const _Orbit({required this.size});

  final double size;

  @override
  State<_Orbit> createState() => _OrbitState();
}

class _OrbitState extends State<_Orbit> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.reduceMotion) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return SizedBox.square(
      dimension: widget.size,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) => CustomPaint(
          painter:
              _OrbitPainter(value: _c.value, color: t.accent, alt: t.accentAlt),
          child: child,
        ),
        child: const Center(child: ZtLogoMark(size: 46)),
      ),
    );
  }
}

class _OrbitPainter extends CustomPainter {
  _OrbitPainter({required this.value, required this.color, required this.alt});

  final double value;
  final Color color;
  final Color alt;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 6;

    // Pulse rings.
    for (var i = 0; i < 2; i++) {
      final p = (value + i * 0.5) % 1.0;
      canvas.drawCircle(
        c,
        28 + (r - 28) * p,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = color.withValues(alpha: 0.35 * (1 - p)),
      );
    }
    // Track.
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = color.withValues(alpha: 0.15),
    );
    // Comet arc.
    final rect = Rect.fromCircle(center: c, radius: r);
    final start = value * 2 * math.pi;
    canvas.drawArc(
      rect,
      start,
      math.pi * 0.9,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: 0,
          endAngle: math.pi * 0.9,
          colors: [color.withValues(alpha: 0), alt],
          transform: GradientRotation(start),
        ).createShader(rect),
    );
    final head = c +
        Offset(
              math.cos(start + math.pi * 0.9),
              math.sin(start + math.pi * 0.9),
            ) *
            r;
    canvas.drawCircle(head, 4, Paint()..color = alt);
    canvas.drawCircle(head, 10, Paint()..color = alt.withValues(alpha: 0.25));
  }

  @override
  bool shouldRepaint(_OrbitPainter old) =>
      old.value != value || old.color != color;
}
