import 'package:flutter/material.dart';

import '../theme/dgut_motion.dart';
import '../theme/dgut_tokens.dart';
import 'dgut_basics.dart';
import 'dgut_sheet.dart';
import 'dgut_theme_sheet.dart';

/// 日期区间选择（DGUT 风格）。
///
/// 不用 `showDateRangePicker`：它是 Material 默认那套大日历，白底、英文
/// "Start Date – End Date"，圆角与字阶都跟本项目无关。
///
/// 交互按常见日历的范围选择来：
/// * 第一次点日期 → 定为**开始**，编辑端自动切到「结束」；
/// * 第二次点日期 → 定为**结束**；点在开始之前则改当新的开始；
/// * 想单独改某一端：点「开始」或「结束」块，块变蓝表示当前在改它。
Future<DateTimeRange?> showDgutDateRangeSheet(
  BuildContext context, {
  DateTimeRange? initial,
  DateTime? first,
  DateTime? last,
}) {
  return showDgutSheet<DateTimeRange>(
    context,
    child: _RangeSheet(
      initial: initial,
      first: first ?? DateTime(DateTime.now().year - 2),
      last: last ?? DateTime(DateTime.now().year + 1, 12, 31),
    ),
  );
}

enum _Edge { start, end }

/// 选择进度：待选开始 → 待选结束 → 两端已定（再点日期就重开一段）
enum _Phase { start, end, done }

/// 标题下方的快选层级：月份面板 →（点年份）年份面板
enum _Panel { none, months, years }

class _RangeSheet extends StatefulWidget {
  const _RangeSheet({
    required this.initial,
    required this.first,
    required this.last,
  });

  final DateTimeRange? initial;
  final DateTime first;
  final DateTime last;

  @override
  State<_RangeSheet> createState() => _RangeSheetState();
}

class _RangeSheetState extends State<_RangeSheet> {
  late DateTime _month;
  DateTime? _start;
  DateTime? _end;
  _Phase _phase = _Phase.start;
  _Edge _editing = _Edge.start;
  _Panel _panel = _Panel.none;

  @override
  void initState() {
    super.initState();
    final DateTime now = DateTime.now();
    _month = DateTime(now.year, now.month);
    final DateTimeRange? init = widget.initial;
    if (init != null) {
      _start = _dayOf(init.start);
      _end = _dayOf(init.end);
      _month = DateTime(init.start.year, init.start.month);
      _phase = _Phase.done;
      _editing = _Edge.end;
    }
  }

  static DateTime _dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

  /// 点日期，按当前进度落到开始或结束：
  /// * 待选开始 → 定为开始，转入待选结束；
  /// * 待选结束 → 定为结束；点在开始之前就改当新的开始，仍待选结束；
  /// * 两端已定 → 以这一天重开一段，转入待选结束。
  void _tapDay(DateTime day) {
    setState(() {
      switch (_phase) {
        case _Phase.start:
          _start = day;
          if (_end != null && _end!.isBefore(day)) _end = day;
          _editing = _Edge.end;
          _phase = _end == null ? _Phase.end : _Phase.done;
        case _Phase.end:
          if (_start != null && day.isBefore(_start!)) {
            _start = day;
            _end = null;
          } else {
            _end = day;
            _phase = _Phase.done;
            _editing = _Edge.end;
          }
        case _Phase.done:
          _start = day;
          _end = null;
          _phase = _Phase.end;
          _editing = _Edge.end;
      }
    });
  }

  /// 点起止块：明确"接下来要改哪一端"，块变蓝
  void _editEdge(_Edge edge) {
    setState(() {
      _editing = edge;
      if (edge == _Edge.start) {
        _phase = _Phase.start;
      } else {
        _phase = _Phase.end;
      }
    });
  }

