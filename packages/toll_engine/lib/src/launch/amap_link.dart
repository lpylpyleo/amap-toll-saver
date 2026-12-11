import '../amap/amap_api.dart';

/// Android 高德客户端的路线规划链接 `amapuri://route/plan/`。
///
/// 坐标已是高德坐标，所以 `dev=0`。驾车 `t=0`。途经点用 `vian`、`vialons`、`vialats`、
/// `vianames` 传，多个点用 `|` 分隔，和 Web API 的 `waypoints` 用 `;` 正好相反。
Uri amapRoutePlanUri({
  required Place origin,
  required Place destination,
  List<ServiceArea> vias = const [],
  String sourceApplication = 'amap_toll_saver',
}) =>
    throw UnimplementedError();

/// 网页导航链接 `https://uri.amap.com/navigation`，没装高德时用。
///
/// 这个协议只支持 1 个途经点。带 `mode=car`、`coordinate=gaode`、`callnative=1`。
Uri amapWebNavigationUri({
  required Place origin,
  required Place destination,
  ServiceArea? via,
  String src = 'amap_toll_saver',
}) =>
    throw UnimplementedError();
