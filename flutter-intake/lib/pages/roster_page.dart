import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/roster_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/zt_widgets.dart';
import 'roster/applying_step.dart';
import 'roster/results_step.dart';
import 'roster/review_step.dart';
import 'roster/upload_step.dart';

/// Roster sync (v2 Day 4): upload the full roster, review the plan, apply it,
/// read the results. Talks to `POST /api/bulk-import?mode=plan|apply`.
class RosterPage extends ConsumerStatefulWidget {
  const RosterPage({super.key});

  @override
  ConsumerState<RosterPage> createState() => _RosterPageState();
}

class _RosterPageState extends ConsumerState<RosterPage> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(rosterProvider);

    // New step: start reading it from the top.
    ref.listen<RosterStep>(rosterProvider.select((s) => s.step), (prev, next) {
      if (prev != next && _scroll.hasClients) {
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
        );
      }
    });

    final body = switch (state.step) {
      RosterStep.upload => const UploadStep(),
      RosterStep.review => const ReviewStep(),
      RosterStep.applying => const ApplyingStep(),
      RosterStep.results => const ResultsStep(),
    };

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 40),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1080),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const PageHeader(
                      eyebrow: 'Roster sync',
                      title: 'Sync the HR roster with Entra ID',
                      subtitle:
                          'Joiners, movers and leavers, computed from one CSV. '
                          'Review every change, then apply it in one run.',
                    ),
                    const SizedBox(height: 28),
                    StepIndicator(
                      steps: const ['Upload', 'Review', 'Apply', 'Results'],
                      current: state.step.index,
                    ),
                    const SizedBox(height: 28),
                    AnimatedSwitcher(
                      duration: context.reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 320),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeIn,
                      layoutBuilder: (current, previous) => Stack(
                        alignment: Alignment.topCenter,
                        children: [...previous, if (current != null) current],
                      ),
                      child:
                          KeyedSubtree(key: ValueKey(state.step), child: body),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (state.step == RosterStep.review)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1080),
                child: const ApplyBar(),
              ),
            ),
          ),
      ],
    );
  }
}
