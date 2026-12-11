// 托盘用的 windowManager pin 在 0.5.1：0.7 重写的「关窗拦截」实测
// 不生效（WM_CLOSE 直接退出），0.5.1 是经大量桌面应用验证的稳定版。
// 等新版拦截修好再升级。
// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_skill/flutter_skill.dart';
import 'package:material_ui/material_ui.dart';
import 'package:system_tray/system_tray.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
// 0.7 把经典的 windowManager 全局 API 挪进了 legacy 导出，托盘场景够用
import 'package:window_manager/window_manager.dart';


import 'backup_restore.dart';
import 'app_theme.dart';
import 'download_format.dart';
import 'downloader.dart';
import 'bili_store.dart';
import 'favorites_model.dart';
import 'library.dart';
import 'models.dart';
import 'history_model.dart';
import 'media_handler.dart';
import 'pages/bili_video_page.dart';
import 'pages/home_page.dart';
import 'widgets/bili_danmaku_overlay.dart';
import 'player_model.dart';
import 'playlist_model.dart';
import 'siren_api.dart';
import 'storage.dart';
import 'music_store.dart';
import 'theme_seed.dart';
/// 托盘与窗口管理相关的桌面开关。window_manager / system_tray 都没有
/// 移动端实现，Android/iOS/Web 上整套逻辑必须跳过。
/// kIsWeb 短路在前面：Web 上 dart:io 的 Platform 桩一碰就抛。
final bool _isDesktop =
    !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);


Future<void> main() async {
  // 恢复播放状态要用 shared_preferences，那是平台通道，得先初始化绑定
  WidgetsFlutterBinding.ensureInitialized();

  // 原生端的音视频都压给 media_kit（libmpv）：视频页一个播放器吃 DASH，
  // 音乐播放也用它（能带请求头，B站 CDN 的 Referer 校验不再需要本地反代）。
  // 必须在这里初始化一次，晚于任何 Player 的构造都会崩。
  // Web 上走 audioplayers + video_player，不加载 libmpv。
  if (!kIsWeb) MediaKit.ensureInitialized();


  // 存档兜底：系统清掉应用数据时（更新回滚、卸载重装）先从公共目录的
  // 快照把歌单/收藏/历史捞回来，再走正常的 load。本地存档还在则原样跳过。
  // 快照写回后这里返回 true，下面的 load 会自动读到恢复出来的内容。
  await BackupRestore.restoreIfNeeded();

  // 先把上次的队列/模式/音量读回来，再起界面 —— 这样首帧迷你条就是对的
  await playerModel.restore();

  // 歌单和播放历史一起读。都是本地数据，先读再起界面，进页面不用等闪一下
  await playlistsModel.load();
  await historyModel.load();

  // B站数据源开关 + 登录态、收藏。都是本地读写，很快；收藏读出来
  // 收藏按钮才能在首帧就显示正确的状态。
  await biliModel.load();
  await favoritesModel.load();

  // 接口代理地址（设置页可改）：在首次网络请求之前生效
  SirenApi.host = await ApiConfigStorage.load();

  // 默认下载格式（保持原格式 / MP3 / WAV）。下载按钮点一下就用它
  await DownloadFormatStore.load();

  // 主题种子色：要在首帧之前读出来，否则会先闪一下默认琥珀色
  await ThemeSeedStore.load();

  // 扫一遍下载目录，把已经下过的歌记下来。这个可以慢慢来，不阻塞启动。
  unawaited(downloader.scanExisting());

  // Android：把播放桥接成标准媒体通知（MediaSession）。国内各 ROM 的
  // 「灵动岛」类胶囊（小米焦点通知、荣耀灵动胶囊、OPPO 流体云）、锁屏
  // 与耳机线控读的都是这套通知；前台服务同时保住后台播放不被系统杀掉。
  // audio_service 不支持 Windows/Linux 桌面，只在 Android 初始化。
  if (!kIsWeb && Platform.isAndroid) {
    await AudioService.init(
      builder: () => PodencoMediaHandler(),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.mint.podencomusic.playback',
        androidNotificationChannelName: '正在播放',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
      ),
    );
    // Android 13+ 通知要运行时授权：启动时尽力申请一次，被拒不阻塞
    unawaited(MusicStore.ensureNotificationPermission());
  }

  _registerDebugExtensions();
  // 落盘诊断钩子只在 debug 包，或显式设了 PODENCO_DIAG=1 时开：
  // 它每秒写临时目录、并且接受任何本地进程写 trigger 文件来控制播放 /
  // 批量下载，不能默认跟着 release 包走。
  if (!kIsWeb &&
      (kDebugMode || Platform.environment['PODENCO_DIAG'] == '1')) {
    _registerDebugFileHooks();
  }

  // 调试期给 AI/自动化工具留的「手眼」：flutter_skill 在 debug 包里注册
  // VM Service 扩展（点按/滑动/截图/日志，253 个工具），release 包
  // kDebugMode 为 false 直接跳过，产物零开销。
  // autoEnableIndicators 关掉：它会往界面上叠测试框，日常用会碍事。
  if (kDebugMode) {
    FlutterSkillBinding.ensureInitialized(autoEnableIndicators: false);
  }

  // 托盘/关窗隐藏是桌面功能：window_manager 没有移动端实现，
  // 在 Android/iOS 上调用会抛 MissingPluginException。移动端
  // 也没有「窗口」概念，整套托盘逻辑只在桌面三平台启用。
  if (_isDesktop) {
    await windowManager.ensureInitialized();
    windowManager.addListener(_windowCloseHandler);
    await windowManager.setPreventClose(true);
  }

  runApp(const PodencoApp());
  if (_isDesktop) {
    unawaited(_initTray());
  }
  _maybeLaunchFromQuery();
}

