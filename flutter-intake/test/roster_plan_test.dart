import 'package:flutter_test/flutter_test.dart';
import 'package:zerotouch_intake/models/roster_plan.dart';
import 'package:zerotouch_intake/services/csv_report.dart';
import 'package:zerotouch_intake/services/roster_api.dart';

import 'roster_fixtures.dart';

void main() {
  group('RosterPlan.fromJson', () {
    test('reads summary, rows and group names', () {
      final plan = RosterPlan.fromJson(planJson());
      expect(plan.summary.join, 2);
      expect(plan.summary.actionCount, 4);
      expect(plan.rows, hasLength(7));
      expect(plan.rowsFor(PlanAction.leave).single.rowNumber, isNull);
      expect(plan.groupName('g-eng'), 'Engineering Team');
      expect(plan.groupName('unknown'), 'unknown');
      expect(plan.generatedAt, DateTime.utc(2026, 12, 6, 14, 30));
      expect(plan.canApply, isTrue);
    });

    test('tolerates ConvertTo-Json collapsing one-element arrays', () {
      final plan = RosterPlan.fromJson(planJson());
      // licenseCheck arrives as a bare object, groupsToRemove as a bare string.
      expect(plan.summary.licenseCheck.single.simulated, isTrue);
      expect(plan.rowsFor(PlanAction.leave).single.groupsToRemove, ['g-eng']);
    });

    test('department change is exposed for the row', () {
      final move =
          RosterPlan.fromJson(planJson()).rowsFor(PlanAction.move).single;
      expect(move.change('department')?.from, 'Engineering');
      expect(move.change('department')?.to, 'Sales');
      expect(move.change('jobTitle'), isNull);
    });

    test('blocking errors or no actions disable apply', () {
      expect(RosterPlan.fromJson(planJson(error: 1)).canApply, isFalse);
      expect(
        RosterPlan.fromJson(planJson(join: 0, move: 0, leave: 0)).canApply,
        isFalse,
      );
    });

    test('summary line matches the V2_PLAN wording', () {
      expect(
        RosterPlan.fromJson(planJson(join: 2, move: 1, leave: 0, noChange: 40))
            .summary
            .line,
        '2 joiners · 1 mover · 0 leavers · 40 unchanged',
      );
      expect(
        RosterPlan.fromJson(
          planJson(join: 1, move: 0, leave: 1, noChange: 0, error: 2),
        ).summary.line,
        '1 joiner · 0 movers · 1 leaver · 0 unchanged · 2 errors',
      );
    });

    test('unknown action strings parse as Error', () {
      expect(PlanActionX.parse('NoChange'), PlanAction.noChange);
      expect(PlanActionX.parse('weird'), PlanAction.error);
    });
  });

  group('ApplyResult.fromJson', () {
    test('reads rows, statuses, notes and the email outcome', () {
      final r = ApplyResult.fromJson(applyJson(failed: 1));
      expect(r.applied, isTrue);
      expect(r.summary.failed, 1);
      expect(r.summary.durationSeconds, 27.4);
      expect(r.rows.first.status, ApplyStatus.failed);
      expect(r.rows.first.notes, ['Welcome email not sent']);
      expect(r.summaryEmail?.sent, isTrue);
      expect(r.plan?.summary.join, 2);
      expect(r.refusal, isNull);
    });

    test('reads a refusal', () {
      final r = ApplyResult.fromJson(
        applyJson(refusal: {'code': 'massLeave', 'message': 'Confirm it.'}),
      );
      expect(r.refusal?.code, 'massLeave');
      expect(r.rows, isEmpty);
    });
  });

  group('bulkImportUri', () {
    test('replaces the LifecycleHttp segment', () {
      expect(
        bulkImportUri('https://func-zt-x.azurewebsites.net/api/LifecycleHttp')
            .toString(),
        'https://func-zt-x.azurewebsites.net/api/bulk-import',
      );
    });

    test('keeps a local port and drops any query', () {
      expect(
        bulkImportUri('http://localhost:7071/api/LifecycleHttp?code=x')
            .toString(),
        'http://localhost:7071/api/bulk-import',
      );
    });
  });

  group('apply CSV report', () {
    test('has a header, one line per row, and escapes quotes and commas', () {
      final csv =
          buildApplyReportCsv(ApplyResult.fromJson(applyJson(failed: 1)));
      final lines = csv.trimRight().split('\r\n');
      expect(
        lines.first,
        'employeeId,action,displayName,userPrincipalName,status,message,notes,durationMs',
      );
      expect(lines, hasLength(5));
      expect(
        lines[1],
        'E1,Join,Person 1,e1@contoso.test,failed,"Graph said no, ""really""",Welcome email not sent,7000',
      );
    });

    test('neutralizes spreadsheet formulas', () {
      const row = ApplyRow(
        employeeId: '=HYPERLINK("x")',
        action: PlanAction.join,
        status: ApplyStatus.applied,
      );
      const result =
          ApplyResult(applied: true, summary: ApplySummary(), rows: [row]);
      expect(
        buildApplyReportCsv(result).split('\r\n')[1],
        startsWith('"\'=HYPERLINK(""x"")"'),
      );
    });

    test('file name is timestamped', () {
      expect(
        applyReportFileName(DateTime(2026, 12, 6, 9, 5, 3)),
        'zerotouch-apply-20261206-090503.csv',
      );
    });
  });
}
