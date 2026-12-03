import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../model/credit.dart';

/// 学分取数。
///
/// 三处系统的鉴权方式不一样，实测如下：
///
/// | 站点 | 鉴权 | 取数方式 |
/// | --- | --- | --- |
/// | kwxf | `Admin-Token`（JWT）+ `Authorization: Bearer` | WebView 只负责拿 token，接口由页面 fetch 并回传 status |
/// | zxs | 同上 | 同上 |
/// | jwx 教务 | 纯 cookie 会话 | 在页面里 fetch 四个 `.do` |
///
/// **kwxf 的坑**：登录走 CAS 的 OAuth2 代理（`cas/oauth2.0/callbackAuthorize`
/// → `/kewaishijian/authorize` → `/index?code=<JWT>`），一路 302，且首屏 JS 有
/// 1MB+。更麻烦的是域里可能留着上一次的过期 `Admin-Token`，SPA 会拿它去请求、
/// 401 之后才跳登录页，这一来一回常常超过一分钟。所以这里的策略是：
/// 先读 cookie 里的 token 直接用，接口回 401 就**清掉旧 token 重走一次 CAS**，
/// 第二次仍然 401 才判定未登录 —— 不在第一次失败时就放弃。
class CreditService {
  CreditService._();

  static final CreditService instance = CreditService._();

  static const String _kwxfHost = 'kwxf.dgut.edu.cn';
  static const String _zxsHost = 'zxs.dgut.edu.cn';
  static const String _jwxHost = 'jwx.dgut.edu.cn';

  static const String _kwxfEntry = 'https://kwxf.dgut.edu.cn/pc/credits/creditList';
  static const String _zxsEntry = 'https://zxs.dgut.edu.cn/pc/myCourseList';
  static const String _jwxEntry =
      'https://jwx.dgut.edu.cn/framework/xsMainV.htmlx';

  static const Duration _pollGap = Duration(milliseconds: 500);

  /// 等页面落到目标站：CAS OAuth2 中转两跳 + 首屏 JS，慢的时候一分钟
  static const Duration _hostTimeout = Duration(seconds: 60);

  /// 等 token 出现在 cookie 里
  static const Duration _tokenTimeout = Duration(seconds: 30);

  bool get available =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  WebViewController? _web;
  Completer<bool>? _pageDone;

  /// 主框架加载失败时的错误码与描述（WebView 会用 chrome-error 页顶掉目标页，
  /// 光看 host 只会得到 `chrome-error://chromewebdata`，看不出错在哪）
  String _lastWebError = '';

  /// 每一类失败时留下的短原因，显示在页面上
  final Map<String, String> notes = <String, String>{};

  Future<DgutCreditBook> fetch({void Function(String)? onStatus}) async {
    final DateTime started = DateTime.now();
    notes.clear();

    DgutCreditSummary? extra;
    DgutCreditSummary? zhixing;
    DgutCreditSummary? elective;

    try {
      onStatus?.call('正在读取课外学分');
      extra = await _extra();
    } catch (e) {
      notes['extra'] = _reason(e);
      debugPrint('[credit] extra failed: $e');
    }

    try {
      onStatus?.call('正在读取知行学分');
      zhixing = await _zhixing(required: CreditParser.zhixingRequirement(extra));
    } catch (e) {
      notes['zhixing'] = _reason(e);
      debugPrint('[credit] zhixing failed: $e');
    }

    try {
      onStatus?.call('正在读取公选课学分');
      elective = await _elective();
    } catch (e) {
      notes['elective'] = _reason(e);
      debugPrint('[credit] elective failed: $e');
    }

    return DgutCreditBook(
      extra: extra,
      zhixing: zhixing,
      elective: elective,
      fetchedAt: started,
    );
  }

  String _reason(Object e) {
    final String s = '$e';
    return s.length > 40 ? s.substring(0, 40) : s;
  }

  // ── 课外学分 ────────────────────────────────────────

  Future<DgutCreditSummary?> _extra() async {
    String token = await _token(_kwxfHost, _kwxfEntry);
    if (token.isEmpty) throw StateError('未登录');

    Map<String, dynamic> got = await _kwxfPages(token);
    if (_authFailed(got)) {
      // 旧 token 过期：清掉重走一次 CAS，再不行才认输
      await _forgetToken('https://kwxf.dgut.edu.cn/kewaishijian');
      token = await _token(_kwxfHost, _kwxfEntry);
      if (token.isEmpty) throw StateError('未登录');
      got = await _kwxfPages(token);
      if (_authFailed(got)) throw StateError('token 无效');
    }

    final String person = _body(got['person']);
    final String list = _body(got['list']);
    DgutCreditSummary? s = CreditParser.parseExtra(person);
    if (s == null) throw StateError('返回结构不对');
    final List<DgutCreditItem> items = CreditParser.parseExtraItems(list);
    s = DgutCreditSummary(
      kind: s.kind,
      earned: s.earned,
      required: s.required,
      pending: s.pending,
      tip: s.tip,
      categories: s.categories,
      items: items,
    );
    return s;
  }

