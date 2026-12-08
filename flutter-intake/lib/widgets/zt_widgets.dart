import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Flat card: solid surface and a hairline border. [highlight] colors the
/// border to mark the card as active (selected action, guardrail, drop zone).
class ZtCard extends StatelessWidget {
  const ZtCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(24),
    this.radius = 18,
    this.highlight,
    this.borderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? highlight;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        color: t.surface,
        border: Border.all(
          color: borderColor ??
              highlight?.withValues(alpha: t.isDark ? 0.55 : 0.6) ??
              t.border,
        ),
      ),
      child: child,
    );
  }
}

/// Eyebrow + big title + subtitle at the top of a page.
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.eyebrow,
    required this.title,
    required this.subtitle,
  });

  final String eyebrow;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          eyebrow.toUpperCase(),
          style: t.mono.copyWith(
            color: t.accent,
            fontSize: 12,
            letterSpacing: 2.4,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          title,
          style: context.text.displaySmall?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -1.2,
            color: t.textPrimary,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          subtitle,
          style:
              context.text.bodyLarge?.copyWith(color: t.textMuted, height: 1.5),
        ),
      ],
    );
  }
}

/// Small rounded label: status, ids, counts.
class ZtPill extends StatelessWidget {
  const ZtPill({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.mono = false,
    this.solid = false,
  });

  final String label;
  final Color color;
  final IconData? icon;
  final bool mono;
  final bool solid;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final fg =
        solid ? (t.isDark ? const Color(0xFF04120D) : Colors.white) : color;
    final style =
        (mono ? t.mono : context.text.labelMedium ?? const TextStyle())
            .copyWith(color: fg, fontSize: 12, fontWeight: FontWeight.w600);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: solid ? color : color.withValues(alpha: t.isDark ? 0.13 : 0.11),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: solid ? 0 : 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(label, style: style, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }
}

/// Animated number (counts up from 0 on first build).
class CountUp extends StatelessWidget {
  const CountUp({super.key, required this.value, this.style});

  final int value;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: value.toDouble()),
      duration: context.reduceMotion
          ? Duration.zero
          : Duration(milliseconds: 500 + (value.clamp(0, 50) * 14)),
      curve: Curves.easeOutCubic,
      builder: (context, v, _) => Text('${v.round()}', style: style),
    );
  }
}

/// Card with a big number: the plan and results counters.
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
    this.caption,
    this.dimWhenZero = true,
  });

  final String label;
  final int value;
  final Color color;
  final IconData icon;
  final String? caption;
  final bool dimWhenZero;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final active = value > 0 || !dimWhenZero;
    final c = active ? color : t.textMuted.withValues(alpha: 0.7);
    return Semantics(
      label: '$label: $value',
      child: ZtCard(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        borderColor: active ? color.withValues(alpha: 0.45) : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: c.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(icon, size: 16, color: c),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label.toUpperCase(),
                    overflow: TextOverflow.ellipsis,
                    style: t.mono.copyWith(
                      fontSize: 11,
                      letterSpacing: 1.6,
                      color: t.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            CountUp(
              value: value,
              style: t.mono.copyWith(
                fontSize: 40,
                height: 1,
                fontWeight: FontWeight.w700,
                color: active ? color : t.textMuted,
              ),
            ),
            if (caption != null) ...[
              const SizedBox(height: 8),
              Text(
                caption!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text.bodySmall?.copyWith(color: t.textMuted),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Lays out stat tiles in a responsive grid (2 to 5 per row).
class StatGrid extends StatelessWidget {
  const StatGrid({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final perRow = c.maxWidth >= 860
            ? children.length.clamp(1, 5)
            : c.maxWidth >= 520
                ? 3
                : 2;
        const gap = 14.0;
        final w = (c.maxWidth - gap * (perRow - 1)) / perRow;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final child in children) SizedBox(width: w, child: child),
          ],
        );
      },
    );
  }
}

/// Colored banner for warnings, blockers and outcomes.
class ZtNotice extends StatelessWidget {
  const ZtNotice({
    super.key,
    required this.color,
    required this.icon,
    required this.title,
    this.message,
    this.trailing,
  });

  final Color color;
  final IconData icon;
  final String title;
  final String? message;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: color.withValues(alpha: t.isDark ? 0.09 : 0.08),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: context.text.titleSmall?.copyWith(
                    color: t.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (message != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    message!,
                    style: context.text.bodySmall?.copyWith(
                      color: t.textMuted,
                      height: 1.45,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 12), trailing!],
        ],
      ),
    );
  }
}

/// Horizontal step indicator: Upload, Review, Apply, Results.
class StepIndicator extends StatelessWidget {
  const StepIndicator({super.key, required this.steps, required this.current});

  final List<String> steps;
  final int current;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final children = <Widget>[];
    for (var i = 0; i < steps.length; i++) {
      final done = i < current;
      final active = i == current;
      final c = active || done ? t.accent : t.textMuted.withValues(alpha: 0.6);
      children.add(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color:
                    done ? t.accent : c.withValues(alpha: active ? 0.16 : 0.06),
                border:
                    Border.all(color: c.withValues(alpha: active ? 0.9 : 0.4)),
              ),
              child: done
                  ? Icon(
                      Icons.check_rounded,
                      size: 15,
                      color: t.isDark ? const Color(0xFF04120D) : Colors.white,
                    )
                  : Text(
                      '${i + 1}',
                      style: t.mono.copyWith(
                        fontSize: 12,
                        color: c,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
            ),
            const SizedBox(width: 8),
            Text(
              steps[i],
              style: context.text.labelLarge?.copyWith(
                color: active ? t.textPrimary : t.textMuted,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      );
      if (i < steps.length - 1) {
        children.add(
          Expanded(
            child: Container(
              height: 1.5,
              margin: const EdgeInsets.symmetric(horizontal: 12),
              color: done ? t.accent : t.border,
            ),
          ),
        );
      }
    }
    return LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth < 560) {
          // Compact: "Step 2 of 4 · Review" with a progress bar.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'STEP ${current + 1} OF ${steps.length} · ${steps[current].toUpperCase()}',
                style: t.mono.copyWith(
                  fontSize: 11,
                  letterSpacing: 1.6,
                  color: t.accent,
                ),
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: (current + 1) / steps.length,
                  minHeight: 4,
                  backgroundColor: t.border,
                  color: t.accent,
                ),
              ),
            ],
          );
        }
        return Row(children: children);
      },
    );
  }
}

/// Primary call to action: solid fill in the action's color.
class ZtButton extends StatelessWidget {
  const ZtButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.color,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Color? color;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final base = color ?? t.accent;
    final enabled = onPressed != null && !busy;
    final fg = t.isDark ? const Color(0xFF03130E) : Colors.white;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: enabled ? base : t.textMuted.withValues(alpha: 0.18),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: enabled ? onPressed : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (busy)
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: fg),
                  )
                else if (icon != null)
                  Icon(icon, size: 18, color: enabled ? fg : t.textMuted),
                if (busy || icon != null) const SizedBox(width: 10),
                Text(
                  label,
                  style: context.text.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: enabled ? fg : t.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
