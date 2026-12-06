import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/intake_page.dart';
import '../pages/roster_page.dart';
import '../theme/app_theme.dart';
import 'aurora_background.dart';

/// Which page the shell shows: 0 = single request, 1 = roster sync.
final navIndexProvider = StateProvider<int>((ref) => 0);

/// Dark first; the toggle in the top bar switches for the session.
final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.dark);

class AppShell extends ConsumerWidget {
  const AppShell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final index = ref.watch(navIndexProvider);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AuroraBackground(
        child: SafeArea(
          child: Column(
            children: [
              const _TopBar(),
              Expanded(
                child: IndexedStack(
                  index: index,
                  children: const [IntakePage(), RosterPage()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopBar extends ConsumerWidget {
  const _TopBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.zt;
    final index = ref.watch(navIndexProvider);
    final mode = ref.watch(themeModeProvider);
    final narrow = MediaQuery.sizeOf(context).width < 720;

    final nav = _NavPill(
      labels: const ['Single request', 'Roster sync'],
      icons: const [Icons.person_add_alt_1_rounded, Icons.table_rows_rounded],
      index: index,
      compact: narrow,
      onChanged: (i) => ref.read(navIndexProvider.notifier).state = i,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Row(
            children: [
              const _Brand(),
              const Spacer(),
              nav,
              const SizedBox(width: 10),
              Tooltip(
                message: mode == ThemeMode.dark ? 'Light theme' : 'Dark theme',
                child: IconButton(
                  onPressed: () => ref.read(themeModeProvider.notifier).state =
                      mode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark,
                  style: IconButton.styleFrom(
                    backgroundColor: t.glassFill,
                    side: BorderSide(color: t.glassBorder),
                  ),
                  icon: Icon(
                    mode == ThemeMode.dark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                    size: 19,
                    color: t.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final narrow = MediaQuery.sizeOf(context).width < 520;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const ZtLogoMark(size: 34),
        if (!narrow) ...[
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'ZeroTouch',
                style: context.text.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              Text(
                'IDENTITY LIFECYCLE',
                style: t.mono.copyWith(
                  fontSize: 9.5,
                  letterSpacing: 2,
                  color: t.textMuted,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// The ZeroTouch mark: a glowing gradient tile with a stylized Z.
class ZtLogoMark extends StatelessWidget {
  const ZtLogoMark({super.key, this.size = 34});

  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.3),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [t.accent, t.accentAlt],
        ),
        boxShadow: [
          BoxShadow(
            color: t.accent.withValues(alpha: 0.5),
            blurRadius: size * 0.6,
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Text(
        'Z',
        style: t.mono.copyWith(
          fontSize: size * 0.55,
          fontWeight: FontWeight.w800,
          color: const Color(0xFF03130E),
          height: 1,
        ),
      ),
    );
  }
}

/// Segmented navigation with a sliding glass indicator.
class _NavPill extends StatelessWidget {
  const _NavPill({
    required this.labels,
    required this.icons,
    required this.index,
    required this.onChanged,
    this.compact = false,
  });

  final List<String> labels;
  final List<IconData> icons;
  final int index;
  final ValueChanged<int> onChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final itemWidth = compact ? 52.0 : 158.0;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: t.glassFill,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: t.glassBorder),
      ),
      child: SizedBox(
        height: 38,
        width: itemWidth * labels.length,
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedPositioned(
              duration: context.reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
              left: itemWidth * index,
              top: 0,
              bottom: 0,
              width: itemWidth,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: t.accent.withValues(alpha: t.isDark ? 0.16 : 0.14),
                  border: Border.all(color: t.accent.withValues(alpha: 0.45)),
                  boxShadow: [
                    BoxShadow(
                      color: t.accent.withValues(alpha: 0.25),
                      blurRadius: 18,
                    ),
                  ],
                ),
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < labels.length; i++)
                  SizedBox(
                    width: itemWidth,
                    child: Tooltip(
                      message: compact ? labels[i] : '',
                      child: Semantics(
                        button: true,
                        selected: i == index,
                        label: labels[i],
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () => onChanged(i),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    icons[i],
                                    size: 17,
                                    color: i == index ? t.accent : t.textMuted,
                                  ),
                                  if (!compact) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      labels[i],
                                      style: context.text.labelLarge?.copyWith(
                                        color: i == index
                                            ? t.textPrimary
                                            : t.textMuted,
                                        fontWeight: FontWeight.w600,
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
            ),
          ],
        ),
      ),
    );
  }
}
