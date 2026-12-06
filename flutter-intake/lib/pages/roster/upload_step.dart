import 'dart:convert';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/roster_provider.dart';
import '../../services/download.dart';
import '../../theme/app_theme.dart';
import '../../widgets/zt_widgets.dart';
import 'action_style.dart';

/// Same content as samples/employees-template.csv (the CSV contract, V2_PLAN 2.1).
const rosterTemplateCsv =
    'employeeId,givenName,surname,department,jobTitle,usageLocation,managerEmployeeId,startDate\r\n'
    'E1001,Ada,Byron,Engineering,Engineering Manager,CA,,2026-01-05\r\n'
    'E1002,Grace,Hopper,Engineering,Developer,CA,E1001,2026-02-02\r\n'
    'E1003,Alan,Turing,Sales,Account Executive,CA,,2026-03-09\r\n';

/// The server refuses rosters over 2 MB (BulkImport/run.ps1).
const _maxBytes = 2 * 1024 * 1024;

class UploadStep extends ConsumerStatefulWidget {
  const UploadStep({super.key});

  @override
  ConsumerState<UploadStep> createState() => _UploadStepState();
}

class _UploadStepState extends ConsumerState<UploadStep> {
  bool _dragging = false;
  String? _localError;

  Future<void> _accept(String name, Uint8List bytes) async {
    setState(() => _localError = null);
    if (!name.toLowerCase().endsWith('.csv')) {
      setState(
        () => _localError =
            '"$name" is not a .csv file. Export the roster as CSV (UTF-8).',
      );
      return;
    }
    if (bytes.length > _maxBytes) {
      setState(() => _localError = '"$name" is larger than 2 MB.');
      return;
    }
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    if (text.trim().isEmpty) {
      setState(() => _localError = '"$name" is empty.');
      return;
    }
    await ref.read(rosterProvider.notifier).planFile(name, text);
  }

  Future<void> _browse() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['csv'],
    );
    if (file == null) return;
    await _accept(file.name, await file.readAsBytes());
  }

  Future<void> _dropped(DropDoneDetails d) async {
    setState(() => _dragging = false);
    if (d.files.isEmpty) return;
    final f = d.files.first;
    await _accept(f.name, await f.readAsBytes());
  }

  void _downloadTemplate() {
    try {
      downloadTextFile('employees-template.csv', rosterTemplateCsv);
    } on UnsupportedError catch (e) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('${e.message}')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final state = ref.watch(rosterProvider);
    final busy = state.planning;
    final error = _localError ?? state.error;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropTarget(
          enable: !busy,
          onDragEntered: (_) => setState(() => _dragging = true),
          onDragExited: (_) => setState(() => _dragging = false),
          onDragDone: _dropped,
          child: GlassCard(
            padding: EdgeInsets.zero,
            glow: _dragging || busy ? t.accent : null,
            borderColor: Colors.transparent,
            child: _DashedFrame(
              active: _dragging || busy,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 280),
                  child: busy
                      ? _Planning(fileName: state.fileName ?? 'roster')
                      : _DropPrompt(dragging: _dragging, onBrowse: _browse),
                ),
              ),
            ),
          ),
        ).ztIn(context),
        if (error != null) ...[
          const SizedBox(height: 16),
          ZtNotice(
            color: t.leave,
            icon: Icons.error_outline_rounded,
            title: 'That roster could not be planned',
            message: error,
          ).ztIn(context),
        ],
        const SizedBox(height: 20),
        _ColumnsCard(onTemplate: _downloadTemplate).ztIn(context, delayMs: 80),
        const SizedBox(height: 20),
        const _SafetyCards(),
      ],
    );
  }
}

class _DropPrompt extends StatelessWidget {
  const _DropPrompt({required this.dragging, required this.onBrowse});

  final bool dragging;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return Column(
      key: const ValueKey('prompt'),
      children: [
        AnimatedScale(
          scale: dragging ? 1.12 : 1,
          duration: const Duration(milliseconds: 220),
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  t.accent.withValues(alpha: 0.35),
                  t.accent.withValues(alpha: 0.04),
                ],
              ),
              border: Border.all(color: t.accent.withValues(alpha: 0.5)),
              boxShadow: [
                BoxShadow(
                  color: t.accent.withValues(alpha: 0.35),
                  blurRadius: 30,
                ),
              ],
            ),
            child: Icon(Icons.upload_file_rounded, color: t.accent, size: 32),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          dragging ? 'Release to plan' : 'Drop your roster CSV here',
          textAlign: TextAlign.center,
          style: context.text.headlineSmall
              ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.4),
        ),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Text(
            'The full HR roster, one row per employee. Nothing is written '
            'yet: you get a plan of every change to review first.',
            textAlign: TextAlign.center,
            style: context.text.bodyMedium
                ?.copyWith(color: t.textMuted, height: 1.5),
          ),
        ),
        const SizedBox(height: 24),
        GlowButton(
          label: 'Browse files',
          icon: Icons.folder_open_rounded,
          onPressed: onBrowse,
        ),
      ],
    );
  }
}

