import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zerotouch_intake/main.dart';
import 'package:zerotouch_intake/models/roster_plan.dart';
import 'package:zerotouch_intake/pages/roster_page.dart';
import 'package:zerotouch_intake/providers/roster_provider.dart';
import 'package:zerotouch_intake/services/roster_api.dart';
import 'package:zerotouch_intake/widgets/zt_widgets.dart';

import 'roster_fixtures.dart';

class FakeRosterApi extends RosterApi {
  FakeRosterApi({required this.planResponse, this.applyResponse})
      : super(functionUrl: 'http://x/api/LifecycleHttp');

  Map<String, dynamic> planResponse;
  ApplyOutcome? applyResponse;
  final applyCalls = <bool>[];
  int planCalls = 0;

  @override
  Future<RosterPlan> plan(String csv) async {
    planCalls++;
    return RosterPlan.fromJson(planResponse);
  }

  @override
  Future<ApplyOutcome> apply(
    String csv, {
    bool confirmMassLeave = false,
  }) async {
    applyCalls.add(confirmMassLeave);
    return applyResponse ??
        ApplyOutcome(result: ApplyResult.fromJson(applyJson()));
  }
}

const _apply = ValueKey('applyButton');

Future<ProviderContainer> _pumpRoster(
  WidgetTester tester,
  FakeRosterApi api,
) async {
  // Reduced motion: no drift, no entrances, so every pumpAndSettle settles.
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  tester.view.physicalSize = const Size(1400, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    tester.view.reset();
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [rosterApiProvider.overrideWithValue(api)],
      child: const ZeroTouchApp(),
    ),
  );
  await tester.tap(find.text('Roster sync'));
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(RosterPage)));
}

Future<void> _plan(WidgetTester tester, ProviderContainer c) async {
  await c
      .read(rosterProvider.notifier)
      .planFile('roster.csv', 'employeeId\nE1');
  await tester.pumpAndSettle();
}

GlowButton _applyButton(WidgetTester tester) =>
    tester.widget<GlowButton>(find.byKey(_apply));

