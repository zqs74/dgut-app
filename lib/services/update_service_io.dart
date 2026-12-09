import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'update_models.dart';

bool get isSupportedImpl => Platform.isAndroid;

const MethodChannel _installChannel = MethodChannel('dgut/install');

/// 先问自建源，不通再问 GitHub Releases。
///
/// 顺序不能反：自建源是自己机器起的 node 服务，走 Tunnel，国内可达且清单自带
/// SHA256；GitHub 那条在国内经常握手就被掐，只能当兜底。两个源都挂才把两边的
/// 真实原因都报给用户，而不是笼统一句「检查失败」。
Future<UpdateInfo?> checkImpl(
  String manifestUrl,
  String repo,
  String currentVersion,
) async {
  UpdateException? primaryError;
  try {
    return await _checkManifest(manifestUrl, currentVersion);
  } on UpdateException catch (e) {
    primaryError = e;
  }

  try {
    return await _checkGitHub(repo, currentVersion);
  } on UpdateException catch (e) {
    final String first = primaryError.message;
    throw UpdateException('$first；备份源${e.message}');
  }
}

/// 自建源：一次 GET 拿到版本、包地址、SHA256 与说明。
/// 返回 null = 已最新；404 = 服务端还没发布过包。
Future<UpdateInfo?> _checkManifest(String url, String currentVersion) async {
  final Uri uri = Uri.parse(url);
  final http.Response res;
  try {
    res = await http.get(uri, headers: {
      'Accept': 'application/json',
      'User-Agent': 'dgut-app',
    }).timeout(const Duration(seconds: 10));
  } catch (e) {
    throw _mapNetworkError(e, action: '连不上更新源', host: uri.host);
  }

  if (res.statusCode == 404) return null;
  if (res.statusCode != 200) {
    throw UpdateException('更新源返回 HTTP ${res.statusCode}');
  }

  final Map<String, dynamic> json;
  try {
    json = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  } catch (_) {
    throw const UpdateException('更新源返回的清单不是有效 JSON');
  }

  final String remote =
      (json['version'] as String? ?? '').trim().replaceFirst(RegExp(r'^[vV]'), '');
  if (remote.isEmpty) {
    throw const UpdateException('更新源清单缺少版本号');
  }
  if (!_isNewer(remote, currentVersion)) return null;

  String apkUrl = (json['apk'] as String? ?? '').trim();
  if (apkUrl.isEmpty) {
    throw const UpdateException('更新源清单缺少安装包地址');
  }
  if (!apkUrl.startsWith('http')) {
    apkUrl = '${uri.origin}$apkUrl';
  }

  return UpdateInfo(
    version: remote,
    apkUrl: apkUrl,
    notes: (json['notes'] as String? ?? '').trim(),
    sizeBytes: (json['size'] as num?)?.toInt() ?? 0,
    sha256: (json['sha256'] as String? ?? '').trim().toLowerCase(),
  );
}

/// 备份源：GitHub Releases 取最新 tag。
Future<UpdateInfo?> _checkGitHub(String repo, String currentVersion) async {
  final Uri uri = Uri.parse('https://api.github.com/repos/$repo/releases/latest');

  final http.Response res;
  try {
    res = await http.get(uri, headers: {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'dgut-app',
    }).timeout(const Duration(seconds: 12));
  } catch (e) {
    throw _mapNetworkError(e, action: '连不上', host: uri.host);
  }

  if (res.statusCode == 404) return null; // 仓库还没有 Release
  if (res.statusCode != 200) {
    throw UpdateException(' GitHub 返回 HTTP ${res.statusCode}');
  }

  final Map<String, dynamic> json =
      jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  final String tag = (json['tag_name'] as String? ?? '').trim();
  final String remote = tag.replaceFirst(RegExp(r'^[vV]'), '');
  if (remote.isEmpty) return null;

  if (!_isNewer(remote, currentVersion)) return null;

  final List<dynamic> rawAssets = (json['assets'] as List<dynamic>? ?? const []);
  Map<String, dynamic>? apk;
  for (final dynamic a in rawAssets) {
    if (a is Map<String, dynamic>) {
      final String name = (a['name'] as String? ?? '').toLowerCase();
      if (name.endsWith('.apk')) {
        apk = a;
        break;
      }
    }
  }
  if (apk == null) {
    throw const UpdateException('这版 Release 里没有 apk 文件');
  }

  // GitHub 较新的接口会带 digest: "sha256:<hex>"，有就用，没有就跳过校验
  final String digest = (apk['digest'] as String? ?? '');
  final String sha = digest.startsWith('sha256:')
      ? digest.substring(7).toLowerCase()
      : '';

  return UpdateInfo(
    version: remote,
    apkUrl: apk['browser_download_url'] as String,
    notes: (json['body'] as String? ?? '').trim(),
    sizeBytes: (apk['size'] as num?)?.toInt() ?? 0,
    sha256: sha,
  );
}