  /// 在 kwxf 页面里打两个接口，把 **HTTP 状态**也带回来 —— 401 和「结构变了」
  /// 必须能分开，否则只能笼统报「没读到」
  Future<Map<String, dynamic>> _kwxfPages(String token) async {
    await _ensureLoaded(_kwxfHost);
    final String js =
        '(function(){'
        'var st = window.__dgutCredit = window.__dgutCredit || {};'
        'st.extra = "";'
        'if (location.host.indexOf("$_kwxfHost") < 0) return "no-page";'
        'var h = {"Authorization": "Bearer " + ${jsonEncode(token)}};'
        'function go(u){return fetch(u,{headers:h}).then(function(r){'
        'return r.text().then(function(b){return {status:r.status, body:b}})})}'
        'go("/kewaishijian/credit/list/person").then(function(a){'
        'return go("/kewaishijian/credit/list/list?pageNum=1&pageSize=200")'
        '.then(function(b){ st.extra = JSON.stringify({person:a, list:b}) })'
        '}).catch(function(e){ st.extra = JSON.stringify({err:String(e)}) });'
        'return "fired";'
        '})()';
    await _js(js);
    final String v = await _pollValue('extra', _tokenTimeout);
    final dynamic j = jsonDecode(v);
    return j is Map<String, dynamic> ? j : <String, dynamic>{};
  }

  bool _authFailed(Map<String, dynamic> got) {
    for (final String k in <String>['person', 'list']) {
      final dynamic o = got[k];
      if (o is Map && (o['status'] as num?)?.toInt() != 200) return true;
    }
    return false;
  }

  String _body(dynamic o) {
    if (o is Map && o['body'] is String) return o['body'] as String;
    return '';
  }

  // ── 知行学分 ────────────────────────────────────────

  Future<DgutCreditSummary?> _zhixing({required double required}) async {
    final String token = await _token(_zxsHost, _zxsEntry);
    if (token.isEmpty) throw StateError('未登录');
    await _ensureLoaded(_zxsHost);

    // 课程与活动分开取：知行学分 = 课程学分 + 活动学分，只取一边会少一半。
    // 活动按学年查，跨学年两个都取一次再按 actId 去重。
    final int thisYear = DateTime.now().year;
    final String js =
        '(function(){'
        'var st = window.__dgutCredit = window.__dgutCredit || {};'
        'st.zhixing = "";'
        'if (location.host.indexOf("$_zxsHost") < 0) return "no-page";'
        'var h = {"Authorization": "Bearer " + ${jsonEncode(token)}};'
        'function go(u){return fetch(u,{headers:h}).then(function(r){return r.text()})}'
        'Promise.all(['
        'go("/zhixing/manage/macmillanCourseEnrol/getEnrolCourseList?pageNum=1&pageSize=200"),'
        'go("/zhixing/manage/macmillanActivityMember/getMyActivityList?pageNum=1&pageSize=200&year=${thisYear - 1}"),'
        'go("/zhixing/manage/macmillanActivityMember/getMyActivityList?pageNum=1&pageSize=200&year=$thisYear")'
        ']).then(function(a){ st.zhixing = JSON.stringify({course:a[0], act1:a[1], act2:a[2]}) })'
        '.catch(function(e){ st.zhixing = JSON.stringify({err:String(e)}) });'
        'return "fired";'
        '})()';
    await _js(js);
    final String v = await _pollValue('zhixing', _tokenTimeout);
    if (v.contains('"err"')) throw StateError('取数失败');
    final dynamic j = jsonDecode(v);
    if (j is! Map) throw StateError('返回结构不对');

    final DgutCreditSummary? course =
        CreditParser.parseZhixing('${j['course'] ?? ''}', required: required);
    final List<DgutCreditItem> acts = <DgutCreditItem>[
      ...CreditParser.parseZhixingActivities('${j['act1'] ?? ''}'),
      ...CreditParser.parseZhixingActivities('${j['act2'] ?? ''}'),
    ];

    double actCredit = 0;
    final Set<int> seen = <int>{};
    final List<DgutCreditItem> unique = <DgutCreditItem>[];
    for (final DgutCreditItem a in acts) {
      if (a.id != null && !seen.add(a.id!)) continue;
      unique.add(a);
      actCredit += a.credit;
    }

    final double earned =
        (course?.earned ?? 0) + (actCredit * 10).roundToDouble() / 10;
    return DgutCreditSummary(
      kind: DgutCreditKind.zhixing,
      earned: earned,
      required: required,
      pending: course?.pending ?? 0,
      tip: '',
      categories: <DgutCreditCategory>[
        DgutCreditCategory(
          group: '知行',
          name: '知行课程',
          earned: course?.earned ?? 0,
          required: required,
          state: required > 0
              ? ((course?.earned ?? 0) >= required
                    ? DgutCreditState.reached
                    : DgutCreditState.short)
              : DgutCreditState.unknown,
        ),
        DgutCreditCategory(
          group: '知行',
          name: '知行活动',
          earned: (actCredit * 10).roundToDouble() / 10,
        ),
      ],
      items: <DgutCreditItem>[...?course?.items, ...unique],
    );
  }

