import 'dart:convert';
import 'dart:io';

import 'package:toll_engine/toll_engine.dart';

const _usage = '''
用法: dart run toll_engine:toll_saver --from <起点> --to <终点> [选项]

选项:
  --from <地址>       起点名称或地址（必填）
  --to <地址>         终点名称或地址（必填）
  --rate <元/小时>    个人时薪底线，默认 60
  --key <高德Key>     Web 服务 Key（不传则读取环境变量 AMAP_KEY）
  --record <目录>     将每次接口原始响应保存为 JSON 文件，供测试使用
  -h, --help          显示本帮助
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
    final planner = TripPlanner(
      AmapApi(client),
      config: PlannerConfig(hourlyRate: parsed.hourlyRate),
    );
    final report = await planner.plan(
      parsed.from!,
      parsed.to!,
      onProgress: (msg) => stderr.writeln(msg),
    );
    _printReport(report, parsed.hourlyRate);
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

void _printReport(TripReport report, double hourlyRate) {
  final base = report.baseline;
  stdout.writeln(
      '起点: ${report.origin.name} (${report.origin.location.toAmap()})');
  stdout.writeln(
      '终点: ${report.destination.name} (${report.destination.location.toAmap()})');
  stdout.writeln(
      '时薪底线: ${hourlyRate.toStringAsFixed(0)} 元/小时 | 计算时间: ${report.computedAt.toIso8601String()}');
  stdout.writeln('');
  stdout.writeln(
      '首推基准 (${base.strategy.label}): ${_fmtKm(base.distanceM)} | ¥${base.tolls.round()} | ${base.durationMin.round()} 分钟');
  if (base.cityChain.isNotEmpty) {
    stdout.writeln('  走廊: ${base.cityChain.join(' -> ')}');
  }

  if (report.plans.isEmpty) {
    stdout.writeln('');
    stdout.writeln('结论: 高德首推路线已经最划算，没有更省钱且值得绕行的方案。');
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
      stdout.writeln('方案 ${i + 1} [$tag] (${path.strategy.label})');
      stdout.writeln(
          '  省 ¥${eval.savedYuan.round()} | $timeDelta | 过路费 ¥${path.tolls.round()} | ${_fmtKm(path.distanceM)}');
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

({
  bool help,
  String? from,
  String? to,
  double hourlyRate,
  String? key,
  String? recordDir,
  String? error,
}) _parseArgs(List<String> args) {
  var help = false;
  String? from;
  String? to;
  var hourlyRate = 60.0;
  String? key;
  String? recordDir;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      help = true;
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
          return (
            help: false,
            from: null,
            to: null,
            hourlyRate: 60,
            key: null,
            recordDir: null,
            error: '--rate 必须是非负数字',
          );
        }
        hourlyRate = parsed;
      case '--key':
        key = nextValue();
      case '--record':
        recordDir = nextValue();
      default:
        return (
          help: false,
          from: null,
          to: null,
          hourlyRate: 60,
          key: null,
          recordDir: null,
          error: '未知参数 $arg',
        );
    }
  }

  if (help) {
    return (
      help: true,
      from: from,
      to: to,
      hourlyRate: hourlyRate,
      key: key,
      recordDir: recordDir,
      error: null,
    );
  }
  if (from == null || from.trim().isEmpty || to == null || to.trim().isEmpty) {
    return (
      help: false,
      from: null,
      to: null,
      hourlyRate: 60,
      key: null,
      recordDir: null,
      error: '必须同时提供 --from 和 --to',
    );
  }
  return (
    help: false,
    from: from,
    to: to,
    hourlyRate: hourlyRate,
    key: key,
    recordDir: recordDir,
    error: null,
  );
}
