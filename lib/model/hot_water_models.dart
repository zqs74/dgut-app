import 'dart:convert';

/// 本机热水设备配置。JWT 不属于此模型，也不会写入持久化。
class HotWaterConfig {
  const HotWaterConfig({
    required this.openId,
    required this.imei,
    required this.userId,
    required this.userName,
    this.roomId = '',
    this.nodeId = 0,
  });

  final String openId;
  final String imei;
  final int userId;
  final String userName;
  final String roomId;
  final int nodeId;

  bool get ready => openId.isNotEmpty && imei.isNotEmpty && userId > 0;

  factory HotWaterConfig.fromJson(Map<String, dynamic> json) => HotWaterConfig(
    openId: (json['openId'] as String?)?.trim() ?? '',
    imei: (json['imei'] as String?)?.trim() ?? '',
    userId: _asInt(json['userId']),
    userName: (json['userName'] as String?)?.trim() ?? '',
    roomId: (json['roomId'] as String?)?.trim() ?? '',
    nodeId: _asInt(json['nodeId']),
  );

  Map<String, Object> toJson() => <String, Object>{
    'openId': openId,
    'imei': imei,
    'userId': userId,
    'userName': userName,
    'roomId': roomId,
    'nodeId': nodeId,
  };

  factory HotWaterConfig.fromJsonString(String raw) {
    final Object? decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('热水配置格式不正确');
    }
    return HotWaterConfig.fromJson(decoded);
  }
}

/// 水表屏上那个二维码的解析。
///
/// 它不是小程序码，而是一个厂商上传地址：
/// `http://58.216.180.214:9000/UpLoad/MAC/MAC=865751080612080`。
/// `MAC=` 后面那串就是热水接口要的 `imei`——电脑端 `scripts/config.json` 里存的是同一个值。
/// 这里只做文本解析，**不访问那个地址**：它是设备厂商的公网服务器，与学校热水平台无关。
class HotWaterDeviceCode {
  const HotWaterDeviceCode._();

  /// 设备号位数。这台水表屏上印的是 865751080612080，15 位。
  static const int imeiLength = 15;

  /// 从扫码原文里取设备号；认不出返回 null。
  ///
  /// 认两种写法：带 `MAC=` 的二维码地址，和纯数字（用户手抄屏上的号）。
  /// 长度不是 15 位一律视为扫错了，不做截断或补零。
  static String? parseImei(String raw) {
    final String text = raw.trim();
    if (text.isEmpty) return null;
    String decoded = text;
    try {
      decoded = Uri.decodeFull(text);
    } catch (_) {
      decoded = text;
    }
    final RegExpMatch? mac = RegExp(
      r'MAC\s*=\s*(\d+)',
      caseSensitive: false,
    ).firstMatch(decoded);
    final String candidate = mac?.group(1) ?? decoded;
    final String bare = candidate.replaceAll(
      RegExp(r'''[\s"“”'‘’]'''),
      '',
    );
    if (bare.length != imeiLength || !RegExp(r'^\d+$').hasMatch(bare)) {
      return null;
    }
    return bare;
  }
}

class HotWaterOrder {
  const HotWaterOrder({
    required this.orderNo,
    required this.orderStatus,
    this.beginTime = '',
    this.waterVolume,
    this.amountFen,
    this.payStatus = 0,
  });

  final String orderNo;
  final int orderStatus;
  final String beginTime;
  final double? waterVolume;
  final int? amountFen;
  final int payStatus;

  double? get amountYuan => amountFen == null ? null : amountFen! / 100;

  bool get active => orderNo.isNotEmpty && orderStatus != 2;

  factory HotWaterOrder.fromJson(Map<String, dynamic> json) => HotWaterOrder(
    orderNo: '${json['orderNo'] ?? ''}',
    orderStatus: _asInt(json['orderStatus']),
    beginTime: '${json['beginTime'] ?? ''}',
    waterVolume: _asDouble(json['waterVolume']),
    amountFen: json['amount'] == null ? null : _asInt(json['amount']),
    payStatus: _asInt(json['payStatus']),
  );

  static HotWaterOrder? firstActive(Object? json) {
    final List<dynamic> list = json is List ? json : <dynamic>[?json];
    for (final Object? item in list) {
      if (item is Map<String, dynamic>) {
        final HotWaterOrder order = HotWaterOrder.fromJson(item);
        if (order.active) return order;
      }
    }
    return null;
  }
}

class HotWaterBill {
  const HotWaterBill({
    required this.orderNo,
    required this.amountFen,
    this.name = '',
    this.billTime = '',
    this.payStatus = 0,
  });

  final String orderNo;
  final int amountFen;
  final String name;
  final String billTime;
  final int payStatus;

  double get amountYuan => amountFen / 100;

  factory HotWaterBill.fromJson(Map<String, dynamic> json) => HotWaterBill(
    orderNo: '${json['orderNo'] ?? ''}',
    amountFen: _asInt(json['amount'] ?? json['totalAmount']),
    name: '${json['billName'] ?? json['name'] ?? ''}',
    billTime: '${json['billTime'] ?? json['createTime'] ?? ''}',
    payStatus: _asInt(json['payStatus']),
  );
}

class HotWaterSnapshot {
  const HotWaterSnapshot({
    required this.loadedAt,
    required this.balanceFen,
    required this.bills,
    required this.activeOrder,
    required this.history,
    this.declaredUnpaidFen,
  });

  final DateTime loadedAt;
  final int? balanceFen;
  final List<HotWaterBill> bills;
  final HotWaterOrder? activeOrder;
  final List<HotWaterOrder> history;

  /// 服务端 `bill/pending` 自己报的待缴总额（分）。明细读不到时用它兜底显示。
  final int? declaredUnpaidFen;

  int get unpaidFen {
    final int fromBills = bills
        .where((HotWaterBill bill) => bill.payStatus != 1)
        .fold<int>(0, (sum, bill) => sum + bill.amountFen);
    return fromBills > 0 ? fromBills : (declaredUnpaidFen ?? 0);
  }

  double get balanceYuan => (balanceFen ?? 0) / 100;
  double get unpaidYuan => unpaidFen / 100;
}

class HotWaterLoginResult {
  const HotWaterLoginResult({
    required this.token,
    this.userId = 0,
    this.userName = '',
  });

  final String token;
  final int userId;
  final String userName;
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse('$value') ?? 0;
}

double? _asDouble(Object? value) {
  if (value is num) return value.toDouble();
  return double.tryParse('$value');
}
