/// Roster sync models: the plan (`POST /api/bulk-import?mode=plan`) and the
/// apply result (`mode=apply`). Shapes follow docs/V2_PLAN.md 2.3 and the
/// "Day 3 outcome" notes; keys are camelCase on the wire.
///
/// Parsing is deliberately tolerant: PowerShell's ConvertTo-Json turns a
/// one-element array into a bare value and an empty one into null in some
/// paths, so every list goes through [_list] / [_strings].
library;

enum PlanAction { join, move, leave, noChange, error }

extension PlanActionX on PlanAction {
  static PlanAction parse(Object? v) => switch ('$v'.toLowerCase()) {
        'join' => PlanAction.join,
        'move' => PlanAction.move,
        'leave' => PlanAction.leave,
        'nochange' => PlanAction.noChange,
        _ => PlanAction.error,
      };

  String get label => switch (this) {
        PlanAction.join => 'Join',
        PlanAction.move => 'Move',
        PlanAction.leave => 'Leave',
        PlanAction.noChange => 'No change',
        PlanAction.error => 'Error',
      };

  /// True for the actions apply executes.
  bool get isAction =>
      this == PlanAction.join ||
      this == PlanAction.move ||
      this == PlanAction.leave;
}

class PlanIssue {
  const PlanIssue({
    required this.severity,
    required this.code,
    required this.message,
  });

  factory PlanIssue.fromJson(Map<String, dynamic> j) => PlanIssue(
        severity: _str(j['severity']) ?? 'warning',
        code: _str(j['code']) ?? '',
        message: _str(j['message']) ?? '',
      );

  final String severity;
  final String code;
  final String message;

  bool get isError => severity.toLowerCase() == 'error';
}

class AttributeChange {
  const AttributeChange({required this.attribute, this.from, this.to});

  factory AttributeChange.fromJson(Map<String, dynamic> j) => AttributeChange(
        attribute: _str(j['attribute']) ?? '',
        from: _str(j['from']),
        to: _str(j['to']),
      );

  final String attribute;
  final String? from;
  final String? to;
}

class ManagerRef {
  const ManagerRef({
    required this.employeeId,
    this.userPrincipalName,
    this.pending = false,
  });

  factory ManagerRef.fromJson(Map<String, dynamic> j) => ManagerRef(
        employeeId: _str(j['employeeId']) ?? '',
        userPrincipalName: _str(j['userPrincipalName']),
        pending: j['pending'] == true,
      );

  final String employeeId;
  final String? userPrincipalName;

  /// The manager is a joiner of the same file (created during this apply).
  final bool pending;
}

class PlanRow {
  const PlanRow({
    required this.action,
    required this.employeeId,
    this.rowNumber,
    this.userPrincipalName,
    this.displayName,
    this.department,
    this.groupsToAdd = const [],
    this.groupsToRemove = const [],
    this.licensesToAdd = const [],
    this.licensesToRemove = const [],
    this.manager,
    this.isSynced = false,
    this.changes = const [],
    this.issues = const [],
  });

  factory PlanRow.fromJson(Map<String, dynamic> j) {
    final mgr = j['manager'];
    return PlanRow(
      action: PlanActionX.parse(j['action']),
      employeeId: _str(j['employeeId']) ?? '',
      rowNumber: _int(j['rowNumber']),
      userPrincipalName: _str(j['userPrincipalName']),
      displayName: _str(j['displayName']),
      department: _str(j['department']),
      groupsToAdd: _strings(j['groupsToAdd']),
      groupsToRemove: _strings(j['groupsToRemove']),
      licensesToAdd: _strings(j['licensesToAdd']),
      licensesToRemove: _strings(j['licensesToRemove']),
      manager: mgr is Map<String, dynamic> ? ManagerRef.fromJson(mgr) : null,
      isSynced: j['isSynced'] == true,
      changes: _list(j['changes']).map(AttributeChange.fromJson).toList(),
      issues: _list(j['issues']).map(PlanIssue.fromJson).toList(),
    );
  }

  final PlanAction action;
  final String employeeId;
  final int? rowNumber; // null for leavers (not in the file)
  final String? userPrincipalName;
  final String? displayName;
  final String? department;
  final List<String> groupsToAdd;
  final List<String> groupsToRemove;
  final List<String> licensesToAdd;
  final List<String> licensesToRemove;
  final ManagerRef? manager;
  final bool isSynced;
  final List<AttributeChange> changes;
  final List<PlanIssue> issues;

  String get title => (displayName?.trim().isNotEmpty ?? false)
      ? displayName!.trim()
      : employeeId;

  AttributeChange? change(String attribute) {
    for (final c in changes) {
      if (c.attribute == attribute) return c;
    }
    return null;
  }

  int get warningCount => issues.where((i) => !i.isError).length;
}

