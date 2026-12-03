/// 三类学分的模型与解析。
///
/// 三处来源口径完全不同，**不能加成一个数字**：
///
/// * 课外学分（kwxf）：3 个认定机构 × 6 个类别，每格带「已得 / 要求 / 差额 / 状态」；
///   学校还在 `tip` 里直接给了一句人话汇总，优先用那句，不自算。
/// * 知行学分（zxs）：知行课程「获得学分」之和；**要求值来自 kwxf 的「知行学分」标准**
///   （0.0 表示学校没配那条标准，就不要画进度条）。
/// * 公选课学分（教务「学业完成情况 → 通选课类别」）：按通识类别汇总的
///   「应修 / 已修 / 正修读」。实测应修全是 0.0 —— 学校没配，所以只报已修与正修读。
///
/// 字段一律存原始两份：分类表给「我的」页三条进度，明细表给学分中心页的列表。
library;

import 'dart:convert';

/// 数字统一保留一位小数：学校的原始值就是一位（41.3、2.0），
/// 不补成 41.30，也不截成 41
String _n(double v) => v.toStringAsFixed(1);

/// 三类学分。`required` 为 0 的场合统一当「学校未配置要求」，不画进度、不算差额。
enum DgutCreditKind { extra, zhixing, elective }

extension DgutCreditKindLabel on DgutCreditKind {
  String get title => switch (this) {
    DgutCreditKind.extra => '课外学分',
    DgutCreditKind.zhixing => '知行学分',
    DgutCreditKind.elective => '公选课学分',
  };

  /// 「我的」页三条进度的短名
  String get short => switch (this) {
    DgutCreditKind.extra => '课外',
    DgutCreditKind.zhixing => '知行',
    DgutCreditKind.elective => '公选',
  };

  /// 学分原点，用于「去原系统」
  String get sourceUrl => switch (this) {
    DgutCreditKind.extra => 'https://kwxf.dgut.edu.cn/pc/credits/creditList',
    DgutCreditKind.zhixing => 'https://zxs.dgut.edu.cn/pc/myCourseList',
    DgutCreditKind.elective => 'https://jwx.dgut.edu.cn/framework/xsMainV.htmlx',
  };
}

/// kwxf 的 `state`：实测 0 达标、1 未达、2 超额。教务那边没有这个字段，用 [unknown]。
enum DgutCreditState { reached, short, over, unknown }

/// 一格分类：`group` 是认定机构 / 课程性质这类上层分组，`name` 是具体类别。
class DgutCreditCategory {
  const DgutCreditCategory({
    required this.group,
    required this.name,
    required this.earned,
    this.required = 0,
    this.pending = 0,
    this.state = DgutCreditState.unknown,
  });

  final String group;
  final String name;
  final double earned;

  /// 要求学分；0 表示学校未配置
  final double required;

  /// 正修读学分（只有教务那张表有）
  final double pending;

  final DgutCreditState state;

  bool get hasRequired => required > 0;

  /// 进度 0..1；没有要求时返回 null（调用方不画条）
  double? get ratio => hasRequired ? (earned / required).clamp(0.0, 1.0) : null;

  /// 还差多少；已达标或没配要求时为 null
  double? get gap {
    if (!hasRequired || earned >= required) return null;
    return required - earned;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'group': group,
    'name': name,
    'earned': earned,
    'required': required,
    'pending': pending,
    'state': state.name,
  };

  factory DgutCreditCategory.fromJson(Map<String, dynamic> j) {
    double d(String k) => (j[k] as num?)?.toDouble() ?? 0;
    return DgutCreditCategory(
      group: (j['group'] as String?) ?? '',
      name: (j['name'] as String?) ?? '',
      earned: d('earned'),
      required: d('required'),
      pending: d('pending'),
      state: DgutCreditState.values.firstWhere(
        (DgutCreditState s) => s.name == j['state'],
        orElse: () => DgutCreditState.unknown,
      ),
    );
  }
}

/// 一条明细（一场活动 / 一门公选课）。**只用来展示，不参与统计** ——
/// 统计一律用源头给的汇总数，避免明细条数与学校口径不一致时对数不上。
class DgutCreditItem {
  const DgutCreditItem({
    required this.title,
    required this.credit,
    this.group = '',
    this.subtitle = '',
    this.tag = '',
    this.id,
    this.tappable = false,
    this.detail = const <String, String>{},
  });

  final String title;
  final double credit;
  final String group;
  final String subtitle;
  final String tag;

