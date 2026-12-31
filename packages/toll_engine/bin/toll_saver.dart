import 'dart:convert';
import 'dart:io';

import 'package:toll_engine/toll_engine.dart';

const _usage = '''
用法: dart run toll_engine:toll_saver --from <起点> --to <终点> [选项]

选项:
  --from <地址>         起点名称或地址（必填）
  --to <地址>           终点名称或地址（必填）
  --rate <元/小时>      个人时薪底线，默认 60
  --energy <元/公里>    每公里油/电成本，默认 0（仅比过路费）
  --cartype <类型>      车辆类型：fuel(0)/ev(1)/phev(2)，默认 fuel
  --plate <车牌号>      可选车牌号（如 浙A12345），用于判断限行
  --no-probe            关闭 avoidpolygons 与城区高架混跑主动探测
  --key <高德Key>       Web 服务 Key（不传则读取环境变量 AMAP_KEY）
  --record <目录>       将每次接口原始响应保存为 JSON 文件，供测试使用
  -h, --help            显示本帮助
''';

Future<void> main(List<String> args) async {
  final parsed = _parseArgs(args);
  if (parsed.help) {
    stdout.write(_usage);
    return;
  }
  if (parsed.error != null) {
    stderr.writeln('参数错误: ${parsed.error}');
    stderr.write(_usage);
    exitCode = 64;
    return;
  }

  final key = parsed.key ?? Platform.environment['AMAP_KEY']?.trim() ?? '';
  if (key.isEmpty) {
    stderr.writeln('缺少高德 Web 服务 Key。请传 --key 或设置环境变量 AMAP_KEY。');
    exitCode = 64;
    return;
  }

  final recorder = parsed.recordDir == null
      ? null
      : _FileRecorder(Directory(parsed.recordDir!));

  final client = AmapClient(key: key, recorder: recorder?.record);
  try {
    final config = PlannerConfig(
      hourlyRate: parsed.hourlyRate,
      energyCostPerKm: parsed.energyCostPerKm,
      carType: parsed.carType,
      plate: parsed.plate,
      enableAvoidProbe: !parsed.noProbe,
      enableExpresswayProbe: !parsed.noProbe,
    );
    final planner = TripPlanner(AmapApi(client), config: config);
    final report = await planner.plan(
      parsed.from!,
      parsed.to!,
      onProgress: (msg) => stderr.writeln(msg),
    );
    _printReport(report, config);
  } on PlaceNotFound catch (e) {
    stderr.writeln('定位失败: ${e.query}');
    exitCode = 1;
  } on AmapError catch (e) {
    stderr.writeln('高德接口错误 [${e.infocode}]: ${e.info}');
    exitCode = 1;
  } finally {
    recorder?.writeIndex();
    client.close();
  }
}