/// 仅 debug：URL 查询串驱动的定点复现钩子。
///
/// Web 调试时改动一行代码就要重新「搜索 → 点进视频 → 拖进度条」，而弹幕
/// 问题恰恰只在特定时间点复现，手动走到那一步的噪声比信号大。这里允许
/// 直接用一条链接落到目标视频的指定播放位置：
///
///   http://127.0.0.1:8080/?debugBvid=BV18t421n7cq&debugSeek=27000
///
/// 支持参数（都可省略）：
///   debugBvid   必填，BV 号。缺省时整条钩子不生效，正常进首页。
///   debugSeek   进页面后先 seek 到的时间，单位毫秒。
///   debugLoop   1 = 循环播放，便于反复观察同一段。
///   debugTitle  AppBar 标题，缺省用 BV 号。
///
/// release 包 kDebugMode 为 false，整段不执行。
void _maybeLaunchFromQuery() {
  if (!kDebugMode) return;
  final query = Uri.base.queryParameters;
  final bvid = query['debugBvid']?.trim() ?? '';
  if (bvid.isEmpty) return;

  final seekMs = int.tryParse(query['debugSeek']?.trim() ?? '') ?? 0;
  final loop = query['debugLoop'] == '1';
  final title = (query['debugTitle']?.trim().isNotEmpty ?? false)
      ? query['debugTitle']!.trim()
      : bvid;

  // 要等第一帧建立出 Navigator，才能 push
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final navigator = PodencoApp.navigatorKey.currentState;
    if (navigator == null) {
      debugPrint('[DEBUG-LAUNCH] navigator 未就绪，放弃跳转');
      return;
    }
    debugPrint(
      '[DEBUG-LAUNCH] bvid=$bvid seek=${seekMs}ms loop=$loop title=$title',
    );
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => BiliVideoPage(
            bvid: bvid,
            title: title,
            initialPosition: Duration(milliseconds: seekMs),
            loop: loop,
          ),
        ),
      ),
    );
  });
}

/// 托盘图标。音乐播放器的托盘价值就一条：窗口关了音乐还在放 ——
/// 点 X 隐藏到托盘，播放控制都在右键菜单里。
final SystemTray _systemTray = SystemTray();
final _WindowCloseHandler _windowCloseHandler = _WindowCloseHandler();

