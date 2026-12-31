import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:toll_engine/toll_engine.dart';

import '../amap_launcher.dart';

final class PlanCard extends StatelessWidget {
  const PlanCard({
    super.key,
    required this.index,
    required this.plan,
    required this.origin,
    required this.destination,
    required this.launcher,
    required this.onFeedback,
  });

  final int index;
  final PlanResult plan;
  final Place origin;
  final Place destination;
  final AmapLauncher launcher;
  final void Function(String message) onFeedback;

  Future<void> _launchRoute(List<ServiceArea> vias) async {
    final outcome = await launcher.openRoute(
      origin: origin,
      destination: destination,
      vias: vias,
    );
    switch (outcome) {
      case LaunchOutcome.openedApp:
        onFeedback('已拉起高德地图，请核对总里程和总过路费。');
      case LaunchOutcome.openedWeb:
        onFeedback('未检测到高德客户端，已用网页导航打开。');
      case LaunchOutcome.failed:
        onFeedback('无法打开导航链接，请使用「复制服务区名」手动添加途经点。');
    }
  }

  Future<void> _launchLeg(Place from, Place to, String label) async {
    final outcome = await launcher.openRoute(origin: from, destination: to);
    switch (outcome) {
      case LaunchOutcome.openedApp:
        onFeedback('已打开分段导航：$label');
      case LaunchOutcome.openedWeb:
        onFeedback('未检测到高德客户端，已用网页打开：$label');
      case LaunchOutcome.failed:
        onFeedback('无法打开分段导航：$label');
    }
  }

  Future<void> _copyServiceAreas(List<ServiceArea> vias) async {
    final text = vias.map((v) => v.name).join('、');
    await Clipboard.setData(ClipboardData(text: text));
    final hasExpressway = vias.any((v) => v.isExpresswayAnchor);
    onFeedback(hasExpressway ? '已复制途经点：$text' : '已复制服务区名称：$text');
  }

  void _showSegmentedSheet(BuildContext context, List<ServiceArea> vias) {
    final stops = <Place>[
      origin,
      for (final v in vias) v.asPlace,
      destination,
    ];
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('分段导航（终极兜底）', style: Theme.of(sheetCtx).textTheme.titleMedium),
              const SizedBox(height: 4),
              const Text('依次跑完各段，到达服务区后再开启下一段。'),
              const SizedBox(height: 12),
              for (var i = 0; i < stops.length - 1; i++) ...[
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(sheetCtx).pop();
                    final label = '${stops[i].name} → ${stops[i + 1].name}';
                    _launchLeg(stops[i], stops[i + 1], label);
                  },
                  icon: const Icon(Icons.turn_right),
                  label: Text('${i + 1}. ${stops[i].name} → ${stops[i + 1].name}'),
                ),
                const SizedBox(height: 8),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final eval = plan.evaluation;
    final path = eval.path;

