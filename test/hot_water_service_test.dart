import 'dart:convert';

import 'package:dgut_app/model/hot_water_models.dart';
import 'package:dgut_app/services/hot_water_service.dart';
import 'package:dgut_app/store/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 回调页的两种形态都钉住：
/// 1. 内联脚本 `var userData = {…"token":"…"};`（密码重新提交时才有）
/// 2. 纯 JSON 响应体（其他链路）
/// 空响应绝不能被当成登录成功。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await Store.instance.reload();
  });

  const String jwt =
      'eyJhbGciOiJIUzUxMiJ9.eyJzdWIiOiI1Njk1MzEiLCJ1c2VySWQiOjU2OTUzMX0.sig';

  test('从回调页内联脚本的 userData 取到 token 与用户', () async {
    final HotWaterService service = HotWaterService();
    await service.importConfigJson(
      '{"openId":"wx-open-id","imei":"865751080612080","userId":569531}',
    );
    final String html =
        '<html><head><style>.a{color:#098d53}</style></head><body>'
        '<script>var userData = {"accountStatus":"normal","id":569531,'
        '"openId":"wx-open-id","token":"$jwt","userName":"张淇森"};'
        "var jwtToken = userData.token || '';</script></body></html>";
    final HotWaterLoginResult? result = service.acceptCallback(
      'https://zhjn.dgut.edu.cn/wechat/wx/auth/login?openId=wx-open-id',
      html,
    );
    expect(result?.token, jwt);
    expect(result?.userId, 569531);
    expect(result?.userName, '张淇森');
    expect(service.loggedIn, isTrue);
    expect(service.config.toJson().containsKey('token'), isFalse);
    service.dispose();
  });

  test('纯 JSON 回调体同样能取到 token', () async {
    final HotWaterService service = HotWaterService();
    await service.importConfigJson(
      '{"openId":"wx-open-id","imei":"1234567890","userId":569531}',
    );
    final HotWaterLoginResult? result = service.acceptCallback(
      HotWaterService.callbackUrl,
      jsonEncode(<String, Object>{
        'id': 569531,
        'userName': '张淇森',
        'token': jwt,
      }),
    );
    expect(result?.token, jwt);
    service.dispose();
  });

  test('免密直通页（只有「登录成功」没有 userData）不能算登录成功', () async {
    final HotWaterService service = HotWaterService();
    await service.importConfigJson(
      '{"openId":"wx-open-id","imei":"1234567890","userId":569531}',
    );
    expect(
      service.acceptCallback(
        HotWaterService.callbackUrl,
        '<html><body>登录成功 身份验证已通过 正在跳转...</body></html>',
      ),
      isNull,
    );
    expect(service.loggedIn, isFalse);
    service.dispose();
  });

  test('renew 版 CAS 地址带上 renew=true，普通版不带', () async {
    final HotWaterService service = HotWaterService();
    await service.importConfigJson(
      '{"openId":"wx-open-id","imei":"1234567890","userId":569531}',
    );
    expect(service.casServiceUri().queryParameters['renew'], isNull);
    expect(service.casServiceUri(renew: true).queryParameters['renew'], 'true');
    final String service0 = service
        .casServiceUri(renew: true)
        .queryParameters['service']!;
    expect(Uri.parse(service0).queryParameters['openId'], 'wx-open-id');
    service.dispose();
  });

  test('账单金额按分解析，已支付的不计入待缴', () {
    final HotWaterSnapshot snapshot = HotWaterSnapshot(
      loadedAt: DateTime.now(),
      balanceFen: 2053,
      bills: <HotWaterBill>[
        const HotWaterBill(orderNo: 'a', amountFen: 46),
        const HotWaterBill(orderNo: 'b', amountFen: 61, payStatus: 1),
      ],
      activeOrder: null,
      history: const <HotWaterOrder>[],
      declaredUnpaidFen: 107,
    );
    expect(snapshot.unpaidFen, 46);
    expect(snapshot.balanceYuan, closeTo(20.53, 1e-9));
  });

  // ── 扫码绑定 + openId 自取（v0.22.0）──────────────────────────────────
  String jwtWith(Map<String, Object> claims) {
    String seg(Map<String, Object> m) =>
        base64Url.encode(utf8.encode(jsonEncode(m)));
    return '${seg(<String, Object>{'alg': 'HS512'})}.${seg(claims)}.sig';
  }

  test('JWT 声明里的 openId 会被记进本机配置，不用再导电脑端文件', () async {
    final HotWaterService service = HotWaterService();
    await service.bindDeviceFromCode(
      'http://58.216.180.214:9000/UpLoad/MAC/MAC=865751080612080',
    );
    expect(service.config.openId, isEmpty);
    expect(service.config.imei, '865751080612080');

    final String token = jwtWith(<String, Object>{
      'sub': '569531',
      'openId': 'wx-open-id',
      'userId': 569531,
      'userName': '张淇森',
    });
    final HotWaterLoginResult? result = service.acceptCallback(
      HotWaterService.callbackUrl,
      jsonEncode(<String, Object>{
        'id': 569531,
        'userName': '张淇森',
        'token': token,
      }),
    );
    expect(result?.token, token);
    expect(service.config.openId, 'wx-open-id');
    expect(service.config.imei, '865751080612080');
    service.dispose();
  });

  test('本机还没有 openId 时，CAS service 不再拼空 openId 参数', () async {
    final HotWaterService service = HotWaterService();
    await service.bindDeviceFromCode('865751080612080');
    expect(service.casServiceUri().queryParameters['service'],
        HotWaterService.callbackUrl);
    service.dispose();
  });

  test('换宿舍重扫只换设备号，openId 与登录状态保留，旧房间号清掉', () async {
    final HotWaterService service = HotWaterService();
    await service.importConfigJson(
      '{"openId":"wx-open-id","imei":"111111111111111","userId":569531,"roomId":"H4296"}',
    );
    final bool changed = await service.bindDeviceFromCode(
      'http://58.216.180.214:9000/UpLoad/MAC/MAC=865751080612080',
    );
    expect(changed, isTrue);
    expect(service.config.imei, '865751080612080');
    expect(service.config.openId, 'wx-open-id');
    expect(service.config.userId, 569531);
    expect(service.config.roomId, isEmpty);
    // 同一台设备再扫一次不该重复提示"已绑定"
    expect(await service.bindDeviceFromCode('865751080612080'), isFalse);
    service.dispose();
  });

  test('扫到别的东西不写配置，抛 FormatException', () async {
    final HotWaterService service = HotWaterService();
    await expectLater(
      service.bindDeviceFromCode('https://weixin.qq.com/r/abcdef'),
      throwsA(isA<FormatException>()),
    );
    expect(service.config.imei, isEmpty);
    service.dispose();
  });
}