/// 点 X 时拦截（setPreventClose），把窗口藏起来而不是退出。
class _WindowCloseHandler with WindowListener {
  @override
  void onWindowClose() {
    unawaited(windowManager.hide());
  }
}

Future<void> _initTray() async {
  try {
    await _systemTray.initSystemTray(
      iconPath: 'assets/app_icon.ico',
      title: 'Podenco Music',
    );

    final Menu menu = Menu();
    await menu.buildFrom([
      MenuItemLabel(
        label: '显示主窗口',
        onClicked: (_) => unawaited(_showWindow()),
      ),
      MenuItemLabel(
        label: '隐藏主窗口',
        onClicked: (_) => unawaited(windowManager.hide()),
      ),
      MenuSeparator(),
      MenuItemLabel(
        label: '播放 / 暂停',
        onClicked: (_) => unawaited(playerModel.toggle()),
      ),
      MenuItemLabel(
        label: '上一首',
        onClicked: (_) => unawaited(playerModel.previous()),
      ),
      MenuItemLabel(
        label: '下一首',
        onClicked: (_) => unawaited(playerModel.next()),
      ),
      MenuSeparator(),
      MenuItemLabel(
        label: '退出',
        onClicked: (_) => unawaited(_exitFromTray()),
      ),
    ]);
    await _systemTray.setContextMenu(menu);

    // 左键 = 窗口在就藏、藏着就弹；右键 = 弹控制菜单。
    // 事件名常量见 system_tray 的 constants.dart（click / right-click）。
    _systemTray.registerSystemTrayEventHandler((eventName) {
      if (eventName == kSystemTrayEventClick) {
        unawaited(_toggleWindow());
      } else if (eventName == kSystemTrayEventRightClick) {
        unawaited(_systemTray.popUpContextMenu());
      }
    });

    // 菜单顶部和悬停提示要跟着「正在播什么 / 在哪个歌单」走。
    // 三路通知都汇到同一个签名守卫：内容没变就不重建。
    playerModel.addListener(_refreshTrayInfo);
    playlistsModel.addListener(_refreshTrayInfo);
    library.addListener(_refreshTrayInfo);
    _refreshTrayInfo();
  } catch (e) {
    // 托盘初始化失败不该拖垮播放器本体
    debugPrint('[tray] 初始化失败：$e');
  }
}

/// 上次托盘菜单对应的播放状态签名，变了才重建菜单。
String _lastTraySignature = '';

/// 重建进行中的标记 + 排队标记：重建是异步的，期间状态又变了就补一次。
bool _trayRebuilding = false;
bool _trayRebuildQueued = false;

/// 当前这首歌所在的歌单名（可能在多个里）。
List<String> _playlistsContaining(Track? track) {
  if (track == null) return const [];
  return playlistsModel.playlists
      .where((p) => p.tracks.any((t) => t.cid == track.cid))
      .map((p) => p.name)
      .toList();
}

/// 曲目 / 播放状态 / 专辑名 / 歌单归属 / 歌单结构 / 专辑缓存
/// 任一变化时重建托盘菜单并更新悬停提示。
/// 播放进度那种 5Hz 通知在这里只做一次字符串比较。
Future<void> _refreshTrayInfo() async {
  final track = playerModel.current;
  final inLists = _playlistsContaining(track);
  // 歌单结构和专辑缓存数量参与签名：增删歌单 / 访问新专辑都要重建
  final playlistsSig = playlistsModel.playlists
      .map((p) => '${p.name}:${p.tracks.length}')
      .join(',');
  final signature =
      '${track?.cid}|${playerModel.playing}|'
      '${library.albumNameOf(track?.albumCid ?? "")}|${inLists.join(",")}|'
      '$playlistsSig|${SirenApi.sessionAlbumDetails.length}';
  if (signature == _lastTraySignature) return;
  _lastTraySignature = signature;

  if (_trayRebuilding) {
    _trayRebuildQueued = true;
    return;
  }
  _trayRebuilding = true;
  try {
    await _rebuildTrayMenu(inLists);
  } finally {
    _trayRebuilding = false;
    if (_trayRebuildQueued) {
      _trayRebuildQueued = false;
      unawaited(_refreshTrayInfo());
    }
  }
}