void _printReport(TripReport report, PlannerConfig config) {
  final base = report.baseline;
  stdout.writeln(
      '起点: ${report.origin.name} (${report.origin.location.toAmap()})');
  stdout.writeln(
      '终点: ${report.destination.name} (${report.destination.location.toAmap()})');
  final metaParts = <String>[
    '时薪底线: ${config.hourlyRate.toStringAsFixed(0)} 元/小时',
    if (config.energyCostPerKm > 0)
      '能耗成本: ${config.energyCostPerKm.toStringAsFixed(2)} 元/公里',
    '车型: ${config.carType.label}',
    if (config.plate != null && config.plate!.trim().isNotEmpty)
      '车牌: ${config.plate!.trim()}',
    '计算时间: ${report.computedAt.toIso8601String()}',
  ];
  stdout.writeln(metaParts.join(' | '));
  stdout.writeln('');
  stdout.writeln(
      '默认最优基准 (${base.sourceLabel}): ${_fmtKm(base.distanceM)} | ¥${base.tolls.round()} | ${base.durationMin.round()} 分钟');
  final rawFirst = report.recommendedFirst;
  if (rawFirst != null) {
    stdout.writeln(
        '  注: 高德接口首条返回 ${_fmtKm(rawFirst.distanceM)} | ¥${rawFirst.tolls.round()} | ${rawFirst.durationMin.round()} 分钟，已取默认高速综合最优为基准');
  }
  if (base.restricted) {
    stdout.writeln('  提醒: 基准路线包含无法规避的限行路段');
  }
  if (base.cityChain.isNotEmpty) {
    stdout.writeln('  走廊: ${base.cityChain.join(' -> ')}');
  }

  if (report.plans.isEmpty) {
    stdout.writeln('');
    stdout.writeln('结论: 高德默认最优路线已经最划算，没有更省钱且值得绕行的隐藏方案。');
  } else {
    for (var i = 0; i < report.plans.length; i++) {
      final result = report.plans[i];
      final eval = result.evaluation;
      final path = eval.path;
      stdout.writeln('');
      final tag = switch (eval.verdict) {
        Verdict.fasterAndCheaper => '又快又省',
        Verdict.worthIt => '折合时薪 ¥${eval.yuanPerHour!.round()}/h',
        Verdict.notWorth => '不划算',
      };
      final timeDelta = eval.extraMinutes <= 0
          ? '快 ${(-eval.extraMinutes).round()} 分钟'
          : '多 ${eval.extraMinutes.round()} 分钟';
      stdout.writeln('方案 ${i + 1} [$tag] (${path.sourceLabel})');
      final savingSummary = config.energyCostPerKm > 0
          ? '净省 ¥${eval.savedYuan.round()}（过路费${eval.savedTollYuan >= 0 ? '省' : '多'} ¥${eval.savedTollYuan.abs().round()}，能耗${eval.extraEnergyYuan >= 0 ? '多' : '省'} ¥${eval.extraEnergyYuan.abs().round()}）'
          : '省 ¥${eval.savedYuan.round()}';
      stdout.writeln(
          '  $savingSummary | $timeDelta | 过路费 ¥${path.tolls.round()} | ${_fmtKm(path.distanceM)}');
      if (path.restricted) {
        stdout.writeln('  提醒: 该路线包含无法规避的限行路段');
      }
      if (!path.tollsConsistent) {
        stdout.writeln('  提醒: 分段收费之和与总收费相差 >= 2 元，请以 App 实算为准');
      }
      if (path.cityChain.isNotEmpty) {
        stdout.writeln('  走廊: ${path.cityChain.join(' -> ')}');
      }

      switch (result.pinning) {
        case Pinned(:final vias, :final verifyPath):
          stdout.writeln(
              '  已验真途经点: ${vias.map((v) => v.name).join(' -> ')}');
          stdout.writeln(
              '  验收双数: 总里程 ${_fmtKm(verifyPath.distanceM)} | 总过路费 ¥${verifyPath.tolls.round()}');
          final uri = amapRoutePlanUri(
            origin: report.origin,
            destination: report.destination,
            vias: vias,
          );
          stdout.writeln('  高德链接: $uri');
        case NoServiceArea():
          stdout.writeln('  钉点状态: 分歧段没有可用高速服务区，建议分段导航');
        case VerifyFailed(:final attempts):
          stdout.writeln('  钉点状态: 回环验证未通过（尝试 $attempts 次），建议分段导航');
      }
    }
  }

  final nonHighway = report.nonHighwayReference;
  if (nonHighway != null) {
    stdout.writeln('');
    stdout.writeln(
        '不走高速参考: ${_fmtKm(nonHighway.distanceM)} | ${nonHighway.durationMin.round()} 分钟 | 过路费 ¥${nonHighway.tolls.round()}');
  }

  stdout.writeln('');
  stdout.writeln('本次请求次数: ${report.requestCount}');
}

String _fmtKm(int meters) => '${(meters / 1000).toStringAsFixed(1)} km';

final class _FileRecorder {
  _FileRecorder(this.dir) {
    dir.createSync(recursive: true);
  }