class _Planning extends StatelessWidget {
  const _Planning({required this.fileName});

  final String fileName;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return Column(
      key: const ValueKey('planning'),
      children: [
        SizedBox(
          width: 56,
          height: 56,
          child: CircularProgressIndicator(
            strokeWidth: 3,
            color: t.accent,
            backgroundColor: t.glassBorder,
          ),
        ),
        const SizedBox(height: 22),
        Text(
          'Comparing with Entra ID…',
          style: context.text.headlineSmall
              ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.4),
        ),
        const SizedBox(height: 8),
        Text(
          '$fileName · read-only, zero writes',
          style: t.mono.copyWith(color: t.textMuted, fontSize: 13),
        ),
        const SizedBox(height: 22),
        SizedBox(
          width: 280,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              minHeight: 3,
              color: t.accent,
              backgroundColor: t.glassBorder,
            ),
          ),
        ),
      ],
    );
  }
}

class _ColumnsCard extends StatelessWidget {
  const _ColumnsCard({required this.onTemplate});

  final VoidCallback onTemplate;

  static const _required = [
    'employeeId',
    'givenName',
    'surname',
    'department',
    'usageLocation',
  ];
  static const _optional = ['jobTitle', 'managerEmployeeId', 'startDate'];

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 10,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Text(
              'COLUMNS',
              style: t.mono.copyWith(
                fontSize: 11,
                letterSpacing: 1.8,
                color: t.textMuted,
              ),
            ),
          ),
          for (final c in _required)
            ZtPill(label: c, color: t.accent, mono: true),
          for (final c in _optional)
            ZtPill(label: '$c?', color: t.same, mono: true),
          TextButton.icon(
            onPressed: onTemplate,
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('Download template'),
          ),
        ],
      ),
    );
  }
}

class _SafetyCards extends StatelessWidget {
  const _SafetyCards();

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    final cards = [
      (
        Icons.visibility_outlined,
        t.accent,
        'Plan before apply',
        'Every joiner, mover and leaver is listed before a single write.'
      ),
      (
        Icons.shield_outlined,
        t.move,
        'Mass-leave guardrail',
        'Offboarding more than 10% of managed users needs explicit confirmation.'
      ),
      (
        Icons.inventory_2_outlined,
        t.leave,
        'Never deletes',
        'Leavers are disabled and retained. Deletion stays a manual step.'
      ),
    ];
    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 720;
        final tiles = [
          for (var i = 0; i < cards.length; i++)
            _SafetyCard(
              icon: cards[i].$1,
              color: cards[i].$2,
              title: cards[i].$3,
              body: cards[i].$4,
            ).ztIn(context, delayMs: 140 + i * 70),
        ];
        if (!wide) {
          return Column(
            children: [
              for (final w in tiles)
                Padding(padding: const EdgeInsets.only(bottom: 12), child: w),
            ],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < tiles.length; i++) ...[
                if (i > 0) const SizedBox(width: 14),
                Expanded(child: tiles[i]),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _SafetyCard extends StatelessWidget {
  const _SafetyCard({
    required this.icon,
    required this.color,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return GlassCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(height: 12),
          Text(
            title,
            style:
                context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            body,
            style: context.text.bodySmall
                ?.copyWith(color: t.textMuted, height: 1.5),
          ),
        ],
      ),
    );
  }
}

/// Rounded dashed border; the dashes march while [active].
class _DashedFrame extends StatefulWidget {
  const _DashedFrame({required this.child, required this.active});

  final Widget child;
  final bool active;

  @override
  State<_DashedFrame> createState() => _DashedFrameState();
}

class _DashedFrameState extends State<_DashedFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 1));

  @override
  void didUpdateWidget(_DashedFrame old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  void _sync() {
    if (widget.active && !context.reduceMotion) {
      if (!_c.isAnimating) _c.repeat();
    } else {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.zt;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) => CustomPaint(
        painter: _DashPainter(
          color: widget.active ? t.accent : t.textMuted.withValues(alpha: 0.4),
          phase: _c.value,
        ),
        child: child,
      ),
      child: widget.child,
    );
  }
}

class _DashPainter extends CustomPainter {
  _DashPainter({required this.color, required this.phase});

  final Color color;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    const dash = 8.0, gap = 7.0, inset = 10.0;
    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        inset,
        inset,
        size.width - inset * 2,
        size.height - inset * 2,
      ),
      const Radius.circular(16),
    );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    for (final metric in (Path()..addRRect(rrect)).computeMetrics()) {
      var d = phase * (dash + gap);
      while (d < metric.length) {
        canvas.drawPath(
          metric.extractPath(d, (d + dash).clamp(0, metric.length)),
          paint,
        );
        d += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashPainter old) =>
      old.color != color || old.phase != phase;
}