  void _shift(int months) {
    setState(() => _month = DateTime(_month.year, _month.month + months));
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;

    // 小屏上整张日历放不下，允许滑动；正常情况下内容只有一屏高
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text('选择区间', style: DgutType.title3.copyWith(color: c.ink)),
              const Spacer(),
              DgutSheetClose(onTap: () => Navigator.of(context).pop()),
            ],
          ),
          const SizedBox(height: DgutSpace.s2),
          Row(
            children: <Widget>[
              Expanded(
                child: _edge(label: '开始', value: _start, edge: _Edge.start),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: DgutSpace.s1),
                child: Text('—', style: DgutType.body.copyWith(color: c.ink4)),
              ),
              Expanded(
                child: _edge(label: '结束', value: _end, edge: _Edge.end),
              ),
            ],
          ),
          const SizedBox(height: DgutSpace.s3),
          _titleRow(c),
          // 面板展开收起走高度过渡，内容切换淡入淡出，点一下不会"瞬间换屏"
          AnimatedSize(
            duration: DgutMotion.exit,
            curve: DgutMotion.easeOutCubic,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: DgutMotion.contact,
              switchInCurve: DgutMotion.easeOutCubic,
              switchOutCurve: Curves.easeOut,
              layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
                alignment: Alignment.topCenter,
                children: <Widget>[...previous, ?current],
              ),
              child: KeyedSubtree(
                key: ValueKey<_Panel>(_panel),
                child: _panel == _Panel.months
                    ? _monthsPanel(c)
                    : _panel == _Panel.years
                    ? _yearsPanel(c)
                    : _calendarBlock(c),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 标题行随层级变化，只有一个（不叠两层）：
  /// 收起 →「2026 年 11 月」，点它进月份面板；
  /// 月份面板 →「2026」，点它进年份面板；
  /// 年份面板 →「2020 - 2029」，点它收起回日历。
  Widget _titleRow(DgutColors c) {
    final int decadeStart = (_month.year ~/ 10) * 10;
    final String label;
    final IconData leftIcon;
    final IconData rightIcon;
    final VoidCallback onLeft;
    final VoidCallback onRight;
    final VoidCallback onTap;

    switch (_panel) {
      case _Panel.none:
        label = '${_month.year} 年 ${_month.month} 月';
        leftIcon = Icons.chevron_left_rounded;
        rightIcon = Icons.chevron_right_rounded;
        onLeft = () => _shift(-1);
        onRight = () => _shift(1);
        onTap = () => setState(() => _panel = _Panel.months);
      case _Panel.months:
        label = '${_month.year}';
        leftIcon = Icons.chevron_left_rounded;
        rightIcon = Icons.chevron_right_rounded;
        onLeft = () =>
            setState(() => _month = DateTime(_month.year - 1, _month.month));
        onRight = () =>
            setState(() => _month = DateTime(_month.year + 1, _month.month));
        onTap = () => setState(() => _panel = _Panel.years);
      case _Panel.years:
        label = '$decadeStart - ${decadeStart + 9}';
        leftIcon = Icons.keyboard_double_arrow_left_rounded;
        rightIcon = Icons.keyboard_double_arrow_right_rounded;
        onLeft = () =>
            setState(() => _month = DateTime(decadeStart - 10, _month.month));
        onRight = () =>
            setState(() => _month = DateTime(decadeStart + 10, _month.month));
        onTap = () => setState(() => _panel = _Panel.none);
    }

    return Row(
      children: <Widget>[
        _arrow(leftIcon, onLeft),
        Expanded(
          child: DgutPressable(
            onTap: onTap,
            pressedOpacity: 0.6,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  label,
                  style: DgutType.body.copyWith(
                    color: c.ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  _panel == _Panel.years
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 18,
                  color: c.ink3,
                ),
              ],
            ),
          ),
        ),
        _arrow(rightIcon, onRight),
      ],
    );
  }

  /// 默认视图：星期表头 + 月历 + 底部按钮
  Widget _calendarBlock(DgutColors c) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            for (final String w in <String>['一', '二', '三', '四', '五', '六', '日'])
              Expanded(
                child: Text(
                  w,
                  textAlign: TextAlign.center,
                  style: DgutType.caption1.copyWith(color: c.ink4),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        _calendar(c),
        const SizedBox(height: DgutSpace.s3),
        Row(
          children: <Widget>[
            Expanded(
              child: DgutButton(
                label: '取消',
                variant: DgutButtonVariant.gray,
                block: true,
                onTap: () => Navigator.of(context).pop(),
              ),
            ),
            const SizedBox(width: DgutSpace.s2),
            Expanded(
              child: DgutButton(
                label: '确定',
                variant: DgutButtonVariant.filled,
                block: true,
                onTap: _start == null
                    ? null
                    : () => Navigator.of(context).pop(
                        DateTimeRange(start: _start!, end: _end ?? _start!),
                      ),
              ),
            ),
          ],
        ),
        const SizedBox(height: DgutSpace.s1),
      ],
    );
  }

  /// 月份面板：标题行已经是「2026」，这里只放 12 个月。
  Widget _monthsPanel(DgutColors c) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: DgutSpace.s1),
        for (int row = 0; row < 3; row++)
          Row(
            children: <Widget>[
              for (int i = 0; i < 4; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: _monthCell(c, row * 4 + i + 1),
                  ),
                ),
            ],
          ),
        const SizedBox(height: DgutSpace.s2),
      ],
    );
  }

  Widget _monthCell(DgutColors c, int month) {
    final bool on = month == _month.month;
    return DgutPressable(
      onTap: () => setState(() {
        _month = DateTime(_month.year, month);
        _panel = _Panel.none;
      }),
      pressedOpacity: 0.7,
      child: AnimatedContainer(
        duration: DgutMotion.contact,
        curve: Curves.easeOut,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? c.blue.withValues(alpha: 0.14) : c.fill,
          borderRadius: BorderRadius.circular(DgutRadius.r2),
        ),
        child: Text(
          '$month 月',
          style: DgutType.footnote.copyWith(
            color: on ? c.blueInk : c.ink2,
            fontWeight: on ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  /// 年份面板：标题行已经是「2020 - 2029」，这里只放 10 年。
  Widget _yearsPanel(DgutColors c) {
    final int decadeStart = (_month.year ~/ 10) * 10;
    final int minYear = widget.first.year;
    final int maxYear = widget.last.year;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: DgutSpace.s1),
        for (int row = 0; row < 3; row++)
          Row(
            children: <Widget>[
              for (int i = 0; i < 4; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: _yearCell(
                      c,
                      decadeStart + row * 4 + i,
                      minYear,
                      maxYear,
                    ),
                  ),
                ),
            ],
          ),
        const SizedBox(height: DgutSpace.s2),
      ],
    );
  }

  Widget _yearCell(DgutColors c, int year, int minYear, int maxYear) {
    final bool enabled = year >= minYear && year <= maxYear;
    final bool on = year == _month.year;
    return DgutPressable(
      onTap: enabled
          ? () => setState(() {
              _month = DateTime(year, _month.month);
              _panel = _Panel.months;
            })
          : null,
      pressedOpacity: 0.7,
      child: AnimatedContainer(
        duration: DgutMotion.contact,
        curve: Curves.easeOut,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? c.blue.withValues(alpha: 0.14) : c.fill,
          borderRadius: BorderRadius.circular(DgutRadius.r2),
        ),
        child: Text(
          '$year',
          style: DgutType.footnote.copyWith(
            color: !enabled ? c.ink4 : (on ? c.blueInk : c.ink2),
            fontWeight: on ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  /// 起止块：点一下＝接下来改它（当前编辑端为蓝底白字）
  Widget _edge({
    required String label,
    required DateTime? value,
    required _Edge edge,
  }) {
    final DgutColors c = context.dg;
    final bool on = _editing == edge;
    return DgutPressable(
      onTap: () => _editEdge(edge),
      pressedOpacity: 0.8,
      child: AnimatedContainer(
        duration: DgutMotion.contact,
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: on ? c.blue : c.fill,
          borderRadius: BorderRadius.circular(DgutRadius.r2),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              label,
              style: DgutType.caption2.copyWith(
                color: on ? Colors.white.withValues(alpha: 0.8) : c.ink3,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              value == null
                  ? '未选'
                  : '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}',
              style: DgutType.body.copyWith(
                color: on ? Colors.white : (value == null ? c.ink3 : c.ink),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _arrow(IconData icon, VoidCallback onTap) {
    final DgutColors c = context.dg;
    return DgutPressable(
      onTap: onTap,
      pressedOpacity: 0.5,
      child: SizedBox(
        width: 40,
        height: 40,
        child: Icon(icon, size: 22, color: c.ink2),
      ),
    );
  }

  /// 月份网格：按周分行，行内日期**连成一条色带**——
  /// 区间两端用实心蓝圆角，中间用浅蓝并彼此相接，行首/行尾才收圆角。
  /// 用 GridView 会把每天切成独立方块，接不起来，所以这里手排 7 列。
  Widget _calendar(DgutColors c) {
    final DateTime firstDay = DateTime(_month.year, _month.month, 1);
    final int leading = (firstDay.weekday + 6) % 7;
    final int days = DateTime(_month.year, _month.month + 1, 0).day;
    final int total = leading + days;
    final int rows = (total / 7).ceil();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (int r = 0; r < rows; r++)
          Row(
            children: <Widget>[
              for (int col = 0; col < 7; col++)
                Expanded(child: _cell(c, r * 7 + col - leading + 1, days, col)),
            ],
          ),
      ],
    );
  }

  /// 一个格子。`day` 越界（1..days 之外）就画空白占位。
  Widget _cell(DgutColors c, int day, int days, int col) {
    if (day < 1 || day > days) return const SizedBox(height: 44);
    final DateTime date = DateTime(_month.year, _month.month, day);
    final bool disabled =
        date.isBefore(_dayOf(widget.first)) ||
        date.isAfter(_dayOf(widget.last));
    if (disabled) {
      return SizedBox(
        height: 44,
        child: Center(
          child: Text('$day', style: DgutType.footnote.copyWith(color: c.ink4)),
        ),
      );
    }

    final bool isStart = _start != null && date == _start;
    final bool isEnd = _end != null && date == _end;
    final bool inRange =
        _start != null &&
        _end != null &&
        date.isAfter(_start!) &&
        date.isBefore(_end!);
    final bool band = isStart || isEnd || inRange;

    // 行内相接：只有行首、区间起点收左圆角；行尾、区间终点收右圆角
    final double full = DgutRadius.full;
    final BorderRadius radius = BorderRadius.horizontal(
      left: Radius.circular(band && (col == 0 || isStart) ? full : 0),
      right: Radius.circular(band && (col == 6 || isEnd) ? full : 0),
    );

    return DgutPressable(
      onTap: () => _tapDay(date),
      pressedOpacity: 0.6,
      child: AnimatedContainer(
        duration: DgutMotion.contact,
        curve: Curves.easeOut,
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: !band
              ? Colors.transparent
              : (isStart || isEnd ? c.blue : c.blue.withValues(alpha: 0.16)),
          borderRadius: radius,
        ),
        child: Text(
          '$day',
          style: DgutType.footnote.copyWith(
            color: isStart || isEnd
                ? Colors.white
                : (inRange ? c.blueInk : c.ink),
            fontWeight: isStart || isEnd ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