Future<void> _rebuildTrayMenu(List<String> inLists) async {
  final track = playerModel.current;
  final items = <MenuItemBase>[];

  if (track != null) {
    final album = library.albumNameOf(track.albumCid);
    final artist = track.artists.isEmpty ? '' : track.artists.first;
    // 悬停提示：歌名 - 艺人 + 专辑 + 歌单归属
    final tooltipLines = [
      '正在播放：${track.name}${artist.isEmpty ? '' : ' - $artist'}',
      if (album.isNotEmpty) '专辑：$album',
      if (inLists.isNotEmpty) '歌单：${inLists.join('、')}',
    ];
    await _systemTray.setToolTip(tooltipLines.join('\n'));

    // 菜单顶部的灰色信息行（enabled: false = 只展示不可点）
    items.add(MenuItemLabel(label: track.name, enabled: false));
    if (album.isNotEmpty) {
      items.add(MenuItemLabel(label: '专辑：$album', enabled: false));
    }
    items.add(
      MenuItemLabel(
        label: inLists.isEmpty ? '不在任何歌单' : '歌单：${inLists.join('、')}',
        enabled: false,
      ),
    );
    items.add(MenuSeparator());
  }

  // 播放控制
  items.addAll([
    MenuItemLabel(
      label: playerModel.playing ? '暂停' : '播放',
      onClicked: (_) => unawaited(playerModel.toggle()),
    ),
    MenuItemLabel(
      label: '上一首',
      onClicked: (_) => unawaited(playerModel.previous()),
    ),
    MenuItemLabel(
      label: '下一首',
      onClicked: (_) => unawaited(playerModel.next()),
    ),
    MenuSeparator(),
  ]);

  // 歌单子菜单：每个歌单 → 每首曲目（点了就从那首开始放整个歌单）
  final playlists = playlistsModel.playlists;
  final playlistSubitems = <MenuItemBase>[];
  for (final playlist in playlists) {
    if (playlist.tracks.isEmpty) continue;
    final tracks = playlist.tracks;
    playlistSubitems.add(
      SubMenu(
        label: '${playlist.name}（${tracks.length}）',
        children: [
          for (final (i, t) in tracks.indexed)
            MenuItemLabel(
              label: '${i + 1}. ${t.name}',
              onClicked: (_) =>
                  unawaited(playerModel.playQueue(tracks, start: i)),
            ),
        ],
      ),
    );
  }
  if (playlistSubitems.isNotEmpty) {
    items.add(SubMenu(label: '歌单', children: playlistSubitems));
  }

  // 专辑子菜单：数据来自会话内存缓存（本次运行打开过的专辑）。
  // 当前播放的专辑不在会话缓存里就拉一次，拉完 _refreshTrayInfo
  // 会被播放器的周期通知再次触发，菜单自己补上。
  if (track != null &&
      !SirenApi.sessionAlbumDetails.any((d) => d.cid == track.albumCid)) {
    unawaited(
      SirenApi.albumDetail(track.albumCid).then((_) => _refreshTrayInfo()),
    );
  }
  final albumDetails = SirenApi.sessionAlbumDetails;
  albumDetails.sort(
    (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
  );
  if (albumDetails.isNotEmpty) {
    items.add(
      SubMenu(
        label: '专辑',
        children: [
          for (final detail in albumDetails)
            SubMenu(
              label: '${detail.name}（${detail.songs.length}）',
              children: [
                for (final (i, t) in detail.songs.indexed)
                  MenuItemLabel(
                    label: '${i + 1}. ${t.name}',
                    onClicked: (_) => unawaited(
                      playerModel.playQueue(detail.songs, start: i),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  // 窗口与退出
  items.addAll([
    MenuSeparator(),
    MenuItemLabel(
      label: '显示主窗口',
      onClicked: (_) => unawaited(_showWindow()),
    ),
    MenuItemLabel(
      label: '隐藏主窗口',
      onClicked: (_) => unawaited(windowManager.hide()),
    ),
    MenuSeparator(),
    MenuItemLabel(
      label: '退出',
      onClicked: (_) => unawaited(_exitFromTray()),
    ),
  ]);

  final menu = Menu();
  await menu.buildFrom(items);
  await _systemTray.setContextMenu(menu);
}

Future<void> _showWindow() async {
  await windowManager.show();
  await windowManager.focus();
}

Future<void> _toggleWindow() async {
  if (await windowManager.isVisible()) {
    await windowManager.hide();
  } else {
    await _showWindow();
  }
}

/// 托盘菜单的「退出」。preventClose 拦得住 WM_CLOSE，拦不住 destroy。
Future<void> _exitFromTray() async {
  try {
    await _systemTray.destroy();
  } catch (_) {}
  await windowManager.destroy();
}

/// 仅 debug：调试服务扩展。release 包 kDebugMode 为 false，
/// 注册根本不会发生，不影响发布产物。
void _registerDebugExtensions() {
  if (!kDebugMode) return;

  developer.registerExtension('ext.podenco/state', (method, params) async {
    final state = {
      'loading': playerModel.loading,
      'playing': playerModel.playing,
      'posMs': playerModel.position.inMilliseconds,
      'durMs': playerModel.duration.inMilliseconds,
      'error': playerModel.error,
      'hasDetail': playerModel.detail != null,
      'cid': playerModel.current?.cid,
      'historyLen': historyModel.tracks.length,
      'queued': downloader.pendingTracks.length,
    };
    return developer.ServiceExtensionResponse.result(jsonEncode(state));
  });

  developer.registerExtension('ext.podenco/toggle', (method, params) async {
    unawaited(playerModel.toggle());
    return developer.ServiceExtensionResponse.result(
      jsonEncode({'triggered': true}),
    );
  });

  // 弹幕引擎内部状态：屏上到底有几条、有没有「同时间戳同文本」的重复、
  // 暂停时引擎有没有真的停。以前这些问题只能靠肉眼盯截图，现在读一个
  // JSON 就能断言。
  //
  // 必须注册在 main()：DWDS 只认 isolate 启动阶段注册的扩展，运行期
  // 动态注册的 handler 调用时一律回落成 "Unexpected null value" （试过，
  // 连返回常量都会失败）。
  developer.registerExtension('ext.podenco/dm', (method, params) async {
    final snapshot =
        BiliDanmakuOverlayState.active?.probeSnapshot() ?? {'mounted': false};
    return developer.ServiceExtensionResponse.result(jsonEncode(snapshot));
  });
}

/// 状态落盘诊断钩子：debug 包默认开；release 包要设环境变量
/// `PODENCO_DIAG=1` 才开（见 main() 里的调用处）。
///
/// 这台机器的播放问题只在其真实运行环境里复现得出来，显示又是虚拟
/// 适配器 + 串流，肉眼验证不可靠 —— 所以把播放器状态每秒写到临时目录，
/// 自动化验证直接读文件拿时间线。等播放问题彻底稳定后移除。
void _registerDebugFileHooks() {
  final temp = Directory.systemTemp.path;
  final stateFile = File('$temp${Platform.pathSeparator}podenco_state.log');
  final triggerFile = File('$temp${Platform.pathSeparator}podenco_play.trigger');

  // 上次运行的旧日志清掉
  try {
    if (stateFile.existsSync()) stateFile.deleteSync();
  } catch (_) {}

  // 日志上限 2MB：长时间挂着也不会把临时目录写满，超了就从头再记
  const maxStateLogBytes = 2 * 1024 * 1024;

  Timer.periodic(const Duration(seconds: 1), (_) {
    try {
      if (stateFile.existsSync() && stateFile.lengthSync() > maxStateLogBytes) {
        stateFile.writeAsStringSync('');
      }
      final line = jsonEncode({
        't': DateTime.now().toIso8601String(),
        'loading': playerModel.loading,
        'playing': playerModel.playing,
        'posMs': playerModel.position.inMilliseconds,
        'durMs': playerModel.duration.inMilliseconds,
        'error': playerModel.error,
        'hasDetail': playerModel.detail != null,
        'cid': playerModel.current?.cid,
        'queued': downloader.pendingTracks.length,
        'historyLen': historyModel.tracks.length,
      });
      stateFile.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    } catch (_) {}
  });

  Timer.periodic(const Duration(milliseconds: 500), (_) async {
    try {
      if (await triggerFile.exists()) {
        final what = await triggerFile.readAsString();
        await triggerFile.delete();
        // 文件内容：空/'toggle' = 点播放；'seekEnd' = 拨到歌曲末尾；
        // 'queueAll' = 对当前这首歌所在的专辑跑一遍批量入队，
        // 结果写回状态文件（诊断批量下载管线用）
        if (what.trim() == 'seekEnd' && playerModel.hasTrack) {
          final dur = playerModel.duration;
          final target = dur > const Duration(seconds: 4)
              ? dur - const Duration(seconds: 2)
              : Duration.zero;
          unawaited(playerModel.seek(target));
        } else if (what.trim() == 'queueAll' && playerModel.hasTrack) {
          final albumCid = playerModel.current!.albumCid;
          try {
            final detail = await SirenApi.albumDetail(albumCid);
            final result = await downloader.queueAll(detail.songs);
            stateFile.writeAsStringSync(
              'queueAll: added=${result.added} skipped=${result.skipped} '
              'blocked=${result.blockedReason ?? "-"}\n',
              mode: FileMode.append,
              flush: true,
            );
          } catch (e) {
            stateFile.writeAsStringSync(
              'queueAll: threw $e\n',
              mode: FileMode.append,
              flush: true,
            );
          }
        } else {
          unawaited(playerModel.toggle());
        }
      }
    } catch (_) {}
  });
}

/// 应用外壳。只干两件事：定主题、指定首页。
///
/// 主题特意保持 Material 3 默认外观 —— 不改圆角、不改字体、不叠渐变。
/// 种子色用户可在设置页改（默认是琥珀，跟塞壬的黄色调对得上），
/// 其余配色全由 M3 从这一颗色推导。
class PodencoApp extends StatefulWidget {
  const PodencoApp({super.key});

  /// 调试查询串钩子要在 runApp 之后主动 push 视频页，需要一个外层能抓到的
  /// Navigator key。release 里没人用它，留着也无副作用。
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  @override
  State<PodencoApp> createState() => _PodencoAppState();
}

class _PodencoAppState extends State<PodencoApp> {
  // 种子色一变就要重新推导整套配色（ColorScheme.fromSeed 要做 HCT 量化，
  // 一次几毫秒）。缓存在这里，免得每次 build 都算两遍。
  Color? _builtFor;
  ThemeData? _light;
  ThemeData? _dark;

  void _ensureTheme(Color seed) {
    if (seed == _builtFor) return;
    _builtFor = seed;
    _light = appTheme(seed, Brightness.light);
    _dark = appTheme(seed, Brightness.dark);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Color>(
      valueListenable: ThemeSeedStore.notifier,
      builder: (context, seed, _) {
        _ensureTheme(seed);
        return MaterialApp(
          title: 'Podenco Music',
          debugShowCheckedModeBanner: false,
          navigatorKey: PodencoApp.navigatorKey,
          theme: _light,
          darkTheme: _dark,
          // 跟随系统。桌面上想在标题栏里切换的话，把这里改成固定值即可。
          // 换种子色时 MaterialApp 内部的 AnimatedTheme 会做一次颜色过渡。
          themeMode: ThemeMode.system,
          home: const HomePage(),
        );
      },
    );
  }
}
