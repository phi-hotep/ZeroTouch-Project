import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/roster_plan.dart';
import '../../providers/roster_provider.dart';
import '../../theme/app_theme.dart';
import '../../widgets/zt_widgets.dart';
import 'action_style.dart';
import 'plan_row_tile.dart';

/// Rough per-action durations for the "about N s" estimate. A joiner was
/// measured at ~7 s on 2026-12-05; the others do fewer Graph calls.
int estimateApplySeconds(PlanSummary s) =>
    s.join * 7 + s.move * 4 + s.leave * 6;

class ReviewStep extends ConsumerStatefulWidget {
  const ReviewStep({super.key});

  @override
  ConsumerState<ReviewStep> createState() => _ReviewStepState();
}

class _ReviewStepState extends ConsumerState<ReviewStep> {
  final _search = TextEditingController();
  String _query = '';

  /// Leavers first (in red at the top, V2_PLAN Day 4), then what blocks apply,
  /// then the rest.
  static const _order = [
    PlanAction.leave,
    PlanAction.error,
    PlanAction.move,
    PlanAction.join,
    PlanAction.noChange,
  ];

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _matches(PlanRow r) {
    if (_query.isEmpty) return true;
    final q = _query.toLowerCase();
    return r.employeeId.toLowerCase().contains(q) ||
        r.title.toLowerCase().contains(q) ||
        (r.userPrincipalName ?? '').toLowerCase().contains(q) ||
        (r.department ?? '').toLowerCase().contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final state = ref.watch(rosterProvider);
    final plan = state.plan!;
    final s = plan.summary;

    final warnings = s.warnings
        .where((w) => w.code != 'massLeave' && w.code != 'licenseShortage')
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _FileBar(
          fileName: state.fileName ?? 'roster.csv',
          rows: s.rosterRows,
          generatedAt: plan.generatedAt,
          planning: state.planning,
          onReplan: () => ref.read(rosterProvider.notifier).replan(),
          onChange: () => ref.read(rosterProvider.notifier).reset(),
        ).ztIn(context),
        const SizedBox(height: 22),
        Text(
          s.line,
          key: const ValueKey('summaryLine'),
          style: context.text.titleMedium
              ?.copyWith(color: t.textMuted, fontWeight: FontWeight.w500),
        ).ztIn(context, delayMs: 40),
        const SizedBox(height: 14),
        StatGrid(
          children: [
            StatTile(
              label: 'Join',
              value: s.join,
              color: t.join,
              icon: Icons.person_add_alt_1_rounded,
              caption: 'accounts to create',
            ),
            StatTile(
              label: 'Move',
              value: s.move,
              color: t.move,
              icon: Icons.swap_horiz_rounded,
              caption: 'access to update',
            ),
            StatTile(
              label: 'Leave',
              value: s.leave,
              color: t.leave,
              icon: Icons.person_remove_alt_1_rounded,
              caption: 'to offboard',
            ),
            StatTile(
              label: 'Unchanged',
              value: s.noChange,
              color: t.same,
              icon: Icons.check_circle_outline_rounded,
              caption: 'already in sync',
            ),
            if (s.error > 0)
              StatTile(
                label: 'Errors',
                value: s.error,
                color: t.error,
                icon: Icons.error_outline_rounded,
                caption: 'block apply',
              ),
          ],
        ).ztIn(context, delayMs: 80),
        const SizedBox(height: 18),
        ..._notices(context, plan, warnings),
        if (plan.rows.length > 8) ...[
          const SizedBox(height: 6),
          TextField(
            controller: _search,
            onChanged: (v) => setState(() => _query = v.trim()),
            decoration: InputDecoration(
              hintText: 'Filter by name, employee id, UPN or department',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => setState(() {
                        _search.clear();
                        _query = '';
                      }),
                    ),
            ),
          ).ztIn(context, delayMs: 110),
          const SizedBox(height: 18),
        ],
        for (final a in _order)
          if (plan.rowsFor(a).where(_matches).isNotEmpty)
            _Section(
              key: ValueKey('section-${a.name}'),
              action: a,
              rows: plan.rowsFor(a).where(_matches).toList(),
              plan: plan,
              initiallyOpen: a != PlanAction.noChange || _query.isNotEmpty,
            ).ztIn(context, delayMs: 120),
      ],
    );
  }

  List<Widget> _notices(
    BuildContext context,
    RosterPlan plan,
    List<PlanIssue> warnings,
  ) {
    final t = context.zt;
    final s = plan.summary;
    final out = <Widget>[];
    void add(Widget w) =>
        out.addAll([w.ztIn(context, delayMs: 100), const SizedBox(height: 12)]);

    if (s.blockingErrors > 0) {
      add(
        ZtNotice(
          key: const ValueKey('blockingNotice'),
          color: t.error,
          icon: Icons.block_rounded,
          title:
              'Apply is blocked: ${s.blockingErrors} row${s.blockingErrors == 1 ? '' : 's'} in error',
          message:
              'Fix them in the roster and upload it again. Nothing has been written.',
        ),
      );
    }
    if (s.guardrailTriggered) {
      final pct = s.activeManagedUsers == 0
          ? 0
          : (s.leave * 100 / s.activeManagedUsers).round();
      add(
        ZtNotice(
          key: const ValueKey('guardrailNotice'),
          color: t.leave,
          icon: Icons.shield_outlined,
          title:
              'Mass-leave guardrail: ${s.leave} of ${s.activeManagedUsers} managed users ($pct%)',
          message:
              'More than ${(s.massLeaveThreshold * 100).round()}% of active managed users would be '
              'offboarded. Apply asks for an explicit confirmation.',
        ),
      );
    }
    if (s.actionCount == 0 && s.blockingErrors == 0) {
      add(
        ZtNotice(
          key: const ValueKey('inSyncNotice'),
          color: t.join,
          icon: Icons.verified_rounded,
          title: 'Entra ID already matches this roster',
          message: 'Every managed user is up to date. Nothing to apply.',
        ),
      );
    }
    if (s.licenseCheck.isNotEmpty) {
      add(_LicenseStrip(checks: s.licenseCheck));
    }
    for (final w in warnings) {
      add(
        ZtNotice(
          color: t.move,
          icon: Icons.info_outline_rounded,
          title: w.message,
        ),
      );
    }
    return out;
  }
}

