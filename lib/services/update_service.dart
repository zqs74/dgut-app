import 'update_models.dart';
import 'update_service_stub.dart'
    if (dart.library.io) 'update_service_io.dart' as impl;

/// 自动更新（只做 Android）。
///
/// 主源是自建更新源：本机 node 分发服务经 Cloudflare Tunnel 暴露在
/// `dgutwater.yaokan.bond`，清单里带整包 SHA256，下载完必须校验一致才唤起安装器。
/// 备份源仍是 GitHub Releases —— 国内连 api.github.com 常被掐握手，所以它只在
/// 主源自建源不可达时兜底，不是主路径。
///
/// 说明：Android 8.0 起不允许静默安装，最后一步必须用户在系统弹窗里点一次「安装」。
///
/// 这个文件是门面，真实实现按平台走条件导入：
/// Android / Windows 用 io 版，Web 用 stub 版（否则 web 构建会因为 dart:io 失败）。
class UpdateService {
  /// 主源：自建分发服务现算的清单（版本 / apk / sha256 全部来自项目里的 pubspec、CHANGELOG 与 release 目录）
  static const String manifestUrl =
      'https://dgutwater.yaokan.bond/update/manifest.json';

  /// 备份源：GitHub Releases，主源不通时才查
  static const String repo = 'zqs74/dgut-app';

  /// 返回 null 表示已是最新（或检查失败）
  static Future<UpdateInfo?> check(String currentVersion) =>
      impl.checkImpl(manifestUrl, repo, currentVersion);

  /// 下载并唤起安装；onProgress 给 0~1（总量未知时给 -1）。
  /// 清单带 sha256 时，校验不一致会删掉下载文件并抛 [UpdateException]。
  static Future<void> downloadAndInstall(
    UpdateInfo info,
    void Function(double progress) onProgress,
  ) =>
      impl.downloadAndInstallImpl(info, onProgress);

  /// 系统是否已允许本应用「安装未知应用」
  static Future<bool> canInstall() => impl.canInstallImpl();

  /// 直接跳到本应用的「安装未知应用」授权页，返回是否成功打开
  static Future<bool> openInstallPermission() =>
      impl.openInstallPermissionImpl();

  /// 当前平台是否支持自动更新（只有 Android 做）
  static bool get isSupported => impl.isSupportedImpl;
}