  /// 知行活动的 actId：有值说明这一条能点开看详情
  final int? id;
  final bool tappable;

  /// 点开浮层时逐行显示的字段（顺序即显示顺序）
  final Map<String, String> detail;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'title': title,
    'credit': credit,
    'group': group,
    'subtitle': subtitle,
    'tag': tag,
    'id': id,
    'tappable': tappable,
    'detail': detail,
  };

  factory DgutCreditItem.fromJson(Map<String, dynamic> j) => DgutCreditItem(
    title: (j['title'] as String?) ?? '',
    credit: (j['credit'] as num?)?.toDouble() ?? 0,
    group: (j['group'] as String?) ?? '',
    subtitle: (j['subtitle'] as String?) ?? '',
    tag: (j['tag'] as String?) ?? '',
    id: (j['id'] as num?)?.toInt(),
    tappable: (j['tappable'] as bool?) ?? false,
    detail: <String, String>{
      for (final MapEntry<String, dynamic> e
          in (j['detail'] as Map<String, dynamic>? ?? const <String, dynamic>{})
              .entries)
        if (e.value is String) e.key: e.value as String,
    },
  );
}

/// 一类学分的完整快照
class DgutCreditSummary {
  const DgutCreditSummary({
    required this.kind,
    required this.earned,
    required this.required,
    required this.pending,
    required this.tip,
    required this.categories,
    required this.items,
  });

  final DgutCreditKind kind;
  final double earned;
  final double required;
  final double pending;

  /// 学校原话（只有课外学分有）。空串表示这处没有汇总句
  final String tip;

  final List<DgutCreditCategory> categories;
  final List<DgutCreditItem> items;

  bool get hasRequired => required > 0;

  double? get ratio => hasRequired ? (earned / required).clamp(0.0, 1.0) : null;

  /// 进度条右侧的文案：有要求写「已得 / 要求」，没要求只写已得（另附正修读）
  String get meterValue {
    final String base = hasRequired
        ? '${_n(earned)} / ${_n(required)}'
        : _n(earned);
    if (pending > 0) return '$base · 在读 ${_n(pending)}';
    return base;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': kind.name,
    'earned': earned,
    'required': required,
    'pending': pending,
    'tip': tip,
    'categories': <Map<String, dynamic>>[
      for (final DgutCreditCategory c in categories) c.toJson(),
    ],
    'items': <Map<String, dynamic>>[
      for (final DgutCreditItem i in items) i.toJson(),
    ],
  };

  factory DgutCreditSummary.fromJson(Map<String, dynamic> j) {
    double d(String k) => (j[k] as num?)?.toDouble() ?? 0;
    return DgutCreditSummary(
      kind: DgutCreditKind.values.firstWhere(
        (DgutCreditKind k) => k.name == j['kind'],
        orElse: () => DgutCreditKind.extra,
      ),
      earned: d('earned'),
      required: d('required'),
      pending: d('pending'),
      tip: (j['tip'] as String?) ?? '',
      categories: <DgutCreditCategory>[
        for (final dynamic e in (j['categories'] as List<dynamic>? ?? const <dynamic>[]))
          if (e is Map<String, dynamic>) DgutCreditCategory.fromJson(e),
      ],
      items: <DgutCreditItem>[
        for (final dynamic e in (j['items'] as List<dynamic>? ?? const <dynamic>[]))
          if (e is Map<String, dynamic>) DgutCreditItem.fromJson(e),
      ],
    );
  }
}

/// 三类学分一起存的一份快照
class DgutCreditBook {
  const DgutCreditBook({
    required this.extra,
    required this.zhixing,
    required this.elective,
    required this.fetchedAt,
  });

  /// 三处各自可能取失败：失败的那一类留 null，其余照常显示
  final DgutCreditSummary? extra;
  final DgutCreditSummary? zhixing;
  final DgutCreditSummary? elective;

  final DateTime fetchedAt;

  bool get isEmpty => extra == null && zhixing == null && elective == null;

  DgutCreditSummary? of(DgutCreditKind kind) => switch (kind) {
    DgutCreditKind.extra => extra,
    DgutCreditKind.zhixing => zhixing,
    DgutCreditKind.elective => elective,
  };

  Map<String, dynamic> toJson() => <String, dynamic>{
    'extra': extra?.toJson(),
    'zhixing': zhixing?.toJson(),
    'elective': elective?.toJson(),
    'fetchedAt': fetchedAt.toIso8601String(),
  };

