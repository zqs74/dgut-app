import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../components/dgut_basics.dart';
import '../components/dgut_confirm_sheet.dart';
import '../components/dgut_page_scaffold.dart';
import '../components/dgut_wip.dart';
import '../model/hot_water_models.dart';
import '../services/hot_water_service.dart';
import '../theme/dgut_tokens.dart';
import 'hot_water_history_page.dart';

class HotWaterPage extends StatefulWidget {
  const HotWaterPage({super.key, required this.offset});

  final ValueNotifier<DgutScrollInfo> offset;

  @override
  State<HotWaterPage> createState() => _HotWaterPageState();
}

class _HotWaterPageState extends State<HotWaterPage> {
  HotWaterService get _service => HotWaterService.instance;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _service.addListener(_changed);
    unawaited(
      _service.loadConfig().then((_) {
        if (!mounted) return;
        setState(() => _initialized = true);
        if (_service.loggedIn) _refresh();
      }),
    );
  }

  @override
  void dispose() {
    _service.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    try {
      await _service.refresh();
    } catch (_) {}
  }

  Future<void> _connect() async {
    final bool? connected = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const _HotWaterLoginPage()),
    );
    if (connected != true || !mounted) return;
    await _refresh();
    // 登录只解决"你是谁"；开阀还差"哪台水表"，没绑就直接把绑定面板带出来。
    if (mounted && _service.config.imei.isEmpty) await _openDeviceActions();
  }

  /// 设备设置入口：扫码（首选）/ 手动填号。
  Future<void> _openDeviceActions() async {
    final _DeviceAction? action = await showModalBottomSheet<_DeviceAction>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _HotWaterDeviceSheet(),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case _DeviceAction.scan:
        await _scanDevice();
      case _DeviceAction.manual:
        await _enterDeviceCode();
      case _DeviceAction.openId:
        await _enterOpenId();
    }
  }

  Future<void> _enterOpenId() async {
    final String? raw = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _HotWaterOpenIdSheet(initial: _service.config.openId),
    );
    if (raw == null || !mounted) return;
    try {
      await _service.saveOpenId(raw);
    } on FormatException catch (e) {
      if (!mounted) return;
      showDgutToast(context, e.message);
      return;
    }
    if (!mounted) return;
    showDgutToast(context, '已保存 openId，请重新连接热水服务');
  }

  Future<void> _scanDevice() async {
    final String? code = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(builder: (_) => const _HotWaterScanPage()),
    );
    if (code == null || !mounted) return;
    await _applyDeviceCode(code);
  }

  Future<void> _enterDeviceCode() async {
    final String? raw = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _HotWaterDeviceCodeSheet(),
    );
    if (raw == null || !mounted) return;
    await _applyDeviceCode(raw);
  }

  Future<void> _applyDeviceCode(String raw) async {
    final String? imei = HotWaterDeviceCode.parseImei(raw);
    if (imei == null) {
      if (!mounted) return;
      showDgutToast(context, '没读出 15 位设备号，请对准水表屏上的二维码重扫');
      return;
    }
    final bool changed = await _service.bindDeviceFromCode(raw);
    if (!mounted) return;
    showDgutToast(
      context,
      changed
          ? '已绑定设备 ${_lastFour(imei)}，请确认就是这台水表'
          : '这台设备已经绑定过了',
    );
    if (changed && _service.loggedIn) await _refresh();
  }

  Future<void> _toggleWater() async {
    final HotWaterOrder? order = _service.snapshot?.activeOrder;
    final bool starting = order == null;
    final String room = _service.config.roomId.isEmpty
        ? '设备 ${_lastFour(_service.config.imei)}'
        : '宿舍 ${_service.config.roomId}';
    final bool confirmed = await showDgutConfirmSheet(
      context,
      title: starting ? '开始用水' : '结束用水',
      message: starting
          ? '将为$room发起热水订单。水控机确认出水后开始计费。'
          : '将结束当前订单并进入结算。此操作会影响实际热水使用。',
      confirmLabel: starting ? '开始用水' : '结束用水',
      danger: !starting,
    );
    if (!confirmed || !mounted) return;
    try {
      if (starting) {
        await _service.openValve();
      } else {
        await _service.closeValve();
      }
      await _refresh();
      if (!mounted) return;
      showDgutToast(context, starting ? '已提交开阀请求，请确认设备实际出水' : '已提交关阀请求，账单结算中');
    } catch (e) {
      if (!mounted) return;
      showDgutToast(context, '$e');
    }
  }

  Future<void> _pay() async {
    final HotWaterSnapshot? snapshot = _service.snapshot;
    if (snapshot == null || snapshot.bills.isEmpty) return;
    final bool confirmed = await showDgutConfirmSheet(
      context,
      title: '校园卡缴费',
      message:
          '将从校园卡扣除 ${_money(snapshot.unpaidFen)} 元，共 ${snapshot.bills.length} 笔待缴账单。确认后逐笔扣款，并核对销账结果。',
      confirmLabel: '确认扣款',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await _service.payBills();
      await _refresh();
      if (!mounted) return;
      showDgutToast(context, '账单已核对');
    } catch (e) {
      if (!mounted) return;
      showDgutToast(context, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final HotWaterSnapshot? snapshot = _service.snapshot;
    final HotWaterOrder? order = snapshot?.activeOrder;
    final bool connected = _service.loggedIn;

    return DgutPageScaffold(
      eyebrow: connected ? '实时状态' : '宿舍热水',
      title: '开热水',
      offset: widget.offset,
      children: <Widget>[
        if (!_initialized)
          const Padding(
            padding: EdgeInsets.fromLTRB(
              DgutSpace.pad,
              DgutSpace.s4,
              DgutSpace.pad,
              0,
            ),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        DgutHero(
          label: order == null
              ? (connected ? '当前没有进行中的订单' : '一键连接热水服务')
              : '正在用水',
          value: order == null
              ? (connected ? '待机中' : '尚未连接')
              : (order.waterVolume == null
                    ? '用水中'
                    : '${order.waterVolume!.toStringAsFixed(1)} L'),
          meta: order == null
              ? (connected ? '开始后按水控机实际用量结算' : '使用已有莞工统一身份认证会话')
              : '${order.beginTime.isEmpty ? '进行中' : '开始于 ${order.beginTime}'} · 订单 ${_lastFour(order.orderNo)}',
          foot: Row(
            children: <Widget>[
              DgutChip(
                label: order == null ? '已停止' : '用水中',
                tone: order == null ? DgutChipTone.neutral : DgutChipTone.warn,
              ),
              const Spacer(),
              DgutButton(
                label: connected ? '刷新' : '连接',
                size: DgutButtonSize.sm,
                variant: connected
                    ? DgutButtonVariant.gray
                    : DgutButtonVariant.filled,
                icon: Icon(
                  connected ? Icons.refresh_rounded : Icons.login_rounded,
                  size: 16,
                ),
                onTap: connected ? _refresh : _connect,
              ),
            ],
          ),
        ),
        if (_service.error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DgutSpace.pad,
              0,
              DgutSpace.pad,
              DgutSpace.s2,
            ),
            child: _InlineNotice(
              text: _service.error!,
              action: _service.loginRequired ? '重新连接' : '重试',
              onTap: _service.loginRequired ? _connect : _refresh,
            ),
          ),
        if (connected)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: DgutSpace.pad),
            child: DgutButton(
              label: _service.writeBusy
                  ? '处理中…'
                  : order == null
                  ? '开始用水'
                  : '结束用水',
              variant: order == null
                  ? DgutButtonVariant.filled
                  : DgutButtonVariant.danger,
              size: DgutButtonSize.lg,
              block: true,
              icon: Icon(
                order == null
                    ? Icons.water_drop_outlined
                    : Icons.stop_circle_outlined,
                size: 20,
              ),
              onTap: _service.writeBusy ? null : _toggleWater,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            DgutSpace.pad,
            DgutSpace.s4,
            DgutSpace.pad,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              DgutGroupHead(title: '校园卡与待缴'),
              DgutRow(
                title: '校园卡余额',
                subtitle: snapshot == null ? '连接后读取' : '热水平台查询 · 分为单位换算',
                value: snapshot?.balanceFen == null
                    ? '—'
                    : '${_money(snapshot!.balanceFen!)} 元',
                leading: Icon(
                  Icons.account_balance_wallet_outlined,
                  size: 18,
                  color: c.ink2,
                ),
                showChevron: false,
              ),
              DgutRow(
                title: '待缴账单',
                subtitle: snapshot == null
                    ? '连接后读取'
                    : snapshot.bills.isEmpty
                    ? '当前没有待缴账单'
                    : '${snapshot.bills.length} 笔 · 核对账单后扣款',
                value: snapshot == null
                    ? '—'
                    : '${_money(snapshot.unpaidFen)} 元',
                leading: Icon(
                  Icons.receipt_long_outlined,
                  size: 18,
                  color: c.ink2,
                ),
                showChevron: false,
              ),
              if (snapshot != null && snapshot.bills.isNotEmpty) ...<Widget>[
                for (final HotWaterBill bill in snapshot.bills)
                  DgutRow(
                    title: bill.name.isEmpty ? '热水账单' : bill.name,
                    subtitle: bill.billTime.isEmpty
                        ? '账单号 ${_lastFour(bill.orderNo)}'
                        : bill.billTime,
                    value: '${_money(bill.amountFen)} 元',
                    tone: DgutRowTone.soon,
                    showDivider: bill != snapshot.bills.last,
                  ),
                Padding(
                  padding: const EdgeInsets.only(top: DgutSpace.s2),
                  child: DgutButton(
                    label: _service.payLocked
                        ? '支付状态待核实'
                        : '用校园卡缴清 ${_money(snapshot.unpaidFen)} 元',
                    variant: DgutButtonVariant.gray,
                    size: DgutButtonSize.md,
                    block: true,
                    onTap: _service.writeBusy || _service.payLocked
                        ? null
                        : _pay,
                  ),
                ),
              ],
              DgutGroupHead(
                title: '最近用水记录',
                action: snapshot != null && snapshot.history.length > 3
                    ? '查看更多 ›'
                    : null,
                onAction: snapshot == null
                    ? null
                    : () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              HotWaterHistoryPage(records: snapshot.history),
                        ),
                      ),
              ),
              if (snapshot == null || snapshot.history.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: DgutSpace.s2),
                  child: Text(
                    connected ? '暂无已结算记录' : '连接后显示最近订单',
                    style: DgutType.footnote.copyWith(color: c.ink3),
                  ),
                )
              else
                for (final HotWaterOrder item in snapshot.history.take(3))
                  DgutRow(
                    title: item.beginTime.isEmpty ? '已结算订单' : item.beginTime,
                    subtitle: item.waterVolume == null
                        ? '用量以服务端结算记录为准'
                        : '${item.waterVolume!.toStringAsFixed(1)} L',
                    value: item.amountYuan == null
                        ? ''
                        : '${item.amountYuan!.toStringAsFixed(2)} 元',
                    showChevron: false,
                    showDivider: item != snapshot.history.take(3).last,
                  ),
              DgutGroupHead(title: '设备设置'),
              DgutRow(
                title: '宿舍热水设备',
                subtitle: _service.config.roomId.isNotEmpty
                    ? '房间 ${_service.config.roomId} · 设备 ${_lastFour(_service.config.imei)}'
                    : _service.config.imei.isNotEmpty
                    ? '设备 ${_lastFour(_service.config.imei)} · 换宿舍可重扫'
                    : '扫水表屏上的二维码绑定',
                leading: Icon(Icons.qr_code_scanner_rounded, size: 18, color: c.ink2),
                onTap: _openDeviceActions,
              ),
              if (snapshot != null)
                Padding(
                  padding: const EdgeInsets.only(top: DgutSpace.s1),
                  child: Text(
                    '数据更新于 ${_time(snapshot.loadedAt)} · 进行中用量待结算后显示',
                    style: DgutType.caption1.copyWith(color: c.ink4),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _HotWaterLoginPage extends StatefulWidget {
  const _HotWaterLoginPage();

  @override
  State<_HotWaterLoginPage> createState() => _HotWaterLoginPageState();
}

class _HotWaterLoginPageState extends State<_HotWaterLoginPage> {
  WebViewController? _web;
  String _status = '正在打开学校统一身份认证';
  String? _error;
  bool _handled = false;
  bool _forcedRenew = false;
  int _bridgeHits = 0;
  final List<String> _urlTrail = <String>[];

  @override
  void initState() {
    super.initState();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) _boot();
  }

  void _boot() {
    late final WebViewController controller;
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'DgutHotWater',
        onMessageReceived: (JavaScriptMessage message) =>
            _onBridge(message.message),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (String url) {
            if (!mounted) return;
            setState(() {
              _error = null;
              _status = url.contains('authserver')
                  ? '请在页面内完成统一身份认证'
                  : '正在完成热水平台登录';
            });
            // 页面脚本一执行就要用到 wx.miniProgram，替身必须赶在它前面装好
            unawaited(
              controller
                  .runJavaScript(_bridgeShim)
                  .then((_) {})
                  .catchError((Object _) {}),
            );
          },
          onPageFinished: _pageFinished,
          onUrlChange: (UrlChange change) {
            final String? next = change.url;
            if (next == null) return;
            // 只留 host + path + 参数名，不存参数值（里面可能有凭证）
            final Uri? uri = Uri.tryParse(next);
            final String shape = uri == null
                ? next
                : '${uri.scheme}://${uri.host}${uri.path}'
                      '${uri.queryParameters.isEmpty ? '' : '?${uri.queryParameters.keys.join(',')}'}';
            _urlTrail.add(shape);
            if (_urlTrail.length > 3) _urlTrail.removeAt(0);
          },
          onWebResourceError: (WebResourceError error) {
            if (!mounted || _handled) return;
            setState(() => _error = '页面加载失败：${error.description}');
          },
        ),
      );
    setState(() {
      _web = controller;
      _status = '正在打开学校统一身份认证';
    });
    unawaited(
      HotWaterService.instance.ensureHotWaterSession(controller).catchError((
        Object e,
      ) {
        if (!mounted) return;
        setState(() => _error = '$e');
      }),
    );
  }

  /// 小程序桥的替身：认证页在「登录成功」之后是把凭证交给
  /// `wx.miniProgram.postMessage` 的，浏览器里没有这个对象，凭证就丢了。
  /// 这里补上同名对象，并把投递内容、页面发出的 XHR/fetch 响应一起交给原生侧。
  static const String _bridgeShim =
      "(function(){"
      "if(window.__dgutBridgeInstalled)return 'already';"
      "window.__dgutBridgeInstalled=true;"
      "function send(kind,payload){try{DgutHotWater.postMessage("
      "JSON.stringify({kind:kind,payload:payload}));}catch(e){}}"
      "var mp={"
      "postMessage:function(o){send('postMessage',o&&o.data!==undefined?o.data:o);},"
      "navigateBack:function(){send('navigateBack','');},"
      "navigateTo:function(o){send('navigateTo',o);},"
      "redirectTo:function(o){send('redirectTo',o);},"
      "switchTab:function(o){send('switchTab',o);},"
      "reLaunch:function(o){send('reLaunch',o);},"
      "getEnv:function(cb){try{cb&&cb({miniprogram:true});}catch(e){}}};"
      "window.wx=window.wx||{};window.wx.miniProgram=mp;window.wx.mini_program=mp;"
      "try{var X=XMLHttpRequest.prototype,open=X.open,sd=X.send;"
      "X.open=function(m,u){this.__dgutUrl=u;return open.apply(this,arguments);};"
      "X.send=function(){var s=this;this.addEventListener('load',function(){"
      "try{var t=s.responseText;if(t&&t.length<6000)send('xhr',"
      "JSON.stringify({url:String(s.__dgutUrl||''),body:t}));}catch(e){}});"
      "return sd.apply(this,arguments);};}catch(e){}"
      "if(window.fetch){var f=window.fetch;window.fetch=function(){"
      "return f.apply(this,arguments).then(function(r){try{r.clone().text()"
      ".then(function(t){if(t&&t.length<6000)send('fetch',t);});}catch(e){}return r;});};}"
      "return 'installed';})()";

  /// 桥接过来的投递：只要里面能认出一个 JWT，就当登录完成。
  void _onBridge(String message) {
    _bridgeHits++;
    if (_handled) return;
    final HotWaterLoginResult? result = HotWaterService.instance.acceptCallback(
      HotWaterService.callbackUrl,
      message,
    );
    if (result != null && mounted) {
      _handled = true;
      Navigator.of(context).pop(true);
    }
  }

  /// 打码：JWT 与长串凭证一律替换，避免把凭证写进日志
  static String _redact(String value) {
    String out = value.replaceAllMapped(
      RegExp(r'[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}'),
      (Match _) => '[JWT]',
    );
    out = out.replaceAllMapped(
      RegExp(r'"(token|jwt_token|ticket|password|openId)"\s*:\s*"[^"]{4,}"'),
      (Match m) => '"${m.group(1)}":"[REDACTED]"',
    );
    return out.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  Future<void> _pageFinished(String url) async {
    if (_handled) return;
    if (!url.contains('zhjn.dgut.edu.cn')) return;
    final WebViewController? web = _web;
    if (web == null) return;
    try {
      // 回调页只写「登录成功 / 正在跳转」，凭证可能只在页面脚本或本地存储里。
      // 三种都读一遍：可见文字、整页 HTML、localStorage/sessionStorage + cookie。
      String text = _decode(
        await _js(web, 'document.body ? document.body.innerText : ""'),
      );
      final String html = _decode(
        await _js(
          web,
          'document.documentElement ? document.documentElement.outerHTML : ""',
        ),
      );
      final String storage = _decode(await _js(web, _storageProbe));
      final String haystack = '$text\n$html\n$storage';

      for (int attempt = 0; attempt < 3; attempt++) {
        final HotWaterLoginResult? result = HotWaterService.instance
            .acceptCallback(
              url,
              attempt == 0
                  ? haystack
                  : '$haystack\n${_decode(await _js(web, _storageProbe))}',
            );
        if (result != null) {
          if (mounted) {
            _handled = true;
            Navigator.of(context).pop(true);
          }
          return;
        }
        if (!mounted) return;
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }

      // 免密直通拿不到凭证：CAS 走 SSO 时回调页只有「登录成功」，不给 token。
      // 实测（2026-11-26）带密码重新提交时同一个页面里才有 JWT，
      // 所以这里让 CAS 再验证一次，密码由用户在校方页面自己输入。
      if (!_forcedRenew) {
        _forcedRenew = true;
        if (mounted) {
          setState(() {
            _status = '请再输入一次统一身份认证密码，用于换取热水凭证';
            _error = null;
          });
        }
        try {
          await HotWaterService.instance.ensureHotWaterSession(
            web,
            renew: true,
          );
        } catch (e) {
          if (mounted) setState(() => _error = '$e');
        }
        return;
      }

      debugPrint('[hotwater] url=$url');
      debugPrint('[hotwater] storage=${_redact(storage)}');
      debugPrint('[hotwater] html=${_redact(html)}');

      // 第二条路：带着这份 WebView 会话再问一次热水平台。
      final Map<String, String> cookies = <String, String>{};
      try {
        final List<WebViewCookie> jar = await WebViewCookieManager().getCookies(
          domain: Uri.parse('https://zhjn.dgut.edu.cn'),
        );
        for (final WebViewCookie cookie in jar) {
          cookies[cookie.name] = cookie.value;
        }
      } catch (_) {}
      final HotWaterLoginResult? viaSession = await HotWaterService.instance
          .fetchSessionByOpenId(
            HotWaterService.instance.config.openId,
            cookies,
          );
      if (viaSession != null) {
        if (mounted) {
          _handled = true;
          Navigator.of(context).pop(true);
        }
        return;
      }
      if (mounted) {
        setState(() {
          _status = '已通过统一身份认证，但热水平台没有返回凭证';
          _error =
              '认证已通过，热水平台没给凭证。诊断：文字 ${text.length} 字，'
              'HTML ${html.length} 字，存储 ${storage.length} 字，'
              'cookie ${cookies.length} 个，桥接 $_bridgeHits 次'
              '${_urlTrail.isEmpty ? '' : '，跳转 ${_urlTrail.join(' → ')}'}';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '读取登录结果失败：$e');
    }
  }

  static const String _storageProbe =
      "(function(){var o={};try{for(var i=0;i<localStorage.length;i++){"
      "var k=localStorage.key(i);o['ls_'+k]=localStorage.getItem(k);}}catch(e){}"
      "try{for(var j=0;j<sessionStorage.length;j++){"
      "var s=sessionStorage.key(j);o['ss_'+s]=sessionStorage.getItem(s);}}catch(e){}"
      "try{o['cookie']=document.cookie;}catch(e){}"
      "try{o['url']=location.href;}catch(e){}"
      "return JSON.stringify(o);})()";

  Future<Object> _js(WebViewController web, String script) async {
    try {
      return await web.runJavaScriptReturningResult(script);
    } catch (_) {
      return '';
    }
  }

  String _decode(Object raw) {
    String text = raw is String ? raw : '$raw';
    if (text.length > 1 && text.startsWith('"') && text.endsWith('"')) {
      try {
        final Object? decoded = jsonDecode(text);
        if (decoded is String) text = decoded;
      } catch (_) {}
    }
    return text;
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        title: Text('连接热水服务', style: DgutType.headline.copyWith(color: c.ink)),
        leading: IconButton(
          tooltip: '返回',
          icon: Icon(Icons.arrow_back_rounded, color: c.ink),
          onPressed: () => Navigator.of(context).pop(false),
        ),
        backgroundColor: c.bg,
        elevation: 0,
      ),
      body: Column(
        children: <Widget>[
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(DgutSpace.pad),
              child: _InlineNotice(text: _error!, action: '重试', onTap: _boot),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(
                DgutSpace.pad,
                0,
                DgutSpace.pad,
                DgutSpace.s1,
              ),
              child: Text(
                _status,
                style: DgutType.footnote.copyWith(color: c.ink3),
              ),
            ),
          Expanded(
            child: _web == null
                ? Center(
                    child: Text(
                      '热水登录在安卓版可用',
                      style: DgutType.body.copyWith(color: c.ink3),
                    ),
                  )
                : WebViewWidget(controller: _web!),
          ),
        ],
      ),
    );
  }
}

/// 热水服务设置面板的三个动作。
enum _DeviceAction { scan, manual, openId }

/// 设备绑定面板。
class _HotWaterDeviceSheet extends StatelessWidget {
  const _HotWaterDeviceSheet();

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    // Windows 没有 mobile_scanner 实现，不给扫码入口，免得点了没反应。
    final bool canScan =
        kIsWeb ||
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          DgutSpace.s2,
          0,
          DgutSpace.s2,
          DgutSpace.s2,
        ),
        child: Container(
          padding: const EdgeInsets.all(DgutSpace.pad),
          decoration: BoxDecoration(
            color: c.bg,
            borderRadius: BorderRadius.circular(DgutRadius.r4),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text('热水服务设置', style: DgutType.title3.copyWith(color: c.ink)),
              const SizedBox(height: DgutSpace.s2),
              if (canScan)
                DgutRow(
                  title: '扫码绑定',
                  leading: Icon(
                    Icons.qr_code_scanner_rounded,
                    size: 18,
                    color: c.ink2,
                  ),
                  onTap: () => Navigator.of(context).pop(_DeviceAction.scan),
                ),
              DgutRow(
                title: '手动输入设备号',
                subtitle: '扫出来的地址或 15 位数字都行',
                leading: Icon(
                  Icons.keyboard_alt_outlined,
                  size: 18,
                  color: c.ink2,
                ),
                onTap: () => Navigator.of(context).pop(_DeviceAction.manual),
              ),
              DgutRow(
                title: '填写 openId',
                subtitle: '登录身份标识，换微信号或重装后才需要改',
                leading: Icon(Icons.badge_outlined, size: 18, color: c.ink2),
                showDivider: false,
                onTap: () => Navigator.of(context).pop(_DeviceAction.openId),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 手填 openId。它是热水平台的用户主键，只能由微信小程序换回来，本机拿不到，
/// 所以给一个手动入口；填一次之后登录会自己记住。
class _HotWaterOpenIdSheet extends StatefulWidget {
  const _HotWaterOpenIdSheet({required this.initial});

  final String initial;

  @override
  State<_HotWaterOpenIdSheet> createState() => _HotWaterOpenIdSheetState();
}

class _HotWaterOpenIdSheetState extends State<_HotWaterOpenIdSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String openId = _controller.text.trim();
    if (openId.length < 16) {
      setState(() => _error = 'openId 是一串 o 开头、28 位的长字符串');
      return;
    }
    Navigator.of(context).pop(openId);
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          DgutSpace.s2,
          0,
          DgutSpace.s2,
          MediaQuery.viewInsetsOf(context).bottom + DgutSpace.s2,
        ),
        child: Container(
          padding: const EdgeInsets.all(DgutSpace.pad),
          decoration: BoxDecoration(
            color: c.bg,
            borderRadius: BorderRadius.circular(DgutRadius.r4),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text('填写 openId', style: DgutType.title3.copyWith(color: c.ink)),
              const SizedBox(height: DgutSpace.s1),
              Text(
                '这是热水平台的用户主键，只能由微信小程序换回来。填一次，登录后会自动记住；'
                '换微信号、重装 App 或清数据之后才需要重填。',
                style: DgutType.footnote.copyWith(color: c.ink3, height: 1.55),
              ),
              const SizedBox(height: DgutSpace.s2),
              TextField(
                controller: _controller,
                keyboardType: TextInputType.text,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: '以 o 开头的 28 位字符串',
                  errorText: _error,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(DgutRadius.r2),
                  ),
                ),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: DgutSpace.s2),
              DgutButton(
                label: '保存',
                variant: DgutButtonVariant.filled,
                block: true,
                onTap: _submit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 手动填设备号：接受二维码原文（`…/MAC/MAC=865751080612080`）或直接 15 位数字。
class _HotWaterDeviceCodeSheet extends StatefulWidget {
  const _HotWaterDeviceCodeSheet();

  @override
  State<_HotWaterDeviceCodeSheet> createState() =>
      _HotWaterDeviceCodeSheetState();
}

class _HotWaterDeviceCodeSheetState extends State<_HotWaterDeviceCodeSheet> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String raw = _controller.text.trim();
    if (HotWaterDeviceCode.parseImei(raw) == null) {
      setState(() => _error = '要 15 位设备号，看水表屏上那串数字');
      return;
    }
    Navigator.of(context).pop(raw);
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          DgutSpace.s2,
          0,
          DgutSpace.s2,
          MediaQuery.viewInsetsOf(context).bottom + DgutSpace.s2,
        ),
        child: Container(
          padding: const EdgeInsets.all(DgutSpace.pad),
          decoration: BoxDecoration(
            color: c.bg,
            borderRadius: BorderRadius.circular(DgutRadius.r4),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text('输入设备号', style: DgutType.title3.copyWith(color: c.ink)),
              const SizedBox(height: DgutSpace.s1),
              Text(
                '把扫码得到的地址整段粘进来，或者直接抄水表屏上那串 15 位数字。',
                style: DgutType.footnote.copyWith(color: c.ink3, height: 1.55),
              ),
              const SizedBox(height: DgutSpace.s2),
              TextField(
                controller: _controller,
                keyboardType: TextInputType.text,
                autocorrect: false,
                decoration: InputDecoration(
                  hintText: '865751080612080',
                  errorText: _error,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(DgutRadius.r2),
                  ),
                ),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: DgutSpace.s2),
              DgutButton(
                label: '绑定这台设备',
                variant: DgutButtonVariant.filled,
                block: true,
                onTap: _submit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 扫码页。只认二维码，并且只把能解析出 15 位设备号的内容当结果——
/// 扫到别的码（支付码、贴纸上的其他码）继续扫，不弹错。
class _HotWaterScanPage extends StatefulWidget {
  const _HotWaterScanPage();

  @override
  State<_HotWaterScanPage> createState() => _HotWaterScanPageState();
}

class _HotWaterScanPageState extends State<_HotWaterScanPage>
    with WidgetsBindingObserver {
  final MobileScannerController _controller = MobileScannerController(
    formats: const <BarcodeFormat>[BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  StreamSubscription<Object?>? _subscription;
  Timer? _focusTimer;
  Timer? _zoomFlush;
  bool _handled = false;
  bool _torchOn = false;
  Offset? _focusPoint;
  double? _pendingZoom;
  double _lastZoom = -1;

  /// 用户一旦自己捏合过，就完全交给他，不再自动推镜头。
  bool _userZoomed = false;
  double _gestureZoomStart = 0.35;
  DateTime _lastAutoZoomAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 自动放大只往上走，绝不回到广角端。
  ///
  /// CameraX 的 linearZoom 是「minZoomRatio…maxZoomRatio」的线性映射，而这台机器的
  /// minZoomRatio 落在超广角上——只要往 0 走画面就跳成广角，扫码反而更难。
  /// 所以下限钉在这里，自动放大从当前倍率往上叠，永远不主动下调。
  static const double _zoomFloor = 0.28;

  /// 二维码宽度占画面宽度低于这个比例，就算离得太远。
  static const double _nearEnough = 0.30;

  /// 手机张合一次（scale 2）对应的 linearZoom 变化量。
  static const double _zoomSpan = 0.45;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _subscription = _controller.barcodes.listen(_onBarcode);
    unawaited(_controller.start());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 相机没起来（还在等权限弹窗）时不要碰控制器，否则会抛未初始化。
    if (!_controller.value.hasCameraPermission) return;
    switch (state) {
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        return;
      case AppLifecycleState.resumed:
        _subscription = _controller.barcodes.listen(_onBarcode);
        unawaited(_controller.start());
      case AppLifecycleState.inactive:
        unawaited(_subscription?.cancel());
        _subscription = null;
        unawaited(_controller.stop());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusTimer?.cancel();
    _zoomFlush?.cancel();
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_controller.dispose());
    super.dispose();
  }

  /// 相机此刻的倍率。
  ///
  /// `value.zoomScale` 在拿到平台真实值之前是占位 1（那表示"1 倍率"，不是 linearZoom 1），
  /// 直接拿去用会被当成"已经最大变焦"，所以 >= 0.99 一律不采信，退到自己记的值或下限。
  double get _currentZoom {
    if (_lastZoom > 0) return _lastZoom;
    final double v = _controller.value.zoomScale;
    if (!v.isFinite || v <= 0 || v >= 0.99) return _zoomFloor;
    return v < _zoomFloor ? _zoomFloor : v;
  }

  /// 缩放走节流：手势再密，也每 40 ms 只往原生发一次，发的是最新值。
  /// 每帧都发会让 CameraX 反复重配，画面卡顿，也不跟手。
  void _applyZoom(double target) {
    _pendingZoom = target.clamp(0.02, 1.0);
    if (_zoomFlush?.isActive ?? false) return;
    _zoomFlush = Timer(const Duration(milliseconds: 40), () {
      final double? next = _pendingZoom;
      _pendingZoom = null;
      if (next == null || !mounted || !_controller.value.isRunning) return;
      _lastZoom = next;
      unawaited(_controller.setZoomScale(next).catchError((Object _) {}));
    });
  }

  String? _deviceCodeOf(BarcodeCapture? capture) {
    if (capture == null) return null;
    for (final Barcode barcode in capture.barcodes) {
      final String? raw = barcode.rawValue;
      if (raw == null) continue;
      if (HotWaterDeviceCode.parseImei(raw) == null) continue;
      return raw;
    }
    return null;
  }

  void _onBarcode(BarcodeCapture capture) {
    if (_handled) return;
    final String? raw = _deviceCodeOf(capture);
    if (raw != null) {
      _handled = true;
      Navigator.of(context).pop(raw);
      return;
    }
    _nudgeZoomIfTiny(capture);
  }

  /// 检测到了码但它在画面里太小：往上推一点点，让下一帧更容易解出来。
  /// 只在"已经看见码"时动手，不去猜用户是不是想扫远处。
  void _nudgeZoomIfTiny(BarcodeCapture capture) {
    if (_userZoomed) return;
    final DateTime now = DateTime.now();
    if (now.difference(_lastAutoZoomAt) < const Duration(milliseconds: 500)) {
      return;
    }
    final Size frame = capture.size;
    if (frame.width <= 0) return;
    double? smallest;
    for (final Barcode barcode in capture.barcodes) {
      final double width = barcode.size.width;
      if (width <= 0) continue;
      final double ratio = width / frame.width;
      if (smallest == null || ratio < smallest) smallest = ratio;
    }
    if (smallest == null || smallest >= _nearEnough) return;
    final double current = _currentZoom;
    if (current >= 0.92) return;
    _lastAutoZoomAt = now;
    // 一次只推一小档，边推边看；推到底就停，剩下的交给手指。
    _applyZoom(current + 0.10);
  }

  Future<void> _toggleTorch() async {
    try {
      await _controller.toggleTorch();
      if (mounted) setState(() => _torchOn = !_torchOn);
    } catch (_) {}
  }

  void _focusAt(TapUpDetails details, Size size) {
    if (size.isEmpty) return;
    final Offset point = Offset(
      (details.localPosition.dx / size.width).clamp(0.0, 1.0),
      (details.localPosition.dy / size.height).clamp(0.0, 1.0),
    );
    unawaited(_controller.setFocusPoint(point).catchError((Object _) {}));
    setState(() => _focusPoint = point);
    _focusTimer?.cancel();
    _focusTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _focusPoint = null);
    });
  }

  Future<void> _scanFromGallery() async {
    if (_handled) return;
    final XFile? file;
    try {
      file = await ImagePicker().pickImage(source: ImageSource.gallery);
    } catch (e) {
      if (!mounted) return;
      showDgutToast(context, '打开相册失败：$e');
      return;
    }
    if (file == null || _handled) return;
    final BarcodeCapture? capture;
    try {
      capture = await _controller.analyzeImage(
        file.path,
        formats: const <BarcodeFormat>[BarcodeFormat.qrCode],
      );
    } catch (e) {
      if (!mounted) return;
      showDgutToast(context, '识别失败：$e');
      return;
    }
    final String? raw = _deviceCodeOf(capture);
    if (raw != null) {
      _handled = true;
      if (mounted) Navigator.of(context).pop(raw);
      return;
    }
    if (!mounted) return;
    showDgutToast(context, '这张图里没找到水表二维码');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final Size size = constraints.biggest;
          return Stack(
            children: <Widget>[
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  // 点哪儿对哪儿：坐标归一化到 0..1，原生那边按比例换算。
                  onTapUp: (TapUpDetails d) => _focusAt(d, size),
                  onScaleStart: (ScaleStartDetails _) {
                    _gestureZoomStart = _currentZoom;
                  },
                  onScaleUpdate: (ScaleUpdateDetails d) {
                    // 单指的 scale 恒为 1，这里只管两指。
                    if (d.pointerCount < 2) return;
                    _userZoomed = true;
                    _applyZoom(
                      _gestureZoomStart + (d.scale - 1) * _zoomSpan,
                    );
                  },
                  child: MobileScanner(controller: _controller),
                ),
              ),
              // 取景框：只做视觉引导，识别范围仍是整幅画面
              IgnorePointer(
                child: Center(
                  child: FractionallySizedBox(
                    widthFactor: 0.68,
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: Container(
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.9),
                            width: 2,
                          ),
                          borderRadius: BorderRadius.circular(DgutRadius.r4),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (_focusPoint != null)
                IgnorePointer(
                  child: Align(
                    alignment: Alignment(
                      _focusPoint!.dx * 2 - 1,
                      _focusPoint!.dy * 2 - 1,
                    ),
                    child: Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.9),
                          width: 1.5,
                        ),
                        borderRadius: BorderRadius.circular(DgutRadius.r1),
                      ),
                    ),
                  ),
                ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(DgutSpace.pad),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: <Widget>[
                          DgutIconButton(
                            icon: Icons.close_rounded,
                            glass: true,
                            onTap: () => Navigator.of(context).pop(),
                          ),
                          DgutIconButton(
                            icon: _torchOn
                                ? Icons.flashlight_on_rounded
                                : Icons.flashlight_off_rounded,
                            glass: true,
                            onTap: _toggleTorch,
                          ),
                        ],
                      ),
                      const Spacer(),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          DgutIconButton(
                            icon: Icons.photo_library_outlined,
                            glass: true,
                            onTap: _scanFromGallery,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
class _InlineNotice extends StatelessWidget {
  const _InlineNotice({
    required this.text,
    required this.action,
    required this.onTap,
  });

  final String text;
  final String action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    return Container(
      padding: const EdgeInsets.all(DgutSpace.s2),
      decoration: BoxDecoration(
        color: c.orange.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(DgutRadius.r2),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              text,
              style: DgutType.footnote.copyWith(color: c.ink2, height: 1.45),
            ),
          ),
          const SizedBox(width: DgutSpace.s1),
          DgutPressable(
            onTap: onTap,
            child: Text(
              action,
              style: DgutType.footnote.copyWith(
                color: c.blueInk,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _money(int fen) => (fen / 100).toStringAsFixed(2);
String _lastFour(String value) =>
    value.length <= 4 ? value : value.substring(value.length - 4);
String _time(DateTime value) =>
    '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