/// 下载到应用私有目录 → 校验 SHA256 → 唤起系统安装器。
///
/// 顺序是「先查权限、再下载」：系统不允许安装未知应用时，26 MB 白下一遍没有意义。
/// 校验放在安装之前：包下坏了还去唤起安装器，用户看到的是系统的「解析包出错」，
/// 比我们自己报「校验失败，请重试」更难懂。
Future<void> downloadAndInstallImpl(
  UpdateInfo info,
  void Function(double progress) onProgress,
) async {
  if (!await canInstallImpl()) {
    throw const UpdateException(
      '需要允许安装未知应用',
      needsInstallPermission: true,
    );
  }

  // 下载目录由原生给（cacheDir）。
  // `Directory.systemTemp` 在 Android 上是 code_cache/，而 FileProvider 只声明了
  // cache/ files/ external 几类根 —— 落在 code_cache 会直接抛
  // "Failed to find configured root that contains ..."，装不上。
  final Directory dir = await _downloadDir();
  final File target = File('${dir.path}/dgut-update.apk');
  if (await target.exists()) {
    await target.delete();
  }

  final http.Client client = http.Client();
  try {
    final http.StreamedResponse res;
    try {
      res = await client
          .send(http.Request('GET', Uri.parse(info.apkUrl)))
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      throw _mapNetworkError(e, action: '下载失败', host: Uri.parse(info.apkUrl).host);
    }
    if (res.statusCode != 200) {
      throw UpdateException('下载失败：HTTP ${res.statusCode}');
    }
    final int total = res.contentLength ?? info.sizeBytes;
    final IOSink sink = target.openWrite();
    int received = 0;
    onProgress(total > 0 ? 0 : -1);
    try {
      await for (final List<int> chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      }
    } catch (e) {
      throw _mapNetworkError(e, action: '下载中断', host: Uri.parse(info.apkUrl).host);
    } finally {
      await sink.flush();
      await sink.close();
    }
  } finally {
    client.close();
  }

  if (info.hasSha256) {
    final String actual = sha256.convert(await target.readAsBytes()).toString();
    if (actual != info.sha256) {
      await target.delete();
      throw const UpdateException('安装包校验失败，请重试');
    }
  }

  try {
    await _installChannel.invokeMethod<bool>('installApk', {'path': target.path});
  } on PlatformException catch (e) {
    if (e.code == 'permission_denied') {
      throw const UpdateException(
        '需要允许安装未知应用',
        needsInstallPermission: true,
      );
    }
    throw UpdateException('唤起安装器失败：${e.message ?? e.code}');
  } on MissingPluginException {
    throw const UpdateException('当前平台不支持安装');
  }
}

/// 系统是否已允许「安装未知应用」
Future<bool> canInstallImpl() async {
  try {
    final bool? ok = await _installChannel.invokeMethod<bool>('canInstall');
    return ok ?? true;
  } on PlatformException {
    return true; // 查不出来就当已授权，让安装那一步自己报错
  } on MissingPluginException {
    return true;
  }
}

/// 直接跳本应用的「安装未知应用」授权页
Future<bool> openInstallPermissionImpl() async {
  try {
    final bool? ok =
        await _installChannel.invokeMethod<bool>('openInstallPermission');
    return ok ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// 把网络层异常翻成人话，并点名是哪个主机出的问题。
UpdateException _mapNetworkError(Object e, {required String action, String host = ''}) {
  if (e is UpdateException) return e;
  final String s = e.toString();
  final String where = host.isEmpty ? '' : '（$host）';

  if (s.contains('HandshakeException') ||
      s.contains('Connection terminated') ||
      s.contains('handshake')) {
    return UpdateException('$action：连接被中断$where');
  }
  if (e is SocketException || s.contains('SocketException')) {
    return UpdateException('$action：连不上$where');
  }
  if (e is TimeoutException || s.contains('TimeoutException')) {
    return UpdateException('$action：超时$where');
  }
  if (e is http.ClientException || s.contains('ClientException')) {
    return UpdateException('$action：连接中断，重试一次');
  }
  return UpdateException(action);
}

/// 语义化版本比较：remote 是否比 local 新
bool _isNewer(String remote, String local) {
  List<int> parts(String v) => v
      .split('.')
      .map((s) => int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
      .toList();

  final List<int> a = parts(remote);
  final List<int> b = parts(local);
  for (var i = 0; i < 3; i++) {
    final int x = i < a.length ? a[i] : 0;
    final int y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// 原生 cacheDir；拿不到就退回 systemTemp（installApk 那边还会兜底搬一次）
Future<Directory> _downloadDir() async {
  try {
    final String? p = await _installChannel.invokeMethod<String>('cacheDir');
    if (p != null && p.isNotEmpty) return Directory(p);
  } on PlatformException {
    // 老版本原生侧没有这个方法
  } on MissingPluginException {
    // 非 Android
  }
  return Directory.systemTemp;
}