  factory DgutCreditBook.fromJson(Map<String, dynamic> j) {
    DgutCreditSummary? one(String k) {
      final dynamic v = j[k];
      return v is Map<String, dynamic> ? DgutCreditSummary.fromJson(v) : null;
    }

    return DgutCreditBook(
      extra: one('extra'),
      zhixing: one('zhixing'),
      elective: one('elective'),
      fetchedAt:
          DateTime.tryParse((j['fetchedAt'] as String?) ?? '') ??
          DateTime.now(),
    );
  }
}

/// 把三个站返回的原始串解析成模型。
///
/// 派生规矩：**汇总数只认源头给的数**。kwxf 用 `tip` 那句话 + `credit` 格子，
/// 教务用「合计」行，知行用行的和 —— 不去交叉验算，算出来的数跟学校对不上
/// 只会让人怀疑 App 编数据。
/// 公选课毕业要求，以及每个通识类别的计分上限。学校在教务里两张表都留空，
/// 这两个数是学校口径（不是 App 算的）。
const double _electiveRequired = 6;
const double _electiveCap = 2;

class CreditParser {
  CreditParser._();


  /// 课外学分：`/kewaishijian/credit/list/person` 的 `data` 段
  static DgutCreditSummary? parseExtra(String raw) {
    final Map<String, dynamic>? j = _jsonObject(raw);
    if (j == null) return null;
    final Map<String, dynamic>? data = j['data'] is Map<String, dynamic>
        ? j['data'] as Map<String, dynamic>
        : null;
    if (data == null) return null;

    final List<DgutCreditCategory> cats = <DgutCreditCategory>[];
    for (final dynamic g in (data['cdv'] as List<dynamic>? ?? const <dynamic>[])) {
      if (g is! Map<String, dynamic>) continue;
      final String group = (g['title1'] as String?) ?? '';
      for (final dynamic e in (g['list'] as List<dynamic>? ?? const <dynamic>[])) {
        if (e is! Map<String, dynamic>) continue;
        cats.add(
          DgutCreditCategory(
            group: group,
            name: (e['title2'] as String?) ?? '',
            earned: (e['credit'] as num?)?.toDouble() ?? 0,
            required: (e['standard'] as num?)?.toDouble() ?? 0,
            state: _stateOf(e['state']),
          ),
        );
      }
    }
    if (cats.isEmpty) return null;

    double sum(Function(DgutCreditCategory) f) =>
        cats.fold<double>(0, (double a, DgutCreditCategory c) => a + f(c));

    // 要求只累加「有标准」的格子：知行学分那两格标准是 0，累进去也不影响
    return DgutCreditSummary(
      kind: DgutCreditKind.extra,
      earned: _round1(sum((DgutCreditCategory c) => c.earned)),
      required: _round1(sum((DgutCreditCategory c) => c.required)),
      pending: 0,
      tip: (data['tip'] as String?) ?? '',
      categories: cats,
      items: const <DgutCreditItem>[],
    );
  }

  /// 课外学分明细：`/kewaishijian/credit/list/list` 的 `rows`
  static List<DgutCreditItem> parseExtraItems(String raw) {
    final Map<String, dynamic>? j = _jsonObject(raw);
    if (j == null) return const <DgutCreditItem>[];
    final List<DgutCreditItem> out = <DgutCreditItem>[];
    for (final dynamic e in (j['rows'] as List<dynamic>? ?? const <dynamic>[])) {
      if (e is! Map<String, dynamic>) continue;
      final String name = (e['activityName'] as String?) ?? '';
      if (name.isEmpty) continue;
      out.add(
        DgutCreditItem(
          title: name,
          credit: (e['credit'] as num?)?.toDouble() ?? 0,
          group: (e['activityTypeName'] as String?) ?? '',
          subtitle: _dateOnly((e['startTime'] as String?) ?? '') +
              (((e['cognizanceName'] as String?) ?? '').isEmpty
                  ? ''
                  : ' · ${e['cognizanceName']}'),
          tag: (e['activityItemName'] as String?) ?? '',
          detail: <String, String>{
            if (((e['activityItemName'] as String?) ?? '').isNotEmpty)
              '项目': e['activityItemName'] as String,
            if (((e['cognizanceName'] as String?) ?? '').isNotEmpty)
              '认定部门': e['cognizanceName'] as String,
            if (((e['startTime'] as String?) ?? '').isNotEmpty)
              '时间': _dateOnly(e['startTime'] as String),
          },
        ),
      );
    }
    return out;
  }

