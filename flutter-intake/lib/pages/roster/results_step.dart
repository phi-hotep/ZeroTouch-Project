import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/roster_plan.dart';
import '../../providers/roster_provider.dart';
import '../../services/csv_report.dart';
import '../../services/download.dart';
import '../../theme/app_theme.dart';
import '../../widgets/zt_widgets.dart';
import 'action_style.dart';

class ResultsStep extends ConsumerWidget {
  const ResultsStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(rosterProvider);
    if (state.applyError != null) {
      return _Unknown(message: state.applyError!, planning: state.planning);
    }
    final outcome = state.outcome;
    if (outcome == null) return const SizedBox.shrink();
    if (outcome.refused) {
      return _Refused(
        refusal: outcome.result.refusal!,
        message: outcome.refusalMessage,
      );
    }
    return _Done(result: outcome.result, planning: state.planning);
  }
}

// ── success (possibly with failed rows) ────────────────────────────────────

class _Done extends ConsumerWidget {
  const _Done({required this.result, required this.planning});

  final ApplyResult result;
  final bool planning;

  void _download(BuildContext context) {
    try {
      downloadTextFile(
        applyReportFileName(DateTime.now()),
        buildApplyReportCsv(result),
      );
    } on UnsupportedError catch (e) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('${e.message}')));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.zt;
    final s = result.summary;
    final total = result.rows.length;
    final allGood = s.failed == 0;
    final color = allGood ? t.join : t.move;

    final title = total == 0
        ? 'Nothing to apply'
        : allGood
            ? (s.skipped == 0
                ? 'All $total action${total == 1 ? '' : 's'} applied'
                : '${s.applied} applied, ${s.skipped} skipped')
            : '${s.applied} applied, ${s.failed} failed';

    final email = result.summaryEmail;
    final emailText = email == null
        ? null
        : email.sent
            ? 'Summary emailed'
            : email.simulated
                ? 'Summary email simulated (no email key)'
                : 'Summary not emailed: ${email.reason ?? 'unknown reason'}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlassCard(
          glow: color,
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
          child: Column(
            children: [
              _HaloIcon(
                icon:
                    allGood ? Icons.check_rounded : Icons.priority_high_rounded,
                color: color,
              ),
              const SizedBox(height: 20),
              Text(
                title,
                key: const ValueKey('resultTitle'),
                textAlign: TextAlign.center,
                style: context.text.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.6,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                [
                  'in ${s.durationSeconds.toStringAsFixed(1)} s',
                  if (emailText != null) emailText,
                ].join(' · '),
                textAlign: TextAlign.center,
                style: t.mono.copyWith(fontSize: 13, color: t.textMuted),
              ),
              const SizedBox(height: 24),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 12,
                children: [
                  GlowButton(
                    key: const ValueKey('downloadReport'),
                    label: 'Download CSV report',
                    icon: Icons.download_rounded,
                    onPressed: total == 0 ? null : () => _download(context),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('verifyButton'),
                    onPressed: planning
                        ? null
                        : () => ref.read(rosterProvider.notifier).replan(),
                    icon: planning
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: t.accent,
                            ),
                          )
                        : const Icon(Icons.fact_check_outlined, size: 18),
                    label: const Text('Verify: plan again'),
                  ),
                  TextButton.icon(
                    onPressed: () => ref.read(rosterProvider.notifier).reset(),
                    icon: const Icon(Icons.restart_alt_rounded, size: 18),
                    label: const Text('New roster'),
                  ),
                ],
              ),
            ],
          ),
        ).ztIn(context),
        const SizedBox(height: 18),
        StatGrid(
          children: [
            StatTile(
              label: 'Applied',
              value: s.applied,
              color: t.join,
              icon: Icons.check_circle_outline_rounded,
            ),
            StatTile(
              label: 'Failed',
              value: s.failed,
              color: t.leave,
              icon: Icons.cancel_outlined,
            ),
            StatTile(
              label: 'Skipped',
              value: s.skipped,
              color: t.move,
              icon: Icons.redo_rounded,
            ),
            StatTile(
              label: 'Seconds',
              value: s.durationSeconds.round(),
              color: t.accentAlt,
              icon: Icons.timer_outlined,
              dimWhenZero: false,
            ),
          ],
        ).ztIn(context, delayMs: 80),
        const SizedBox(height: 18),
        if (s.leave > 0)
          ZtNotice(
            color: t.accentAlt,
            icon: Icons.inventory_2_outlined,
            title: 'Leavers are disabled and retained, not deleted',
            message:
                'Deletion is a separate, manual step after the retention period.',
          ).ztIn(context, delayMs: 120),
        const SizedBox(height: 18),
        for (var i = 0; i < result.rows.length; i++)
          _ResultRow(row: result.rows[i])
              .ztIn(context, delayMs: 140 + (i.clamp(0, 12) * 30)),
      ],
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.row});

  final ApplyRow row;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final a = ActionStyle.of(context, row.action);
    final st = ActionStyle.status(context, row.status);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: t.glassFill,
        border: Border.all(
          color: row.status == ApplyStatus.failed
              ? t.leave.withValues(alpha: 0.45)
              : t.glassBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 3, color: a.color),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(a.icon, size: 18, color: a.color),
                        const SizedBox(width: 10),
                        IdChip(row.employeeId, color: a.color),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                row.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.text.titleSmall
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                              if ((row.userPrincipalName ?? '').isNotEmpty)
                                Text(
                                  row.userPrincipalName!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.mono.copyWith(
                                    fontSize: 11.5,
                                    color: t.textMuted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${(row.durationMs / 1000).toStringAsFixed(1)} s',
                          style: t.mono
                              .copyWith(fontSize: 11.5, color: t.textMuted),
                        ),
                        const SizedBox(width: 10),
                        ZtPill(
                          label: st.label,
                          color: st.color,
                          icon: st.icon,
                          solid: row.status == ApplyStatus.applied,
                        ),
                      ],
                    ),
                    if ((row.message ?? '').isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        row.message!,
                        style: context.text.bodySmall?.copyWith(
                          color: row.status == ApplyStatus.failed
                              ? t.leave
                              : t.textMuted,
                          height: 1.45,
                        ),
                      ),
                    ],
                    for (final n in row.notes)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.subdirectory_arrow_right_rounded,
                              size: 14,
                              color: t.textMuted,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                n,
                                style: context.text.bodySmall?.copyWith(
                                  color: t.textMuted,
                                  height: 1.45,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── refused (409): nothing was written ─────────────────────────────────────

class _Refused extends ConsumerWidget {
  const _Refused({required this.refusal, this.message});

  final ApplyRefusal refusal;
  final String? message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.zt;
    final title = switch (refusal.code) {
      'blockingErrors' => 'Apply refused: the roster has errors',
      'massLeave' => 'Apply refused: mass leave not confirmed',
      'tooManyActions' => 'Apply refused: too many actions for one run',
      _ => 'Apply refused',
    };
    return GlassCard(
      glow: t.leave,
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
      child: Column(
        children: [
          _HaloIcon(icon: Icons.block_rounded, color: t.leave),
          const SizedBox(height: 20),
          Text(
            title,
            key: const ValueKey('refusalTitle'),
            textAlign: TextAlign.center,
            style: context.text.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Text(
              message ?? refusal.message,
              textAlign: TextAlign.center,
              style: context.text.bodyMedium
                  ?.copyWith(color: t.textMuted, height: 1.5),
            ),
          ),
          const SizedBox(height: 14),
          ZtPill(
            label: 'Nothing was written to Entra ID',
            color: t.join,
            icon: Icons.verified_user_outlined,
          ),
          const SizedBox(height: 24),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              GlowButton(
                label: 'Back to review',
                icon: Icons.arrow_back_rounded,
                onPressed: () =>
                    ref.read(rosterProvider.notifier).backToReview(),
              ),
              TextButton.icon(
                onPressed: () => ref.read(rosterProvider.notifier).reset(),
                icon: const Icon(Icons.restart_alt_rounded, size: 18),
                label: const Text('New roster'),
              ),
            ],
          ),
        ],
      ),
    ).ztIn(context);
  }
}

