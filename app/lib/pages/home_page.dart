import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:toll_engine/toll_engine.dart';

import '../amap_launcher.dart';
import '../location_service.dart';
import '../settings.dart';
import '../widgets/plan_card.dart';
import 'settings_page.dart';

typedef PlannerFactory = TripPlanner Function(
  String apiKey,
  PlannerConfig config,
);

typedef AmapApiFactory = AmapApi Function(String apiKey);

enum _EndpointField { from, to }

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
    this.apiFactory,
    this.locationProvider,
    this.keyTester,
    this.tipDebounceDuration = const Duration(milliseconds: 350),
  });

  final SettingsStore store;
  final AmapLauncher? launcher;
  final PlannerFactory? plannerFactory;
  final AmapApiFactory? apiFactory;
  final DeviceLocationProvider? locationProvider;
  final KeyTester? keyTester;
  final Duration tipDebounceDuration;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const int _maxTipsDisplayed = 8;
  static const int _maxCacheEntries = 50;

  final _fromController = TextEditingController();
  final _toController = TextEditingController();
  final _fromFocusNode = FocusNode();
  final _toFocusNode = FocusNode();

  late final AmapLauncher _launcher = widget.launcher ?? AmapLauncher();
  late final DeviceLocationProvider _locationProvider =
      widget.locationProvider ?? const MethodChannelLocationProvider();

  AppSettings _settings = const AppSettings(
    apiKey: '',
    hourlyRate: AppSettings.defaultHourlyRate,
  );
  bool _loadingSettings = true;
  SearchState _state = const SearchIdle();

  // 起终点已选中的精确地点（来自自动定位或输入提示下拉）。
  Place? _fromPlace;
  Place? _toPlace;
  bool _fromIsCurrentLocation = false;
  bool _toIsCurrentLocation = false;
  int _fromEditVersion = 0;
  int _toEditVersion = 0;
  bool _suppressTextListener = false;

  // 当前设备定位状态（缓存用于一键填入、输入提示同城优先和距离展示）。
  ResolvedAddress? _currentLocation;
  _EndpointField? _locatingField;
  int _locateRequestSeq = 0;
  bool _autoLocateAttempted = false;

  // 地址补全下拉状态。
  _EndpointField? _activeField;
  Timer? _tipDebounce;
  int _tipRequestSeq = 0;
  bool _loadingTips = false;
  String _tipsQuery = '';
  List<PlaceTip> _tips = const [];
  String? _tipsError;
  final Map<String, List<PlaceTip>> _tipsCache = {};

  // 共享同一个串行 AmapClient，避免输入提示/定位与算路撞 3 QPS 限流。
  AmapClient? _ownedClient;
  AmapApi? _sessionApi;
  String? _sessionApiKey;

  @override
  void initState() {
    super.initState();
    _fromController.addListener(() => _onFieldTextChanged(_EndpointField.from));
    _toController.addListener(() => _onFieldTextChanged(_EndpointField.to));
    _fromFocusNode.addListener(() => _onFocusChanged(_EndpointField.from));
    _toFocusNode.addListener(() => _onFocusChanged(_EndpointField.to));
    _loadSettings();
  }

  @override
  void dispose() {
    _tipDebounce?.cancel();
    _ownedClient?.close();
    _fromController.dispose();
    _toController.dispose();
    _fromFocusNode.dispose();
    _toFocusNode.dispose();
    super.dispose();
  }

  AmapApi _ensureApi() {
    final key = _settings.apiKey.trim();
    if (_sessionApi != null && _sessionApiKey == key) {
      return _sessionApi!;
    }
    _ownedClient?.close();
    _ownedClient = null;
    _tipsCache.clear();
    _sessionApiKey = key;
    if (widget.apiFactory != null) {
      _sessionApi = widget.apiFactory!(key);
    } else {
      _ownedClient = AmapClient(key: key);
      _sessionApi = AmapApi(_ownedClient!);
    }
    return _sessionApi!;
  }

  TextEditingController _controllerFor(_EndpointField field) =>
      field == _EndpointField.from ? _fromController : _toController;

  Place? _placeFor(_EndpointField field) =>
      field == _EndpointField.from ? _fromPlace : _toPlace;

  int _editVersionFor(_EndpointField field) =>
      field == _EndpointField.from ? _fromEditVersion : _toEditVersion;

  void _setFieldText(_EndpointField field, String text) {
    final controller = _controllerFor(field);
    _suppressTextListener = true;
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _suppressTextListener = false;
  }

  void _onFocusChanged(_EndpointField field) {
    if (!mounted) return;
    final hasFocus = field == _EndpointField.from
        ? _fromFocusNode.hasFocus
        : _toFocusNode.hasFocus;
    if (hasFocus) {
      setState(() {
        _activeField = field;
        _tipsError = null;
      });
      final query = _controllerFor(field).text.trim();
      final selected = _placeFor(field);
      if (query.length >= 2 && (selected == null || selected.name != query)) {
        _scheduleTipsLookup(field, query);
      } else {
        _tipDebounce?.cancel();
        _tipRequestSeq++;
        setState(() {
          _loadingTips = false;
          _tips = const [];
          _tipsQuery = '';
          _tipsError = null;
        });
      }
      return;
    }

    // 仅当两个输入框都失去焦点时收起，避免起终点切换焦点时面板闪烁。
    if (!_fromFocusNode.hasFocus && !_toFocusNode.hasFocus) {
      _tipDebounce?.cancel();
      if (_activeField != null || _tips.isNotEmpty || _loadingTips) {
        setState(() {
          _activeField = null;
          _loadingTips = false;
        });
      }
    }
  }

  void _onFieldTextChanged(_EndpointField field) {
    if (_suppressTextListener || !mounted) return;
    setState(() {
      if (field == _EndpointField.from) {
        _fromEditVersion++;
        _fromPlace = null;
        _fromIsCurrentLocation = false;
      } else {
        _toEditVersion++;
        _toPlace = null;
        _toIsCurrentLocation = false;
      }
      if (_activeField == null) {
        final hasFocus = field == _EndpointField.from
            ? _fromFocusNode.hasFocus
            : _toFocusNode.hasFocus;
        if (hasFocus) {
          _activeField = field;
        }
      }
    });
    _scheduleTipsLookup(field, _controllerFor(field).text);
  }

  void _clearField(_EndpointField field) {
    _tipDebounce?.cancel();
    _tipRequestSeq++;
    _setFieldText(field, '');
    setState(() {
      if (field == _EndpointField.from) {
        _fromEditVersion++;
        _fromPlace = null;
        _fromIsCurrentLocation = false;
      } else {
        _toEditVersion++;
        _toPlace = null;
        _toIsCurrentLocation = false;
      }
      _activeField = field;
      _loadingTips = false;
      _tips = const [];
      _tipsQuery = '';
      _tipsError = null;
    });
    if (field == _EndpointField.from) {
      _fromFocusNode.requestFocus();
    } else {
      _toFocusNode.requestFocus();
    }
  }

  void _scheduleTipsLookup(_EndpointField field, String rawText) {
    _tipDebounce?.cancel();
    final query = rawText.trim();
    if (!_settings.hasKey || query.length < 2) {
      _tipRequestSeq++;
      setState(() {
        _loadingTips = false;
        _tips = const [];
        _tipsQuery = '';
        _tipsError = null;
      });
      return;
    }

    final cityBias = _currentLocation?.cityCode ?? '';
    final cacheKey = '$cityBias|$query';
    final cached = _tipsCache[cacheKey];
    if (cached != null) {
      _tipRequestSeq++;
      setState(() {
        _loadingTips = false;
        _tips = cached;
        _tipsQuery = query;
        _tipsError = null;
      });
      return;
    }

    final seq = ++_tipRequestSeq;
    setState(() {
      _loadingTips = true;
      _tipsQuery = query;
      _tipsError = null;
    });

    _tipDebounce = Timer(widget.tipDebounceDuration, () {
      _fetchTips(
        field: field,
        query: query,
        cacheKey: cacheKey,
        seq: seq,
      );
    });
  }

  Future<void> _fetchTips({
    required _EndpointField field,
    required String query,
    required String cacheKey,
    required int seq,
  }) async {
    if (!mounted || seq != _tipRequestSeq) return;
    try {
      final api = _ensureApi();
      final tips = await api.inputTips(
        query,
        city: _currentLocation?.cityCode,
        location: _currentLocation?.place.location,
      );
      if (!mounted || seq != _tipRequestSeq) return;
      if (_tipsCache.length >= _maxCacheEntries) {
        _tipsCache.remove(_tipsCache.keys.first);
      }
      final clipped = tips.take(_maxTipsDisplayed).toList(growable: false);
      _tipsCache[cacheKey] = clipped;
      if (_activeField != field) return;
      setState(() {
        _loadingTips = false;
        _tips = clipped;
        _tipsQuery = query;
        _tipsError = null;
      });
    } on AmapError catch (e) {
      if (!mounted || seq != _tipRequestSeq) return;
      setState(() {
        _loadingTips = false;
        _tips = const [];
        _tipsError = formatAmapError(e);
      });
    } catch (_) {
      if (!mounted || seq != _tipRequestSeq) return;
      setState(() {
        _loadingTips = false;
        _tips = const [];
        _tipsError = '地址补全暂时不可用，可直接点击「开始比价」';
      });
    }
  }

  void _selectTip(_EndpointField field, PlaceTip tip) {
    _tipDebounce?.cancel();
    _tipRequestSeq++;
    _setFieldText(field, tip.name);
    setState(() {
      if (field == _EndpointField.from) {
        _fromEditVersion++;
        _fromPlace = tip.asPlace;
        _fromIsCurrentLocation = false;
      } else {
        _toEditVersion++;
        _toPlace = tip.asPlace;
        _toIsCurrentLocation = false;
      }
      _loadingTips = false;
      _tips = const [];
      _tipsQuery = '';
      _tipsError = null;
    });
    _advanceFocusAfterSelection(field);
  }

  void _applyCachedCurrentLocation(_EndpointField field) {
    final current = _currentLocation;
    if (current == null) {
      unawaited(_locateIntoField(field, silent: false, forceRefresh: false));
      return;
    }
    _tipDebounce?.cancel();
    _tipRequestSeq++;
    _setFieldText(field, current.place.name);
    setState(() {
      if (field == _EndpointField.from) {
        _fromEditVersion++;
        _fromPlace = current.place;
        _fromIsCurrentLocation = true;
      } else {
        _toEditVersion++;
        _toPlace = current.place;
        _toIsCurrentLocation = true;
      }
      _loadingTips = false;
      _tips = const [];
      _tipsQuery = '';
      _tipsError = null;
    });
    _advanceFocusAfterSelection(field);
  }

  void _advanceFocusAfterSelection(_EndpointField selectedField) {
    if (selectedField == _EndpointField.from &&
        _toController.text.trim().isEmpty) {
      setState(() => _activeField = _EndpointField.to);
      _toFocusNode.requestFocus();
    } else if (selectedField == _EndpointField.to &&
        _fromController.text.trim().isEmpty) {
      setState(() => _activeField = _EndpointField.from);
      _fromFocusNode.requestFocus();
    } else {
      setState(() => _activeField = null);
      FocusScope.of(context).unfocus();
    }
  }

  Future<void> _locateIntoField(
    _EndpointField field, {
    required bool silent,
    required bool forceRefresh,
  }) async {
    if (!_settings.hasKey) {
      if (!silent) {
        _showSnack('请先在设置页填写高德 Web 服务 Key，再使用定位自动填入地址。');
        await _openSettings();
      }
      return;
    }

    final reqSeq = ++_locateRequestSeq;
    final editVersionBefore = _editVersionFor(field);
    setState(() => _locatingField = field);

    try {
      final pos = await _locationProvider.getCurrentPosition(
        requestPermission: true,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      final resolved = await _ensureApi().locateFromGps(pos.wgs84);
      if (!mounted) return;

      final unchanged = _editVersionFor(field) == editVersionBefore;
      final canOverwrite =
          unchanged && (!silent || _controllerFor(field).text.trim().isEmpty);

      if (canOverwrite) {
        _setFieldText(field, resolved.place.name);
      }

      setState(() {
        _currentLocation = resolved;
        if (_locateRequestSeq == reqSeq) {
          _locatingField = null;
        }
        if (canOverwrite) {
          if (field == _EndpointField.from) {
            _fromEditVersion++;
            _fromPlace = resolved.place;
            _fromIsCurrentLocation = true;
          } else {
            _toEditVersion++;
            _toPlace = resolved.place;
            _toIsCurrentLocation = true;
          }
          if (!silent) {
            _tips = const [];
            _tipsQuery = '';
            _tipsError = null;
          }
        }
      });

      if (canOverwrite && !silent) {
        _advanceFocusAfterSelection(field);
      }
    } on DeviceLocationException catch (e) {
      if (!mounted) return;
      if (_locateRequestSeq == reqSeq) {
        setState(() => _locatingField = null);
      }
      if (silent || e.code == DeviceLocationErrorCode.cancelled) return;
      _showLocationErrorSnack(e);
    } on AmapError catch (e) {
      if (!mounted) return;
      if (_locateRequestSeq == reqSeq) {
        setState(() => _locatingField = null);
      }
      if (!silent) {
        _showSnack('定位解析地址失败：${formatAmapError(e)}');
      }
    } catch (e) {
      if (!mounted) return;
      if (_locateRequestSeq == reqSeq) {
        setState(() => _locatingField = null);
      }
      if (!silent) {
        _showSnack('获取当前位置失败：$e');
      }
    }
  }

  void _showLocationErrorSnack(DeviceLocationException e) {
    if (!mounted) return;
    final SnackBarAction? action = switch (e.code) {
      DeviceLocationErrorCode.permissionDeniedForever => SnackBarAction(
          label: '去设置',
          onPressed: () => unawaited(_locationProvider.openAppSettings()),
        ),
      DeviceLocationErrorCode.serviceDisabled => SnackBarAction(
          label: '去开启',
          onPressed: () => unawaited(_locationProvider.openLocationSettings()),
        ),
      _ => null,
    };
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(e.message), action: action));
  }

  Future<void> _loadSettings() async {
    final loaded = await widget.store.load();
    if (!mounted) return;
    setState(() {
      _settings = loaded;
      _loadingSettings = false;
    });
    _maybeAutoLocateOrigin();
  }

  void _maybeAutoLocateOrigin() {
    if (_autoLocateAttempted) return;
    if (!_settings.hasKey) return;
    if (_fromController.text.trim().isNotEmpty) return;
    _autoLocateAttempted = true;
    unawaited(
      _locateIntoField(
        _EndpointField.from,
        silent: true,
        forceRefresh: false,
      ),
    );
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
      _maybeAutoLocateOrigin();
    } else {
      await _loadSettings();
    }
  }

  void _swapEndpoints() {
    _tipDebounce?.cancel();
    _tipRequestSeq++;
    final fromText = _fromController.text;
    final toText = _toController.text;
    _setFieldText(_EndpointField.from, toText);
    _setFieldText(_EndpointField.to, fromText);

    setState(() {
      final oldFromPlace = _fromPlace;
      final oldFromIsCurrent = _fromIsCurrentLocation;
      _fromPlace = _toPlace;
      _fromIsCurrentLocation = _toIsCurrentLocation;
      _toPlace = oldFromPlace;
      _toIsCurrentLocation = oldFromIsCurrent;
      _fromEditVersion++;
      _toEditVersion++;
      _activeField = null;
      _loadingTips = false;
      _tips = const [];
      _tipsQuery = '';
      _tipsError = null;
    });
    FocusScope.of(context).unfocus();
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

    _tipDebounce?.cancel();
    _tipRequestSeq++;
    FocusScope.of(context).unfocus();
    setState(() {
      _activeField = null;
      _loadingTips = false;
      _tips = const [];
      _tipsError = null;
      _state = const SearchRunning('准备开始比价...');
    });

    final config = PlannerConfig(
      hourlyRate: _settings.hourlyRate,
      energyCostPerKm: _settings.energyCostPerKm,
      carType: _settings.carType,
      plate: _settings.plate.trim().isEmpty ? null : _settings.plate.trim(),
    );
    try {
      final TripPlanner planner = widget.plannerFactory != null
          ? widget.plannerFactory!(_settings.apiKey, config)
          : TripPlanner(_ensureApi(), config: config);

      final report = await planner.planEndpoints(
        origin: _fromPlace,
        from: from,
        destination: _toPlace,
        to: to,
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
    final activeField = isRunning ? null : _activeField;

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
                              focusNode: _fromFocusNode,
                              enabled: !isRunning,
                              textInputAction: TextInputAction.next,
                              onSubmitted: (_) => _toFocusNode.requestFocus(),
                              decoration: InputDecoration(
                                labelText: '起点',
                                hintText: _locatingField == _EndpointField.from
                                    ? '正在获取当前位置...'
                                    : '例如：杭州东站',
                                helperText: _fromIsCurrentLocation
                                    ? '已自动定位当前位置'
                                    : null,
                                prefixIcon: Icon(
                                  _fromIsCurrentLocation
                                      ? Icons.my_location
                                      : Icons.trip_origin,
                                  color: _fromIsCurrentLocation
                                      ? theme.colorScheme.primary
                                      : null,
                                ),
                                suffixIcon: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_fromController.text.isNotEmpty &&
                                        !isRunning)
                                      IconButton(
                                        icon: const Icon(Icons.close, size: 18),
                                        tooltip: '清空起点',
                                        onPressed: () =>
                                            _clearField(_EndpointField.from),
                                      ),
                                    if (_locatingField == _EndpointField.from)
                                      const Padding(
                                        padding: EdgeInsets.all(12),
                                        child: SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        ),
                                      )
                                    else
                                      IconButton(
                                        icon: Icon(
                                          Icons.my_location,
                                          size: 20,
                                          color: _fromIsCurrentLocation
                                              ? theme.colorScheme.primary
                                              : null,
                                        ),
                                        tooltip: '定位当前位置',
                                        onPressed: isRunning
                                            ? null
                                            : () => _locateIntoField(
                                                  _EndpointField.from,
                                                  silent: false,
                                                  forceRefresh: true,
                                                ),
                                      ),
                                  ],
                                ),
                                border: const OutlineInputBorder(),
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _toController,
                              focusNode: _toFocusNode,
                              enabled: !isRunning,
                              textInputAction: TextInputAction.search,
                              onSubmitted: (_) => _runSearch(),
                              decoration: InputDecoration(
                                labelText: '终点',
                                hintText: _locatingField == _EndpointField.to
                                    ? '正在获取当前位置...'
                                    : '例如：合肥南站',
                                helperText: _toIsCurrentLocation
                                    ? '已自动定位当前位置'
                                    : null,
                                prefixIcon: Icon(
                                  _toIsCurrentLocation
                                      ? Icons.my_location
                                      : Icons.place_outlined,
                                  color: _toIsCurrentLocation
                                      ? theme.colorScheme.primary
                                      : null,
                                ),
                                suffixIcon: _locatingField == _EndpointField.to
                                    ? const Padding(
                                        padding: EdgeInsets.all(12),
                                        child: SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        ),
                                      )
                                    : (_toController.text.isNotEmpty &&
                                            !isRunning
                                        ? IconButton(
                                            icon: const Icon(
                                              Icons.close,
                                              size: 18,
                                            ),
                                            tooltip: '清空终点',
                                            onPressed: () =>
                                                _clearField(_EndpointField.to),
                                          )
                                        : null),
                                border: const OutlineInputBorder(),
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
                  if (activeField != null) ...[
                    const SizedBox(height: 10),
                    _SuggestionsPanel(
                      activeField: activeField,
                      currentLocation: _currentLocation,
                      isLocating: _locatingField == activeField,
                      loadingTips: _loadingTips,
                      tipsQuery: _tipsQuery,
                      tips: _tips,
                      tipsError: _tipsError,
                      onUseCurrentLocation: () =>
                          _applyCachedCurrentLocation(activeField),
                      onRefreshCurrentLocation: () => _locateIntoField(
                        activeField,
                        silent: false,
                        forceRefresh: true,
                      ),
                      onSelectTip: (tip) => _selectTip(activeField, tip),
                      onClose: () {
                        setState(() => _activeField = null);
                        FocusScope.of(context).unfocus();
                      },
                    ),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          ActionChip(
                            avatar: const Icon(Icons.schedule, size: 18),
                            label: Text('时薪 ¥${_settings.hourlyRate.round()}/h'),
                            onPressed: _openSettings,
                          ),
                          if (_settings.energyCostPerKm > 0)
                            ActionChip(
                              avatar: const Icon(Icons.local_gas_station, size: 18),
                              label: Text(
                                '能耗 ¥${_settings.energyCostPerKm.toStringAsFixed(2)}/km',
                              ),
                              onPressed: _openSettings,
                            ),
                          if (_settings.carType != CarType.fuel)
                            ActionChip(
                              avatar: const Icon(Icons.directions_car, size: 18),
                              label: Text(_settings.carType.label),
                              onPressed: _openSettings,
                            ),
                          if (_settings.plate.trim().isNotEmpty)
                            ActionChip(
                              avatar: const Icon(Icons.badge_outlined, size: 18),
                              label: Text(_settings.plate.trim()),
                              onPressed: _openSettings,
                            ),
                        ],
                      ),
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

