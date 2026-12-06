import '../models/roster_plan.dart';

/// Per-row apply report, RFC 4180 CSV (opens cleanly in Excel and Sheets).
String buildApplyReportCsv(ApplyResult result) {
  final lines = <String>[
    _line([
      'employeeId',
      'action',
      'displayName',
      'userPrincipalName',
      'status',
      'message',
      'notes',
      'durationMs',
    ]),
    for (final r in result.rows)
      _line([
        r.employeeId,
        r.action.label,
        r.displayName ?? '',
        r.userPrincipalName ?? '',
        r.status.name,
        r.message ?? '',
        r.notes.join(' | '),
        '${r.durationMs}',
      ]),
  ];
  return '${lines.join('\r\n')}\r\n';
}

/// `zerotouch-apply-20261206-143005.csv` (local time).
String applyReportFileName(DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  return 'zerotouch-apply-${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}.csv';
}

String _line(List<String> cells) => cells.map(_cell).join(',');

String _cell(String v) {
  // Neutralize spreadsheet formulas (CSV injection) from roster-sourced text.
  var s = v;
  if (s.isNotEmpty && '=+-@\t\r'.contains(s[0])) s = "'$s";
  if (s.contains(RegExp(r'[",\r\n]'))) return '"${s.replaceAll('"', '""')}"';
  return s;
}
