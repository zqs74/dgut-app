import 'dart:async';

import 'package:flutter/material.dart';

import '../components/dgut_basics.dart';
import '../components/dgut_confirm_sheet.dart';
import '../components/dgut_page_scaffold.dart';
import '../components/dgut_timeline.dart';
import '../components/dgut_wip.dart';
import '../data/today.dart';
import '../model/hot_water_models.dart';
import '../pages/course_detail_page.dart';
import '../services/hot_water_service.dart';
import '../store/timetable_repository.dart';
import '../theme/dgut_tokens.dart';

/// 首页「今天」。
///
/// v0.11.0 起这里不再有写死的值：眉标（星期 / 第几周 / 时刻）、时间线、
/// 今天几节、本周概况全部来自 [TimetableRepository] 与 [buildToday]。
/// 之前那版把「周一 · 第 11 周 · 10:05」和「4 门课 · 18 节」直接写在 build 里，
/// 过了第 11 周就一直在说谎，而且看不出错在哪。
class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.offset, required this.onOpenTab});

  final ValueNotifier<DgutScrollInfo> offset;

  /// 切到别的 tab：0 首页 / 1 课表 / 2 服务 / 3 消息 / 4 我的
  final ValueChanged<int> onOpenTab;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  /// 首页显示的是「此刻」，要随钟走：分钟数、三态、今天还剩几节。
  /// 30 秒重建一次就够 —— 分钟级显示用不到秒，太频繁只是白重建整页。
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final TimetableRepository repo = TimetableRepository.instance;

    return ListenableBuilder(
      listenable: repo,
      builder: (BuildContext context, Widget? _) {
        final DateTime now = DateTime.now();
        final TodaySnapshot snap = buildToday(
          courses: repo.courses,
          calendar: repo.calendar,
          now: now,
        );

        return DgutPageScaffold(
          eyebrow: snap.eyebrow(now),
          title: snap.title,
          offset: widget.offset,
          footerHeight: 520,
          children: [
            DgutStatLine(
              padding: const EdgeInsets.fromLTRB(
                DgutSpace.pad,
                DgutSpace.s2,
                DgutSpace.pad,
                2,
              ),
              spans: _statSpans(context, snap),
            ),
            const SizedBox(height: DgutSpace.s1),
            if (snap.isEmptyDay)
              _EmptyDay(snap: snap, onTap: () => widget.onOpenTab(1))
            else
              DgutTimeline(
                items: <DgutTimelineItemData>[
                  for (final TodayClass item in snap.items)
                    DgutTimelineItemData(
                      time: item.startLabel,
                      title: item.course.name,
                      subtitle: item.subtitle,
                      state: switch (item.state) {
                        TodayState.past => DgutTimelineState.past,
                        TodayState.now => DgutTimelineState.now,
                        TodayState.todo => DgutTimelineState.todo,
                      },
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              CourseDetailPage(courseId: item.course.id),
                        ),
                      ),
                    ),
                ],
              ),
            // 本周概况：一行统计，不重复课程清单
            Padding(
              padding: const EdgeInsets.fromLTRB(
                DgutSpace.pad,
                DgutSpace.s1,
                DgutSpace.pad,
                0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DgutGroupHead(
                    title: '本周',
                    action: '查看课表 ›',
                    onAction: () => widget.onOpenTab(1),
                  ),
                  DgutLegend(snap.weekSummary),
                ],
              ),
            ),
            // 用水快捷区：课程之后、四格之前。开关阀与缴费都在本页完成，
            // 不用为了开个热水先切页（深夜洗澡那一下最忌多点两下）。
            _WaterQuickBlock(onGotoHotWater: () => widget.onOpenTab(3)),
            // 控件区：与内容用留白隔开（HIG: differentiate controls from content）
            Padding(
              padding: const EdgeInsets.fromLTRB(
                DgutSpace.pad,
                DgutSpace.s3,
                DgutSpace.pad,
                0,
              ),
              child: Row(
                children: [
                  // 莞工码 / 开热水是微信小程序，去处要等 F4 的微信引导页；
                  // 这两格暂时没有真去处，点下去仍无反应
                  _QuickItem(
                    icon: Icons.qr_code_2_rounded,
                    label: '莞工码',
                    color: c.greenInk,
                  ),
                  const SizedBox(width: 2),
                  _QuickItem(
                    icon: Icons.water_drop_outlined,
                    label: '开热水',
                    color: c.blueInk,
                    onTap: () => widget.onOpenTab(3),
                  ),
                  const SizedBox(width: 2),
                  _QuickItem(
                    icon: Icons.calendar_month_outlined,
                    label: '课表',
                    color: c.orangeInk,
                    onTap: () => widget.onOpenTab(1),
                  ),
                  const SizedBox(width: 2),
                  _QuickItem(
                    icon: Icons.pie_chart_outline_rounded,
                    label: '学分',
                    color: c.violetInk,
                    onTap: () => widget.onOpenTab(4),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 统计行
  ///
  /// 今天：`今天 4 节课 · 已过 2 · 还有 2`（「还有」含正在上的那节，
  /// 否则三个数加起来对不上当天节数）。
  /// 明天：`明天 3 节课 · 08:30–12:00` —— 明天的课还没上，
  /// 「已过 / 还有」没有意义，改成给起止时间。
  ///
  /// 这天没课时这里只说「今天 / 明天没有课」，**下一节交给下面那一行**：
  /// 两处都写一遍，同一句话会在同一屏出现两次。
  List<InlineSpan> _statSpans(BuildContext context, TodaySnapshot snap) {
    if (!snap.hasCourses) {
      return <InlineSpan>[dgutPlain('课表还没建')];
    }
    if (snap.isEmptyDay) {
      return <InlineSpan>[dgutPlain('${snap.title}没有课')];
    }
    if (snap.showingTomorrow) {
      return <InlineSpan>[
        dgutPlain('明天 '),
        dgutStrong(context, '${snap.items.length}'),
        dgutPlain(' 节课 · ${snap.daySpan}'),
      ];
    }
    return <InlineSpan>[
      dgutPlain('今天 '),
      dgutStrong(context, '${snap.items.length}'),
      dgutPlain(' 节课 · 已过 '),
      dgutStrong(context, '${snap.pastCount}'),
      dgutPlain(' · 还有 '),
      dgutStrong(context, '${snap.items.length - snap.pastCount}'),
    ];
  }
}

/// 视图日没课时的占位行。三种情况、三种出路，不能共用一句"暂无数据"：
/// 课表还没建 → 去建；今天没有课 → 等明天；明天也没有课 → 看下一节是哪天。
class _EmptyDay extends StatelessWidget {
  const _EmptyDay({required this.snap, required this.onTap});

  final TodaySnapshot snap;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final String? next = snap.nextSummary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: DgutSpace.pad),
      child: DgutRow(
        title: snap.hasCourses ? '${snap.title}没有课' : '课表还没建',
        subtitle: !snap.hasCourses
            ? '导入教务课表，或手动添加一门'
            : (next == null ? '这个学期都没有排课' : '下一节 $next'),
        showDivider: false,
        onTap: onTap,
      ),
    );
  }
}

/// 首页用水快捷区：状态一行 + 开/关阀 + 待缴缴费，全在本页完成。
///
/// 只在已连接时给动作按钮；没连接只留一个「去连接」，避免按下去没反应。
class _WaterQuickBlock extends StatefulWidget {
  const _WaterQuickBlock({required this.onGotoHotWater});

  final VoidCallback onGotoHotWater;

  @override
  State<_WaterQuickBlock> createState() => _WaterQuickBlockState();
}

class _WaterQuickBlockState extends State<_WaterQuickBlock> {
  HotWaterService get _service => HotWaterService.instance;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _service.addListener(_changed);
    // 已登录但还没拉过数据（比如冷启动直接进首页）：静默取一次
    if (_service.loggedIn && _service.snapshot == null) {
      unawaited(
        _service.refresh().then<void>((_) {}).catchError((Object _) {}),
      );
    }
    // 用水时长要随钟走
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _service.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _toggle() async {
    final HotWaterOrder? order = _service.snapshot?.activeOrder;
    final bool starting = order == null;
    final bool confirmed = await showDgutConfirmSheet(
      context,
      title: starting ? '开始用水' : '结束用水',
      message: starting ? '发起热水订单后，水控机确认出水才开始计费。' : '将结束当前订单并进入结算。',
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
      await _service.refresh().then<void>((_) {}).catchError((Object _) {});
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
          '将从校园卡扣除 ${_yuan(snapshot.unpaidFen)} 元，共 ${snapshot.bills.length} 笔待缴账单。',
      confirmLabel: '确认扣款',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await _service.payBills();
      await _service.refresh().then<void>((_) {}).catchError((Object _) {});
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

    final String headline = !connected
        ? '热水还没连接'
        : order == null
        ? '热水待机'
        : '正在用水 ${_elapsed(order.beginTime)}';
    final String hint = !connected
        ? '登录统一身份认证后可用'
        : order == null
        ? '开始用水后才会计费'
        : (order.waterVolume == null
              ? '用量结算后显示'
              : '已用 ${order.waterVolume!.toStringAsFixed(1)} L');

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DgutSpace.pad,
        DgutSpace.s3,
        DgutSpace.pad,
        0,
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(DgutSpace.s2, 14, DgutSpace.s2, 14),
        decoration: BoxDecoration(
          color: c.surface2,
          borderRadius: BorderRadius.circular(DgutRadius.r3),
          border: Border.all(color: c.line, width: 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: order == null ? c.ink4 : c.brand,
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    headline,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DgutType.body.copyWith(
                      color: c.ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(hint, style: DgutType.caption1.copyWith(color: c.ink3)),
              ],
            ),
            if (snapshot != null && snapshot.bills.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '待缴 ${_yuan(snapshot.unpaidFen)} 元 · ${snapshot.bills.length} 笔',
                      style: DgutType.footnote.copyWith(color: c.orangeInk),
                    ),
                  ),
                  DgutButton(
                    label: _service.payLocked ? '待核实' : '缴费',
                    size: DgutButtonSize.sm,
                    variant: DgutButtonVariant.tinted,
                    onTap: _service.writeBusy || _service.payLocked
                        ? null
                        : _pay,
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: DgutButton(
                    label: !connected
                        ? '去连接'
                        : order == null
                        ? '开始用水'
                        : '结束用水',
                    variant: !connected
                        ? DgutButtonVariant.gray
                        : order == null
                        ? DgutButtonVariant.filled
                        : DgutButtonVariant.danger,
                    size: DgutButtonSize.md,
                    block: true,
                    icon: Icon(
                      !connected
                          ? Icons.login_rounded
                          : order == null
                          ? Icons.water_drop_outlined
                          : Icons.stop_circle_outlined,
                      size: 18,
                    ),
                    onTap: !connected
                        ? widget.onGotoHotWater
                        : (_service.writeBusy ? null : _toggle),
                  ),
                ),
                const SizedBox(width: DgutSpace.s1),
                DgutButton(
                  label: '明细',
                  size: DgutButtonSize.md,
                  variant: DgutButtonVariant.gray,
                  onTap: widget.onGotoHotWater,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// `beginTime` → 「3 分」/「1 小时 04 分」；解析不出来就不显示时长
String _elapsed(String beginTime) {
  final DateTime? start = DateTime.tryParse(beginTime.replaceAll('/', '-'));
  if (start == null) return '';
  final Duration d = DateTime.now().difference(start);
  if (d.isNegative) return '';
  if (d.inMinutes < 1) return '不到 1 分';
  if (d.inHours < 1) return '${d.inMinutes} 分';
  return '${d.inHours} 小时 ${(d.inMinutes % 60).toString().padLeft(2, '0')} 分';
}

String _yuan(int fen) => (fen / 100).toStringAsFixed(2);

class _QuickItem extends StatelessWidget {
  const _QuickItem({
    required this.icon,
    required this.label,
    required this.color,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;

  /// 为空表示这一格还没有真去处：此时**不给按压反馈**，
  /// 免得按下去有反应、松手什么都不发生 —— 那比不能点更让人困惑
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final Widget body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
      child: Column(
        children: [
          Icon(icon, size: 24, color: color),
          const SizedBox(height: 9),
          Text(
            label,
            style: DgutType.caption1.copyWith(
              color: c.ink2,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );

    return Expanded(
      child: onTap == null
          ? body
          : DgutPressable(
              onTap: onTap,
              pressedScale: 0.94,
              pressedOpacity: 1,
              pressedFill: c.fill,
              radius: BorderRadius.circular(DgutRadius.r2),
              child: body,
            ),
    );
  }
}