class _FileBar extends StatelessWidget {
  const _FileBar({
    required this.fileName,
    required this.rows,
    required this.generatedAt,
    required this.planning,
    required this.onReplan,
    required this.onChange,
  });

  final String fileName;
  final int rows;
  final DateTime? generatedAt;
  final bool planning;
  final VoidCallback onReplan;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final at = generatedAt?.toLocal();
    final time = at == null
        ? ''
        : ' · planned ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: t.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(Icons.description_outlined, color: t.accent, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  '$rows roster row${rows == 1 ? '' : 's'}$time',
                  style: t.mono.copyWith(fontSize: 11.5, color: t.textMuted),
                ),
              ],
            ),
          ),
          Tooltip(
            message: 'Plan again (re-reads Entra ID)',
            child: IconButton(
              onPressed: planning ? null : onReplan,
              icon: planning
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: t.accent,
                      ),
                    )
                  : Icon(Icons.refresh_rounded, color: t.textMuted),
            ),
          ),
          const SizedBox(width: 4),
          if (MediaQuery.sizeOf(context).width < 560)
            IconButton(
              tooltip: 'Change file',
              onPressed: planning ? null : onChange,
              icon: Icon(Icons.swap_vert_rounded, color: t.textMuted),
            )
          else
            OutlinedButton.icon(
              onPressed: planning ? null : onChange,
              icon: const Icon(Icons.swap_vert_rounded, size: 18),
              label: const Text('Change file'),
            ),
        ],
      ),
    );
  }
}

class _LicenseStrip extends StatelessWidget {
  const _LicenseStrip({required this.checks});

  final List<LicenseCheck> checks;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return GlassCard(
      blur: false,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      radius: 16,
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.workspace_premium_outlined,
                  size: 18,
                  color: t.textMuted,
                ),
                const SizedBox(width: 8),
                Text(
                  'LICENSES',
                  style: t.mono.copyWith(
                    fontSize: 11,
                    letterSpacing: 1.8,
                    color: t.textMuted,
                  ),
                ),
              ],
            ),
          ),
          for (final c in checks)
            Tooltip(
              message: c.simulated
                  ? 'The license stage simulates: ${c.reason ?? 'no seats'}. Nothing is assigned or removed.'
                  : '${c.needed} needed, ${c.freed} freed, ${c.available} available',
              child: ZtPill(
                mono: true,
                color: c.simulated ? t.same : (c.sufficient ? t.join : t.leave),
                icon: c.simulated
                    ? Icons.science_outlined
                    : (c.sufficient
                        ? Icons.check_rounded
                        : Icons.warning_amber_rounded),
                label: c.simulated
                    ? '${c.skuPartNumber ?? 'No SKU'} · simulated'
                    : '${c.skuPartNumber} · ${c.needed} needed / ${c.available} free',
              ),
            ),
        ],
      ),
    );
  }
}

