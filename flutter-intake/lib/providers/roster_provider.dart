import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/roster_plan.dart';
import '../services/roster_api.dart';

final rosterApiProvider = Provider<RosterApi>((ref) => RosterApi());

enum RosterStep { upload, review, applying, results }

class RosterState {
  const RosterState({
    this.step = RosterStep.upload,
    this.fileName,
    this.csv,
    this.plan,
    this.outcome,
    this.planning = false,
    this.error,
    this.applyError,
    this.applyStartedAt,
  });

  final RosterStep step;
  final String? fileName;
  final String? csv;
  final RosterPlan? plan;
  final ApplyOutcome? outcome;

  /// A plan request is in flight (upload or re-plan).
  final bool planning;

  /// Last plan error, shown on the current step.
  final String? error;

  /// The apply request failed without a result (network, timeout): the
  /// outcome is unknown, the results step offers a re-plan to find out.
  final String? applyError;
  final DateTime? applyStartedAt;

  RosterState copyWith({
    RosterStep? step,
    String? fileName,
    String? csv,
    RosterPlan? plan,
    ApplyOutcome? outcome,
    bool? planning,
    String? error,
    String? applyError,
    DateTime? applyStartedAt,
    bool clearError = false,
    bool clearOutcome = false,
  }) =>
      RosterState(
        step: step ?? this.step,
        fileName: fileName ?? this.fileName,
        csv: csv ?? this.csv,
        plan: plan ?? this.plan,
        outcome: clearOutcome ? null : (outcome ?? this.outcome),
        planning: planning ?? this.planning,
        error: clearError ? null : (error ?? this.error),
        applyError: clearOutcome ? null : (applyError ?? this.applyError),
        applyStartedAt: applyStartedAt ?? this.applyStartedAt,
      );
}

/// Upload -> review (plan) -> applying -> results. Apply always sends the
/// same CSV the plan came from: the server recomputes the plan itself.
class RosterNotifier extends Notifier<RosterState> {
  @override
  RosterState build() => const RosterState();

  RosterApi get _api => ref.read(rosterApiProvider);

  /// Plans a newly chosen file.
  Future<void> planFile(String fileName, String csv) async {
    state = RosterState(fileName: fileName, csv: csv, planning: true);
    await _plan();
  }

  /// Plans the current file again (after apply: proves idempotency).
  Future<void> replan() async {
    if (state.csv == null) return;
    state = state.copyWith(planning: true, clearError: true);
    await _plan();
  }

  Future<void> _plan() async {
    try {
      final plan = await _api.plan(state.csv!);
      state = state.copyWith(
        step: RosterStep.review,
        plan: plan,
        planning: false,
        clearError: true,
        clearOutcome: true,
      );
    } catch (e) {
      state = state.copyWith(planning: false, error: _message(e));
    }
  }

  Future<void> apply({bool confirmMassLeave = false}) async {
    final csv = state.csv;
    if (csv == null || state.step == RosterStep.applying) return;
    state = state.copyWith(
      step: RosterStep.applying,
      applyStartedAt: DateTime.now(),
      clearError: true,
      clearOutcome: true,
    );
    try {
      final outcome = await _api.apply(csv, confirmMassLeave: confirmMassLeave);
      state = state.copyWith(step: RosterStep.results, outcome: outcome);
    } catch (e) {
      state = state.copyWith(step: RosterStep.results, applyError: _message(e));
    }
  }

  void backToReview() => state = state.copyWith(
        step: RosterStep.review,
        clearOutcome: true,
        clearError: true,
      );

  void reset() => state = const RosterState();

  void clearError() => state = state.copyWith(clearError: true);

  static String _message(Object e) => switch (e) {
        RosterApiException(:final message) => message,
        StateError(:final message) => message,
        _ => '$e',
      };
}

final rosterProvider =
    NotifierProvider<RosterNotifier, RosterState>(RosterNotifier.new);
