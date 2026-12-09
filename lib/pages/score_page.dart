import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../components/dgut_basics.dart';
import '../components/dgut_page_scaffold.dart';
import '../model/score.dart';
import '../store/score_repository.dart';
import '../theme/dgut_tokens.dart';
import 'web_container_page.dart';

/// 成绩查询：**真集成**，不是套浏览器。
///
/// 抓取流程在电脑上用 CDP 对着真实页面逐帧摸过（见 `.probe/`），确定是：
///
/// 1. 打开 `framework/xsMainV.htmlx`（教务主框架，**点击任何菜单主文档 URL 都不变**）；
/// 2. 点侧边栏「课程成绩查询」——它是 `<span>`/`<li>` + JS 绑定，没有 href 也没有
///    onclick，只能模拟点击；
/// 3. 内容加载进名为 `contentWindow` 的 iframe，地址是 `/kscj/cjcx_frm`；
/// 4. 该帧里再点「查询」按钮，成绩才渲染出来；
/// 5. 结果分页（20 条/页，实测 51 条 3 页），逐页点页码抓；
/// 6. 每页是 layui 的「表头表 + 数据表」双表结构，合并后交给 [ScoreParser]。
///
/// 为什么拿到的 HTML 要拼起来再解析：表头和数据在两张独立 `<table>` 里，
/// 单页内靠 `HtmlTable.parseAll` 的跨表表头延续解决，多页则直接把 HTML 连起来。
class ScorePage extends StatefulWidget {
  const ScorePage({super.key});

  @override
  State<ScorePage> createState() => _ScorePageState();
}

class _ScorePageState extends State<ScorePage> {
  static const String _entry =
      'https://jwx.dgut.edu.cn/framework/xsMainV.htmlx';

  /// 点侧边栏菜单。优先点最内层（span 在外层 li 里）
  static const String _clickMenuJs = r'''
(function(){
  var want = ['课程成绩查询','我的成绩','考试成绩'];
  for (var k=0;k<want.length;k++){
    var hits = [];
    var els = document.querySelectorAll('li,span,a,div');
    for (var i=0;i<els.length;i++){
      var t = (els[i].textContent||'').replace(/\s/g,'');
      if (t === want[k]) hits.push(els[i]);
    }
    if (hits.length){
      var e = hits[hits.length-1];
      try { e.click(); return 'ok'; } catch(err){}
      try {
        var ev = document.createEvent('MouseEvents');
        ev.initEvent('click', true, true);
        e.dispatchEvent(ev);
        return 'ok';
      } catch(err){}
    }
  }
  return '';
})()
''';

  /// 内容帧是否已经就绪（能拿到 document）
  static const String _hasContentJs = r'''
(function(){
  try {
    var w = window.frames['contentWindow'];
    if (!w || !w.document) return '0';
    var t = w.document.querySelectorAll('table').length;
    return '1:' + t;
  } catch(e) { return '0'; }
})()
''';

  /// 在内容帧里点「查询」
  static const String _clickQueryJs = r'''
(function(){
  try {
    var d = window.frames['contentWindow'].document;
    var bs = d.querySelectorAll('button,input[type=button]');
    for (var i=0;i<bs.length;i++){
      var t = ((bs[i].textContent||bs[i].value||'')+'').replace(/\s/g,'');
      if (t === '查询'){ bs[i].click(); return 'ok'; }
    }
    return '';
  } catch(e) { return ''; }
})()
''';

  /// 数据表当前有多少行（用来判断查询是否出结果）
  static const String _rowCountJs = r'''
(function(){
  try {
    var d = window.frames['contentWindow'].document;
    var tbs = d.querySelectorAll('table.layui-table');
    var best = 0;
    for (var i=0;i<tbs.length;i++){
      var n = tbs[i].querySelectorAll('tr').length;
      if (n > best) best = n;
    }
    return String(best);
  } catch(e) { return '0'; }
})()
''';