class _Section extends StatefulWidget {
  const _Section({
    super.key,
    required this.action,
    required this.rows,
    required this.plan,
    required this.initiallyOpen,
  });

  final PlanAction action;
  final List<PlanRow> rows;
  final RosterPlan plan;
  final bool initiallyOpen;

  @override
  State<_Section> createState() => _SectionState();
}

class _SectionState extends State<_Section> {
  late bool _open = widget.initiallyOpen;
  int _visible = 60;

  @override
  void didUpdateWidget(_Section old) {
    super.didUpdateWidget(old);
    if (widget.initiallyOpen && !old.initiallyOpen) _open = true;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final style = ActionStyle.of(context, widget.action);
    final rows = widget.rows.take(_visible).toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
              child: Row(
                children: [
                  Container(
                    width: 4,
                    height: 18,
                    decoration: BoxDecoration(
                      color: style.color,
                      borderRadius: BorderRadius.circular(2),
                      boxShadow: [
                        BoxShadow(
                          color: style.color.withValues(alpha: 0.7),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Icon(style.icon, size: 18, color: style.color),
                  const SizedBox(width: 8),
                  Text(
                    style.section.toUpperCase(),
                    style: t.mono.copyWith(
                      fontSize: 12.5,
                      letterSpacing: 2,
                      fontWeight: FontWeight.w700,
                      color: t.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  ZtPill(
                    label: '${widget.rows.length}',
                    color: style.color,
                    mono: true,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Divider(color: style.color.withValues(alpha: 0.25)),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    _open
                        ? Icons.unfold_less_rounded
                        : Icons.unfold_more_rounded,
                    size: 18,
                    color: t.textMuted,
                  ),
                ],
              ),
            ),
          ),
          if (_open) ...[
            const SizedBox(height: 8),
            for (final r in rows)
              PlanRowTile(
                key: ValueKey(
                  '${r.action.name}-${r.employeeId}-${r.rowNumber}',
                ),
                row: r,
                plan: widget.plan,
              ),
            if (widget.rows.length > rows.length)
              Center(
                child: TextButton(
                  onPressed: () => setState(() => _visible += 200),
                  child: Text('Show ${widget.rows.length - rows.length} more'),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Bottom bar on the review step: what apply will do, and the button.
class ApplyBar extends ConsumerWidget {
  const ApplyBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.zt;
    final state = ref.watch(rosterProvider);
    final plan = state.plan;
    if (plan == null) return const SizedBox.shrink();
    final s = plan.summary;
    final n = s.actionCount;

    final (String title, String detail) = s.blockingErrors > 0
        ? (
            'Apply is blocked',
            'Fix the ${s.blockingErrors} row(s) in error and upload the roster again.'
          )
        : n == 0
            ? ('Nothing to apply', 'Entra ID already matches this roster.')
            : (
                'Ready to apply $n action${n == 1 ? '' : 's'}',
                'About ${estimateApplySeconds(s)} s · leavers are disabled and retained, never deleted',
              );

    final enabled = plan.canApply && !state.planning;
    final button = GlowButton(
      key: const ValueKey('applyButton'),
      label: n == 0 ? 'Apply' : 'Apply $n action${n == 1 ? '' : 's'}',
      icon: s.guardrailTriggered ? Icons.shield_outlined : Icons.bolt_rounded,
      color: s.guardrailTriggered ? t.leave : null,
      onPressed: enabled ? () => confirmAndApply(context, ref, s) : null,
    );

    return GlassCard(
      radius: 20,
      padding: const EdgeInsets.fromLTRB(20, 14, 14, 14),
      glow: enabled ? (s.guardrailTriggered ? t.leave : t.accent) : null,
      child: LayoutBuilder(
        builder: (context, c) {
          final text = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: context.text.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(
                detail,
                style: context.text.bodySmall?.copyWith(color: t.textMuted),
              ),
            ],
          );
          if (c.maxWidth < 560) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [text, const SizedBox(height: 12), button],
            );
          }
          return Row(
            children: [
              Expanded(child: text),
              const SizedBox(width: 16),
              button,
            ],
          );
        },
      ),
    );
  }
}

/// Every apply is confirmed (it writes to the tenant). When the mass-leave
/// guardrail triggered, the person must type the number of leavers.
Future<void> confirmAndApply(
  BuildContext context,
  WidgetRef ref,
  PlanSummary s,
) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => s.guardrailTriggered
        ? _MassLeaveDialog(summary: s)
        : _ApplyDialog(summary: s),
  );
  if (ok == true) {
    await ref
        .read(rosterProvider.notifier)
        .apply(confirmMassLeave: s.guardrailTriggered);
  }
}

class _ApplyDialog extends StatelessWidget {
  const _ApplyDialog({required this.summary});

  final PlanSummary summary;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final s = summary;
    return AlertDialog(
      icon: Icon(Icons.bolt_rounded, color: t.accent, size: 30),
      title: Text(
        'Apply ${s.actionCount} change${s.actionCount == 1 ? '' : 's'} to Entra ID?',
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _breakdown(
              context,
              t.join,
              Icons.person_add_alt_1_rounded,
              s.join,
              'joiner',
              'create, license, groups',
            ),
            _breakdown(
              context,
              t.move,
              Icons.swap_horiz_rounded,
              s.move,
              'mover',
              'profile, manager, access',
            ),
            _breakdown(
              context,
              t.leave,
              Icons.person_remove_alt_1_rounded,
              s.leave,
              'leaver',
              'disable, revoke, reclaim, strip',
            ),
            const SizedBox(height: 10),
            Text(
              'This writes to your tenant. The server recomputes the plan from the same file before '
              'running it, and a summary is emailed when it is done.',
              style: context.text.bodySmall
                  ?.copyWith(color: t.textMuted, height: 1.5),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('confirmApply'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

class _MassLeaveDialog extends StatefulWidget {
  const _MassLeaveDialog({required this.summary});

  final PlanSummary summary;

  @override
  State<_MassLeaveDialog> createState() => _MassLeaveDialogState();
}

class _MassLeaveDialogState extends State<_MassLeaveDialog> {
  final _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final s = widget.summary;
    final pct = s.activeManagedUsers == 0
        ? 0
        : (s.leave * 100 / s.activeManagedUsers).round();
    final matches = _typed.text.trim() == '${s.leave}';
    return AlertDialog(
      icon: Icon(Icons.shield_outlined, color: t.leave, size: 32),
      title: const Text('Confirm mass leave'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ZtNotice(
              color: t.leave,
              icon: Icons.warning_amber_rounded,
              title:
                  '${s.leave} of ${s.activeManagedUsers} active managed users ($pct%) will be offboarded',
              message:
                  'Each one is disabled, signed out everywhere, stripped of licenses and groups. '
                  'Accounts are retained, not deleted.',
            ),
            const SizedBox(height: 18),
            Text('Type ${s.leave} to confirm', style: context.text.bodyMedium),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('massLeaveInput'),
              controller: _typed,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              style: t.mono.copyWith(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: t.textPrimary,
              ),
              decoration: InputDecoration(hintText: '${s.leave}'),
            ),
            if (s.join + s.move > 0) ...[
              const SizedBox(height: 12),
              Text(
                'The same run also applies ${s.join} joiner(s) and ${s.move} mover(s).',
                style: context.text.bodySmall?.copyWith(color: t.textMuted),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('confirmMassLeave'),
          style: FilledButton.styleFrom(
            backgroundColor: t.leave,
            foregroundColor: Colors.white,
          ),
          onPressed: matches ? () => Navigator.pop(context, true) : null,
          child: Text('Offboard ${s.leave} and apply'),
        ),
      ],
    );
  }
}

Widget _breakdown(
  BuildContext context,
  Color c,
  IconData icon,
  int n,
  String noun,
  String what,
) {
  final t = context.zt;
  final active = n > 0;
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Icon(
          icon,
          size: 18,
          color: active ? c : t.textMuted.withValues(alpha: 0.5),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 30,
          child: Text(
            '$n',
            style: t.mono.copyWith(
              fontWeight: FontWeight.w700,
              fontSize: 15,
              color: active ? t.textPrimary : t.textMuted,
            ),
          ),
        ),
        Text(
          '$noun${n == 1 ? '' : 's'}',
          style: context.text.bodyMedium
              ?.copyWith(color: active ? t.textPrimary : t.textMuted),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            what,
            overflow: TextOverflow.ellipsis,
            style: context.text.bodySmall?.copyWith(color: t.textMuted),
          ),
        ),
      ],
    ),
  );
}
