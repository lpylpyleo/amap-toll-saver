import 'package:flutter/material.dart';
import 'package:toll_engine/toll_engine.dart';

import '../amap_launcher.dart';
import '../settings.dart';
import '../widgets/plan_card.dart';
import 'settings_page.dart';

typedef PlannerFactory = TripPlanner Function(
  String apiKey,
  PlannerConfig config,
);

sealed class SearchState {
  const SearchState();
}

final class SearchIdle extends SearchState {
  const SearchIdle();
}

final class SearchRunning extends SearchState {
  const SearchRunning(this.progress);

  final String progress;
}

final class SearchDone extends SearchState {
  const SearchDone(this.report);

  final TripReport report;
}

final class SearchFailed extends SearchState {
  const SearchFailed(this.message);

  final String message;
}

final class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.store,
    this.launcher,
    this.plannerFactory,
    this.keyTester,
  });

  final SettingsStore store;
  final AmapLauncher? launcher;
  final PlannerFactory? plannerFactory;
  final KeyTester? keyTester;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _fromController = TextEditingController();
  final _toController = TextEditingController();
  late final AmapLauncher _launcher = widget.launcher ?? AmapLauncher();

  AppSettings _settings = const AppSettings(
    apiKey: '',
    hourlyRate: AppSettings.defaultHourlyRate,
  );
  bool _loadingSettings = true;
  SearchState _state = const SearchIdle();

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _fromController.dispose();
    _toController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final loaded = await widget.store.load();
    if (!mounted) return;
    setState(() {
      _settings = loaded;
      _loadingSettings = false;
    });
  }

  Future<void> _openSettings() async {
    final updated = await Navigator.of(context).push<AppSettings>(
      MaterialPageRoute(
        builder: (_) => SettingsPage(
          initial: _settings,
          store: widget.store,
          keyTester: widget.keyTester,
        ),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _settings = updated);
    } else {
      await _loadSettings();
    }
  }

  void _swapEndpoints() {
    final from = _fromController.text;
    _fromController.text = _toController.text;
    _toController.text = from;
  }

  Future<void> _runSearch() async {
    final from = _fromController.text.trim();
    final to = _toController.text.trim();
    if (from.isEmpty || to.isEmpty) {
      _showSnack('请输入起点和终点。');
      return;
    }
    if (!_settings.hasKey) {
      _showSnack('请先在设置页填写高德 Web 服务 Key。');
      await _openSettings();
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _state = const SearchRunning('准备开始比价...'));

    final config = PlannerConfig(hourlyRate: _settings.hourlyRate);
    AmapClient? ownedClient;
    try {
      final TripPlanner planner;
      if (widget.plannerFactory != null) {
        planner = widget.plannerFactory!(_settings.apiKey, config);
      } else {
        ownedClient = AmapClient(key: _settings.apiKey);
        planner = TripPlanner(AmapApi(ownedClient), config: config);
      }

      final report = await planner.plan(
        from,
        to,
        onProgress: (msg) {
          if (!mounted) return;
          setState(() => _state = SearchRunning(msg));
        },
      );
      if (!mounted) return;
      setState(() => _state = SearchDone(report));
    } on PlaceNotFound catch (e) {
      if (!mounted) return;
      setState(() => _state = SearchFailed('无法定位地址「${e.query}」，请写得更具体一些。'));
    } on AmapError catch (e) {
      if (!mounted) return;
      setState(() => _state = SearchFailed(formatAmapError(e)));
    } catch (e) {
      if (!mounted) return;
      setState(() => _state = SearchFailed('比价失败: $e'));
    } finally {
      ownedClient?.close();
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isRunning = _state is SearchRunning;

    return Scaffold(
      appBar: AppBar(
        title: const Text('高德自驾比价'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: '设置',
            onPressed: _openSettings,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!_loadingSettings && !_settings.hasKey)
            Card(
              color: theme.colorScheme.tertiaryContainer,
              margin: const EdgeInsets.only(bottom: 12),
              child: ListTile(
                leading: const Icon(Icons.key),
                title: const Text('尚未配置高德 Web 服务 Key'),
                subtitle: const Text('点击前往设置页填写并测试连通性'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _openSettings,
              ),
            ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          children: [
                            TextField(
                              controller: _fromController,
                              enabled: !isRunning,
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(
                                labelText: '起点',
                                hintText: '例如：杭州东站',
                                prefixIcon: Icon(Icons.trip_origin),
                                border: OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _toController,
                              enabled: !isRunning,
                              textInputAction: TextInputAction.search,
                              onSubmitted: (_) => _runSearch(),
                              decoration: const InputDecoration(
                                labelText: '终点',
                                hintText: '例如：合肥南站',
                                prefixIcon: Icon(Icons.place_outlined),
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        onPressed: isRunning ? null : _swapEndpoints,
                        icon: const Icon(Icons.swap_vert),
                        tooltip: '交换起终点',
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      ActionChip(
                        avatar: const Icon(Icons.schedule, size: 18),
                        label: Text('时薪底线 ¥${_settings.hourlyRate.round()}/h'),
                        onPressed: _openSettings,
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: isRunning ? null : _runSearch,
                        icon: isRunning
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.search),
                        label: Text(isRunning ? '比价中' : '开始比价'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          switch (_state) {
            SearchIdle() => Padding(
                padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
                child: Text(
                  '输入长途起终点后，工具会枚举多档策略隐藏路径，并在分歧段自动筛选可回环验证的高速服务区。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            SearchRunning(:final progress) => Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const LinearProgressIndicator(),
                      const SizedBox(height: 12),
                      Text(progress, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
              ),
            SearchFailed(:final message) => Card(
                color: theme.colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    message,
                    style: TextStyle(color: theme.colorScheme.onErrorContainer),
                  ),
                ),
              ),
            SearchDone(:final report) => _ReportView(
                report: report,
                launcher: _launcher,
                onFeedback: _showSnack,
              ),
          },
        ],
      ),
    );
  }
}

final class _ReportView extends StatelessWidget {
  const _ReportView({
    required this.report,
    required this.launcher,
    required this.onFeedback,
  });

  final TripReport report;
  final AmapLauncher launcher;
  final void Function(String message) onFeedback;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final base = report.baseline;
    final baseKm = (base.distanceM / 1000).toStringAsFixed(1);
    final computed = _formatTime(report.computedAt);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          color: theme.colorScheme.surfaceContainerLow,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '高德首推基准：总里程 $baseKm km | 总过路费 ¥${base.tolls.round()} | ${base.durationMin.round()} 分钟',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (base.cityChain.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '走廊：${base.cityChain.join(' → ')}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  '计算时间 $computed · 实时路况、节假日免费政策与 App 内新能源/车牌设置均可能造成差额。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (report.plans.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('高德首推路线已经最划算，没有更省钱且值得绕行的方案。'),
            ),
          )
        else
          for (var i = 0; i < report.plans.length; i++)
            PlanCard(
              index: i + 1,
              plan: report.plans[i],
              origin: report.origin,
              destination: report.destination,
              launcher: launcher,
              onFeedback: onFeedback,
            ),
        if (report.nonHighwayReference != null) ...[
          Card(
            color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                '不走高速参考：${(report.nonHighwayReference!.distanceM / 1000).toStringAsFixed(1)} km | '
                '${report.nonHighwayReference!.durationMin.round()} 分钟 | 过路费 ¥${report.nonHighwayReference!.tolls.round()}',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ),
        ],
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            '本次共调用高德接口 ${report.requestCount} 次',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  static String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }
}
