import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'update_models.dart';

bool get isSupportedImpl => Platform.isAndroid;

const MethodChannel _installChannel = MethodChannel('dgut/install');

/// 只有一个源：自建更新源。返回 null = 已最新；404 = 服务端还没发布过包。
///
/// 不再回落 GitHub：那条链路在校园网里基本连不上，留着只会让用户多等一轮超时，
/// 还把错误信息搅成两种原因叠加。现在失败就报一个源的真实原因。
Future<UpdateInfo?> checkImpl(String manifestUrl, String currentVersion) async {
  final Uri uri = Uri.parse(manifestUrl);

  final http.Response res;
  try {
    res = await http.get(uri, headers: {
      'Accept': 'application/json',
      'User-Agent': 'dgut-app',
    }).timeout(const Duration(seconds: 12));
  } catch (e) {
    throw _mapNetworkError(e);
  }

  if (res.statusCode == 404) {
    throw const UpdateException('更新源还没发布包，等下一版');
  }
  if (res.statusCode != 200) {
    throw UpdateException('更新源返回 HTTP ${res.statusCode}，稍后重试');
  }

  final Map<String, dynamic> json;
  try {
    json = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  } catch (_) {
    throw const UpdateException('更新源清单不是有效 JSON，稍后重试');
  }

  final String remote =
      (json['version'] as String? ?? '').trim().replaceFirst(RegExp(r'^[vV]'), '');
  if (remote.isEmpty) {
    throw const UpdateException('更新源清单缺版本号，稍后重试');
  }
  if (!_isNewer(remote, currentVersion)) return null;

  String apkUrl = (json['apk'] as String? ?? '').trim();
  if (apkUrl.isEmpty) {
    throw const UpdateException('更新源清单缺包地址，稍后重试');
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

/// 下载到应用私有目录 → 校验 SHA256 → 唤起系统安装器。
///
/// 顺序是「先查权限、再下载」：系统不允许安装未知应用时，26 MB 白下一遍没有意义。
/// 校验放在安装之前：包下坏了还去唤起安装器，用户看到的是系统的「解析包出错」，
/// 比自己报「校验失败」更难懂。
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

  final Uri apkUri = Uri.parse(info.apkUrl);
  final http.Client client = http.Client();
  try {
    final http.StreamedResponse res;
    try {
      res = await client
          .send(http.Request('GET', apkUri))
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      throw _mapNetworkError(e);
    }
    if (res.statusCode != 200) {
      throw UpdateException('下载失败：HTTP ${res.statusCode}，稍后重试');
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
      throw _mapNetworkError(e);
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
      throw const UpdateException('安装包校验失败，损坏文件已删除，重试');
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
    throw const UpdateException('唤起安装器失败，去设置允许安装');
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

/// 把网络层异常翻成人话：一句说清哪里坏了 + 下一步怎么做。
///
/// 对用户只说「服务器」，不暴露域名：他要知道的是本机那台分发服务有没有响应，
/// 不是背下 dgutwater.yaokan.bond 这个串。
UpdateException _mapNetworkError(Object e) {
  if (e is UpdateException) return e;
  final String s = e.toString();

  if (s.contains('HandshakeException') ||
      s.contains('Connection terminated') ||
      s.contains('handshake')) {
    return const UpdateException('到服务器的连接被中断，换网络重试');
  }
  if (e is SocketException || s.contains('SocketException')) {
    return const UpdateException('连不上服务器，检查联网后重试');
  }
  if (e is TimeoutException || s.contains('TimeoutException')) {
    return const UpdateException('连服务器超时，换个网络再试');
  }
  if (e is http.ClientException || s.contains('ClientException')) {
    return const UpdateException('到服务器的连接中断，重试一次');
  }
  return const UpdateException('服务器没响应，重试一次');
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