  final Directory dir;
  final List<Map<String, Object?>> _entries = [];
  var _seq = 0;

  void record(String path, Map<String, String> query, String body) {
    _seq++;
    final tag = path.split('/').where((s) => s.isNotEmpty).join('_');
    final fileName = '${_seq.toString().padLeft(3, '0')}_$tag.json';
    File('${dir.path}/$fileName').writeAsStringSync(body);
    _entries.add({
      'seq': _seq,
      'file': fileName,
      'path': path,
      'query': query,
    });
  }

  void writeIndex() {
    if (_entries.isEmpty) return;
    File('${dir.path}/index.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(_entries));
  }
}

CarType? _parseCarType(String raw) => switch (raw.trim().toLowerCase()) {
      '0' || 'fuel' => CarType.fuel,
      '1' || 'ev' || 'electric' => CarType.electric,
      '2' || 'phev' || 'hybrid' => CarType.plugInHybrid,
      _ => null,
    };

({
  bool help,
  String? from,
  String? to,
  double hourlyRate,
  double energyCostPerKm,
  CarType carType,
  String? plate,
  bool noProbe,
  String? key,
  String? recordDir,
  String? error,
}) _parseArgs(List<String> args) {
  var help = false;
  String? from;
  String? to;
  var hourlyRate = 60.0;
  var energyCostPerKm = 0.0;
  var carType = CarType.fuel;
  String? plate;
  var noProbe = false;
  String? key;
  String? recordDir;

  ({
    bool help,
    String? from,
    String? to,
    double hourlyRate,
    double energyCostPerKm,
    CarType carType,
    String? plate,
    bool noProbe,
    String? key,
    String? recordDir,
    String? error,
  }) fail(String message) => (
        help: false,
        from: null,
        to: null,
        hourlyRate: 60,
        energyCostPerKm: 0,
        carType: CarType.fuel,
        plate: null,
        noProbe: false,
        key: null,
        recordDir: null,
        error: message,
      );

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      help = true;
      continue;
    }
    if (arg == '--no-probe') {
      noProbe = true;
      continue;
    }

    String? nextValue() {
      if (i + 1 >= args.length) return null;
      return args[++i];
    }

    switch (arg) {
      case '--from':
        from = nextValue();
      case '--to':
        to = nextValue();
      case '--rate':
        final raw = nextValue();
        final parsed = raw == null ? null : double.tryParse(raw);
        if (parsed == null || parsed < 0) {
          return fail('--rate 必须是非负数字');
        }
        hourlyRate = parsed;
      case '--energy':
        final raw = nextValue();
        final parsed = raw == null ? null : double.tryParse(raw);
        if (parsed == null || parsed < 0) {
          return fail('--energy 必须是非负数字');
        }
        energyCostPerKm = parsed;
      case '--cartype':
        final raw = nextValue();
        final parsed = raw == null ? null : _parseCarType(raw);
        if (parsed == null) {
          return fail('--cartype 必须是 fuel(0)、ev(1) 或 phev(2)');
        }
        carType = parsed;
      case '--plate':
        plate = nextValue();
      case '--key':
        key = nextValue();
      case '--record':
        recordDir = nextValue();
      default:
        return fail('未知参数 $arg');
    }
  }

  if (help) {
    return (
      help: true,
      from: from,
      to: to,
      hourlyRate: hourlyRate,
      energyCostPerKm: energyCostPerKm,
      carType: carType,
      plate: plate,
      noProbe: noProbe,
      key: key,
      recordDir: recordDir,
      error: null,
    );
  }
  if (from == null || from.trim().isEmpty || to == null || to.trim().isEmpty) {
    return fail('必须同时提供 --from 和 --to');
  }
  return (
    help: false,
    from: from,
    to: to,
    hourlyRate: hourlyRate,
    energyCostPerKm: energyCostPerKm,
    carType: carType,
    plate: plate,
    noProbe: noProbe,
    key: key,
    recordDir: recordDir,
    error: null,
  );
}
