// Wire-shaped fixtures for roster sync tests (what BulkImport/run.ps1 returns).

Map<String, dynamic> planRow(
  String action,
  String id, {
  String? name,
  String? upn,
  String department = 'Engineering',
  List<String> groupsToAdd = const [],
  Object? groupsToRemove = const <String>[],
  List<Map<String, dynamic>> changes = const [],
  List<Map<String, dynamic>> issues = const [],
  bool isSynced = false,
  int? rowNumber = 2,
}) =>
    {
      'rowNumber': rowNumber,
      'employeeId': id,
      'action': action,
      'userPrincipalName': upn ?? '${id.toLowerCase()}@contoso.test',
      'displayName': name ?? 'Person $id',
      'department': department,
      'groupsToAdd': groupsToAdd,
      'groupsToRemove': groupsToRemove,
      'licensesToAdd': <String>[],
      'licensesToRemove': <String>[],
      'manager': null,
      'isSynced': isSynced,
      'changes': changes,
      'issues': issues,
    };

Map<String, dynamic> planJson({
  int join = 2,
  int move = 1,
  int leave = 1,
  int noChange = 3,
  int error = 0,
  int activeManaged = 40,
  bool guardrail = false,
}) {
  final rows = <Map<String, dynamic>>[
    for (var i = 0; i < join; i++)
      planRow('Join', 'J${i + 1}', groupsToAdd: ['g-eng']),
    for (var i = 0; i < move; i++)
      planRow(
        'Move',
        'M${i + 1}',
        department: 'Sales',
        changes: [
          {'attribute': 'department', 'from': 'Engineering', 'to': 'Sales'},
        ],
      ),
    for (var i = 0; i < leave; i++)
      planRow('Leave', 'L${i + 1}', rowNumber: null, groupsToRemove: 'g-eng'),
    for (var i = 0; i < noChange; i++) planRow('NoChange', 'N${i + 1}'),
    for (var i = 0; i < error; i++)
      planRow(
        'Error',
        'X${i + 1}',
        issues: [
          {
            'severity': 'error',
            'code': 'unknownDepartment',
            'message': 'Unknown department.',
          },
        ],
      ),
  ];
  return {
    'generatedAt': '2026-12-06T14:30:00.0000000Z',
    'summary': {
      'join': join,
      'move': move,
      'leave': leave,
      'noChange': noChange,
      'error': error,
      'rosterRows': join + move + noChange + error,
      'managedUsers': activeManaged,
      'activeManagedUsers': activeManaged,
      'guardrailTriggered': guardrail,
      'massLeaveThreshold': 0.1,
      'blockingErrors': error,
      'hybridTenant': false,
      // ConvertTo-Json collapses a one-element array: keep that shape here.
      'licenseCheck': {
        'skuPartNumber': 'POWERAPPS_DEV',
        'simulated': true,
        'reason': 'SKU not found in tenant',
        'needed': 0,
        'freed': 0,
        'available': null,
        'sufficient': true,
      },
      'warnings': <Map<String, dynamic>>[],
    },
    'groups': {'g-eng': 'Engineering Team'},
    'rows': rows,
  };
}

Map<String, dynamic> applyJson({
  int failed = 0,
  Map<String, dynamic>? refusal,
}) =>
    {
      'applied': refusal == null,
      'whatIf': false,
      'refusal': refusal,
      'summary': {
        'join': 2,
        'move': 1,
        'leave': 1,
        'applied': refusal == null ? 4 - failed : 0,
        'failed': refusal == null ? failed : 0,
        'skipped': 0,
        'durationSeconds': 27.4,
        'maxActions': 25,
      },
      'rows': refusal != null
          ? <Map<String, dynamic>>[]
          : [
              for (var i = 0; i < 4; i++)
                {
                  'employeeId': 'E${i + 1}',
                  'action': ['Join', 'Join', 'Move', 'Leave'][i],
                  'userPrincipalName': 'e${i + 1}@contoso.test',
                  'displayName': 'Person ${i + 1}',
                  'status': i < failed ? 'failed' : 'applied',
                  'message': i < failed ? 'Graph said no, "really"' : null,
                  'notes': i == 0 ? 'Welcome email not sent' : <String>[],
                  'durationMs': 7000,
                },
            ],
      'summaryEmail': refusal == null
          ? {
              'Sent': true,
              'Simulated': false,
              'Id': 'abc',
              'Reason': 'Accepted by Resend (HTTP 200)',
            }
          : null,
      'plan': planJson(),
    };
