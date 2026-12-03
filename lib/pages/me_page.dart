import 'package:flutter/material.dart';

import '../components/dgut_basics.dart';
import '../components/dgut_confirm_sheet.dart';
import '../components/dgut_page_scaffold.dart';
import '../components/dgut_theme_sheet.dart';
import '../data/changelog.dart';
import '../model/credit.dart';
import '../model/identity.dart';
import '../services/session.dart';
import '../store/credit_repository.dart';
import '../theme/dgut_tokens.dart';
import 'about_page.dart';
import 'credit_page.dart';
import 'login_page.dart';
import 'logout_page.dart';

class MePage extends StatelessWidget {
  const MePage({
    super.key,
    required this.offset,
    required this.themeMode,
    required this.onThemeModeChanged,
  });

  final ValueNotifier<DgutScrollInfo> offset;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  String get _themeLabel => switch (themeMode) {
    ThemeMode.system => '跟随系统',
    ThemeMode.light => '浅色',
    ThemeMode.dark => '深色',
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Session.instance,
      builder: (BuildContext context, Widget? _) {
        final DgutColors c = context.dg;
        final DgutIdentity? id = Session.instance.identity;

        return DgutPageScaffold(
          eyebrow: '',
          title: '我的',
          showHeader: false,
          offset: offset,
          children: [
            const SizedBox(height: 66),
            // 身份：未登录时整块就是登录入口
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: DgutSpace.pad),
              child: DgutPressable(
                onTap: id == null ? () => _openLogin(context) : null,
                pressedOpacity: 0.88,
                child: Row(
                  children: [
                    Container(
                      width: 62,
                      height: 62,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: id == null ? c.fillStrong : null,
                        gradient: id == null
                            ? null
                            : LinearGradient(
                                begin: const Alignment(-0.5, -1),
                                end: const Alignment(0.6, 1),
                                colors: [c.brand, c.brandInk],
                              ),
                      ),
                      child: id == null
                          ? Icon(
                              Icons.person_outline_rounded,
                              size: 28,
                              color: c.ink3,
                            )
                          : Text(
                              id.initial,
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                                height: 1.2,
                              ),
                            ),
                    ),
                    const SizedBox(width: DgutSpace.s2),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            id?.name ?? '未登录',
                            style: DgutType.title3.copyWith(color: c.ink),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            id?.subtitle ?? '登录莞工统一身份认证',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DgutType.footnote.copyWith(color: c.ink3),
                          ),
                          if (id != null && id.detail.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              id.detail,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: DgutType.caption1.copyWith(color: c.ink4),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (id == null)
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: c.ink3,
                      ),
                  ],
                ),
              ),
            ),
            // 学分：三类真实学分（课外 / 知行 / 公选）+ 明细入口。
            // 数字来自三处校园系统，缓存在本机；抓取在学分中心页里做，
            // 这一块只读缓存 —— 每次进「我的」都去开三个 WebView 太重。
            const _CreditBlock(),
            // 设置：只留日常会动的。检查更新与版本历史收进「关于」
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: DgutSpace.pad),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DgutGroupHead(title: '设置'),
                  DgutRow(
                    title: '外观',
                    value: _themeLabel,
                    showChevron: true,
                    onTap: () async {
                      final ThemeMode? mode = await showDgutThemeSheet(
                        context,
                        themeMode,
                      );
                      if (mode != null) onThemeModeChanged(mode);
                    },
                  ),
                  DgutRow(title: '通知与提醒', onTap: () {}),
                  DgutRow(
                    title: '关于一莞通',
                    value: 'v$kCurrentVersion',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const AboutPage()),
                    ),
                  ),
                  if (id != null)
                    DgutRow(
                      title: '退出登录',
                      subtitle: '清除登录状态与各校园系统的会话',
                      destructive: true,
                      showDivider: false,
                      onTap: () => _confirmLogout(context, id),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _openLogin(BuildContext context) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const LoginPage()),
    );
  }

  Future<void> _confirmLogout(
    BuildContext context,
    DgutIdentity identity,
  ) async {
    final bool ok = await showDgutConfirmSheet(
      context,
      title: '退出登录',
      message:
          '会清除「${identity.name}」的登录状态，以及 App 内各校园系统的会话。'
          '下次使用需要重新在统一身份认证页登录。',
      confirmLabel: '退出登录',
      danger: true,
    );
    if (!ok || !context.mounted) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const LogoutPage()),
    );
  }
}

/// 「我的」页的学分块：三条真实进度 + 明细入口。
///
/// 只读本机缓存。抓取放在 [CreditPage] 里做 —— 每次进「我的」就去开三个
/// 校园系统的 WebView，代价太大，而且多半是不需要的。
class _CreditBlock extends StatefulWidget {
  const _CreditBlock();

  @override
  State<_CreditBlock> createState() => _CreditBlockState();
}

class _CreditBlockState extends State<_CreditBlock> {
  DgutCreditBook? _book;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final DgutCreditBook? b = await CreditRepository.instance.load();
    if (mounted) setState(() => _book = b);
  }

  Future<void> _open() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const CreditPage()),
    );
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final DgutColors c = context.dg;
    final DgutCreditBook? book = _book;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DgutSpace.pad,
        DgutSpace.s3,
        DgutSpace.pad,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          DgutGroupHead(title: '学分', action: '明细 ›', onAction: _open),
          const SizedBox(height: 10),
          if (book == null)
            Text(
              '暂无学分',
              style: DgutType.callout.copyWith(color: c.ink3),
            )
          else
            for (final DgutCreditKind kind in DgutCreditKind.values)
              _meter(kind, book.of(kind), c),
        ],
      ),
    );
  }

  Widget _meter(DgutCreditKind kind, DgutCreditSummary? s, DgutColors c) {
    final Color color = switch (kind) {
      DgutCreditKind.extra => c.blue,
      DgutCreditKind.zhixing => c.green,
      DgutCreditKind.elective => c.violet,
    };
    return DgutMeter(
      name: kind.title,
      value: s == null ? '没读到' : s.meterValue,
      ratio: s?.ratio ?? 0,
      color: color,
      // 「我的」页这块要一眼能看清，比规范默认的 13/12 放大一号
      nameStyle: DgutType.body.copyWith(
        color: c.ink,
        fontWeight: FontWeight.w500,
      ),
      valueStyle: DgutType.callout.copyWith(color: c.ink2),
    );
  }
}