final class _SuggestionsPanel extends StatelessWidget {
  const _SuggestionsPanel({
    required this.activeField,
    required this.currentLocation,
    required this.isLocating,
    required this.loadingTips,
    required this.tipsQuery,
    required this.tips,
    required this.tipsError,
    required this.onUseCurrentLocation,
    required this.onRefreshCurrentLocation,
    required this.onSelectTip,
    required this.onClose,
  });

  final _EndpointField activeField;
  final ResolvedAddress? currentLocation;
  final bool isLocating;
  final bool loadingTips;
  final String tipsQuery;
  final List<PlaceTip> tips;
  final String? tipsError;
  final VoidCallback onUseCurrentLocation;
  final VoidCallback onRefreshCurrentLocation;
  final ValueChanged<PlaceTip> onSelectTip;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fieldLabel = activeField == _EndpointField.from ? '起点' : '终点';

    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loadingTips) const LinearProgressIndicator(minHeight: 2),
          ListTile(
            dense: true,
            leading: Icon(
              Icons.my_location,
              color: theme.colorScheme.primary,
              size: 20,
            ),
            title: Text(
              currentLocation != null
                  ? '我的位置 · ${currentLocation!.place.name}'
                  : '使用当前位置作为$fieldLabel',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              currentLocation != null
                  ? currentLocation!.subtitle
                  : (isLocating ? '正在定位并解析地址...' : '自动定位并填入当前地址'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isLocating)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else if (currentLocation != null)
                  IconButton(
                    icon: const Icon(Icons.refresh, size: 18),
                    tooltip: '重新定位',
                    onPressed: onRefreshCurrentLocation,
                  ),
                IconButton(
                  icon: const Icon(Icons.keyboard_arrow_up, size: 20),
                  tooltip: '收起候选',
                  onPressed: onClose,
                ),
              ],
            ),
            onTap: isLocating ? null : onUseCurrentLocation,
          ),
          if (tipsError != null) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 16,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      tipsError!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else if (tips.isNotEmpty) ...[
            const Divider(height: 1),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: ListView.separated(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: tips.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final tip = tips[index];
                  final distText = currentLocation == null
                      ? null
                      : _formatDistance(
                          distanceM(
                            currentLocation!.place.location,
                            tip.location,
                          ),
                        );
                  return ListTile(
                    dense: true,
                    leading: const Icon(Icons.place_outlined, size: 20),
                    title: Text(
                      tip.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: tip.subtitle.isEmpty
                        ? null
                        : Text(
                            tip.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                    trailing: distText == null
                        ? null
                        : Text(
                            distText,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                    onTap: () => onSelectTip(tip),
                  );
                },
              ),
            ),
          ] else if (!loadingTips && tipsQuery.length >= 2) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Text(
                '未找到匹配地点，可直接点击「开始比价」按地址搜索。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _formatDistance(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    final km = meters / 1000;
    if (km < 100) return '${km.toStringAsFixed(1)} km';
    return '${km.round()} km';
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
                  '高德默认最优基准：总里程 $baseKm km | 总过路费 ¥${base.tolls.round()} | ${base.durationMin.round()} 分钟',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (report.recommendedFirst != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    '注：高德接口首条返回 ${(report.recommendedFirst!.distanceM / 1000).toStringAsFixed(1)} km / ¥${report.recommendedFirst!.tolls.round()}，已自动取默认高速中综合最优为基准。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (base.restricted) ...[
                  const SizedBox(height: 4),
                  Text(
                    '提醒：高德默认最优基准包含无法规避的限行路段，以下方案按同样限行前提比价。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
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
              child: Text('高德默认最优路线已经最划算，没有更省钱且值得绕行的隐藏方案。'),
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