  /// 总页数（没有分页就是 1）
  static const String _pageCountJs = r'''
(function(){
  try {
    var d = window.frames['contentWindow'].document;
    var as = d.querySelectorAll('.layui-laypage a');
    var max = 1;
    for (var i=0;i<as.length;i++){
      var n = parseInt(((as[i].textContent||'')+'').trim(), 10);
      if (!isNaN(n) && n > max) max = n;
    }
    return String(max);
  } catch(e) { return '1'; }
})()
''';

  /// 抓内容帧整页 HTML
  static const String _grabHtmlJs = r'''
(function(){
  try {
    return window.frames['contentWindow'].document.documentElement.outerHTML;
  } catch(e) { return ''; }
})()
''';

  /// 诊断用：列出所有 frame 里跟「成绩」有关的元素
  static const String _probeJs = r'''
(function(){
  var out = [];
  function walk(doc, depth){
    if(!doc || depth>4) return;
    try{
      var els = doc.querySelectorAll('a,span,div,td,li,button');
      for(var i=0;i<els.length;i++){
        var e = els[i];
        var t = (e.textContent||'').replace(/\s/g,'');
        if(!t || t.length>24) continue;
        if(t.indexOf('成绩')>=0 && out.length<30){
          out.push(e.tagName+'|'+t);
        }
      }
    }catch(e){}
    try{
      var fs = doc.querySelectorAll('iframe,frame');
      for(var i=0;i<fs.length;i++){
        var d=null; try{d=fs[i].contentDocument;}catch(e){}
        walk(d, depth+1);
      }
    }catch(e){}
  }
  walk(document, 0);
  return out.join(' ;; ');
})()
''';

  final ValueNotifier<DgutScrollInfo> _offset = ValueNotifier<DgutScrollInfo>(
    DgutScrollInfo.zero,
  );

  WebViewController? _web;
  List<DgutScore>? _scores;
  DateTime? _fetchedAt;
  String _status = '正在打开教务';
  String? _error;
  bool _fetching = false;
  bool _fromCache = false;

  /// 学期筛选；null = 全部
  String? _term;

  /// 必修/选修筛选
  _Nature _nature = _Nature.all;

  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  Future<void> _boot() async {
    final List<DgutScore> cached = await ScoreRepository.instance.load();
    final DateTime? at = await ScoreRepository.instance.lastFetchedAt();
    if (!mounted) return;
    if (cached.isNotEmpty) {
      setState(() {
        _scores = ScoreParser.mergeRetakes(cached);
        _fetchedAt = at;
        _fromCache = true;
      });
    }
    if (!_android) {
      setState(() => _status = '成绩读取在安卓版可用');
      return;
    }
    _startWeb();
  }

