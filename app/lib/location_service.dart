import 'dart:async';

import 'package:flutter/services.dart';
import 'package:toll_engine/toll_engine.dart';

enum DeviceLocationErrorCode {
  permissionDenied,
  permissionDeniedForever,
  serviceDisabled,
  timeout,
  cancelled,
  unsupported,
  failed,
}

final class DeviceLocationException implements Exception {
  const DeviceLocationException(this.code, this.message);

  final DeviceLocationErrorCode code;
  final String message;

  @override
  String toString() => 'DeviceLocationException($code: $message)';
}

/// 设备原始定位坐标（Android LocationManager 输出 WGS-84）。
final class DevicePosition {
  const DevicePosition({
    required this.wgs84,
    this.accuracyM,
    this.provider = '',
  });

  final LngLat wgs84;
  final double? accuracyM;
  final String provider;
}

abstract interface class DeviceLocationProvider {
  Future<DevicePosition> getCurrentPosition({
    bool requestPermission = true,
    bool forceRefresh = false,
  });

  Future<void> openLocationSettings();

  Future<void> openAppSettings();
}

final class MethodChannelLocationProvider implements DeviceLocationProvider {
  const MethodChannelLocationProvider({
    MethodChannel channel = defaultChannel,
    this.timeout = const Duration(seconds: 12),
  }) : _channel = channel;

  static const MethodChannel defaultChannel =
      MethodChannel('io.github.spikeliao.amap_toll_saver/location');

  final MethodChannel _channel;
  final Duration timeout;

  @override
  Future<DevicePosition> getCurrentPosition({
    bool requestPermission = true,
    bool forceRefresh = false,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getCurrentPosition',
        <String, Object>{
          'requestPermission': requestPermission,
          'forceRefresh': forceRefresh,
        },
      ).timeout(timeout);
      if (raw == null) {
        throw const DeviceLocationException(
          DeviceLocationErrorCode.failed,
          '定位服务未返回坐标',
        );
      }
      final lat = (raw['lat'] as num?)?.toDouble();
      final lng = (raw['lng'] as num?)?.toDouble();
      if (lat == null || lng == null || !lat.isFinite || !lng.isFinite) {
        throw const DeviceLocationException(
          DeviceLocationErrorCode.failed,
          '定位坐标格式异常',
        );
      }
      return DevicePosition(
        wgs84: LngLat(lng, lat),
        accuracyM: (raw['accuracy'] as num?)?.toDouble(),
        provider: raw['provider']?.toString() ?? '',
      );
    } on TimeoutException {
      throw const DeviceLocationException(
        DeviceLocationErrorCode.timeout,
        '获取当前位置超时，请稍后重试',
      );
    } on MissingPluginException {
      throw const DeviceLocationException(
        DeviceLocationErrorCode.unsupported,
        '当前平台不支持设备定位',
      );
    } on PlatformException catch (e) {
      throw _mapPlatformError(e);
    }
  }

  @override
  Future<void> openLocationSettings() async {
    try {
      await _channel.invokeMethod<void>('openLocationSettings');
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    } on PlatformException {
      // Ignore if settings activity cannot be opened.
    }
  }

  @override
  Future<void> openAppSettings() async {
    try {
      await _channel.invokeMethod<void>('openAppSettings');
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    } on PlatformException {
      // Ignore if settings activity cannot be opened.
    }
  }

  static DeviceLocationException _mapPlatformError(PlatformException e) {
    final msg = e.message?.trim();
    return switch (e.code) {
      'PERMISSION_DENIED' => DeviceLocationException(
          DeviceLocationErrorCode.permissionDenied,
          msg?.isNotEmpty == true ? msg! : '未授予定位权限',
        ),
      'PERMISSION_DENIED_FOREVER' => DeviceLocationException(
          DeviceLocationErrorCode.permissionDeniedForever,
          msg?.isNotEmpty == true ? msg! : '定位权限已被拒绝，请在系统设置中开启',
        ),
      'LOCATION_DISABLED' => DeviceLocationException(
          DeviceLocationErrorCode.serviceDisabled,
          msg?.isNotEmpty == true ? msg! : '系统定位服务未开启',
        ),
      'TIMEOUT' => DeviceLocationException(
          DeviceLocationErrorCode.timeout,
          msg?.isNotEmpty == true ? msg! : '获取当前位置超时，请稍后重试',
        ),
      'CANCELLED' => DeviceLocationException(
          DeviceLocationErrorCode.cancelled,
          msg?.isNotEmpty == true ? msg! : '定位已取消',
        ),
      'UNSUPPORTED' => DeviceLocationException(
          DeviceLocationErrorCode.unsupported,
          msg?.isNotEmpty == true ? msg! : '当前设备不支持定位',
        ),
      _ => DeviceLocationException(
          DeviceLocationErrorCode.failed,
          msg?.isNotEmpty == true ? msg! : '获取当前位置失败',
        ),
    };
  }
}
