import 'package:flutter/material.dart';

import '../../models/roster_plan.dart';
import '../../theme/app_theme.dart';
import '../../widgets/zt_widgets.dart';
import 'action_style.dart';

/// One plan row: a compact line (id, name, what changes) that expands into
/// the full diff (attributes, groups, licenses, manager, issues).
class PlanRowTile extends StatefulWidget {
  const PlanRowTile({super.key, required this.row, required this.plan});

  final PlanRow row;
  final RosterPlan plan;

  @override
  State<PlanRowTile> createState() => _PlanRowTileState();
}

class _PlanRowTileState extends State<PlanRowTile> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final row = widget.row;
    final style = ActionStyle.of(context, row.action);
    final narrow = MediaQuery.sizeOf(context).width < 640;

    final headline = Row(
      children: [
        IdChip(row.employeeId, color: style.color),
        const SizedBox(width: 12),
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
                  style: t.mono.copyWith(fontSize: 11.5, color: t.textMuted),
                ),
            ],
          ),
        ),
        if (!narrow) ...[
          const SizedBox(width: 12),
          // Right-aligned next to the chevron, capped so long names still fit.
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: _Department(row: row),
          ),
        ],
        const SizedBox(width: 12),
        if (row.issues.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Tooltip(
              message: '${row.issues.length} issue(s)',
              child: Icon(
                row.issues.any((i) => i.isError)
                    ? Icons.error_rounded
                    : Icons.warning_amber_rounded,
                size: 18,
                color: row.issues.any((i) => i.isError) ? t.error : t.move,
              ),
            ),
          ),
        AnimatedRotation(
          turns: _open ? 0.5 : 0,
          duration: const Duration(milliseconds: 200),
          child: Icon(Icons.expand_more_rounded, color: t.textMuted),
        ),
      ],
    );

    final chips = _summaryChips(context, row);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: t.glassFill,
        border: Border.all(
          color: _open ? style.color.withValues(alpha: 0.4) : t.glassBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 3,
              decoration: BoxDecoration(
                color: style.color,
                boxShadow: [
                  BoxShadow(
                    color: style.color.withValues(alpha: 0.6),
                    blurRadius: 8,
                  ),
                ],
              ),
            ),
            Expanded(
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: () => setState(() => _open = !_open),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        headline,
                        if (narrow) ...[
                          const SizedBox(height: 8),
                          _Department(row: row),
                        ],
                        if (chips.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Wrap(spacing: 6, runSpacing: 6, children: chips),
                        ],
                        AnimatedSize(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: _open
                              ? _Details(row: row, plan: widget.plan)
                              : const SizedBox(width: double.infinity),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _summaryChips(BuildContext context, PlanRow row) {
    final t = context.zt;
    String n(int v, String w) => '$v $w${v == 1 ? '' : 's'}';
    return [
      if (row.isSynced)
        ZtPill(
          label: 'Synced from AD',
          color: t.accentAlt,
          icon: Icons.sync_rounded,
        ),
      if (row.action == PlanAction.leave)
        ZtPill(
          label: 'Disable · revoke · retain',
          color: t.leave,
          icon: Icons.lock_outline_rounded,
        ),
      if (row.groupsToAdd.isNotEmpty)
        ZtPill(label: '+${n(row.groupsToAdd.length, 'group')}', color: t.join),
      if (row.groupsToRemove.isNotEmpty)
        ZtPill(
          label: '−${n(row.groupsToRemove.length, 'group')}',
          color: t.leave,
        ),
      for (final l in row.licensesToAdd)
        ZtPill(label: '+$l', color: t.join, mono: true),
      for (final l in row.licensesToRemove)
        ZtPill(label: '−$l', color: t.leave, mono: true),
      for (final c in row.changes.where((c) => c.attribute != 'department'))
        ZtPill(
          label: _attrLabel(c.attribute),
          color: t.move,
          icon: Icons.edit_outlined,
        ),
      if (row.manager?.pending ?? false)
        ZtPill(
          label: 'Manager joins in this run',
          color: t.accentAlt,
          icon: Icons.schedule_rounded,
        ),
    ];
  }
}

String _attrLabel(String a) => switch (a) {
      'jobTitle' => 'Job title',
      'manager' => 'Manager',
      'department' => 'Department',
      _ => a,
    };

class _Department extends StatelessWidget {
  const _Department({required this.row});

  final PlanRow row;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final change = row.change('department');
    final style = context.text.bodySmall?.copyWith(color: t.textMuted);
    if (change != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              (change.from ?? '').isEmpty ? '(none)' : change.from!,
              style: style,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Icon(Icons.arrow_forward_rounded, size: 14, color: t.move),
          ),
          Flexible(
            child: Text(
              change.to ?? '',
              overflow: TextOverflow.ellipsis,
              style: style?.copyWith(
                color: t.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      );
    }
    return Text(
      row.department ?? '',
      style: style,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.row, required this.plan});

  final PlanRow row;
  final RosterPlan plan;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final blocks = <Widget>[];

    if (row.action == PlanAction.leave) {
      blocks.add(
        _Block(
          title: 'Offboarding pipeline',
          child: Text(
            row.isSynced
                ? 'Synced account: apply skips it. Disable it in on-prem AD.'
                : 'Snapshot, disable sign-in, revoke sessions, reclaim licenses, '
                    'remove from groups, report. The account is retained, not deleted.',
            style: context.text.bodySmall
                ?.copyWith(color: t.textMuted, height: 1.5),
          ),
        ),
      );
    }
    if (row.changes.isNotEmpty) {
      blocks.add(
        _Block(
          title: 'Attributes',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final c in row.changes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${_attrLabel(c.attribute)}  ',
                          style: TextStyle(color: t.textMuted),
                        ),
                        TextSpan(
                          text: (c.from ?? '').isEmpty ? '(none)' : c.from,
                          style: TextStyle(
                            color: t.textMuted,
                            decoration: TextDecoration.lineThrough,
                          ),
                        ),
                        TextSpan(
                          text: '  →  ',
                          style: TextStyle(color: t.move),
                        ),
                        TextSpan(
                          text: c.to ?? '',
                          style: TextStyle(
                            color: t.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    style: context.text.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      );
    }
    if (row.groupsToAdd.isNotEmpty || row.groupsToRemove.isNotEmpty) {
      blocks.add(
        _Block(
          title: 'Groups',
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final g in row.groupsToAdd)
                ZtPill(
                  label: plan.groupName(g),
                  color: t.join,
                  icon: Icons.add_rounded,
                ),
              for (final g in row.groupsToRemove)
                ZtPill(
                  label: plan.groupName(g),
                  color: t.leave,
                  icon: Icons.remove_rounded,
                ),
            ],
          ),
        ),
      );
    }
    if (row.licensesToAdd.isNotEmpty || row.licensesToRemove.isNotEmpty) {
      blocks.add(
        _Block(
          title: 'Licenses',
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final l in row.licensesToAdd)
                ZtPill(
                  label: l,
                  color: t.join,
                  icon: Icons.add_rounded,
                  mono: true,
                ),
              for (final l in row.licensesToRemove)
                ZtPill(
                  label: l,
                  color: t.leave,
                  icon: Icons.remove_rounded,
                  mono: true,
                ),
            ],
          ),
        ),
      );
    }
    if (row.manager != null) {
      final m = row.manager!;
      blocks.add(
        _Block(
          title: 'Manager',
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IdChip(m.employeeId),
              if ((m.userPrincipalName ?? '').isNotEmpty)
                Text(
                  m.userPrincipalName!,
                  style: t.mono.copyWith(fontSize: 12, color: t.textMuted),
                ),
              if (m.pending)
                ZtPill(label: 'created in this run', color: t.accentAlt),
            ],
          ),
        ),
      );
    }
    if (row.issues.isNotEmpty) {
      blocks.add(
        _Block(
          title: 'Issues',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final i in row.issues)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        i.isError
                            ? Icons.error_rounded
                            : Icons.warning_amber_rounded,
                        size: 16,
                        color: i.isError ? t.error : t.move,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          i.message,
                          style: context.text.bodySmall
                              ?.copyWith(color: t.textPrimary, height: 1.45),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final meta = [
      if (row.rowNumber != null) 'CSV line ${row.rowNumber}',
      if (row.action == PlanAction.leave) 'Not in the roster',
      if (row.action == PlanAction.join) 'Account to create',
    ];

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Divider(color: t.glassBorder, height: 1),
          const SizedBox(height: 14),
          if (blocks.isEmpty)
            Text(
              'No change for this employee.',
              style: context.text.bodySmall?.copyWith(color: t.textMuted),
            )
          else
            Wrap(spacing: 28, runSpacing: 16, children: blocks),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              meta.join(' · '),
              style: t.mono.copyWith(fontSize: 11, color: t.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _Block extends StatelessWidget {
  const _Block({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 180, maxWidth: 460),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title.toUpperCase(),
            style: t.mono.copyWith(
              fontSize: 10.5,
              letterSpacing: 1.6,
              color: t.textMuted,
            ),
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}