  /// 知行学分：`/zhixing/manage/macmillanCourseEnrol/getEnrolCourseList` 的 `rows`
  ///
  /// [required] 从 kwxf 的「知行学分」标准带过来 —— 知行系统自己不配要求值，
  /// 少了它就只能显示一个裸数字。
  static DgutCreditSummary? parseZhixing(String raw, {double required = 0}) {
    final Map<String, dynamic>? j = _jsonObject(raw);
    if (j == null) return null;
    final List<dynamic> rows = j['rows'] as List<dynamic>? ?? const <dynamic>[];
    if (rows.isEmpty) {
      return DgutCreditSummary(
        kind: DgutCreditKind.zhixing,
        earned: 0,
        required: required,
        pending: 0,
        tip: '',
        categories: const <DgutCreditCategory>[],
        items: const <DgutCreditItem>[],
      );
    }

    double earned = 0;
    double pending = 0;
    final List<DgutCreditItem> items = <DgutCreditItem>[];
    for (final dynamic e in rows) {
      if (e is! Map<String, dynamic>) continue;
      final double credit = (e['newPoint'] as num?)?.toDouble() ??
          (e['point'] as num?)?.toDouble() ??
          0;
      // status 2 = 已完成并给分；其余算在读
      final bool done = (e['status'] as num?)?.toInt() == 2;
      if (done) {
        earned += credit;
      } else {
        pending += credit;
      }
      final String score = (e['score'] as String?) ?? '';
      items.add(
        DgutCreditItem(
          title: (e['className'] as String?) ?? '',
          credit: credit,
          group: '知行课程',
          subtitle: <String>[
            (e['yearTerm'] as String?) ?? '',
            (e['name'] as String?) ?? '',
            (e['campus'] as String?) ?? '',
          ].where((String s) => s.isNotEmpty).join(' · '),
          tag: done ? (score.isEmpty ? '已获得' : score) : '在读',
          detail: <String, String>{
            if (((e['yearTerm'] as String?) ?? '').isNotEmpty)
              '学期': e['yearTerm'] as String,
            if (((e['name'] as String?) ?? '').isNotEmpty) '教师': e['name'] as String,
            if (((e['campus'] as String?) ?? '').isNotEmpty)
              '校区': e['campus'] as String,
            if (((e['score'] as String?) ?? '').isNotEmpty)
              '成绩': e['score'] as String,
            if ((e['dateAddress'] as List<dynamic>? ?? const <dynamic>[])
                .isNotEmpty)
              '上课': (e['dateAddress'] as List<dynamic>)
                  .map((dynamic x) => '$x')
                  .join('；'),
          },
        ),
      );
    }

    return DgutCreditSummary(
      kind: DgutCreditKind.zhixing,
      earned: _round1(earned),
      required: required,
      pending: _round1(pending),
      tip: '',
      categories: <DgutCreditCategory>[
        DgutCreditCategory(
          group: '知行课程',
          name: '已获得',
          earned: _round1(earned),
          required: required,
          state: required <= 0
              ? DgutCreditState.unknown
              : (earned >= required
                    ? DgutCreditState.reached
                    : DgutCreditState.short),
        ),
      ],
      items: items,
    );
  }

  /// 公选课：教务 `xxwcqkOnszklb.do` 经页面内 JS 归一化后的 JSON
  static DgutCreditSummary? parseElective(String raw) {
    final Map<String, dynamic>? j = _jsonObject(raw);
    if (j == null) return null;

    final List<DgutCreditCategory> cats = <DgutCreditCategory>[];
    for (final dynamic e in (j['cats'] as List<dynamic>? ?? const <dynamic>[])) {
      if (e is! Map<String, dynamic>) continue;
      final String name = (e['name'] as String?) ?? '';
      if (name.isEmpty) continue;
      final double req = _num(e['required']);
      final double got = _num(e['earned']);
      cats.add(
        DgutCreditCategory(
          group: '通选课类别',
          name: name,
          earned: got,
          required: req,
          pending: _num(e['pending']),
          state: req <= 0
              ? DgutCreditState.unknown
              : (got >= req ? DgutCreditState.reached : DgutCreditState.short),
        ),
      );
    }

    final List<DgutCreditItem> items = <DgutCreditItem>[];
    for (final dynamic e in (j['items'] as List<dynamic>? ?? const <dynamic>[])) {
      if (e is! Map<String, dynamic>) continue;
      final String name = (e['name'] as String?) ?? '';
      if (name.isEmpty) continue;
      items.add(
        DgutCreditItem(
          title: name,
          credit: _num(e['credit']),
          group: (e['cat'] as String?) ?? '',
          subtitle: [
            if (((e['term'] as String?) ?? '').isNotEmpty) e['term'] as String,
            if (((e['nature'] as String?) ?? '').isNotEmpty)
              e['nature'] as String,
          ].join(' · '),
          tag: (e['state'] as String?) ?? '',
        ),
      );
    }

    final Map<String, dynamic>? total = j['total'] is Map<String, dynamic>
        ? j['total'] as Map<String, dynamic>
        : null;
    if (total == null && cats.isEmpty) return null;

    // 教务这张表没配应修（全是 0.0）。实际口径：公选课毕业要求 6 分，
    // 每个通识类别最多计 2 分 —— 按这个把要求补上，否则进度条永远是空的。
    final List<DgutCreditCategory> capped = <DgutCreditCategory>[
      for (final DgutCreditCategory c in cats)
        DgutCreditCategory(
          group: c.group,
          name: c.name,
          earned: c.earned,
          required: _electiveCap,
          pending: c.pending,
          state: c.earned >= _electiveCap
              ? DgutCreditState.reached
              : DgutCreditState.short,
        ),
    ];

    return DgutCreditSummary(
      kind: DgutCreditKind.elective,
      earned: total == null ? 0 : _num(total['earned']),
      required: _electiveRequired,
      pending: total == null ? 0 : _num(total['pending']),
      tip: '',
      categories: capped,
      items: items,
    );
  }

