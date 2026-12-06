import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../models/roster_plan.dart';
import '../../theme/app_theme.dart';

/// Color, icon and section title for each plan action.
class ActionStyle {
  const ActionStyle(this.color, this.icon, this.section);

  final Color color;
  final IconData icon;
  final String section;

  static ActionStyle of(BuildContext context, PlanAction a) {
    final t = context.zt;
    return switch (a) {
      PlanAction.join =>
        ActionStyle(t.join, Icons.person_add_alt_1_rounded, 'Joiners'),
      PlanAction.move =>
        ActionStyle(t.move, Icons.swap_horiz_rounded, 'Movers'),
      PlanAction.leave =>
        ActionStyle(t.leave, Icons.person_remove_alt_1_rounded, 'Leavers'),
      PlanAction.noChange =>
        ActionStyle(t.same, Icons.check_circle_outline_rounded, 'Unchanged'),
      PlanAction.error =>
        ActionStyle(t.error, Icons.error_outline_rounded, 'Errors'),
    };
  }

  static ({Color color, IconData icon, String label}) status(
    BuildContext context,
    ApplyStatus s,
  ) {
    final t = context.zt;
    return switch (s) {
      ApplyStatus.applied => (
          color: t.join,
          icon: Icons.check_rounded,
          label: 'Applied'
        ),
      ApplyStatus.failed => (
          color: t.leave,
          icon: Icons.close_rounded,
          label: 'Failed'
        ),
      ApplyStatus.skipped => (
          color: t.move,
          icon: Icons.redo_rounded,
          label: 'Skipped'
        ),
      ApplyStatus.whatIf => (
          color: t.same,
          icon: Icons.visibility_outlined,
          label: 'Dry run'
        ),
    };
  }
}

extension ZtEntrance on Widget {
  /// Fade-and-rise entrance; a no-op when the OS asks for reduced motion.
  Widget ztIn(BuildContext context, {int delayMs = 0}) {
    if (context.reduceMotion) return this;
    return animate(delay: delayMs.ms)
        .fadeIn(duration: 380.ms, curve: Curves.easeOut)
        .slideY(
          begin: 0.04,
          end: 0,
          duration: 420.ms,
          curve: Curves.easeOutCubic,
        );
  }
}

/// Monospace id chip, e.g. `E1042`.
class IdChip extends StatelessWidget {
  const IdChip(this.id, {super.key, this.color});

  final String id;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final c = color ?? t.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: c.withValues(alpha: 0.25)),
      ),
      child: Text(
        id.isEmpty ? '(no id)' : id,
        style: t.mono.copyWith(
          fontSize: 12,
          color: t.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