  // ── 公选课学分 ──────────────────────────────────────

  Future<DgutCreditSummary?> _elective() async {
    await _load(_jwxEntry);
    await _waitHost(_jwxHost);
    final String js =
        '(function(){'
        'var st = window.__dgutCredit = window.__dgutCredit || {};'
        'st.elective = "";'
        'if (location.host.indexOf("$_jwxHost") < 0) return "no-page";'
        'fetch("/xxwcqk/xxwcqkOnszklb.do?isdb=0",{credentials:"include"})'
        '.then(function(r){return r.text()})'
        '.then(function(html){'
        'if (html.indexOf("authserver/login") >= 0){ st.elective = JSON.stringify({err:"未登录"}); return; }'
        'var doc = new DOMParser().parseFromString(html, "text/html");'
        'function cells(el){return Array.prototype.map.call(el.querySelectorAll(".list-td-cell"),'
        'function(x){return (x.textContent||"").replace(/\\s+/g," ").trim()})}'
        'var cats = [], total = null;'
        'Array.prototype.forEach.call(doc.querySelectorAll(".total-list .list-tr"), function(tr){'
        'var v = cells(tr); if (v.length < 4) return;'
        'if (v[0] === "合计"){ total = {required:v[1],earned:v[2],pending:v[3]}; return; }'
        'cats.push({name:v[0],required:v[1],earned:v[2],pending:v[3]});'
        '});'
        'var items = [];'
        'Array.prototype.forEach.call(doc.querySelectorAll(".mod-item-detail"), function(blk){'
        'var cat = "";'
        'var catEl = blk.querySelector(".header-title-blod");'
        'if (catEl){ var cl = catEl.cloneNode(true);'
        'var ics = cl.querySelectorAll("i");'
        'for (var q=0;q<ics.length;q++){ ics[q].parentNode.removeChild(ics[q]) }'
        'cat = (cl.textContent||"").replace(/[\\s\\ue000-\\uf8ff]+/g,""); }'
        'var head = [];'
        'Array.prototype.forEach.call(blk.querySelectorAll(".sub-table-header-tr .header-th-cell"),'
        'function(x){head.push((x.textContent||"").replace(/\\s+/g,"").trim())});'
        'Array.prototype.forEach.call(blk.querySelectorAll(".sub-table .list-tr"), function(tr){'
        'var v = cells(tr); if (!v.length) return; var o = {};'
        'for (var i = 0; i < head.length && i < v.length; i++) o[head[i]] = v[i];'
        'items.push({cat:cat,name:o["课程名称"]||"",credit:o["学分"]||"",'
        'term:o["修读学期"]||"",nature:o["课程性质"]||"",state:o["修读情况"]||""});'
        '});'
        '});'
        'st.elective = JSON.stringify({total:total,cats:cats,items:items});'
        '})'
        '.catch(function(e){ st.elective = JSON.stringify({err:String(e)}) });'
        'return "fired";'
        '})()';
    await _js(js);
    final String v = await _pollValue('elective', _tokenTimeout);
    if (v.contains('"err"')) throw StateError('未登录');
    return CreditParser.parseElective(v);
  }

  // ── token ───────────────────────────────────────────

