import 'package:material_ui/material_ui.dart';
import 'package:toll_engine/toll_engine.dart';

import '../settings.dart';

typedef KeyTester = Future<Place> Function(String key);

final class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.initial,
    required this.store,
    this.keyTester,
  });

  final AppSettings initial;
  final SettingsStore store;
  final KeyTester? keyTester;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _keyController;
  late final TextEditingController _plateController;
  late double _hourlyRate;
  late double _energyCostPerKm;
  late CarType _carType;
  bool _obscureKey = true;
  bool _testing = false;
  bool? _testPassed;
  String? _testMessage;

  static const _energyPresets = <(String, double)>[
    ('不计', 0.0),
    ('纯电 ¥0.15', 0.15),
    ('混动 ¥0.35', 0.35),
    ('燃油 ¥0.60', 0.60),
  ];

  @override
  void initState() {
    super.initState();
    _keyController = TextEditingController(text: widget.initial.apiKey);
    _plateController = TextEditingController(text: widget.initial.plate);
    _hourlyRate = widget.initial.hourlyRate.clamp(20, 300).toDouble();
    _energyCostPerKm =
        widget.initial.energyCostPerKm.clamp(0.0, 1.5).toDouble();
    _carType = widget.initial.carType;
  }

  @override
  void dispose() {
    _keyController.dispose();
    _plateController.dispose();
    super.dispose();
  }

  Future<void> _testConnectivity() async {
    final key = _keyController.text.trim();
    if (key.isEmpty) {
      setState(() {
        _testPassed = false;
        _testMessage = '请先输入高德 Web 服务 Key。';
      });
      return;
    }

    setState(() {
      _testing = true;
      _testPassed = null;
      _testMessage = null;
    });

    try {
      final Place place;
      if (widget.keyTester != null) {
        place = await widget.keyTester!(key);
      } else {
        final client = AmapClient(key: key);
        try {
          place = await AmapApi(client).locate('杭州市西湖区');
        } finally {
          client.close();
        }
      }
      if (!mounted) return;
      setState(() {
        _testPassed = true;
        _testMessage = '连通成功，已定位 ${place.name} (${place.location.toAmap()})。';
      });
    } on AmapError catch (e) {
      if (!mounted) return;
      setState(() {
        _testPassed = false;
        _testMessage = formatAmapError(e);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testPassed = false;
        _testMessage = '测试失败: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  Future<void> _save() async {
    final next = AppSettings(
      apiKey: _keyController.text.trim(),
      hourlyRate: _hourlyRate,
      energyCostPerKm: double.parse(_energyCostPerKm.toStringAsFixed(2)),
      carType: _carType,
      plate: _plateController.text.trim().toUpperCase(),
    );
    await widget.store.save(next);
    if (!mounted) return;
    Navigator.of(context).pop(next);
  }

  Future<void> _clearKey() async {
    await widget.store.clearKey();
    _keyController.clear();
    if (!mounted) return;
    setState(() {
      _testPassed = null;
      _testMessage = '已清空本地保存的 Key。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('高德 Web 服务 Key', style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            '必须在高德控制台选择「Web 服务」平台，否则无法访问路径规划接口。Key 仅保存在本机。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _keyController,
            obscureText: _obscureKey,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Web 服务 Key',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureKey ? Icons.visibility : Icons.visibility_off,
                ),
                onPressed: () => setState(() => _obscureKey = !_obscureKey),
                tooltip: _obscureKey ? '显示 Key' : '隐藏 Key',
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _testing ? null : _testConnectivity,
                icon: _testing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.network_check),
                label: const Text('测试连通性'),
              ),
              TextButton.icon(
                onPressed: _testing ? null : _clearKey,
                icon: const Icon(Icons.delete_outline),
                label: const Text('清空 Key'),
              ),
            ],
          ),
          if (_testMessage != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: switch (_testPassed) {
                  true => Colors.green.withValues(alpha: 0.1),
                  false => theme.colorScheme.errorContainer,
                  null => theme.colorScheme.surfaceContainerHighest,
                },
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _testMessage!,
                style: TextStyle(
                  color: switch (_testPassed) {
                    true => Colors.green.shade900,
                    false => theme.colorScheme.onErrorContainer,
                    null => theme.colorScheme.onSurfaceVariant,
                  },
                ),
              ),
            ),
          ],
          const Divider(height: 36),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('个人时薪底线', style: theme.textTheme.titleMedium),
              Text(
                '¥${_hourlyRate.round()}/小时',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '每多花 1 小时至少要省下这么多净费用，方案才值得选。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          Slider(
            value: _hourlyRate,
            min: 20,
            max: 300,
            divisions: 28,
            label: '¥${_hourlyRate.round()}/h',
            onChanged: (v) => setState(() => _hourlyRate = v),
          ),
          const Divider(height: 36),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('每公里油/电成本', style: theme.textTheme.titleMedium),
              Text(
                _energyCostPerKm == 0
                    ? '不计（仅比过路费）'
                    : '¥${_energyCostPerKm.toStringAsFixed(2)}/km',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '两条路线里程不同时，计入油费或电费差额避免「省了过路费却多烧油」。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final (label, value) in _energyPresets)
                ChoiceChip(
                  label: Text(label),
                  selected: (_energyCostPerKm - value).abs() < 0.005,
                  onSelected: (_) => setState(() => _energyCostPerKm = value),
                ),
            ],
          ),
          Slider(
            value: _energyCostPerKm,
            min: 0,
            max: 1.5,
            divisions: 30,
            label: '¥${_energyCostPerKm.toStringAsFixed(2)}/km',
            onChanged: (v) => setState(
              () => _energyCostPerKm = double.parse(v.toStringAsFixed(2)),
            ),
          ),
          const Divider(height: 36),
          Text('车辆与限行（可选）', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          SegmentedButton<CarType>(
            segments: [
              for (final type in CarType.values)
                ButtonSegment<CarType>(
                  value: type,
                  label: Text(type.label),
                ),
            ],
            selected: {_carType},
            onSelectionChanged: (selection) =>
                setState(() => _carType = selection.first),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _plateController,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: '车牌号（可选）',
              hintText: '例如：浙A12345，用于判断和规避限行路段',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _save,
            child: const Text('保存设置'),
          ),
        ],
      ),
    );
  }
}

String formatAmapError(AmapError error) => switch (error) {
      RateLimited(:final infocode) => '请求过于频繁 ($infocode)，请稍后重试。',
      QuotaExceeded(:final infocode) =>
        '高德今日或本月配额已用完 ($infocode)，请明天再试或检查控制台。',
      InvalidKey(:final infocode) =>
        'Key 无效或平台类型不是「Web 服务」($infocode)，请到高德控制台核对。',
      AmapFailure(:final infocode, :final info) =>
        infocode.isEmpty ? info : '高德接口错误 ($infocode): $info',
      NetworkFailure(:final info) => '网络请求失败: $info',
    };
