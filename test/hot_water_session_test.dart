import 'package:dgut_app/services/hot_water_service.dart';
import 'package:dgut_app/store/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 会话持久化：冷启动要还是"登录着"，过期与退出要清掉。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String jwt =
      'eyJhbGciOiJIUzUxMiJ9.eyJzdWIiOiI1Njk1MzEiLCJ1c2VySWQiOjU2OTUzMX0.sig';

  Future<void> reset([
    Map<String, Object> seeded = const <String, Object>{},
  ]) async {
    SharedPreferences.setMockInitialValues(seeded);
    await Store.instance.reload();
  }

  test('重新启动后从本机恢复会话，不用再点连接', () async {
    await reset(<String, Object>{
      'dgut.hotWater.session.v1': '{"token":"$jwt","exp":${_futureSeconds()}}',
    });
    final HotWaterService service = HotWaterService();
    await service.loadConfig();
    expect(service.loggedIn, isTrue);
    service.dispose();
  });

  test('过期凭证不会被恢复', () async {
    await reset(<String, Object>{
      'dgut.hotWater.session.v1':
          '{"token":"$jwt","exp":${DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch ~/ 1000}}',
    });
    final HotWaterService service = HotWaterService();
    await service.loadConfig();
    expect(service.loggedIn, isFalse);
    // 过期的还要顺手删掉，别留在本机
    expect(Store.instance.readJsonObject('hotWater.session.v1'), isNull);
    service.dispose();
  });

  test('登录成功后会话被写进本机', () async {
    await reset();
    final HotWaterService service = HotWaterService();
    await service.importConfigJson(
      '{"openId":"wx-open-id","imei":"1234567890","userId":569531}',
    );
    service.acceptCallback(
      HotWaterService.callbackUrl,
      '{"id":569531,"token":"$jwt"}',
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final Map<String, dynamic>? saved = Store.instance.readJsonObject(
      'hotWater.session.v1',
    );
    expect(saved?['token'], jwt);
    service.dispose();
  });

  test('退出登录会清掉热水会话', () async {
    await reset(<String, Object>{
      'dgut.hotWater.session.v1': '{"token":"$jwt","exp":${_futureSeconds()}}',
    });
    final HotWaterService service = HotWaterService();
    await service.loadConfig();
    expect(service.loggedIn, isTrue);
    await service.clearSession();
    expect(service.loggedIn, isFalse);
    expect(Store.instance.readJsonObject('hotWater.session.v1'), isNull);
    service.dispose();
  });
}

int _futureSeconds() =>
    DateTime.now().add(const Duration(days: 3)).millisecondsSinceEpoch ~/ 1000;
