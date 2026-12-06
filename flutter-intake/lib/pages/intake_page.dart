import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/lifecycle_request.dart';
import '../providers/submission_provider.dart';
import '../services/lifecycle_api.dart';
import '../theme/app_theme.dart';
import '../widgets/zt_widgets.dart';
import 'roster/action_style.dart' show ZtEntrance;

/// Unified single-request form. The action selector (Joiner / Mover / Leaver)
/// determines which fields are shown, the equivalent of section branching in
/// a Google Form. The wire contract is unchanged (see LifecycleRequest).
class IntakePage extends ConsumerStatefulWidget {
  const IntakePage({super.key});

  @override
  ConsumerState<IntakePage> createState() => _IntakePageState();
}

class _IntakePageState extends ConsumerState<IntakePage> {
  final _formKey = GlobalKey<FormState>();

  LifecycleAction _action = LifecycleAction.joiner;

  // Joiner
  final _employeeId = TextEditingController();
  final _firstName = TextEditingController();
  final _lastName = TextEditingController();
  final _jobTitle = TextEditingController();
  final _personalEmail = TextEditingController();
  String? _department;

  // Mover / Leaver
  final _identity = TextEditingController();
  String? _newDepartment;
  DateTime? _lastDay;
  bool _removeStaleAccess = false;

  static const _departments = ['Engineering', 'Sales', 'Finance'];

  @override
  void dispose() {
    _employeeId.dispose();
    _firstName.dispose();
    _lastName.dispose();
    _jobTitle.dispose();
    _personalEmail.dispose();
    _identity.dispose();
    super.dispose();
  }

  void _resetFieldsForAction() {
    // Clear validation errors on now-hidden fields.
    _formKey.currentState?.reset();
    _removeStaleAccess = false;
  }

  LifecycleRequest _buildRequest() {
    return switch (_action) {
      LifecycleAction.joiner => LifecycleRequest(
          action: _action,
          employeeId: _employeeId.text.trim(),
          firstName: _firstName.text.trim(),
          lastName: _lastName.text.trim(),
          department: _department,
          jobTitle:
              _jobTitle.text.trim().isEmpty ? null : _jobTitle.text.trim(),
          personalEmail: _personalEmail.text.trim(),
        ),
      LifecycleAction.mover => LifecycleRequest(
          action: _action,
          identity: _identity.text.trim(),
          newDepartment: _newDepartment,
          removeStaleAccess: _removeStaleAccess,
        ),
      LifecycleAction.leaver => LifecycleRequest(
          action: _action,
          identity: _identity.text.trim(),
          lastDay: _lastDay,
        ),
    };
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    await ref.read(submissionProvider.notifier).submit(_buildRequest());
  }

  Color _actionColor(BuildContext context, LifecycleAction a) {
    final t = context.zt;
    return switch (a) {
      LifecycleAction.joiner => t.join,
      LifecycleAction.mover => t.move,
      LifecycleAction.leaver => t.leave,
    };
  }

