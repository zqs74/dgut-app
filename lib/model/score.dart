/// 教务成绩模型与解析。
///
/// 设计要点：**不写死列名**。教务的成绩表各学期列不完全一样
/// （「成绩」/「总成绩」、「学分」/「课程学分」、「考核方式」/「考试性质」），
/// 写死字段的结果是某学期突然全空。这里保留原始行、按候选列名取值，
/// 改版后最多某格变空，一眼看得出来。
library;

import '../services/html_table.dart';

class DgutScore {
  const DgutScore({required this.cells});

  /// 原始「表头名 → 值」
  final Map<String, String> cells;

  /// 按候选列名取值。
  ///
  /// **必须先精确匹配整列名，再退到包含匹配**。教务同时有「考试性质」和
  /// 「课程性质」两列，如果直接按包含关系找「性质」，会从「考试性质」里
  /// 捞出「重修一」当成课程性质。
  String pick(List<String> candidates) {
    for (final String key in candidates) {
      final String v = cells[key] ?? '';
      if (v.isNotEmpty) return v;
    }
    for (final String key in candidates) {
      for (final MapEntry<String, String> e in cells.entries) {
        if (e.key.contains(key) && e.value.isNotEmpty) return e.value;
      }
    }
    return '';
  }

  String get course => pick(<String>['课程名称', '课程名', '课程']);
  String get score => pick(<String>['总成绩', '最终成绩', '成绩']);
  String get credit => pick(<String>['学分']);
  String get point => pick(<String>['绩点', '学分绩']);

  /// 考核方式：考试 / 考查
  String get examWay => pick(<String>['考核方式', '考试方式']);

  /// 考试性质：正常考试 / 重修一 / 补考 …（这是「这次考试怎么来的」，
  /// 不是「怎么考的」，别跟 [examWay] 混）
  String get examNature => pick(<String>['考试性质']);

  /// 课程属性：必修 / 选修
  String get nature => pick(<String>['课程属性']);

  /// 课程性质（教务单独一列，多为「其他」等分类标签）
  String get category => pick(<String>['课程性质']);
  String get term => pick(<String>['开课学期', '学期']);

  /// 学期显示名。教务没填时照样能分组，不然空字符串会被当成一个学期
  String get termLabel => term.isEmpty ? '未标学期' : term;

  /// 课程编号：同一门课重修时学期不同、编号相同
  String get code => pick(<String>['课程编号', '课程代码']);

  /// 是不是选修。教务这一列只写必修/选修；没填按必修算
  /// （2026-12-03 实测的 51 门里没有空值，留着是防改版后整列消失）
  bool get isElective => nature.contains('选');

  /// 分数是否为数字（「优秀」「合格」这类不是）
  bool get isNumeric => double.tryParse(score) != null;

  /// 换算成百分制分数；非数字返回 null
  double? get numericScore => double.tryParse(score);

  /// 行内所有值拼起来，用于搜索
  String get searchText => cells.values.join(' ');
}

class ScoreParser {
  ScoreParser._();

  /// 从整页 HTML 解析成绩列表
  static List<DgutScore> parse(String html) {
    final List<Map<String, String>> rows = HtmlTable.parseAll(html);
    final List<DgutScore> out = <DgutScore>[];
    for (final Map<String, String> row in rows) {
      if (!HtmlTable.isDataRow(row)) continue;
      final DgutScore s = DgutScore(cells: row);
      // 没有课程名的行是表头残留或备注行
      if (s.course.isEmpty) continue;
      out.add(s);
    }
    return out;
  }

  /// 合并重修记录：同一学期同一门课只留一条最高分。
  ///
  /// 教务把「重修一 61」和「正常考试 53」当两行给出来，按学期分组后并排
  /// 看着像重复数据；分数高的那条才是最终认定的成绩。
  static List<DgutScore> mergeRetakes(List<DgutScore> scores) {
    final List<DgutScore> out = <DgutScore>[];
    final Map<String, int> seen = <String, int>{};
    for (final DgutScore s in scores) {
      final String key = '${s.termLabel}\u0000'
          '${s.code.isEmpty ? s.course : s.code}';
      final int? at = seen[key];
      if (at == null) {
        seen[key] = out.length;
        out.add(s);
        continue;
      }
      if (_betterThan(s, out[at])) out[at] = s;
    }
    return out;
  }

  /// 分数高的算认定成绩；分数一样（或都不是数字）时留带重修标记的那条
  static bool _betterThan(DgutScore a, DgutScore b) {
    final double? sa = a.numericScore;
    final double? sb = b.numericScore;
    if (sa != null && sb != null && sa != sb) return sa > sb;
    if (sa != null && sb == null) return true;
    if (sa == null && sb != null) return false;
    return a.examNature.contains('重修') && !b.examNature.contains('重修');
  }

  /// 简单统计：门数、加权平均分（只算数字成绩且有学分的）
  static ScoreSummary summarize(List<DgutScore> scores) {
    int count = scores.length;
    double weightSum = 0;
    double scoreWeight = 0;
    for (final DgutScore s in scores) {
      final double? sc = s.numericScore;
      final double? cr = double.tryParse(s.credit);
      if (sc == null) continue;
      final double w = (cr == null || cr <= 0) ? 1.0 : cr;
      weightSum += w;
      scoreWeight += sc * w;
    }
    return ScoreSummary(
      count: count,
      average: weightSum > 0 ? scoreWeight / weightSum : null,
    );
  }
}

class ScoreSummary {
  const ScoreSummary({required this.count, this.average});

  final int count;

  /// 学分加权平均分；没有可用成绩时为 null
  final double? average;
}