  void _startWeb() {
    final WebViewController c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (String url) => _fetch(),
          onWebResourceError: (WebResourceError e) {
            if (e.isForMainFrame != true) return;
            _fail('打不开教务：${e.description}');
          },
        ),
      )
      ..loadRequest(Uri.parse(_entry));
    setState(() {
      _web = c;
      _fetching = true;
      _error = null;
      _status = '正在打开教务';
    });
  }

  /// 执行 JS 拿字符串结果。
  ///
  /// **不要对结果做 replaceAll('"')**：`runJavaScriptReturningResult` 返回的
  /// 字符串已经是解码过的，再删双引号会把 HTML 里所有属性引号一起干掉，
  /// 解析必然失败（踩过）。
  Future<String> _js(String expr) async {
    final WebViewController? web = _web;
    if (web == null) return '';
    try {
      final Object r = await web.runJavaScriptReturningResult(expr);
      String s = (r is String ? r : r.toString()).trim();
      // 有的平台直接给解码后的字符串，有的给 JSON 字面量（带外层引号）。
      // 统一在这里剥一次，后面所有比较都不用再操心引号。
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

  /// 轮询等待某个 JS 条件成立
  Future<bool> _waitFor(
    String expr,
    bool Function(String) ok, {
    int tries = 24,
    Duration gap = const Duration(milliseconds: 500),
  }) async {
    for (int i = 0; i < tries; i++) {
      await Future<void>.delayed(gap);
      final String v = await _js(expr);
      if (ok(v)) return true;
    }
    return false;
  }

  /// "1:3" 表示内容帧就绪且有 3 张表
  bool _hasContent(String v) {
    final RegExpMatch? m = RegExp(r'1:(\d+)').firstMatch(v);
    if (m == null) return false;
    return (int.tryParse(m.group(1) ?? '0') ?? 0) > 0;
  }

  Future<void> _fetch() async {
    _setStatus('正在打开成绩页');

    // 1) 点侧边栏菜单
    final String hit = await _js(_clickMenuJs);
    if (!hit.contains('ok')) {
      final String probe = await _js(_probeJs);
      final String cur = (await _web?.currentUrl()) ?? '';
      _fail(
        '没找到成绩菜单（停在 $cur）\n${probe.substring(0, probe.length.clamp(0, 400))}',
      );
      return;
    }

    // 2) 等内容帧
    _setStatus('正在等成绩页加载');
    if (!await _waitFor(_hasContentJs, _hasContent)) {
      _fail('成绩页没加载出来');
      return;
    }

    // 3) 点查询
    _setStatus('正在查询成绩');
    final String q = await _js(_clickQueryJs);
    if (!q.contains('ok')) {
      _fail('成绩页里没找到「查询」按钮');
      return;
    }

    // 4) 等数据出来
    if (!await _waitFor(
      _rowCountJs,
      (String v) => (int.tryParse(v) ?? 0) > 1,
    )) {
      _fail('查询没出结果，可能是这学期还没成绩');
      return;
    }

    // 5) 逐页抓
    final int pages = (int.tryParse(await _js(_pageCountJs)) ?? 1).clamp(1, 30);
    final StringBuffer buf = StringBuffer();
    for (int n = 1; n <= pages; n++) {
      _setStatus('正在读取第 $n/$pages 页');
      if (n > 1) {
        await _js(_gotoPageJs(n));
        await Future<void>.delayed(const Duration(milliseconds: 2200));
      }
      buf
        ..write(await _js(_grabHtmlJs))
        ..write('\n<!--PAGE-->\n');
    }

    final String all = buf.toString();
    final List<DgutScore> list = ScoreParser.mergeRetakes(ScoreParser.parse(all));
    if (list.isEmpty) {
      _fail('没读到成绩（抓到  字符），页面结构可能变了');
      return;
    }
    await ScoreRepository.instance.save(list);
    if (!mounted) return;
    setState(() {
      _scores = list;
      _fetchedAt = DateTime.now();
      _fetching = false;
      _fromCache = false;
      _error = null;
      _status = '';
    });
  }

  static String _gotoPageJs(int n) =>
      '''
(function(){
  try {
    var d = window.frames['contentWindow'].document;
    var as = d.querySelectorAll('.layui-laypage a');
    for (var i=0;i<as.length;i++){
      var t = ((as[i].textContent||'')+'').trim();
      if (t === '$n'){ as[i].click(); return 'ok'; }
    }
    return '';
  } catch(e) { return ''; }
})()
''';

  void _setStatus(String s) {
    if (!mounted) return;
    setState(() => _status = s);
  }

  void _fail(String msg) {
    if (!mounted) return;
    setState(() {
      _error = msg;
      _fetching = false;
      _status = '';
    });
  }

  /// 借用正常的网页容器完成教务登录，回来后自动重抓
  Future<void> _openJwx() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const WebContainerPage(title: '教务系统', url: _entry),
      ),
    );
    if (mounted) _startWeb();
  }

  String _subtitle() {
    final DateTime? at = _fetchedAt;
    final String when = at == null
        ? '教务'
        : '${at.month}/${at.day} '
              '${at.hour.toString().padLeft(2, '0')}:'
              '${at.minute.toString().padLeft(2, '0')}';
    return _fromCache ? '上次读取 $when' : '更新于 $when';
  }

  /// 用得到的学期，新的在前
  List<String> get _terms {
    final List<String> out = <String>[];
    for (final DgutScore s in _scores ?? const <DgutScore>[]) {
      final String t = s.termLabel;
      if (!out.contains(t)) out.add(t);
    }
    out.sort((String a, String b) {
      final bool an = a.startsWith(RegExp(r'\d'));
      final bool bn = b.startsWith(RegExp(r'\d'));
      if (an != bn) return an ? -1 : 1;
      return b.compareTo(a);
    });
    return out;
  }

  /// 当前选中的学期；数据刷新后该学期没了就退回全部
  String? get _activeTerm {
    final String? t = _term;
    if (t == null) return null;
    return _terms.contains(t) ? t : null;
  }

  /// 学期 + 必修/选修两层筛选后的行
  List<DgutScore> get _visible {
    final String? term = _activeTerm;
    return <DgutScore>[
      for (final DgutScore s in _scores ?? const <DgutScore>[])
        if ((term == null || s.termLabel == term) &&
            (_nature == _Nature.all ||
                (_nature == _Nature.elective ? s.isElective : !s.isElective)))
          s,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final List<DgutScore> all = _scores ?? const <DgutScore>[];
    final List<DgutScore> rows = _visible;

    return Scaffold(
      backgroundColor: c.bg,
      body: DgutPageScaffold(
        eyebrow: _subtitle(),
        title: '成绩',
        offset: _offset,
        footerHeight: 120,
        onBack: () => Navigator.of(context).maybePop(),
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: DgutSpace.pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (_error != null) ...<Widget>[
                  _Notice(text: _error!, onRetry: _startWeb),
                  const SizedBox(height: DgutSpace.s2),
                  Center(
                    child: DgutButton(
                      label: '去登录教务',
                      variant: DgutButtonVariant.tinted,
                      onTap: _openJwx,
                    ),
                  ),
                ],
                if (all.isEmpty && _fetching)
                  _Notice(text: _status.isEmpty ? '正在读取' : _status),
                if (all.isEmpty && !_fetching && _error == null) ...<Widget>[
                  _Notice(text: _status.isEmpty ? '还没有成绩数据' : _status),
                  const SizedBox(height: DgutSpace.s2),
                  Center(
                    child: DgutButton(
                      label: '重新读取',
                      variant: DgutButtonVariant.tinted,
                      onTap: _startWeb,
                    ),
                  ),
                ],
                if (all.isNotEmpty) ...<Widget>[
                  if (_fetching)
                    _Notice(text: _status.isEmpty ? '正在更新' : _status),
                  _filters(),
                  _Summary(scores: rows),
                  ..._groups(rows),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 两排筛选档：学期一排、必修/选修一排
  Widget _filters() {
    return Padding(
      padding: const EdgeInsets.only(
        top: DgutSpace.s2,
        bottom: DgutSpace.s2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            spacing: DgutSpace.s1,
            runSpacing: DgutSpace.s1,
            children: <Widget>[
              _filter('全部', _activeTerm == null, () {
                setState(() => _term = null);
              }),
              for (final String t in _terms)
                _filter(t, _activeTerm == t, () {
                  setState(() => _term = t);
                }),
            ],
          ),
          const SizedBox(height: DgutSpace.s1),
          Wrap(
            spacing: DgutSpace.s1,
            runSpacing: DgutSpace.s1,
            children: <Widget>[
              for (final _Nature n in _Nature.values)
                _filter(n.label, _nature == n, () {
                  setState(() => _nature = n);
                }),
            ],
          ),
        ],
      ),
    );
  }

  /// 筛选档就是按钮的两档外观：选中蓝底、未选灰底，不另造控件
  Widget _filter(String label, bool on, VoidCallback onTap) => DgutButton(
    label: label,
    size: DgutButtonSize.sm,
    variant: on ? DgutButtonVariant.filled : DgutButtonVariant.gray,
    onTap: onTap,
  );

  /// 学期分组 → 学期内必修/选修两段
  List<Widget> _groups(List<DgutScore> rows) {
    if (rows.isEmpty) {
      return <Widget>[
        DgutStatLine(
          padding: const EdgeInsets.only(top: DgutSpace.s2),
          spans: <InlineSpan>[
            dgutPlain('${_activeTerm ?? '全部学期'}没有${_nature.label}成绩'),
          ],
        ),
      ];
    }

    final List<Widget> out = <Widget>[];
    for (final String term in _terms) {
      final List<DgutScore> inTerm = rows
          .where((DgutScore s) => s.termLabel == term)
          .toList(growable: false);
      if (inTerm.isEmpty) continue;
      out
        ..add(DgutGroupHead(title: term))
        ..add(_statLine(ScoreParser.summarize(inTerm)));
      for (final (String label, List<DgutScore> part) in _split(inTerm)) {
        if (part.isEmpty) continue;
        final ScoreSummary ps = ScoreParser.summarize(part);
        // 已经按必修/选修筛过时不再挂段标题：段里只剩一种，标题是废话
        if (_nature == _Nature.all) {
          out.add(
            DgutGroupHead(
              title: '$label ${part.length} 门'
                  '${ps.average == null ? '' : ' · 均分 ${_one(ps.average!)}'}',
            ),
          );
        }
        for (int i = 0; i < part.length; i++) {
          out.add(_ScoreRow(score: part[i], last: i == part.length - 1));
        }
      }
    }
    return out;
  }

  Widget _statLine(ScoreSummary s) => DgutStatLine(
    padding: EdgeInsets.zero,
    spans: <InlineSpan>[
      dgutStrong(context, '${s.count}'),
      dgutPlain(' 门'),
      if (s.average != null) ...<InlineSpan>[
        dgutPlain(' · 加权平均 '),
        dgutStrong(context, _one(s.average!)),
      ],
    ],
  );

  /// 学期内两段：必修在前；教务「课程属性」没填的按必修算
  List<(String, List<DgutScore>)> _split(List<DgutScore> term) {
    final List<DgutScore> required = <DgutScore>[];
    final List<DgutScore> elective = <DgutScore>[];
    for (final DgutScore s in term) {
      if (s.isElective) {
        elective.add(s);
      } else {
        required.add(s);
      }
    }
    return <(String, List<DgutScore>)>[('必修', required), ('选修', elective)];
  }

  static String _one(double v) => v.toStringAsFixed(1);
}

class _Summary extends StatelessWidget {
  const _Summary({required this.scores});

  final List<DgutScore> scores;

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final ScoreSummary sum = ScoreParser.summarize(scores);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: <Widget>[
        Text('${sum.count}', style: DgutType.title1.copyWith(color: c.ink)),
        const SizedBox(width: 6),
        Text('门', style: DgutType.caption1.copyWith(color: c.ink3)),
        if (sum.average != null) ...<Widget>[
          const SizedBox(width: DgutSpace.s2),
          Text(
            '加权平均 ${sum.average!.toStringAsFixed(1)}',
            style: DgutType.caption1.copyWith(color: c.ink2),
          ),
        ],
      ],
    );
  }
}

