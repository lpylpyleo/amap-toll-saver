import 'package:test/test.dart';
import 'package:toll_engine/toll_engine.dart';

void main() {
  const origin = Place('杭州东站', LngLat(120.2126, 30.2909));
  const dest = Place('合肥南站', LngLat(117.291234, 31.798765));
  const via1 = ServiceArea(
    id: '1',
    name: '太湖服务区',
    location: LngLat(119.8, 30.9),
    address: '',
  );
  const via2 = ServiceArea(
    id: '2',
    name: '宣城服务区',
    location: LngLat(118.7, 30.95),
    address: '',
  );

  test('amapRoutePlanUri uses | separator for multiple vias and dev=0&t=0', () {
    final uri = amapRoutePlanUri(
      origin: origin,
      destination: dest,
      vias: const [via1, via2],
    );

    expect(uri.scheme, 'amapuri');
    expect(uri.host, 'route');
    expect(uri.path, '/plan/');
    expect(uri.queryParameters['dev'], '0');
    expect(uri.queryParameters['t'], '0');
    expect(uri.queryParameters['vian'], '2');
    expect(uri.queryParameters['vialons'], '119.800000|118.700000');
    expect(uri.queryParameters['vialats'], '30.900000|30.950000');
    expect(uri.queryParameters['vianames'], '太湖服务区|宣城服务区');
  });

  test('amapRoutePlanUri omits vian params when vias is empty', () {
    final uri = amapRoutePlanUri(origin: origin, destination: dest);
    expect(uri.queryParameters.containsKey('vian'), isFalse);
    expect(uri.queryParameters.containsKey('vialons'), isFalse);
  });

  test('amapWebNavigationUri formats from, to, and optional via', () {
    final uri = amapWebNavigationUri(
      origin: origin,
      destination: dest,
      via: via1,
    );

    expect(uri.scheme, 'https');
    expect(uri.host, 'uri.amap.com');
    expect(uri.path, '/navigation');
    expect(uri.queryParameters['from'], '120.212600,30.290900,杭州东站');
    expect(uri.queryParameters['to'], '117.291234,31.798765,合肥南站');
    expect(uri.queryParameters['via'], '119.800000,30.900000,太湖服务区');
    expect(uri.queryParameters['mode'], 'car');
    expect(uri.queryParameters['coordinate'], 'gaode');
  });
}