  @override
  Widget build(BuildContext context) {
    final submission = ref.watch(submissionProvider);
    final isLoading = submission.isLoading;
    final color = _actionColor(context, _action);

    final form = GlassCard(
      glow: color,
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ActionSelector(
              selected: _action,
              colorOf: (a) => _actionColor(context, a),
              onChanged: isLoading
                  ? null
                  : (a) {
                      setState(() => _action = a);
                      _resetFieldsForAction();
                      ref.read(submissionProvider.notifier).reset();
                    },
            ),
            const SizedBox(height: 24),
            AnimatedSize(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: Column(
                key: ValueKey(_action),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _fieldsForAction(),
              ),
            ),
            const SizedBox(height: 8),
            GlowButton(
              label: isLoading
                  ? 'Processing…'
                  : 'Submit ${_action.label.toLowerCase()}',
              icon: Icons.send_rounded,
              color: color,
              busy: isLoading,
              onPressed: _submit,
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              child: _ResultCard(submission: submission),
            ),
          ],
        ),
      ),
    );

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const PageHeader(
                eyebrow: 'Single request',
                title: 'One person, one change',
                subtitle:
                    'Onboard a new hire, move someone to another department, '
                    'or offboard a leaver. ZeroTouch runs the whole pipeline.',
              ),
              const SizedBox(height: 28),
              LayoutBuilder(
                builder: (context, c) {
                  final pipeline =
                      _PipelinePanel(action: _action, color: color);
                  if (c.maxWidth < 860) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        form.ztIn(context),
                        const SizedBox(height: 18),
                        pipeline,
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 3, child: form.ztIn(context)),
                      const SizedBox(width: 20),
                      Expanded(
                        flex: 2,
                        child: pipeline.ztIn(context, delayMs: 90),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _fieldsForAction() {
    return switch (_action) {
      LifecycleAction.joiner => [
          _text(
            _employeeId,
            'Employee ID',
            required: true,
            maxLength: employeeIdMaxLength,
            icon: Icons.badge_outlined,
          ),
          _pair(
            _text(_firstName, 'First name', required: true),
            _text(_lastName, 'Last name', required: true),
          ),
          _departmentDropdown(
            value: _department,
            label: 'Department',
            onChanged: (v) => setState(() => _department = v),
          ),
          _text(
            _jobTitle,
            'Job title (optional)',
            icon: Icons.work_outline_rounded,
          ),
          _text(
            _personalEmail,
            'Personal email',
            required: true,
            email: true,
            icon: Icons.alternate_email_rounded,
          ),
        ],
      LifecycleAction.mover => [
          _text(
            _identity,
            'Work email (UPN)',
            required: true,
            email: true,
            icon: Icons.alternate_email_rounded,
          ),
          _departmentDropdown(
            value: _newDepartment,
            label: 'New department',
            onChanged: (v) => setState(() => _newDepartment = v),
          ),
          _removeStaleAccessCheckbox(),
        ],
      LifecycleAction.leaver => [
          _text(
            _identity,
            'Work email (UPN)',
            required: true,
            email: true,
            icon: Icons.alternate_email_rounded,
          ),
          _lastDayPicker(),
        ],
    };
  }

  // ── Field widgets ─────────────────────────────────────────────────────────

  Widget _pair(Widget a, Widget b) => LayoutBuilder(
        builder: (context, c) => c.maxWidth < 420
            ? Column(children: [a, b])
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: a),
                  const SizedBox(width: 14),
                  Expanded(child: b),
                ],
              ),
      );

  Widget _text(
    TextEditingController controller,
    String label, {
    bool required = false,
    bool email = false,
    int? maxLength,
    IconData? icon,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextFormField(
        controller: controller,
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: icon == null ? null : Icon(icon, size: 20),
        ),
        keyboardType: email ? TextInputType.emailAddress : TextInputType.text,
        validator: (value) {
          final v = value?.trim() ?? '';
          if (required && v.isEmpty) return 'This field is required';
          if (maxLength != null && v.length > maxLength) {
            return 'At most $maxLength characters';
          }
          if (email && v.isNotEmpty && !v.contains('@')) {
            return 'Invalid email';
          }
          return null;
        },
      ),
    );
  }

  Widget _departmentDropdown({
    required String? value,
    required String label,
    required ValueChanged<String?> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: DropdownButtonFormField<String>(
        initialValue: value,
        borderRadius: BorderRadius.circular(14),
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: const Icon(Icons.apartment_rounded, size: 20),
        ),
        items: _departments
            .map((d) => DropdownMenuItem(value: d, child: Text(d)))
            .toList(),
        validator: (v) => v == null ? 'This field is required' : null,
        onChanged: onChanged,
      ),
    );
  }

  /// Mover only. By default, a Mover is ADDITIVE: access to the new
  /// department is granted, but access to the previous department is kept,
  /// useful for transition periods. Checking this box also removes the
  /// previous department's access in the same operation.
  Widget _removeStaleAccessCheckbox() {
    final t = context.zt;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        decoration: BoxDecoration(
          color: t.inputFill,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: _removeStaleAccess
                ? t.move.withValues(alpha: 0.5)
                : t.glassBorder,
          ),
        ),
        child: CheckboxListTile(
          value: _removeStaleAccess,
          onChanged: (v) => setState(() => _removeStaleAccess = v ?? false),
          controlAffinity: ListTileControlAffinity.leading,
          activeColor: t.move,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: const Text('Remove access from previous department'),
          subtitle: Text(
            'By default, old access is kept (transition period). '
            'Check to remove it immediately.',
            style: TextStyle(color: t.textMuted),
          ),
        ),
      ),
    );
  }

  Widget _lastDayPicker() {
    final t = context.zt;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: InputDecorator(
        decoration: const InputDecoration(
          labelText: 'Last working day',
          prefixIcon: Icon(Icons.event_rounded, size: 20),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              _lastDay == null
                  ? 'Today (immediate)'
                  : LifecycleRequest(action: _action, lastDay: _lastDay)
                      .toJson()['lastDay'] as String,
              style: t.mono.copyWith(color: t.textPrimary),
            ),
            TextButton(
              onPressed: () async {
                final now = DateTime.now();
                final picked = await showDatePicker(
                  context: context,
                  initialDate: _lastDay ?? now,
                  firstDate: now.subtract(const Duration(days: 1)),
                  lastDate: now.add(const Duration(days: 365)),
                );
                if (picked != null) setState(() => _lastDay = picked);
              },
              child: const Text('Choose'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Three action cards (Joiner / Mover / Leaver), colored like roster sync.
class _ActionSelector extends StatelessWidget {
  const _ActionSelector({
    required this.selected,
    required this.onChanged,
    required this.colorOf,
  });

  final LifecycleAction selected;
  final ValueChanged<LifecycleAction>? onChanged;
  final Color Function(LifecycleAction) colorOf;

  static IconData _icon(LifecycleAction a) => switch (a) {
        LifecycleAction.joiner => Icons.person_add_alt_1_rounded,
        LifecycleAction.mover => Icons.swap_horiz_rounded,
        LifecycleAction.leaver => Icons.person_remove_alt_1_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final narrow = MediaQuery.sizeOf(context).width < 520;
    return Row(
      children: [
        for (final a in LifecycleAction.values) ...[
          if (a != LifecycleAction.values.first) const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              button: true,
              selected: a == selected,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  color: a == selected
                      ? colorOf(a).withValues(alpha: t.isDark ? 0.12 : 0.10)
                      : t.inputFill,
                  border: Border.all(
                    color: a == selected
                        ? colorOf(a).withValues(alpha: 0.7)
                        : t.glassBorder,
                    width: a == selected ? 1.5 : 1,
                  ),
                  boxShadow: a == selected
                      ? [
                          BoxShadow(
                            color: colorOf(a).withValues(alpha: 0.3),
                            blurRadius: 22,
                            spreadRadius: -4,
                          ),
                        ]
                      : null,
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: onChanged == null ? null : () => onChanged!(a),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            _icon(a),
                            color: a == selected ? colorOf(a) : t.textMuted,
                            size: 22,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            a.label,
                            style: context.text.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color:
                                  a == selected ? t.textPrimary : t.textMuted,
                            ),
                          ),
                          // Too cramped on phones: the label is enough there.
                          if (!narrow) ...[
                            const SizedBox(height: 2),
                            Text(
                              a.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: context.text.bodySmall?.copyWith(
                                color: t.textMuted,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Inline outcome of the last submission (replaces the old SnackBars).
class _ResultCard extends StatelessWidget {
  const _ResultCard({required this.submission});

  final AsyncValue<LifecycleResult?> submission;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final notice = submission.when(
      loading: () => null,
      error: (err, _) => ZtNotice(
        color: t.leave,
        icon: Icons.error_outline_rounded,
        title: 'Request failed',
        message: '$err',
      ),
      data: (r) {
        if (r == null) return null;
        if (!r.ok) {
          return ZtNotice(
            color: t.leave,
            icon: Icons.error_outline_rounded,
            title: 'Request failed',
            message: r.message,
          );
        }
        if (r.scheduled) {
          return ZtNotice(
            color: t.move,
            icon: Icons.schedule_rounded,
            title: 'Scheduled',
            message: r.message,
          );
        }
        return ZtNotice(
          color: t.join,
          icon: Icons.check_circle_rounded,
          title: 'Done',
          message: r.message,
        );
      },
    );
    if (notice == null) return const SizedBox(width: double.infinity);
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: notice.ztIn(context),
    );
  }
}

/// What the engine does for the selected action: the stage functions in order.
class _PipelinePanel extends StatelessWidget {
  const _PipelinePanel({required this.action, required this.color});

  final LifecycleAction action;
  final Color color;

  static List<(String, String)> _stages(LifecycleAction a) => switch (a) {
        LifecycleAction.joiner => const [
            (
              'Create account',
              'UPN from the department rule, tagged for roster sync'
            ),
            (
              'Assign license',
              'Department SKU (simulated when the tenant has none)'
            ),
            ('Add to groups', 'Department groups, idempotent'),
            ('Welcome email', 'Temporary password to the personal address'),
          ],
        LifecycleAction.mover => const [
            ('Update department', 'Profile follows the new department'),
            ('Grant new access', 'New department groups and license'),
            (
              'Remove old access',
              'Only when you ask for it (transition period)'
            ),
          ],
        LifecycleAction.leaver => const [
            ('Snapshot', 'Groups and licenses recorded first'),
            ('Lock out', 'Disable sign-in, revoke every session'),
            ('Reclaim licenses', 'Seats back to the pool'),
            ('Strip groups', 'Cloud groups (synced and dynamic are skipped)'),
            ('Report', 'Tombstone kept, report emailed. Never deleted'),
          ],
      };

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final stages = _stages(action);
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'PIPELINE',
            style: t.mono.copyWith(
              fontSize: 11,
              letterSpacing: 2,
              color: t.textMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${action.label}: what runs',
            style:
                context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 18),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            child: Column(
              key: ValueKey(action),
              children: [
                for (var i = 0; i < stages.length; i++)
                  _Stage(
                    index: i + 1,
                    title: stages[i].$1,
                    detail: stages[i].$2,
                    color: color,
                    last: i == stages.length - 1,
                  ).ztIn(context, delayMs: i * 60),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Stage extends StatelessWidget {
  const _Stage({
    required this.index,
    required this.title,
    required this.detail,
    required this.color,
    required this.last,
  });

  final int index;
  final String title;
  final String detail;
  final Color color;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            children: [
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color.withValues(alpha: 0.14),
                  border: Border.all(color: color.withValues(alpha: 0.6)),
                  boxShadow: [
                    BoxShadow(
                      color: color.withValues(alpha: 0.3),
                      blurRadius: 10,
                    ),
                  ],
                ),
                child: Text(
                  '$index',
                  style: t.mono.copyWith(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ),
              if (!last)
                Expanded(
                  child: Container(
                    width: 1.5,
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          color.withValues(alpha: 0.5),
                          color.withValues(alpha: 0.08),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : 18, top: 3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: context.text.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    style: context.text.bodySmall
                        ?.copyWith(color: t.textMuted, height: 1.4),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
