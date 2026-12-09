import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:webview_flutter/webview_flutter.dart';

import '../model/hot_water_models.dart';
import '../store/store.dart';

class HotWaterApiException implements Exception {
  const HotWaterApiException(this.message, {this.unauthorized = false});

  final String message;
  final bool unauthorized;

  @override
  String toString() => message;
}

/// 热水 API owner。凭证只保存在当前进程内存；持久化层只保存设备标识。
class HotWaterService extends ChangeNotifier {
  HotWaterService({http.Client? client}) : _client = client ?? http.Client();

  static final HotWaterService instance = HotWaterService();
  static const String storageKey = 'hotWater.config.v1';

  /// 会话单独一个键：设备标识与凭证不混在一份 JSON 里。
  /// 存的是热水平台的 7 天 JWT（App 私有目录），退出登录时一并清掉。
  static const String sessionKey = 'hotWater.session.v1';
  static const String baseUrl = 'https://zhjn.dgut.edu.cn/wechat/wx';
  static const String callbackUrl =
      'https://zhjn.dgut.edu.cn/wechat/wx/auth/login';
  static const String casLoginUrl = 'https://auth.dgut.edu.cn/authserver/login';

  final http.Client _client;
  HotWaterConfig _config = const HotWaterConfig(
    openId: '',
    imei: '',
    userId: 0,
    userName: '',
  );
  String? _token;
  HotWaterSnapshot? _snapshot;
  String? _error;
  bool _loading = false;
  bool _loginRequired = false;
  bool _writeBusy = false;
  bool _payLocked = false;

  HotWaterConfig get config => _config;
  HotWaterSnapshot? get snapshot => _snapshot;
  String? get error => _error;
  bool get loading => _loading;
  bool get loggedIn => _token != null;
  bool get loginRequired => _loginRequired;
  bool get writeBusy => _writeBusy;
  bool get payLocked => _payLocked;
  bool get ready => _config.ready;

  Future<void> loadConfig() async {
    await Store.instance.init();
    final Map<String, dynamic>? json = Store.instance.readJsonObject(
      storageKey,
    );
    if (json != null) {
      try {
        _config = HotWaterConfig.fromJson(json);
      } catch (_) {
        _error = '设备配置已损坏，请重新绑定热水设备';
      }
    }
    await _loadSession();
    notifyListeners();
  }

  /// 冷启动恢复会话：JWT 有效期 7 天，过期就丢掉，不拿过期凭证去撞接口。
  Future<void> _loadSession() async {
    final Map<String, dynamic>? json = Store.instance.readJsonObject(
      sessionKey,
    );
    if (json == null) return;
    final String token = '${json['token'] ?? ''}';
    if (token.split('.').length != 3) return;
    final int exp = _asInt(json['exp']);
    if (exp > 0 &&
        DateTime.fromMillisecondsSinceEpoch(exp * 1000)
            .isBefore(DateTime.now())) {
      await Store.instance.remove(sessionKey);
      return;
    }
    _token = token;
  }

  Future<void> _saveSession(String token) async {
    final int exp = _asInt(_jwtClaims(token)['exp']);
    await Store.instance.writeJson(sessionKey, <String, Object>{
      'token': token,
      'exp': exp,
    });
  }

  /// 退出登录时清掉热水凭证，避免"退出后仍然能用"
  Future<void> clearSession() async {
    _token = null;
    _snapshot = null;
    await Store.instance.remove(sessionKey);
    notifyListeners();
  }

  Future<void> saveConfig(HotWaterConfig config) async {
    _config = config;
    await Store.instance.writeJson(storageKey, config.toJson());
    notifyListeners();
  }

  /// 手动从电脑端 config.json 导入，解析只保留 OpenID、设备号和房间显示信息；token 丢弃。
  Future<void> importConfigJson(String raw) async {
    final HotWaterConfig imported = HotWaterConfig.fromJsonString(raw);
    if (imported.openId.isEmpty || imported.imei.isEmpty) {
      throw const FormatException('配置文件缺少 openId 或 imei');
    }
    await saveConfig(imported);
    _token = null;
    _loginRequired = true;
    _error = null;
  }