  /// 把 WebView 带到目标站，然后从 cookie 里读 `Admin-Token`
  Future<String> _token(String host, String entry) async {
    final String cached = await _readToken(host);
    if (cached.isNotEmpty) return cached;

    // 先落到站内的静态页：这一步没有 302 链，最容易成功。
    // kwxf 的后端授权入口 `/kewaishijian` 会 302 到 CAS 的 OAuth2 授权端点，
    // 那个 Location 里套了两层 URL 编码，WebView 会直接甩到 chrome-error。
    await _load(entry);
    await _waitHost(host);

    String t = await _waitToken(host, const Duration(seconds: 8));
    if (t.isNotEmpty) return t;

    // 站内没有 token，交给页面自己跳授权入口（同源跳转，不经过 loadRequest）
    await _js(
      '(function(){location.assign("https://kwxf.dgut.edu.cn/kewaishijian");'
      'return "ok";})()',
    );
    t = await _waitToken(host, _tokenTimeout);
    return t;
  }

  Future<String> _waitToken(String host, Duration limit) async {
    final Stopwatch sw = Stopwatch()..start();
    while (sw.elapsed < limit) {
      final String t = await _readToken(host);
      if (t.isNotEmpty) return t;
      await Future<void>.delayed(_pollGap);
    }
    return '';
  }

  Future<String> _readToken(String host) async {
    final String v = await _js(
      '(function(){'
      'if (location.host.indexOf("$host") < 0) return "";'
      'var m = document.cookie.match(/(?:^|;\\s*)Admin-Token=([^;]+)/);'
      'return m ? decodeURIComponent(m[1]) : "";'
      '})()',
    );
    return v.startsWith('ey') ? v : '';
  }

  /// 清掉旧 token 并让页面重走一次 CAS
  Future<void> _forgetToken(String entry) async {
    await _js(
      '(function(){'
      'document.cookie = "Admin-Token=; Max-Age=0; path=/";'
      'document.cookie = "Admin-Token=; Max-Age=0; path=/kewaishijian";'
      'try { sessionStorage.clear(); localStorage.clear(); } catch(e) {}'
      'return "ok";'
      '})()',
    );
    await _load(entry);
  }

  // ── WebView 驱动 ────────────────────────────────────

  Future<void> _load(String url) async {
    final WebViewController web = _ensureWeb();
    _pageDone = Completer<bool>();
    _lastWebError = '';
    await web.loadRequest(Uri.parse(url));
    try {
      await _pageDone!.future.timeout(const Duration(seconds: 20));
    } catch (_) {
      // 主文档没到 onPageFinished 也往下走：老系统帧套帧，主文档不再触发
    }
  }

  Future<void> _waitHost(String host) async {
    final Stopwatch sw = Stopwatch()..start();
    String last = '';
    while (sw.elapsed < _hostTimeout) {
      final String h = await _js('location.host');
      last = h;
      if (h.contains(host)) return;
      await Future<void>.delayed(_pollGap);
    }
    if (_lastWebError.isNotEmpty) {
      throw TimeoutException(_lastWebError);
    }
    throw TimeoutException(last.isEmpty ? '页面没加载' : '停在 $last');
  }

  Future<void> _ensureLoaded(String host) async {
    final String h = await _js('location.host');
    if (!h.contains(host)) {
      await _waitHost(host);
    }
  }

  Future<String> _pollValue(String key, Duration limit) async {
    final Stopwatch sw = Stopwatch()..start();
    while (sw.elapsed < limit) {
      final String v = await _js(
        '(function(){var st=window.__dgutCredit;'
        'return st && st.$key ? st.$key : "";})()',
      );
      if (v.isNotEmpty) return v;
      await Future<void>.delayed(_pollGap);
    }
    throw TimeoutException('取数超时');
  }

  WebViewController _ensureWeb() {
    final WebViewController? old = _web;
    if (old != null) return old;
    final WebViewController c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onWebResourceError: (WebResourceError e) {
            if (e.isForMainFrame == true) {
              _lastWebError = '${e.errorCode} ${e.description}';
            }
          },
          onPageFinished: (String url) {
            final Completer<bool>? d = _pageDone;
            if (d != null && !d.isCompleted) d.complete(true);
          },
        ),
      );
    _web = c;
    return c;
  }

  Future<String> _js(String expr) async {
    final WebViewController? web = _web;
    if (web == null) return '';
    try {
      final Object r = await web.runJavaScriptReturningResult(expr);
      String s = (r is String ? r : r.toString()).trim();
      if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
        try {
          final Object? d = jsonDecode(s);
          if (d is String) s = d;
        } catch (_) {}
      }
      return s;
    } catch (_) {
      return '';
    }
  }
}