  /// 知行活动：`/zhixing/manage/macmillanActivityMember/getMyActivityList`
  ///
  /// 知行学分由两块组成 —— 知行课程（每门 1 分）和知行活动（按活动给分），
  /// 两边各有各的接口，只取课程会少一半。
  static List<DgutCreditItem> parseZhixingActivities(String raw) {
    final Map<String, dynamic>? j = _jsonObject(raw);
    if (j == null) return const <DgutCreditItem>[];
    final List<DgutCreditItem> out = <DgutCreditItem>[];
    final Set<int> seen = <int>{};
    for (final dynamic e in (j['rows'] as List<dynamic>? ?? const <dynamic>[])) {
      if (e is! Map<String, dynamic>) continue;
      final String name = (e['actName'] as String?) ?? '';
      if (name.isEmpty) continue;
      final int? id = (e['actId'] as num?)?.toInt();
      if (id != null && !seen.add(id)) continue;
      final bool done = (e['status'] as num?)?.toInt() == 2;
      out.add(
        DgutCreditItem(
          id: id,
          tappable: id != null,
          title: name,
          credit: (e['grade'] as num?)?.toDouble() ?? 0,
          group: '知行活动',
          subtitle: <String>[
            (e['type'] as String?) ?? '',
            (e['community'] as String?) ?? '',
            (e['startTimes'] as String?) ?? '',
          ].where((String s) => s.isNotEmpty).join(' · '),
          tag: done ? '已完成' : '进行中',
          detail: <String, String>{
            if (((e['type'] as String?) ?? '').isNotEmpty) '类型': e['type'] as String,
            if (((e['community'] as String?) ?? '').isNotEmpty)
              '社区': e['community'] as String,
            if (((e['startTimes'] as String?) ?? '').isNotEmpty)
              '时间': e['startTimes'] as String,
          },
        ),
      );
    }
    return out;
  }

  /// 从课外学分里取「知行学分」那条标准，供 [parseZhixing] 用
  static double zhixingRequirement(DgutCreditSummary? extra) {
    if (extra == null) return 0;
    for (final DgutCreditCategory c in extra.categories) {
      if (c.name.contains('知行') && c.required > 0) return c.required;
    }
    return 0;
  }

  // ── 小工具 ─────────────────────────────────────────

  static Map<String, dynamic>? _jsonObject(String raw) {
    final String t = raw.trim();
    if (!t.startsWith('{')) return null;
    try {
      final dynamic v = jsonDecode(t);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  static DgutCreditState _stateOf(dynamic v) {
    final int n = (v as num?)?.toInt() ?? -1;
    return switch (n) {
      0 => DgutCreditState.reached,
      1 => DgutCreditState.short,
      2 => DgutCreditState.over,
      _ => DgutCreditState.unknown,
    };
  }

  static double _num(dynamic v) => (v is num)
      ? v.toDouble()
      : double.tryParse('${v ?? ''}') ?? 0;

  static double _round1(double v) => (v * 10).roundToDouble() / 10;

  static String _dateOnly(String iso) {
    if (iso.length < 10) return iso;
    return iso.substring(0, 10);
  }
}