  /// 手动填 openId。
  ///
  /// openId 是热水平台的用户主键，只能由微信小程序用 `wx.login()` 换回来，本机拿不到，
  /// 所以留一个手动入口。换微信号、重装、清数据之后才需要动它。
  ///
  /// 换了 openId 就把旧凭证丢掉：那份 JWT 绑的是上一个微信用户。
  Future<void> saveOpenId(String raw) async {
    final String openId = raw.trim();
    if (openId.length < 16) {
      throw const FormatException('openId 至少 16 位，是一串 o 开头的长字符串');
    }
    final bool changed = openId != _config.openId;
    await saveConfig(
      HotWaterConfig(
        openId: openId,
        imei: _config.imei,
        userId: _config.userId,
        userName: _config.userName,
        roomId: _config.roomId,
        nodeId: _config.nodeId,
      ),
    );
    if (changed) {
      _token = null;
      _snapshot = null;
      _loginRequired = true;
      await Store.instance.remove(sessionKey);
      notifyListeners();
    }
  }

  /// 扫码绑定设备：从二维码原文里取设备号写进本机配置。
  ///
  /// 只动 `imei`，已登录拿到的 openId/userId 全部保留——换宿舍重扫一次就够，
  /// 不用再回电脑跑脚本导 config.json。
  /// 返回 true 表示设备号确实换了一台。
  Future<bool> bindDeviceFromCode(String raw) async {
    final String? imei = HotWaterDeviceCode.parseImei(raw);
    if (imei == null) {
      throw const FormatException('没从二维码里读出 15 位设备号');
    }
    if (imei == _config.imei) return false;
    await saveConfig(
      HotWaterConfig(
        openId: _config.openId,
        imei: imei,
        userId: _config.userId,
        userName: _config.userName,
        // 房间号属于上一台水表，换设备后不再沿用，避免首页显示错的宿舍。
        roomId: '',
        nodeId: _config.nodeId,
      ),
    );
    // 进行中订单挂在旧水表上，快照必须丢掉重查。
    _snapshot = null;
    _error = null;
    notifyListeners();
    return true;
  }

  /// 打开热水平台的 CAS 入口。
  ///
  /// `service` 上的 `?openId=` 是「把已知 openId 告诉服务端」的传参，不是登录前提：
  /// 实测（2026-12-03）不带 openId 直接请求 `/wechat/wx/auth/login` 也照样 302 到
  /// 统一身份认证，service 原样透传。所以本机还没有 openId（全新安装、只扫了设备码）
  /// 时就不再拼这个参数；登录成功能从 JWT 声明里把 openId 取回来。
  Uri casServiceUri({bool renew = false}) {
    final String service = _config.openId.isEmpty
        ? callbackUrl
        : '$callbackUrl?openId=${Uri.encodeQueryComponent(_config.openId)}';
    return Uri.parse(casLoginUrl).replace(
      queryParameters: <String, String>{
        'service': service,
        'type': 'userNameLogin',
        if (renew) 'renew': 'true',
      },
    );
  }

  /// 打开热水平台的 CAS 入口。
  ///
  /// `renew: true` 会强制 CAS 重新走一次密码验证——这是拿到凭证的必要条件：
  /// 实测（2026-11-26）免密直通（已有 TGC）时，回调页 `登录成功` 里**没有** token；
  /// 而带密码重新提交时，同一个页面 HTML 里带 JWT。
  Future<void> ensureHotWaterSession(
    WebViewController web, {
    bool renew = false,
  }) async {
    final Uri target = casServiceUri(renew: renew);
    final String current = await web.currentUrl() ?? '';
    // renew 必须无条件重新加载：否则会停在第一次「免密直通」的成功页上，
    // 而那页里没有 userData / token，永远等不到凭证。
    if (renew ||
        (current != target.toString() && !current.startsWith(callbackUrl))) {
      await web.loadRequest(target);
    }
    _loginRequired = false;
    notifyListeners();
  }

  /// 在回调页结束时从「地址栏 / 页面文字 / 页面 HTML / 页面存储」里找凭证。
  /// JWT 不写存储，只留内存。
  HotWaterLoginResult? acceptCallback(String url, String pageText) {
    if (!url.contains('zhjn.dgut.edu.cn')) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(pageText);
    } catch (_) {
      decoded = _findUserData(pageText) ?? _findJsonObject(pageText);
    }
    final Map<String, dynamic>? data = _map(decoded);
    final String token =
        _findToken(data) ??
        _tokenFromBody(pageText) ??
        _tokenFromUrl(url) ??
        '';
    if (token.split('.').length != 3) return null;