    final badgeText = switch (eval.verdict) {
      Verdict.fasterAndCheaper => '又快又省',
      Verdict.worthIt => '折合时薪 ¥${eval.yuanPerHour!.round()}/h',
      Verdict.notWorth => '不划算',
    };
    final timeDelta = eval.extraMinutes <= 0
        ? '快 ${(-eval.extraMinutes).round()} 分钟'
        : '多 ${eval.extraMinutes.round()} 分钟';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  eval.extraEnergyYuan.abs() >= 0.5
                      ? '方案 $index · 净省 ¥${eval.savedYuan.round()}'
                      : '方案 $index · 省 ¥${eval.savedYuan.round()}',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    badgeText,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '$timeDelta · 策略「${path.sourceLabel}」 · 预计 ${path.durationMin.round()} 分钟',
              style: theme.textTheme.bodyMedium,
            ),
            if (eval.extraEnergyYuan.abs() >= 0.5) ...[
              const SizedBox(height: 4),
              Text(
                '过路费${eval.savedTollYuan >= 0 ? '省' : '多'} ¥${eval.savedTollYuan.abs().round()} · '
                '能耗${eval.extraEnergyYuan >= 0 ? '多' : '省'} ¥${eval.extraEnergyYuan.abs().round()}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (path.restricted) ...[
              const SizedBox(height: 8),
              Chip(
                avatar: const Icon(Icons.block, size: 18),
                label: const Text('该路线包含无法规避的限行路段'),
                backgroundColor: Colors.red.withValues(alpha: 0.14),
              ),
            ],
            if (!path.tollsConsistent) ...[
              const SizedBox(height: 8),
              Chip(
                avatar: const Icon(Icons.warning_amber_rounded, size: 18),
                label: const Text('分段收费之和与总收费相差 >= 2 元，请以 App 实算为准'),
                backgroundColor: Colors.amber.withValues(alpha: 0.18),
              ),
            ],
            if (path.cityChain.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '走廊：${path.cityChain.join(' → ')}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const Divider(height: 24),
            switch (plan.pinning) {
              Pinned(:final vias, :final verifyPath) => _PinnedSection(
                  vias: vias,
                  verifyPath: verifyPath,
                  onLaunch: () => _launchRoute(vias),
                  onCopy: () => _copyServiceAreas(vias),
                  onSegmented: () => _showSegmentedSheet(context, vias),
                ),
              NoServiceArea() => _UnpinnedSection(
                  badge: '分歧段无可用服务区',
                  reason: '无法用单一服务区钉住本方案，可复制走廊提示或直接出发后按路口标识切换。',
                  onLaunchDirect: () => _launchRoute(const []),
                ),
              VerifyFailed(:final attempts) => _UnpinnedSection(
                  badge: '回环验证未通过（尝试 $attempts 次）',
                  reason: '加上途经点后高德仍未复现目标里程和过路费，建议按走廊在高速分叉前手动选路。',
                  onLaunchDirect: () => _launchRoute(const []),
                ),
            },
          ],
        ),
      ),
    );
  }
}

final class _PinnedSection extends StatelessWidget {
  const _PinnedSection({
    required this.vias,
    required this.verifyPath,
    required this.onLaunch,
    required this.onCopy,
    required this.onSegmented,
  });

  final List<ServiceArea> vias;
  final RoutePath verifyPath;
  final VoidCallback onLaunch;
  final VoidCallback onCopy;
  final VoidCallback onSegmented;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final names = vias.map((v) => v.name).join(' → ');
    final hasExpressway = vias.any((v) => v.isExpresswayAnchor);
    final km = (verifyPath.distanceM / 1000).toStringAsFixed(1);
    final yuan = verifyPath.tolls.round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '已验真',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: Colors.green.shade800,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (hasExpressway)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.tertiaryContainer,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '含城区高架',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onTertiaryContainer,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                hasExpressway ? '途经点：$names' : '途经服务区：$names',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '验收双数：总里程 $km km | 总过路费 ¥$yuan',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '进高德地图开始导航前，请核对这两个数（误差在 5 km 与 10 元以内即为成功）。',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: onLaunch,
              icon: const Icon(Icons.navigation_outlined),
              label: const Text('拉起高德导航'),
            ),
            OutlinedButton.icon(
              onPressed: onCopy,
              icon: const Icon(Icons.copy),
              label: Text(hasExpressway ? '复制途经点' : '复制服务区名'),
            ),
            TextButton.icon(
              onPressed: onSegmented,
              icon: const Icon(Icons.alt_route),
              label: const Text('分段导航'),
            ),
          ],
        ),
      ],
    );
  }
}

final class _UnpinnedSection extends StatelessWidget {
  const _UnpinnedSection({
    required this.badge,
    required this.reason,
    required this.onLaunchDirect,
  });

  final String badge;
  final String reason;
  final VoidCallback onLaunchDirect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: Colors.orange.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            badge,
            style: theme.textTheme.labelMedium?.copyWith(
              color: Colors.orange.shade900,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(reason, style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: onLaunchDirect,
          icon: const Icon(Icons.open_in_new),
          label: const Text('直接打开高德'),
        ),
      ],
    );
  }
}
