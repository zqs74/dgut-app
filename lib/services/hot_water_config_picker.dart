import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android Storage Access Framework file picker for a user-selected hot-water config JSON.
class HotWaterConfigPicker {
  static const MethodChannel _channel = MethodChannel('dgut/hot_water');

  static Future<String?> pickJson() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError('从文件导入目前仅支持安卓版');
    }
    return _channel.invokeMethod<String>('pickConfigJson');
  }
}
