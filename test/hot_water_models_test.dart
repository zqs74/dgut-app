import 'package:flutter_test/flutter_test.dart';
import 'package:dgut_app/model/hot_water_models.dart';

void main() {
  test('仅从配置提取设备标识，不要求或保留 token', () {
    final HotWaterConfig config = HotWaterConfig.fromJsonString(
      '{"openId":"wx-open-id","imei":"865751080612080","userId":569531,"userName":"学生","roomId":"H4296","nodeId":2025001,"token":"discard-me"}',
    );
    expect(config.ready, isTrue);
    expect(config.openId, 'wx-open-id');
    expect(config.imei, '865751080612080');
    expect(config.toJson().containsKey('token'), isFalse);
  });

  test('账单金额以分存储并换算成人民币', () {
    final HotWaterBill bill = HotWaterBill.fromJson(<String, dynamic>{
      'orderNo': 'bill-1',
      'amount': 46,
    });
    expect(bill.amountFen, 46);
    expect(bill.amountYuan, 0.46);
  });

  test('进行中订单取首笔状态非 2 的订单', () {
    final HotWaterOrder? order = HotWaterOrder.firstActive(
      <Map<String, dynamic>>[
        <String, dynamic>{'orderNo': 'done', 'orderStatus': 2},
        <String, dynamic>{'orderNo': 'active', 'orderStatus': 1},
      ],
    );
    expect(order?.orderNo, 'active');
    expect(order?.active, isTrue);
    expect(HotWaterOrder.firstActive(<dynamic>[]), isNull);
  });

  test('进行中订单的空水量保持 null，不转换成 0', () {
    final HotWaterOrder? order = HotWaterOrder.firstActive(<String, dynamic>{
      'orderNo': 'active',
      'orderStatus': 1,
      'waterVolume': null,
    });
    expect(order?.waterVolume, isNull);
  });

  group('水表二维码取设备号', () {
    test('从厂商上传地址的 MAC= 后面取 15 位', () {
      expect(
        HotWaterDeviceCode.parseImei(
          'http://58.216.180.214:9000/UpLoad/MAC/MAC=865751080612080',
        ),
        '865751080612080',
      );
    });

    test('大写 MAC、带空格、带百分号编码都认', () {
      expect(
        HotWaterDeviceCode.parseImei('HTTP://HOST/UpLoad/MAC/MAC%3D865751080612080'),
        '865751080612080',
      );
      expect(HotWaterDeviceCode.parseImei('  MAC = 865751080612080 \n'),
          '865751080612080');
    });

    test('手抄屏上的纯数字直接认', () {
      expect(HotWaterDeviceCode.parseImei('865751080612080'), '865751080612080');
      expect(HotWaterDeviceCode.parseImei('"865751080612080"'), '865751080612080');
    });

    test('位数不对或不是数字一律不认，不做截断补零', () {
      expect(HotWaterDeviceCode.parseImei('86575108061208'), isNull);
      expect(HotWaterDeviceCode.parseImei('8657510806120801'), isNull);
      expect(HotWaterDeviceCode.parseImei(''), isNull);
      expect(HotWaterDeviceCode.parseImei('https://weixin.qq.com/r/abc'), isNull);
    });
  });
}