class LicenseCheck {
  const LicenseCheck({
    this.skuPartNumber,
    this.simulated = false,
    this.reason,
    this.needed = 0,
    this.freed = 0,
    this.available,
    this.sufficient = true,
  });

  factory LicenseCheck.fromJson(Map<String, dynamic> j) => LicenseCheck(
        skuPartNumber: _str(j['skuPartNumber']),
        simulated: j['simulated'] == true,
        reason: _str(j['reason']),
        needed: _int(j['needed']) ?? 0,
        freed: _int(j['freed']) ?? 0,
        available: _int(j['available']),
        sufficient: j['sufficient'] != false,
      );

  final String? skuPartNumber;
  final bool simulated;
  final String? reason;
  final int needed;
  final int freed;
  final int? available;
  final bool sufficient;
}

class PlanSummary {
  const PlanSummary({
    this.join = 0,
    this.move = 0,
    this.leave = 0,
    this.noChange = 0,
    this.error = 0,
    this.rosterRows = 0,
    this.managedUsers = 0,
    this.activeManagedUsers = 0,
    this.guardrailTriggered = false,
    this.massLeaveThreshold = 0.1,
    this.blockingErrors = 0,
    this.hybridTenant = false,
    this.licenseCheck = const [],
    this.warnings = const [],
  });

  factory PlanSummary.fromJson(Map<String, dynamic> j) => PlanSummary(
        join: _int(j['join']) ?? 0,
        move: _int(j['move']) ?? 0,
        leave: _int(j['leave']) ?? 0,
        noChange: _int(j['noChange']) ?? 0,
        error: _int(j['error']) ?? 0,
        rosterRows: _int(j['rosterRows']) ?? 0,
        managedUsers: _int(j['managedUsers']) ?? 0,
        activeManagedUsers: _int(j['activeManagedUsers']) ?? 0,
        guardrailTriggered: j['guardrailTriggered'] == true,
        massLeaveThreshold:
            (j['massLeaveThreshold'] as num?)?.toDouble() ?? 0.1,
        blockingErrors: _int(j['blockingErrors']) ?? 0,
        hybridTenant: j['hybridTenant'] == true,
        licenseCheck:
            _list(j['licenseCheck']).map(LicenseCheck.fromJson).toList(),
        warnings: _list(j['warnings']).map(PlanIssue.fromJson).toList(),
      );

  final int join;
  final int move;
  final int leave;
  final int noChange;
  final int error;
  final int rosterRows;
  final int managedUsers;
  final int activeManagedUsers;
  final bool guardrailTriggered;
  final double massLeaveThreshold;
  final int blockingErrors;
  final bool hybridTenant;
  final List<LicenseCheck> licenseCheck;
  final List<PlanIssue> warnings;

  int get actionCount => join + move + leave;

  /// "2 joiners · 1 mover · 0 leavers · 40 unchanged"
  String get line {
    String n(int v, String one, String many) => '$v ${v == 1 ? one : many}';
    return [
      n(join, 'joiner', 'joiners'),
      n(move, 'mover', 'movers'),
      n(leave, 'leaver', 'leavers'),
      '$noChange unchanged',
      if (error > 0) n(error, 'error', 'errors'),
    ].join(' · ');
  }
}

class RosterPlan {
  const RosterPlan({
    required this.summary,
    required this.rows,
    this.groups = const {},
    this.generatedAt,
  });

  factory RosterPlan.fromJson(Map<String, dynamic> j) {
    final groups = <String, String>{};
    final g = j['groups'];
    if (g is Map) {
      g.forEach((k, v) => groups['$k'] = v == null ? '$k' : '$v');
    }
    final summary = j['summary'];
    return RosterPlan(
      summary: summary is Map<String, dynamic>
          ? PlanSummary.fromJson(summary)
          : const PlanSummary(),
      rows: _list(j['rows']).map(PlanRow.fromJson).toList(),
      groups: groups,
      generatedAt: DateTime.tryParse(_str(j['generatedAt']) ?? ''),
    );
  }

  final PlanSummary summary;
  final List<PlanRow> rows;

  /// Group id to display name.
  final Map<String, String> groups;
  final DateTime? generatedAt;

  List<PlanRow> rowsFor(PlanAction a) =>
      rows.where((r) => r.action == a).toList();

  String groupName(String id) => groups[id] ?? id;

  bool get canApply => summary.blockingErrors == 0 && summary.actionCount > 0;
}

// ── Apply ──────────────────────────────────────────────────────────────────

enum ApplyStatus { applied, failed, skipped, whatIf }

class ApplyRow {
  const ApplyRow({
    required this.employeeId,
    required this.action,
    required this.status,
    this.userPrincipalName,
    this.displayName,
    this.message,
    this.notes = const [],
    this.durationMs = 0,
  });