// ── no answer: outcome unknown ─────────────────────────────────────────────

class _Unknown extends ConsumerWidget {
  const _Unknown({required this.message, required this.planning});

  final String message;
  final bool planning;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.zt;
    final err = ref.watch(rosterProvider).error;
    return GlassCard(
      glow: t.move,
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
      child: Column(
        children: [
          _HaloIcon(icon: Icons.help_outline_rounded, color: t.move),
          const SizedBox(height: 20),
          Text(
            'The outcome could not be confirmed',
            textAlign: TextAlign.center,
            style: context.text.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Text(
              '$message\n\nEvery stage is idempotent: planning the same file again shows exactly what is left, '
              'and applying again only does what is missing.',
              textAlign: TextAlign.center,
              style: context.text.bodyMedium
                  ?.copyWith(color: t.textMuted, height: 1.5),
            ),
          ),
          if (err != null) ...[
            const SizedBox(height: 14),
            Text(
              err,
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(color: t.leave),
            ),
          ],
          const SizedBox(height: 24),
          GlowButton(
            label: 'Plan again to check',
            icon: Icons.fact_check_outlined,
            busy: planning,
            onPressed: () => ref.read(rosterProvider.notifier).replan(),
          ),
        ],
      ),
    ).ztIn(context);
  }
}

class _HaloIcon extends StatelessWidget {
  const _HaloIcon({required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 76,
      height: 76,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [
            color.withValues(alpha: 0.35),
            color.withValues(alpha: 0.05),
          ],
        ),
        border: Border.all(color: color.withValues(alpha: 0.6), width: 1.5),
        boxShadow: [
          BoxShadow(color: color.withValues(alpha: 0.45), blurRadius: 36),
        ],
      ),
      child: Icon(icon, color: color, size: 38),
    );
  }
}