class _ScoreRow extends StatelessWidget {
  const _ScoreRow({required this.score, required this.last});

  final DgutScore score;

  /// 一段的最后一行不画分隔线：段与段之间已经隔着标题
  final bool last;

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final List<String> meta = <String>[
      if (score.credit.isNotEmpty) '${score.credit} 学分',
      if (score.examWay.isNotEmpty) score.examWay,
      if (score.examNature.isNotEmpty) score.examNature,
    ];

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: last
            ? null
            : Border(bottom: BorderSide(color: c.line, width: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  score.course,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: DgutType.body.copyWith(color: c.ink),
                ),
                if (meta.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    meta.join(' · '),
                    style: DgutType.caption1.copyWith(color: c.ink3),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: DgutSpace.s2),
          Text(
            score.score.isEmpty ? '—' : score.score,
            style: DgutType.title3.copyWith(
              color: score.isNumeric ? c.ink : c.ink2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// 必修/选修筛选档
enum _Nature {
  all('全部'),
  required('必修'),
  elective('选修');

  const _Nature(this.label);

  final String label;
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, this.onRetry});

  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    return Container(
      margin: const EdgeInsets.only(bottom: DgutSpace.s2),
      padding: const EdgeInsets.all(DgutSpace.s2),
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(DgutRadius.r2),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(text, style: DgutType.caption1.copyWith(color: c.ink2)),
          ),
          if (onRetry != null)
            DgutPressable(
              onTap: onRetry,
              child: Text(
                '重试',
                style: DgutType.caption1.copyWith(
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
