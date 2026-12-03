import 'package:flutter/material.dart';

import '../components/dgut_basics.dart';
import '../components/dgut_page_scaffold.dart';
import '../components/dgut_sheet.dart';
import '../model/credit.dart';
import '../services/credit_service.dart';
import '../store/credit_repository.dart';
import '../theme/dgut_tokens.dart';
import 'web_container_page.dart';

/// 学分中心：课外 / 知行 / 公选三段。
///
/// 课外学分按类别收起（类别多的页面直接铺开会一屏几十条），点类别看该类活动；
/// 知行与公选的条目直接列在本页，点条目看详情。
class CreditPage extends StatefulWidget {
  const CreditPage({super.key});

  @override
  State<CreditPage> createState() => _CreditPageState();
}

class _CreditPageState extends State<CreditPage> {
  final ValueNotifier<DgutScrollInfo> _offset = ValueNotifier<DgutScrollInfo>(
    DgutScrollInfo.zero,
  );

  DgutCreditBook? _book;
  String _status = '';
  String? _error;
  bool _fetching = false;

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
    final DgutCreditBook? cached = await CreditRepository.instance.load();
    if (!mounted) return;
    if (cached != null) setState(() => _book = cached);
    await _refresh();
  }

  Future<void> _refresh() async {
    if (_fetching) return;
    if (!CreditService.instance.available) {
      setState(() => _error = '学分只在安卓版可读');
      return;
    }
    setState(() {
      _fetching = true;
      _error = null;
      _status = '正在读取';
    });
    try {
      final DgutCreditBook next = await CreditService.instance.fetch(
        onStatus: (String s) {
          if (mounted) setState(() => _status = s);
        },
      );
      final DgutCreditBook merged = await CreditRepository.instance.save(
        next,
        previous: _book,
      );
      if (!mounted) return;
      setState(() {
        _book = merged;
        _fetching = false;
        _status = '';
        _error = merged.isEmpty ? '没读到，去原系统登录一次再回来' : null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _fetching = false;
        _status = '';
        _error = '读取失败';
      });
    }
  }

  Future<void> _openSource(DgutCreditKind kind) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            WebContainerPage(title: kind.title, url: kind.sourceUrl),
      ),
    );
    if (mounted) _refresh();
  }

  String get _eyebrow {
    final DateTime? at = _book?.fetchedAt;
    if (at == null) return '课外 · 知行 · 公选';
    final String when =
        '${at.month}/${at.day} '
        '${at.hour.toString().padLeft(2, '0')}:'
        '${at.minute.toString().padLeft(2, '0')}';
    return _fetching ? '更新中' : '更新于 $when';
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final DgutCreditBook? book = _book;

    return Scaffold(
      backgroundColor: c.bg,
      body: DgutPageScaffold(
        eyebrow: _eyebrow,
        title: '学分',
        offset: _offset,
        footerHeight: 120,
        onBack: () => Navigator.of(context).maybePop(),
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: DgutSpace.pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (_fetching) _Loading(text: _status),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: DgutSpace.s2),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            _error!,
                            style: DgutType.footnote.copyWith(color: c.ink2),
                          ),
                        ),
                        const SizedBox(width: DgutSpace.s2),
                        DgutButton(
                          label: '重试',
                          size: DgutButtonSize.sm,
                          variant: DgutButtonVariant.tinted,
                          onTap: _refresh,
                        ),
                      ],
                    ),
                  ),
                for (final DgutCreditKind kind in DgutCreditKind.values)
                  _section(kind, book?.of(kind)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(DgutCreditKind kind, DgutCreditSummary? s) {
    final DgutColors c = context.dg;
    final String? note = CreditService.instance.notes[kind.name];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        DgutGroupHead(
          title: kind.title,
          action: s == null ? '去登录 ›' : '原系统 ›',
          onAction: () => _openSource(kind),
        ),
        const SizedBox(height: 10),
        if (s == null)
          Row(
            children: <Widget>[
              Text('—', style: DgutType.title2.copyWith(color: c.ink3, height: 1)),
              const SizedBox(width: DgutSpace.s1),
              Expanded(
                child: Text(
                  note ?? '没读到',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DgutType.footnote.copyWith(color: c.ink3),
                ),
              ),
              DgutButton(
                label: '重试',
                size: DgutButtonSize.sm,
                variant: DgutButtonVariant.tinted,
                onTap: _refresh,
              ),
            ],
          )
        else ...<Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Text(
                s.earned.toStringAsFixed(1),
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -1.2,
                  height: 1.1,
                ).copyWith(color: c.ink),
              ),
              const SizedBox(width: 4),
              Text('分', style: DgutType.callout.copyWith(color: c.ink3)),
              const Spacer(),
              if (s.hasRequired)
                Text(
                  '要求 ${s.required.toStringAsFixed(1)} 分',
                  style: DgutType.footnote.copyWith(color: c.ink3),
                ),
            ],
          ),
          if (_statusLine(s).isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(_statusLine(s), style: DgutType.footnote.copyWith(color: c.ink2)),
          ],
          const SizedBox(height: DgutSpace.s2),
          if (kind == DgutCreditKind.extra)
            for (final DgutCreditCategory cat in _categories(kind, s))
              _catRow(c, cat, s)
          else
            for (final DgutCreditItem item in _orderItems(s.items))
              _itemRow(c, item, s),
        ],
        const SizedBox(height: DgutSpace.s4),
      ],
    );
  }

  /// 课外把同一类别的三个认定机构合起来算，避免 18 行
  List<DgutCreditCategory> _categories(
    DgutCreditKind kind,
    DgutCreditSummary s,
  ) {
    if (kind != DgutCreditKind.extra) return const <DgutCreditCategory>[];
    final Map<String, List<DgutCreditCategory>> byName =
        <String, List<DgutCreditCategory>>{};
    for (final DgutCreditCategory cat in s.categories) {
      byName.putIfAbsent(cat.name, () => <DgutCreditCategory>[]).add(cat);
    }
    final List<DgutCreditCategory> out = <DgutCreditCategory>[];
    byName.forEach((String name, List<DgutCreditCategory> list) {
      double earned = 0, required = 0;
      for (final DgutCreditCategory cat in list) {
        earned += cat.earned;
        required += cat.required;
      }
      out.add(
        DgutCreditCategory(
          group: '课外',
          name: name,
          earned: (earned * 10).roundToDouble() / 10,
          required: (required * 10).roundToDouble() / 10,
          state: required <= 0
              ? DgutCreditState.unknown
              : (earned >= required
                    ? DgutCreditState.reached
                    : DgutCreditState.short),
        ),
      );
    });
    return out;
  }

  String _statusLine(DgutCreditSummary s) {
    final List<String> parts = <String>[];
    if (s.hasRequired) {
      final double gap = s.required - s.earned;
      if (gap > 0) parts.add('还差 ${gap.toStringAsFixed(1)} 分');
    }
    if (s.pending > 0) parts.add('修读中 ${s.pending.toStringAsFixed(1)} 分');
    return parts.join(' · ');
  }

  Widget _catRow(DgutColors c, DgutCreditCategory cat, DgutCreditSummary s) {
    final Map<String, Color> palette = _palette(s);
    final String got = cat.earned.toStringAsFixed(1);
    final String need = cat.required.toStringAsFixed(1);
    final String value;
    if (cat.hasRequired) {
      final double? gap = cat.gap;
      value = gap == null
          ? '$got / $need 分'
          : '$got / $need 分 · 差 ${gap.toStringAsFixed(1)}';
    } else {
      value = '$got 分';
    }
    final List<DgutCreditItem> items = s.items
        .where((DgutCreditItem i) => i.group == cat.name)
        .toList();
    final Widget body = Container(
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line, width: 0.5)),
      ),
      child: Row(
        children: <Widget>[
          _dot(_colorOf(palette, cat.name)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(cat.name, style: DgutType.subhead.copyWith(color: c.ink)),
          ),
          Text(value, style: DgutType.subhead.copyWith(color: c.ink2)),
          if (items.isNotEmpty) ...<Widget>[
            const SizedBox(width: 2),
            Icon(Icons.chevron_right_rounded, size: 16, color: c.ink4),
          ],
        ],
      ),
    );
    if (items.isEmpty) return body;
    return DgutPressable(
      onTap: () => _openCategory(cat.name, items, _colorOf(palette, cat.name)),
      pressedOpacity: 0.7,
      child: body,
    );
  }

  Future<void> _openCategory(
    String name,
    List<DgutCreditItem> items,
    Color color,
  ) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => _CategoryPage(name: name, items: items, color: color),
      ),
    );
  }

  Widget _itemRow(DgutColors c, DgutCreditItem item, DgutCreditSummary s) {
    final Map<String, Color> palette = _palette(s);
    final bool reading = item.tag.contains('修读中') || item.tag == '进行中';
    final Widget body = Container(
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line, width: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: DgutType.subhead.copyWith(color: c.ink),
                ),
                const SizedBox(height: 3),
                Row(
                  children: <Widget>[
                    if (item.group.isNotEmpty) ...<Widget>[
                      _dot(_colorOf(palette, item.group)),
                      const SizedBox(width: 6),
                      Text(
                        item.group,
                        style: DgutType.caption1.copyWith(
                          color: _colorOf(palette, item.group),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (item.subtitle.isNotEmpty)
                        Text(
                          ' · ',
                          style: DgutType.caption1.copyWith(color: c.ink4),
                        ),
                    ],
                    Flexible(
                      child: Text(
                        item.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DgutType.caption1.copyWith(color: c.ink3),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: DgutSpace.s1),
          Text(
            reading ? item.tag : '${item.credit.toStringAsFixed(1)} 分',
            style: DgutType.subhead.copyWith(
              color: reading ? c.orangeInk : c.ink2,
              fontWeight: reading ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
          if (item.detail.isNotEmpty) ...<Widget>[
            const SizedBox(width: 2),
            Icon(Icons.chevron_right_rounded, size: 16, color: c.ink4),
          ],
        ],
      ),
    );
    if (item.detail.isEmpty) return body;
    return DgutPressable(
      onTap: () => showDgutSheet<void>(
        context,
        child: _ItemSheet(item: item),
      ),
      pressedOpacity: 0.7,
      child: body,
    );
  }

  /// 修读中 / 进行中的类别排前面
  List<DgutCreditItem> _orderItems(List<DgutCreditItem> all) {
    final List<DgutCreditItem> reading = all
        .where((DgutCreditItem i) => i.tag.contains('修读中'))
        .toList();
    final List<DgutCreditItem> rest = all
        .where((DgutCreditItem i) => !i.tag.contains('修读中'))
        .toList();
    return <DgutCreditItem>[...reading, ...rest];
  }

  Widget _dot(Color color) => Container(
    width: 7,
    height: 7,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );

  /// 类别配色按**出现顺序**分配，不用名字哈希 —— 哈希会让「知行课程」和
  /// 「知行活动」撞到相邻色系，看着像同一种颜色。
  Map<String, Color> _palette(DgutCreditSummary s) {
    final List<String> names = <String>[];
    for (final DgutCreditCategory c in s.categories) {
      if (!names.contains(c.name)) names.add(c.name);
    }
    for (final DgutCreditItem i in s.items) {
      if (i.group.isNotEmpty && !names.contains(i.group)) names.add(i.group);
    }
    return <String, Color>{
      for (int k = 0; k < names.length; k++)
        names[k]: _morandi[k % _morandi.length],
    };
  }

  Color _colorOf(Map<String, Color> palette, String name) =>
      palette[name] ?? _morandi[0];
}

/// 某一类别下的活动列表（目前只有课外学分会用到）
class _CategoryPage extends StatefulWidget {
  const _CategoryPage({
    required this.name,
    required this.items,
    required this.color,
  });

  final String name;
  final List<DgutCreditItem> items;
  final Color color;

  @override
  State<_CategoryPage> createState() => _CategoryPageState();
}

class _CategoryPageState extends State<_CategoryPage> {
  final ValueNotifier<DgutScrollInfo> _offset = ValueNotifier<DgutScrollInfo>(
    DgutScrollInfo.zero,
  );

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final Color tint = widget.color;

    return Scaffold(
      backgroundColor: c.bg,
      body: DgutPageScaffold(
        eyebrow: '${widget.items.length} 条',
        title: widget.name,
        offset: _offset,
        footerHeight: 80,
        onBack: () => Navigator.of(context).maybePop(),
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: DgutSpace.pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (final DgutCreditItem item in widget.items)
                  DgutPressable(
                    onTap: () => showDgutSheet<void>(
                      context,
                      child: _ItemSheet(item: item),
                    ),
                    pressedOpacity: 0.7,
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: c.line, width: 0.5),
                        ),
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: DgutType.subhead.copyWith(color: c.ink),
                            ),
                          ),
                          const SizedBox(width: DgutSpace.s2),
                          Text(
                            '${item.credit.toStringAsFixed(1)} 分',
                            style: DgutType.subhead.copyWith(color: c.ink2),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: tint,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 条目详情：标题 + 学分/状态 + 逐行字段
class _ItemSheet extends StatelessWidget {
  const _ItemSheet({required this.item});

  final DgutCreditItem item;

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          item.title,
          textAlign: TextAlign.center,
          style: DgutType.title3.copyWith(color: c.ink),
        ),
        const SizedBox(height: 6),
        Text(
          '${item.credit.toStringAsFixed(1)} 分 · ${item.tag}',
          textAlign: TextAlign.center,
          style: DgutType.footnote.copyWith(color: c.ink3),
        ),
        DgutKeyValue(
          rows: <(String, String)>[
            for (final MapEntry<String, String> e in item.detail.entries)
              (e.key, e.value),
          ],
        ),
        const SizedBox(height: DgutSpace.s3),
      ],
    );
  }
}

/// 读取中：一个小转圈 + 当前在读哪一处
class _Loading extends StatelessWidget {
  const _Loading({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: DgutSpace.s2),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 15,
            height: 15,
            child: CircularProgressIndicator(strokeWidth: 2, color: c.ink3),
          ),
          const SizedBox(width: 10),
          Text(text, style: DgutType.footnote.copyWith(color: c.ink2)),
        ],
      ),
    );
  }
}

/// 类别圆点的莫兰迪色：低饱和，明暗两套主题下都不刺眼
const List<Color> _morandi = <Color>[
  Color(0xFFA3B1A1),
  Color(0xFF9BA7B8),
  Color(0xFFBFAF9F),
  Color(0xFFA79FB2),
  Color(0xFFA2B2AD),
  Color(0xFFC0A6AA),
  Color(0xFFB8B49C),
  Color(0xFFB3A49C),
];
