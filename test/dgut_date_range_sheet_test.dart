import 'package:dgut_app/components/dgut_date_range_sheet.dart';
import 'package:dgut_app/theme/dgut_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 区间选择的交互钉住：第一下选开始、第二下选结束、
/// 点起止块能单独改某一端。之前这里的条件写错，第二下仍落在开始上。
///
/// 时间锚点一律取「今天所在的那一月」，不写死某年某月：面板打开时显示的是当月，
/// 早先把范围钉成 2026-11 后，跨到 12 月就整片失败（2026-12-03 实测挂 7 条）。
void main() {
  final DateTime today = DateTime.now();
  final int year = today.year;
  final int month = today.month;
  final int decade = (year ~/ 10) * 10;

  String code(int day) =>
      '$year-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

  /// 当月 1 号与当月最后一天。
  final DateTime monthFirst = DateTime(year, month, 1);
  final DateTime monthLast = DateTime(year, month + 1, 0);

  Future<void> openSheet(
    WidgetTester tester, {
    ValueChanged<DateTimeRange?>? onDone,
    DateTime? from,
    DateTime? to,
  }) async {
    // 手机尺寸（1080×2400 @3x）：默认 800×600 的测试窗口装不下整张日历
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildDgutTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: TextButton(
                onPressed: () async {
                  final DateTimeRange? r = await showDgutDateRangeSheet(
                    context,
                    first: from ?? monthFirst,
                    last: to ?? monthLast,
                  );
                  onDone?.call(r);
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  Future<void> tapDay(WidgetTester tester, String day) async {
    // 日历格子里只显示数字，取最后一个匹配（标题里没有单天数字）
    await tester.tap(find.text(day).last);
    await tester.pump();
  }

  testWidgets('第一次点日期选开始，第二次点选结束', (WidgetTester tester) async {
    await openSheet(tester);
    await tapDay(tester, '5');
    // 只有开始被定：开始行显示日期，结束仍是未选
    expect(find.text(code(5)), findsOneWidget);
    expect(find.text('未选'), findsOneWidget);

    await tapDay(tester, '18');
    expect(find.text(code(5)), findsOneWidget);
    expect(find.text(code(18)), findsOneWidget);
    expect(find.text('未选'), findsNothing);
  });

  testWidgets('两端定了以后再点日期，按新的一段重开', (WidgetTester tester) async {
    await openSheet(tester);
    await tapDay(tester, '5');
    await tapDay(tester, '18');
    await tapDay(tester, '25');
    expect(find.text(code(25)), findsOneWidget);
    expect(find.text(code(18)), findsNothing);
    expect(find.text('未选'), findsOneWidget);
  });

  testWidgets('点「结束」块后可以直接改结束日期', (WidgetTester tester) async {
    await openSheet(tester);
    await tapDay(tester, '5');
    await tapDay(tester, '18');
    await tester.tap(find.text('结束'));
    await tester.pump();
    await tapDay(tester, '28');
    expect(find.text(code(5)), findsOneWidget);
    expect(find.text(code(28)), findsOneWidget);
  });

  testWidgets('确定回传选中的区间', (WidgetTester tester) async {
    DateTimeRange? result;
    await openSheet(tester, onDone: (DateTimeRange? r) => result = r);
    await tapDay(tester, '5');
    await tapDay(tester, '18');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result?.start, DateTime(year, month, 5));
    expect(result?.end, DateTime(year, month, 18));
  });

  testWidgets('点标题先给月份面板，年不变', (WidgetTester tester) async {
    await openSheet(
      tester,
      from: DateTime(year - 2, 1, 1),
      to: DateTime(year + 2, 12, 31),
    );
    await tester.tap(find.text('$year 年 $month 月'));
    await tester.pumpAndSettle();
    // 12 个月都在，年份仍是当年（顶部单独一行）
    for (int m = 1; m <= 12; m++) {
      expect(find.text('$m 月'), findsOneWidget);
    }
    expect(find.text('$year'), findsOneWidget);
    expect(find.text('${year - 1}'), findsNothing);
    await tester.tap(find.text('3 月'));
    await tester.pumpAndSettle();
    expect(find.text('$year 年 3 月'), findsOneWidget);
    expect(find.text('3 月'), findsNothing);
  });

  testWidgets('月份面板里点年份才进年份网格，选完回到月份面板', (WidgetTester tester) async {
    await openSheet(
      tester,
      from: DateTime(year - 2, 1, 1),
      to: DateTime(year + 2, 12, 31),
    );
    await tester.tap(find.text('$year 年 $month 月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('$year'));
    await tester.pumpAndSettle();
    expect(find.text('$decade - ${decade + 9}'), findsOneWidget);
    expect(find.text('${year - 1}'), findsOneWidget);
    await tester.tap(find.text('${year - 1}'));
    await tester.pumpAndSettle();
    // 回到月份面板，年已换
    expect(find.text('12 月'), findsOneWidget);
    await tester.tap(find.text('6 月'));
    await tester.pumpAndSettle();
    expect(find.text('${year - 1} 年 6 月'), findsOneWidget);
  });

  testWidgets('超出可选范围的年份不可点', (WidgetTester tester) async {
    // 范围只给当年，所以「上一年」一定超范围；
    // 上一年与当年同在 $decade 那个十年网格里，点得到才谈得上"不可点"。
    await openSheet(
      tester,
      from: DateTime(year, 1, 1),
      to: DateTime(year + 1, 12, 31),
    );
    await tester.tap(find.text('$year 年 $month 月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('$year'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('${year - 1}'));
    await tester.pumpAndSettle();
    // 仍在年份面板（没被选中），十年网格还在
    expect(find.text('$decade - ${decade + 9}'), findsOneWidget);
  });
}