    final Map<String, dynamic> claims = _jwtClaims(token);
    final Map<String, dynamic>? profile =
        _findUser(data) ?? _findUserFromClaims(claims);
    final int userId = _asInt(
      profile?['id'] ?? profile?['userId'] ?? claims['userId'] ?? claims['sub'],
    );
    final String userName =
        '${profile?['userName'] ?? profile?['name'] ?? claims['userName'] ?? ''}';
    if (userId <= 0) return null;
    return _adopt(
      token: token,
      userId: userId,
      userName: userName,
      openId: '${claims['openId'] ?? ''}',
    );
  }

  /// 第二条取凭证的路：CAS 回调页只写「登录成功 / 正在跳转」时，
  /// 带着 WebView 的 cookie 再问一次热水平台。
  ///
  /// 依据是莞工热水小程序自己的登录链（`莞工热水-一键启动方案-2026-11-08-v2.md` §五）：
  /// `POST /auth/checkLoginStatus {openId}` 返回用户对象和 token。它认的是服务端会话，
  /// 所以必须把打开过 CAS 页面的那份 cookie 一起带上，裸 POST 只会拿到空 body。
  Future<HotWaterLoginResult?> fetchSessionByOpenId(
    String openId,
    Map<String, String> cookies,
  ) async {
    if (openId.isEmpty) return null;
    final String cookie = cookies.entries
        .map((MapEntry<String, String> e) => '${e.key}=${e.value}')
        .join('; ');
    final http.Response response;
    try {
      response = await _client
          .post(
            Uri.parse('$baseUrl/auth/checkLoginStatus'),
            headers: <String, String>{
              'Content-Type': 'application/json;charset=UTF-8',
              if (cookie.isNotEmpty) 'Cookie': cookie,
            },
            body: jsonEncode(<String, Object>{'openId': openId}),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      return null;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) return null;
    final String text = utf8
        .decode(response.bodyBytes, allowMalformed: true)
        .trim();
    if (text.isEmpty) return null;
    final Map<String, dynamic>? data = _map(_findJsonObject(text));
    final String token = _findToken(data) ?? _tokenFromBody(text) ?? '';
    if (token.split('.').length != 3) return null;
    final Map<String, dynamic> claims = _jwtClaims(token);
    final Map<String, dynamic>? profile =
        _findUser(data) ?? _findUserFromClaims(claims);
    final int userId = _asInt(
      profile?['id'] ?? profile?['userId'] ?? claims['userId'] ?? claims['sub'],
    );
    if (userId <= 0) return null;
    return _adopt(
      token: token,
      userId: userId,
      userName:
          '${profile?['userName'] ?? profile?['name'] ?? claims['userName'] ?? ''}',
      openId: '${claims['openId'] ?? profile?['openId'] ?? ''}',
    );
  }

  HotWaterLoginResult _adopt({
    required String token,
    required int userId,
    required String userName,
    String openId = '',
  }) {
    _token = token;
    _loginRequired = false;
    _error = null;
    _config = HotWaterConfig(
      // 热水平台的 JWT 声明里就带 openId，登录一次就把它记下来：
      // 之后再也不用从电脑端 config.json 抄。
      openId: openId.isNotEmpty ? openId : _config.openId,
      imei: _config.imei,
      userId: userId,
      userName: userName.isNotEmpty ? userName : _config.userName,
      roomId: _config.roomId,
      nodeId: _config.nodeId,
    );
    unawaited(Store.instance.writeJson(storageKey, _config.toJson()));
    unawaited(_saveSession(token));
    notifyListeners();
    return HotWaterLoginResult(
      token: token,
      userId: userId,
      userName: userName,
    );
  }

  Future<HotWaterSnapshot> refresh() async {
    if (_config.userId <= 0) throw const FormatException('请先完成统一身份认证');
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final String token = _requireToken();
      final int year = DateTime.now().year;
      final Map<String, Object?> query = <String, Object?>{
        'userId': _config.userId,
      };
      final List<Object?> response = await Future.wait<Object?>(
        <Future<Object?>>[
          _get('/skj/checkUnfinishedOrder', query, token),
          _get('/skj/getCardBalance', query, token),
          _get('/skj/bill/pending', query, token),
          _get('/skj/getUsedOrderList', <String, Object?>{
            'userId': _config.userId,
            'beginTime': '$year-01-01 00:00:00',
            'endTime': '$year-12-31 23:59:59',
          }, token),
        ],
      );
      final Object? activeRaw = response[0];
      final Map<String, dynamic>? balanceJson = _map(response[1]);
      final Map<String, dynamic>? pendingJson = _map(response[2]);
      final List<dynamic> historyRaw = response[3] is List
          ? response[3]! as List<dynamic>
          : const <dynamic>[];

      final Map<String, dynamic>? pendingData = _pendingPayload(pendingJson);
      final List<dynamic> billsRaw = pendingData?['bills'] is List
          ? pendingData!['bills'] as List<dynamic>
          : const <dynamic>[];
      final List<HotWaterBill> bills = billsRaw
          .whereType<Map<String, dynamic>>()
          .map(HotWaterBill.fromJson)
          .where(
            (HotWaterBill b) =>
                b.orderNo.isNotEmpty && b.amountFen > 0 && b.payStatus != 1,
          )
          .toList(growable: false);
      final Object? balanceValue = balanceJson?['balance'];
      final int? balance = balanceValue == null ? null : _asInt(balanceValue);
      final List<HotWaterOrder> history = historyRaw
          .whereType<Map<String, dynamic>>()
          .map(HotWaterOrder.fromJson)
          .where((HotWaterOrder o) => o.orderNo.isNotEmpty)
          .toList(growable: false);
      final HotWaterSnapshot next = HotWaterSnapshot(
        loadedAt: DateTime.now(),
        balanceFen: balance,
        bills: bills,
        activeOrder: HotWaterOrder.firstActive(activeRaw),
        history: history,
        declaredUnpaidFen: pendingData?['totalAmount'] == null
            ? null
            : _asInt(pendingData!['totalAmount']),
      );
      _snapshot = next;
      if (next.unpaidFen == 0) _payLocked = false;
      return next;
    } on HotWaterApiException catch (e) {
      _error = e.message;
      if (e.unauthorized) {
        _token = null;
        _loginRequired = true;
        await Store.instance.remove(sessionKey);
      }
      rethrow;
    } catch (e) {
      _error = '读取热水信息失败：$e';
      rethrow;
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> openValve() async {
    _ensureWriteReady();
    if ((_snapshot?.activeOrder) != null) throw StateError('当前已有进行中的用水订单');
    _writeBusy = true;
    notifyListeners();
    try {
      final Uri uri = _uri('/skj/open', <String, Object?>{
        'imei': _config.imei,
        'balance': '9999',
        'userId': _config.userId,
        'name': _config.userName,
      });
      final Map<String, dynamic>? json = _map(
        await _request(uri, 'GET', _requireToken()),
      );
      if ('${json?['code']}' != '200' || json?['message'] != 'success') {
        throw HotWaterApiException('${json?['message'] ?? '开始用水失败'}');
      }
    } finally {
      _writeBusy = false;
      notifyListeners();
    }
  }

  Future<void> closeValve() async {
    _ensureWriteReady();
    final HotWaterOrder? order = _snapshot?.activeOrder;
    if (order == null) throw StateError('当前没有进行中的用水订单');
    _writeBusy = true;
    notifyListeners();
    try {
      final Uri uri = _uri('/skj/close', <String, Object?>{
        'imei': _config.imei,
        'userId': _config.userId,
        'ordernum': order.orderNo,
      });
      final Map<String, dynamic>? json = _map(
        await _request(uri, 'GET', _requireToken()),
      );
      if (json?['message'] != 'success') {
        throw HotWaterApiException('${json?['message'] ?? '结束用水失败'}');
      }
    } finally {
      _writeBusy = false;
      notifyListeners();
    }
  }

  Future<void> payBills() async {
    _ensureWriteReady();
    final HotWaterSnapshot? before = _snapshot;
    if (before == null || before.bills.isEmpty || before.unpaidFen <= 0) {
      throw StateError('当前没有可缴账单');
    }
    if (_payLocked) throw StateError('支付状态待核实，请先到莞工热水小程序确认');
    if (_config.openId.isEmpty) throw StateError('热水配置缺少 openId');
    _writeBusy = true;
    notifyListeners();
    try {
      final Object? summary0Raw = await _get(
        '/skj/bill/summary',
        <String, Object?>{'userId': _config.userId},
        _requireToken(),
      );
      final Object? history0Raw = await _get(
        '/skj/getPayHistoryTotal',
        <String, Object?>{'userId': _config.userId},
        _requireToken(),
      );
      final Map<String, dynamic>? summary0 = _map(_map(summary0Raw)?['data']);
      final double total0 =
          _asDouble(_map(history0Raw)?['onlinebuyTotal']) ?? -1;
      double paid = 0;

      try {
        for (final HotWaterBill bill in before.bills) {
          final Map<String, Object?> body = <String, Object?>{
            'userId': _config.userId,
            'openId': _config.openId,
            'payFee': bill.amountYuan.toStringAsFixed(2),
            'nodeId': null,
            'billOrderNo': bill.orderNo,
          };
          final Map<String, dynamic>? result = _map(
            await _request(
              _uri('/skj/getCardPayOrder', const <String, Object?>{}),
              'POST',
              _requireToken(),
              body: body,
            ),
          );
          if (result?['success'] != true) {
            _payLocked = true;
            throw HotWaterApiException(
              '${result?['msg'] ?? '扣款响应不确定，请去莞工热水小程序核实'}',
            );
          }
          paid += bill.amountYuan;
        }
      } catch (_) {
        _payLocked = true;
        rethrow;
      }

      final Object? summary1Raw = await _get(
        '/skj/bill/summary',
        <String, Object?>{'userId': _config.userId},
        _requireToken(),
      );
      final Object? history1Raw = await _get(
        '/skj/getPayHistoryTotal',
        <String, Object?>{'userId': _config.userId},
        _requireToken(),
      );
      final Map<String, dynamic>? summary1 = _map(_map(summary1Raw)?['data']);
      final double total1 =
          _asDouble(_map(history1Raw)?['onlinebuyTotal']) ?? -1;
      final bool cleared =
          summary0 != null &&
          summary1 != null &&
          _asInt(summary1['unpaidCount']) < _asInt(summary0['unpaidCount']);
      final bool reflected =
          total0 >= 0 && total1 >= 0 && total1 - total0 >= paid - 0.005;
      if (!cleared && !reflected) {
        _payLocked = true;
        throw const HotWaterApiException('扣款结果未能核实，请到莞工热水小程序确认；已暂停再次支付');
      }
    } finally {
      _writeBusy = false;
      notifyListeners();
    }
  }

  void dismissError() {
    _error = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  void _ensureWriteReady() {
    if (_token == null) throw StateError('请先完成莞工统一身份认证');
    // 开阀/关阀只用到 imei + userId，openId 不参与请求，所以这里不拿 `ready` 一刀切。
    if (_config.imei.isEmpty) throw StateError('请先扫码绑定宿舍热水设备');
    if (_config.userId <= 0) throw StateError('请先完成莞工统一身份认证');
    if (_writeBusy) throw StateError('正在处理，请稍候');
  }

  String _requireToken() {
    final String? token = _token;
    if (token == null || token.isEmpty) {
      _loginRequired = true;
      throw const HotWaterApiException('热水会话未建立，请登录统一身份认证', unauthorized: true);
    }
    return token;
  }

  Future<Object?> _get(String path, Map<String, Object?> query, String token) =>
      _request(_uri(path, query), 'GET', token);

  Uri _uri(String path, Map<String, Object?> query) =>
      Uri.parse('$baseUrl$path').replace(
        queryParameters: <String, String>{
          for (final MapEntry<String, Object?> entry in query.entries)
            if (entry.value != null) entry.key: '${entry.value}',
        },
      );

  Future<Object?> _request(
    Uri uri,
    String method,
    String token, {
    Map<String, Object?>? body,
  }) async {
    final Map<String, String> headers = <String, String>{
      'Content-Type': 'application/json;charset=UTF-8',
      'Authorization': 'Bearer $token',
      if (method != 'GET') 'X-Nonce': _uuidV4(),
    };
    final http.Response response;
    try {
      response = method == 'POST'
          ? await _client
                .post(uri, headers: headers, body: jsonEncode(body))
                .timeout(const Duration(seconds: 25))
          : await _client
                .get(uri, headers: headers)
                .timeout(const Duration(seconds: 25));
    } catch (e) {
      throw HotWaterApiException('网络连接失败：$e');
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const HotWaterApiException('热水凭证过期，请重新登录', unauthorized: true);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HotWaterApiException('热水服务返回 HTTP ${response.statusCode}');
    }
    final String text = utf8
        .decode(response.bodyBytes, allowMalformed: true)
        .trim();
    if (text.isEmpty) throw const HotWaterApiException('热水服务返回空内容，操作结果需重新核实');
    try {
      return jsonDecode(text);
    } catch (_) {
      throw const HotWaterApiException('热水服务响应格式无法识别');
    }
  }
}

Map<String, dynamic>? _map(Object? value) =>
    value is Map<String, dynamic> ? value : null;

/// 待缴账单的真实层级在本项目两份实现里口径不同：
/// `莞工热水一键启动\app\MainForm.cs` 读 `data.bills`（实盘扣款与销账是用它验过的），
/// `莞工热水一键启动\scripts\lib.mjs` 读 `data.data.totalAmount`。
/// 按「先 data、再 data.data」读，两种形态都不会把账单读成 0。
Map<String, dynamic>? _pendingPayload(Map<String, dynamic>? response) {
  final Map<String, dynamic>? data = _map(response?['data']);
  if (data == null) return null;
  if (data['bills'] is List) return data;
  return _map(data['data']) ?? data;
}

/// JWT 的 `sub` 就是学号/用户 id（电脑端 JWT 里两者都有），
/// 用它兜底，避免回调页只给 token 不给用户对象时被判成「没登录」。
/// 回调页把整份用户对象写在内联脚本里：
/// `var userData = {…,"token":"…"}; var jwtToken = userData.token || '';`
/// （实测 2026-11-26，密码重新提交时才有这一段）。先按它取，比在整页里猜 JSON 稳。
Map<String, dynamic>? _findUserData(String text) {
  final RegExpMatch? match = RegExp(
    r'userData\s*=\s*(\{.*?\})\s*;',
    dotAll: true,
  ).firstMatch(text);
  if (match == null) return null;
  try {
    final Object? decoded = jsonDecode(match.group(1)!);
    return _map(decoded);
  } catch (_) {
    return null;
  }
}

Map<String, dynamic>? _findUserFromClaims(Map<String, dynamic> claims) {
  final int sub = _asInt(claims['sub']);
  if (sub > 0) return <String, dynamic>{'id': sub};
  return null;
}

Map<String, dynamic>? _findUser(Map<String, dynamic>? map) {
  if (map == null) return null;
  if (_asInt(map['id'] ?? map['userId']) > 0) return map;
  for (final String key in const <String>['data', 'wechat_user', 'user']) {
    final Map<String, dynamic>? nested = _findUser(_map(map[key]));
    if (nested != null) return nested;
  }
  return null;
}

String? _findToken(Map<String, dynamic>? map) {
  if (map == null) return null;
  final Object? direct = map['token'] ?? map['jwt_token'];
  if (direct is String && direct.split('.').length == 3) return direct;
  for (final String key in const <String>['data', 'wechat_user', 'user']) {
    final String? nested = _findToken(_map(map[key]));
    if (nested != null) return nested;
  }
  return null;
}

String? _tokenFromBody(String text) {
  final RegExp jwt = RegExp(
    r'([A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,})',
  );
  return jwt.firstMatch(text)?.group(1);
}

Object? _findJsonObject(String text) {
  final int start = text.indexOf('{');
  final int end = text.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  try {
    return jsonDecode(text.substring(start, end + 1));
  } catch (_) {
    return null;
  }
}

String? _tokenFromUrl(String url) {
  final Uri? uri = Uri.tryParse(url);
  if (uri == null) return null;
  for (final String key in const <String>['token', 'jwt_token']) {
    final String? value = uri.queryParameters[key];
    if (value != null && value.split('.').length == 3) return value;
  }
  return null;
}

Map<String, dynamic> _jwtClaims(String token) {
  try {
    final List<String> parts = token.split('.');
    String payload = parts[1].replaceAll('-', '+').replaceAll('_', '/');
    payload += '=' * ((4 - payload.length % 4) % 4);
    final Object? decoded = jsonDecode(utf8.decode(base64Url.decode(parts[1])));
    return _map(decoded) ?? <String, dynamic>{};
  } catch (_) {
    return <String, dynamic>{};
  }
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

String _uuidV4() {
  final Random random = Random.secure();
  final List<int> bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final String hex = bytes
      .map((int b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
