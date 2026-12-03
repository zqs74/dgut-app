import 'package:flutter/material.dart';

import '../components/dgut_basics.dart';
import '../components/dgut_date_range_sheet.dart';
import '../components/dgut_page_scaffold.dart';
import '../model/hot_water_models.dart';
import '../theme/dgut_tokens.dart';

/// 用水记录（二级页）：全部已结算订单 + 日期区间筛选。
///
/// 热水页只留最新三条，完整清单在这里；筛选按 `beginTime` 算，
/// 解析不出日期的记录只在「全部」里出现，不硬塞进某个区间。
class HotWaterHistoryPage extends StatefulWidget {
  const HotWaterHistoryPage({super.key, required this.records});

  final List<HotWaterOrder> records;

  @override
  State<HotWaterHistoryPage> createState() => _HotWaterHistoryPageState();
}

enum _Range {
  all('全部'),
  week('近 7 天'),
  month('近 30 天'),
  custom('自定义');

  const _Range(this.label);

  final String label;
}

class _HotWaterHistoryPageState extends State<HotWaterHistoryPage> {
  final ValueNotifier<DgutScrollInfo> _offset = ValueNotifier<DgutScrollInfo>(
    DgutScrollInfo.zero,
  );

  _Range _range = _Range.all;
  DateTimeRange? _custom;

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  DateTime? _date(HotWaterOrder o) =>
      DateTime.tryParse(o.beginTime.replaceAll('/', '-'));

  /// 当前筛选下的记录；区间判断用「开始时间落在区间内」
  List<HotWaterOrder> get _filtered {
    final DateTime now = DateTime.now();
    DateTime? from;
    DateTime? to;
    switch (_range) {
      case _Range.all:
        break;
      case _Range.week:
        from = now.subtract(const Duration(days: 7));
      case _Range.month:
        from = now.subtract(const Duration(days: 30));
      case _Range.custom:
        from = _custom?.start;
        to = _custom == null
            ? null
            : DateTime(
                _custom!.end.year,
                _custom!.end.month,
                _custom!.end.day,
                23,
                59,
                59,
              );
    }
    if (from == null) return widget.records;
    return widget.records
        .where((HotWaterOrder o) {
          final DateTime? d = _date(o);
          if (d == null) return false;
          if (d.isBefore(from!)) return false;
          if (to != null && d.isAfter(to)) return false;
          return true;
        })
        .toList(growable: false);
  }

  Future<void> _pick() async {
    final DateTimeRange? picked = await showDgutDateRangeSheet(
      context,
      initial: _custom,
      first: DateTime(DateTime.now().year - 2),
      last: DateTime.now(),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _custom = picked;
      _range = _Range.custom;
    });
  }

  Future<void> _onRange(_Range range) async {
    if (range == _Range.custom) {
      await _pick();
      return;
    }
    setState(() => _range = range);
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final List<HotWaterOrder> rows = _filtered;
    final double liters = rows.fold<double>(
      0,
      (double sum, HotWaterOrder o) => sum + (o.waterVolume ?? 0),
    );
    final int cents = rows.fold<int>(
      0,
      (int sum, HotWaterOrder o) => sum + (o.amountFen ?? 0),
    );

    // 二级页必须自己套 Scaffold：直接返回 DgutPageScaffold 会让 Text 失去
    // Material 祖先，真机上表现为满屏黄色下划线
    return Scaffold(
      backgroundColor: c.bg,
      body: DgutPageScaffold(
        eyebrow:
            '${rows.length} 条 · ${liters.toStringAsFixed(1)} L · ${(cents / 100).toStringAsFixed(2)} 元',
        title: '用水记录',
        offset: _offset,
        onBack: () => Navigator.of(context).maybePop(),
        footerHeight: 120,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DgutSpace.pad,
              DgutSpace.s2,
              DgutSpace.pad,
              0,
            ),
            child: Wrap(
              spacing: DgutSpace.s1,
              runSpacing: DgutSpace.s1,
              children: <Widget>[
                for (final _Range r in _Range.values)
                  DgutPressable(
                    onTap: () => _onRange(r),
                    pressedOpacity: 0.6,
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: r == _range ? c.blue : c.fill,
                        borderRadius: BorderRadius.circular(DgutRadius.full),
                      ),
                      child: Text(
                        r == _Range.custom && _custom != null
                            ? '${_md(_custom!.start)}–${_md(_custom!.end)}'
                            : r.label,
                        style: DgutType.footnote.copyWith(
                          color: r == _range ? Colors.white : c.ink2,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DgutSpace.pad,
              DgutSpace.s3,
              DgutSpace.pad,
              0,
            ),
            child: rows.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: DgutSpace.s4),
                    child: Text(
                      _range == _Range.all ? '还没有已结算的用水记录' : '这个区间没有记录',
                      style: DgutType.footnote.copyWith(color: c.ink3),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (final HotWaterOrder o in rows)
                        DgutRow(
                          title: o.beginTime.isEmpty ? '已结算订单' : o.beginTime,
                          subtitle: _subtitle(o),
                          value: o.amountYuan == null
                              ? ''
                              : '${o.amountYuan!.toStringAsFixed(2)} 元',
                          showChevron: false,
                          showDivider: o != rows.last,
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  /// 副标题：用量 + 时长（有结束时间才算）；两个都没有就说明以服务端为准
  String _subtitle(HotWaterOrder o) {
    final List<String> parts = <String>[];
    if (o.waterVolume != null) {
      parts.add('${o.waterVolume!.toStringAsFixed(1)} L');
    }
    return parts.isEmpty ? '用量以服务端结算记录为准' : parts.join(' · ');
  }

  static String _md(DateTime d) =>
      '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