  factory ApplyRow.fromJson(Map<String, dynamic> j) => ApplyRow(
        employeeId: _str(j['employeeId']) ?? '',
        action: PlanActionX.parse(j['action']),
        status: switch ('${j['status']}'.toLowerCase()) {
          'applied' => ApplyStatus.applied,
          'skipped' => ApplyStatus.skipped,
          'whatif' => ApplyStatus.whatIf,
          _ => ApplyStatus.failed,
        },
        userPrincipalName: _str(j['userPrincipalName']),
        displayName: _str(j['displayName']),
        message: _str(j['message']),
        notes: _strings(j['notes']),
        durationMs: _int(j['durationMs']) ?? 0,
      );

  final String employeeId;
  final PlanAction action;
  final ApplyStatus status;
  final String? userPrincipalName;
  final String? displayName;
  final String? message;
  final List<String> notes;
  final int durationMs;

  String get title => (displayName?.trim().isNotEmpty ?? false)
      ? displayName!.trim()
      : employeeId;
}

class ApplySummary {
  const ApplySummary({
    this.join = 0,
    this.move = 0,
    this.leave = 0,
    this.applied = 0,
    this.failed = 0,
    this.skipped = 0,
    this.durationSeconds = 0,
    this.maxActions,
  });

  factory ApplySummary.fromJson(Map<String, dynamic> j) => ApplySummary(
        join: _int(j['join']) ?? 0,
        move: _int(j['move']) ?? 0,
        leave: _int(j['leave']) ?? 0,
        applied: _int(j['applied']) ?? 0,
        failed: _int(j['failed']) ?? 0,
        skipped: _int(j['skipped']) ?? 0,
        durationSeconds: (j['durationSeconds'] as num?)?.toDouble() ?? 0,
        maxActions: _int(j['maxActions']),
      );

  final int join;
  final int move;
  final int leave;
  final int applied;
  final int failed;
  final int skipped;
  final double durationSeconds;
  final int? maxActions;
}

class ApplyRefusal {
  const ApplyRefusal({required this.code, required this.message});

  factory ApplyRefusal.fromJson(Map<String, dynamic> j) => ApplyRefusal(
        code: _str(j['code']) ?? '',
        message: _str(j['message']) ?? '',
      );

  /// blockingErrors | massLeave | tooManyActions | cancelled
  final String code;
  final String message;
}

/// Outcome of the summary email (Send-ZtEmail's result, PascalCase keys).
class EmailOutcome {
  const EmailOutcome({
    required this.sent,
    required this.simulated,
    this.reason,
  });

  factory EmailOutcome.fromJson(Map<String, dynamic> j) => EmailOutcome(
        sent: (j['Sent'] ?? j['sent']) == true,
        simulated: (j['Simulated'] ?? j['simulated']) == true,
        reason: _str(j['Reason'] ?? j['reason']),
      );

  final bool sent;
  final bool simulated;
  final String? reason;
}

class ApplyResult {
  const ApplyResult({
    required this.applied,
    required this.summary,
    required this.rows,
    this.refusal,
    this.summaryEmail,
    this.plan,
  });

  factory ApplyResult.fromJson(Map<String, dynamic> j) {
    final summary = j['summary'];
    final refusal = j['refusal'];
    final email = j['summaryEmail'];
    final plan = j['plan'];
    return ApplyResult(
      applied: j['applied'] == true,
      summary: summary is Map<String, dynamic>
          ? ApplySummary.fromJson(summary)
          : const ApplySummary(),
      rows: _list(j['rows']).map(ApplyRow.fromJson).toList(),
      refusal: refusal is Map<String, dynamic>
          ? ApplyRefusal.fromJson(refusal)
          : null,
      summaryEmail:
          email is Map<String, dynamic> ? EmailOutcome.fromJson(email) : null,
      plan: plan is Map<String, dynamic> ? RosterPlan.fromJson(plan) : null,
    );
  }

  final bool applied;
  final ApplySummary summary;
  final List<ApplyRow> rows;
  final ApplyRefusal? refusal;
  final EmailOutcome? summaryEmail;

  /// The plan apply recomputed on the server (what it actually executed).
  final RosterPlan? plan;
}

// ── tolerant JSON helpers ───────────────────────────────────────────────────

String? _str(Object? v) {
  if (v == null) return null;
  final s = '$v';
  return s.isEmpty ? null : s;
}

int? _int(Object? v) => switch (v) {
      final int i => i,
      final num n => n.toInt(),
      final String s => int.tryParse(s),
      _ => null,
    };

List<Map<String, dynamic>> _list(Object? v) {
  if (v is List) return v.whereType<Map<String, dynamic>>().toList();
  if (v is Map<String, dynamic>) return [v];
  return const [];
}

List<String> _strings(Object? v) {
  if (v is List) {
    return v
        .where((e) => e != null && '$e'.isNotEmpty)
        .map((e) => '$e')
        .toList();
  }
  if (v == null || '$v'.isEmpty) return const [];
  return ['$v'];
}
