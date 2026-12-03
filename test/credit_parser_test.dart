import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dgut_app/model/credit.dart';

/// 三个解析器都拿 2026-12-03 真抓的报文跑。
///
/// 报文来自探针目录 `.probe/credits/`：课外学分是 kwxf 两个接口的原文，
/// 知行学分是 zxs 的 `getEnrolCourseList`，公选课是教务通选课类别页经
/// 页面内 JS 归一化后的 JSON（`.probe/credits/xxwcqk-szklb.html` 同源）。
void main() {
  group('课外学分', () {
    final String person = _read('extra-person.json');
    final String list = _read('extra-list.json');

    test('汇总数与学校 tip 一致', () {
      final DgutCreditSummary? s = CreditParser.parseExtra(person);
      expect(s, isNotNull);
      // tip 原话：「已经成功修得课外实践活动项目学分41.3分」
      expect(s!.earned.toStringAsFixed(1), '41.3');
      expect(s.tip, contains('41.3'));
      expect(s.kind, DgutCreditKind.extra);
    });

    test('分类表是 3 个机构 × 6 个类别', () {
      final DgutCreditSummary s = CreditParser.parseExtra(person)!;
      expect(s.categories.length, 18);
      expect(
        s.categories.map((DgutCreditCategory c) => c.group).toSet(),
        <String>{'二级教学机构', '知行学院', '学校部门'},
      );
      // 特色体育在二级教学机构下是 0.2 / 0.5，未达标
      final DgutCreditCategory short = s.categories.firstWhere(
        (DgutCreditCategory c) => c.group == '二级教学机构' && c.name == '特色体育',
      );
      expect(short.earned, 0.2);
      expect(short.required, 0.5);
      expect(short.state, DgutCreditState.short);
      expect(short.gap, closeTo(0.3, 1e-9));
    });

    test('知行学分的标准值能取出来（给知行那节当要求）', () {
      final DgutCreditSummary s = CreditParser.parseExtra(person)!;
      expect(CreditParser.zhixingRequirement(s), 2.0);
    });

    test('明细能解析出条目', () {
      final List<DgutCreditItem> items = CreditParser.parseExtraItems(list);
      expect(items.length, 10); // fixture 是 pageSize=10 那一页
      expect(items.first.title, isNotEmpty);
      expect(items.first.credit, greaterThan(0));
    });
  });

  group('知行学分', () {
    final String raw = _read('zhixing-list.json');

    test('已获得 = 两门课各 1 分', () {
      final DgutCreditSummary? s = CreditParser.parseZhixing(
        raw,
        required: 2.0,
      );
      expect(s, isNotNull);
      expect(s!.earned.toStringAsFixed(1), '2.0');
      expect(s.required, 2.0);
      expect(s.ratio, closeTo(1.0, 1e-9));
      expect(s.items.length, 2);
      expect(s.items.where((DgutCreditItem i) => i.tag == 'A').length, 1);
    });

    test('没带要求值时不当成 0 进度条', () {
      final DgutCreditSummary s = CreditParser.parseZhixing(raw)!;
      expect(s.hasRequired, isFalse);
      expect(s.ratio, isNull);
    });
  });

  group('公选课学分', () {
    final String raw = _read('elective.json');

    test('合计行 = 已修 5.0 / 正修读 2.0', () {
      final DgutCreditSummary? s = CreditParser.parseElective(raw);
      expect(s, isNotNull);
      expect(s!.earned.toStringAsFixed(1), '5.0');
      expect(s.pending.toStringAsFixed(1), '2.0');
      // 教务没配应修，按学校口径补：毕业要求 6 分
      expect(s.required, 6);
      expect(s.ratio, closeTo(5 / 6, 1e-9));
    });

    test('二十个通识类别里只有四类有数，四门课都对上', () {
      final DgutCreditSummary s = CreditParser.parseElective(raw)!;
      // 教务那张表把 20 个类别全列出来，绝大多数 0/0/0
      expect(s.categories.length, 20);
      final List<DgutCreditCategory> live = s.categories
          .where((DgutCreditCategory c) => c.earned > 0 || c.pending > 0)
          .toList();
      expect(live.length, 4);
      // 每个类别上限 2 分
      expect(live.every((DgutCreditCategory c) => c.required == 2), isTrue);
      expect(
        live.map((DgutCreditCategory c) => c.name).toSet(),
        <String>{'通识(高阶)', '通识(认知)', '通识(协作)', '通识(应用)'},
      );
      expect(s.items.length, 4);
      final DgutCreditItem modern = s.items.firstWhere(
        (DgutCreditItem i) => i.title.contains('现代科技与人类未来'),
      );
      expect(modern.credit, 2.0);
      expect(modern.tag, '已修读');
    });

    test('空报文不崩', () {
      expect(CreditParser.parseElective('{}'), isNull);
      expect(CreditParser.parseExtra('not json'), isNull);
      expect(CreditParser.parseZhixing(''), isNull);
    });
  });

  group('整份快照', () {
    test('三类能原样存取', () {
      final DgutCreditBook book = DgutCreditBook(
        extra: CreditParser.parseExtra(_read('extra-person.json')),
        zhixing: CreditParser.parseZhixing(_read('zhixing-list.json')),
        elective: CreditParser.parseElective(_read('elective.json')),
        fetchedAt: DateTime(2026, 12, 3, 23, 20),
      );
      final DgutCreditBook back = DgutCreditBook.fromJson(
        jsonDecode(jsonEncode(book.toJson())) as Map<String, dynamic>,
      );
      expect(back.extra!.earned, book.extra!.earned);
      expect(back.zhixing!.items.length, book.zhixing!.items.length);
      expect(back.elective!.categories.length, 20);
      expect(back.fetchedAt, DateTime(2026, 12, 3, 23, 20));
      expect(back.isEmpty, isFalse);
    });
  });
}

String _read(String name) =>
    File('test/fixtures/$name').readAsStringSync();
