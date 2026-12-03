import '../model/credit.dart';
import 'store.dart';

/// 学分本地缓存。
///
/// 跟 [ScoreRepository] 同一套规矩：抓一次存一次，进来先显示旧的再后台刷新。
/// **三处分别可能取失败**（各站登录态独立、时效不同），所以整份 [DgutCreditBook]
/// 原地存，失败的那类在里面就是 null，不会把上一次的好数据冲掉 —— 覆盖写之前
/// 先跟旧数据合并一次，缺哪类补哪类。
class CreditRepository {
  CreditRepository._();

  static final CreditRepository instance = CreditRepository._();

  static const String _key = 'credits.v1';

  Future<DgutCreditBook?> load() async {
    await Store.instance.init();
    final Map<String, dynamic>? j = Store.instance.readJsonObject(_key);
    if (j == null) return null;
    try {
      return DgutCreditBook.fromJson(j);
    } catch (_) {
      // 结构对不上就当没有，不让 App 因为一条脏数据起不来
      return null;
    }
  }

  /// 存一份新的；[previous] 里比新数据多的那几类会被保留。
  Future<DgutCreditBook> save(
    DgutCreditBook next, {
    DgutCreditBook? previous,
  }) async {
    final DgutCreditBook merged = previous == null
        ? next
        : DgutCreditBook(
            extra: next.extra ?? previous.extra,
            zhixing: next.zhixing ?? previous.zhixing,
            elective: next.elective ?? previous.elective,
            fetchedAt: next.extra != null || next.zhixing != null || next.elective != null
                ? next.fetchedAt
                : previous.fetchedAt,
          );
    await Store.instance.init();
    await Store.instance.writeJson(_key, merged.toJson());
    return merged;
  }

  Future<void> clear() async {
    await Store.instance.init();
    await Store.instance.remove(_key);
  }
}