void main() {
  testWidgets('starts on the upload step', (tester) async {
    await _pumpRoster(tester, FakeRosterApi(planResponse: planJson()));
    expect(find.text('Drop your roster CSV here'), findsOneWidget);
    expect(find.text('Browse files'), findsOneWidget);
  });

  testWidgets('review shows the summary line and puts leavers above movers',
      (tester) async {
    final c = await _pumpRoster(
      tester,
      FakeRosterApi(planResponse: planJson(noChange: 40)),
    );
    await _plan(tester, c);

    expect(
      find.text('2 joiners · 1 mover · 1 leaver · 40 unchanged'),
      findsOneWidget,
    );
    final leave =
        tester.getTopLeft(find.byKey(const ValueKey('section-leave'))).dy;
    final move =
        tester.getTopLeft(find.byKey(const ValueKey('section-move'))).dy;
    final join =
        tester.getTopLeft(find.byKey(const ValueKey('section-join'))).dy;
    expect(leave, lessThan(move));
    expect(move, lessThan(join));
    expect(_applyButton(tester).onPressed, isNotNull);
  });

  testWidgets('blocking errors disable apply', (tester) async {
    final c = await _pumpRoster(
      tester,
      FakeRosterApi(planResponse: planJson(error: 2)),
    );
    await _plan(tester, c);

    expect(find.byKey(const ValueKey('blockingNotice')), findsOneWidget);
    expect(_applyButton(tester).onPressed, isNull);
  });

  testWidgets('an in-sync roster has nothing to apply', (tester) async {
    final c = await _pumpRoster(
      tester,
      FakeRosterApi(planResponse: planJson(join: 0, move: 0, leave: 0)),
    );
    await _plan(tester, c);

    expect(find.byKey(const ValueKey('inSyncNotice')), findsOneWidget);
    expect(_applyButton(tester).onPressed, isNull);
  });

  testWidgets('apply asks for confirmation, then shows per-row results',
      (tester) async {
    final api = FakeRosterApi(planResponse: planJson());
    final c = await _pumpRoster(tester, api);
    await _plan(tester, c);

    await tester.tap(find.byKey(_apply));
    await tester.pumpAndSettle();
    expect(find.text('Apply 4 changes to Entra ID?'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('confirmApply')));
    await tester.pumpAndSettle();

    expect(api.applyCalls, [false]);
    expect(find.text('All 4 actions applied'), findsOneWidget);
    expect(find.textContaining('Summary emailed'), findsOneWidget);
    expect(find.text('Welcome email not sent'), findsOneWidget);
    expect(find.byKey(const ValueKey('downloadReport')), findsOneWidget);
  });

  testWidgets('cancelling the confirmation does not apply', (tester) async {
    final api = FakeRosterApi(planResponse: planJson());
    final c = await _pumpRoster(tester, api);
    await _plan(tester, c);

    await tester.tap(find.byKey(_apply));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(api.applyCalls, isEmpty);
    expect(find.byKey(_apply), findsOneWidget);
  });

  testWidgets('mass leave needs the typed count, then sends confirmMassLeave',
      (tester) async {
    final api =
        FakeRosterApi(planResponse: planJson(leave: 5, guardrail: true));
    final c = await _pumpRoster(tester, api);
    await _plan(tester, c);
    expect(find.byKey(const ValueKey('guardrailNotice')), findsOneWidget);

    await tester.tap(find.byKey(_apply));
    await tester.pumpAndSettle();
    expect(find.text('Confirm mass leave'), findsOneWidget);

    final confirm = find.byKey(const ValueKey('confirmMassLeave'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.enterText(find.byKey(const ValueKey('massLeaveInput')), '4');
    await tester.pump();
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    await tester.enterText(find.byKey(const ValueKey('massLeaveInput')), '5');
    await tester.pump();
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(api.applyCalls, [true]);
  });

  testWidgets('a refusal says nothing was written and goes back to review',
      (tester) async {
    final api = FakeRosterApi(
      planResponse: planJson(),
      applyResponse: ApplyOutcome(
        result: ApplyResult.fromJson(
          applyJson(
            refusal: {
              'code': 'tooManyActions',
              'message': 'The plan has 30 actions.',
            },
          ),
        ),
        refusalMessage: 'The plan has 30 actions; one run applies at most 25.',
      ),
    );
    final c = await _pumpRoster(tester, api);
    await _plan(tester, c);
    await tester.tap(find.byKey(_apply));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirmApply')));
    await tester.pumpAndSettle();

    expect(
      find.text('Apply refused: too many actions for one run'),
      findsOneWidget,
    );
    expect(find.text('Nothing was written to Entra ID'), findsOneWidget);

    await tester.tap(find.text('Back to review'));
    await tester.pumpAndSettle();
    expect(find.byKey(_apply), findsOneWidget);
  });

  testWidgets('verify re-plans the same file', (tester) async {
    final api = FakeRosterApi(planResponse: planJson());
    final c = await _pumpRoster(tester, api);
    await _plan(tester, c);
    await tester.tap(find.byKey(_apply));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirmApply')));
    await tester.pumpAndSettle();

    api.planResponse = planJson(join: 0, move: 0, leave: 0, noChange: 4);
    await tester.tap(find.byKey(const ValueKey('verifyButton')));
    await tester.pumpAndSettle();

    expect(api.planCalls, 2);
    expect(find.byKey(const ValueKey('inSyncNotice')), findsOneWidget);
  });

  testWidgets('single request form switches fields by action', (tester) async {
    await _pumpRoster(tester, FakeRosterApi(planResponse: planJson()));
    await tester.tap(find.text('Single request'));
    await tester.pumpAndSettle();

    expect(find.text('Personal email'), findsOneWidget);
    await tester.tap(find.text('Leaver'));
    await tester.pumpAndSettle();
    expect(find.text('Last working day'), findsOneWidget);
    expect(find.text('Personal email'), findsNothing);
  });
}
