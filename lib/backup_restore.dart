import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'music_store.dart';

/// 存档兜底：把整份 SharedPreferences 镜像一份到公共目录，
/// 系统清掉应用私有数据时（更新回滚、卸载重装、ROM 清理）还能捞回来。
///
/// 为什么镜像原始键值，而不是逐 model 打包：
///   · 存档散在 8 个键里（队列/进度/歌单/收藏/历史/B站/B站会话/设置），
///     逐份打包要改 6 个 model 的恢复逻辑，漏一个就少一份；
///   · 镜像键值是「原样写回」，不依赖任何 model 的解析，新增存档键也自动带上。
///
/// 落点是「下载/PodencoMusic/」，卸载应用不会被删（音频也在这个体系里）。
/// 写入走 MusicStore.saveText，读回走 readText，都经过 MediaStore。
class BackupRestore {
  static const _fileName = 'podenco-backup.json';
  static const _version = 1;

  /// 纳入快照的存档键。落公共目录的文件没有沙箱保护，
  /// B站登录凭证 / sid 这类敏感数据刻意不进去 —— 丢了重新扫码即可。
  static const _keys = <String>{
    'player_state_v1',
    'song_progress_v1',
    'playlists_v1',
    'history_v1',
    'favorites_v1',
    'api_base_url',
    'albums_sort_by_name',
    'bili_source_enabled_v1',
    'bili_proxy_v1',
  };

  /// 防抖：存档变化很密集（历史每首歌、进度每 5 秒），
  /// 每次都往 MediaStore 写文件太浪费。攒 1.5 秒合并成一次。
  static const _debounce = Duration(milliseconds: 1500);
  static Timer? _timer;

  /// 快照的纯数据形状。键名和 SharedPreferences 里的完全一致。
  static Map<String, dynamic> buildSnapshot({
    required Map<String, Object> values,
    required DateTime savedAt,
  }) =>
      {
        'app': 'Podenco Music',
        'version': _version,
        'savedAt': savedAt.toIso8601String(),
        'values': values,
      };

  /// 从快照 JSON 里取出键值表。版本不认识、字段坏了都当没有快照。
  static Map<String, Object>? parseSnapshot(String raw) {
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return null;
      if (json['version'] != _version) return null;
      final values = json['values'];
      if (values is! Map<String, dynamic>) return null;
      return values.map((key, value) => MapEntry(key, value as Object));
    } catch (_) {
      return null;
    }
  }

  /// 存档变了就调一下，内部自己防抖。
  static void scheduleBackup() {
    if (!MusicStore.isSupported) return;
    _timer?.cancel();
    _timer = Timer(_debounce, () {
      _timer = null;
      unawaited(backupNow());
    });
  }

  /// 立刻把当前所有存档键写进快照文件。
  static Future<bool> backupNow() async {
    if (!MusicStore.isSupported) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final values = <String, Object>{};
      for (final key in _keys) {
        final value = prefs.get(key);
        if (value != null) values[key] = value;
      }
      final content = jsonEncode(
        buildSnapshot(values: values, savedAt: DateTime.now()),
      );
      await MusicStore.saveText(fileName: _fileName, content: content);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 冷启动调用：本地存档一个键都没有、但快照有内容 → 写回并让调用方重载。
  ///
  /// 「一个键都没有」是关键判据：老用户升级后存档完好，绝不能被旧快照覆盖；
  /// 只有被清空的新存档才走恢复。快照自己也可能是老的 —— 那总比全丢强。
  ///
  /// 返回 true 表示写回了数据，调用方需要重新 load 各个 model。
  static Future<bool> restoreIfNeeded() async {
    if (!MusicStore.isSupported) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      // 本地还有任何受保护存档键就不动 —— 快照是兜底，不是同步源
      // 只看白名单：B站凭证这类键单独存在时不算「存档还在」
      if (_keys.any(prefs.containsKey)) return false;

      final raw = await MusicStore.readText(fileName: _fileName);
      if (raw == null || raw.isEmpty) return false;
      final values = parseSnapshot(raw);
      if (values == null || values.isEmpty) return false;

      for (final entry in values.entries) {
        final key = entry.key;
        final value = entry.value;
        if (value is String) {
          await prefs.setString(key, value);
        } else if (value is bool) {
          await prefs.setBool(key, value);
        } else if (value is int) {
          await prefs.setInt(key, value);
        } else if (value is double) {
          await prefs.setDouble(key, value);
        } else if (value is List) {
          await prefs.setStringList(
            key,
            value.map((e) => e.toString()).toList(),
          );
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 调试/手动用：删掉公共目录的快照文件（通过覆盖成空内容实现，
  /// 原生侧没有删除 Downloads 条目的通道，写空串后 parseSnapshot 返回 null）。
  static Future<void> clearBackup() async {
    if (!MusicStore.isSupported) return;
    await MusicStore.saveText(fileName: _fileName, content: '');
  }
}
