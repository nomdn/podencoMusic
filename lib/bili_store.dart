import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'bili_api.dart';

/// 登录后拿到的哔哩哔哩账号。
///
/// 只存展示需要的信息 + 一个 cookie 串。cookie 是明文存在本地存档里的，
/// 和浏览器保存登录态是同一个性质 —— 这是「用自己账号登录」的必然代价，
/// 所以界面上要明确写出来，并给一个退出登录的入口。
class BiliSession {
  const BiliSession({
    required this.mid,
    required this.name,
    required this.face,
    required this.cookie,
  });

  final int mid;
  final String name;
  final String face;

  /// 完整 Cookie 请求头，包含 SESSDATA / bili_jct 等
  final String cookie;

  /// 会话是否算「登录着」。
  ///
  /// 只看 mid，不看 cookie：走反代时凭证在服务端手里，客户端手上的可能是
  /// 一张空 cookie 的会话 —— 有些账号扫码成功后 `data.url` 是空的，凭证
  /// 只经 Set-Cookie 落到反代，浏览器读不到。能问到 mid 就说明刚才认证成功。
  ///
  /// 「反代关掉 + 本地没 cookie」这种真用不了的情况，由 [BiliModel.setProxy]
  /// 清掉会话，不会留下「看着登录、请求全是匿名」的假状态。
  bool get isValid => mid > 0;

  Map<String, dynamic> toJson() => {
    'mid': mid,
    'name': name,
    'face': face,
    'cookie': cookie,
  };

  factory BiliSession.fromJson(Map<String, dynamic> json) => BiliSession(
    mid: (json['mid'] as num?)?.toInt() ?? 0,
    name: json['name'] as String? ?? '',
    face: json['face'] as String? ?? '',
    cookie: json['cookie'] as String? ?? '',
  );
}

/// 哔哩哔哩数据源的本地状态：开关 + 登录态。
///
/// 做成 ChangeNotifier，是因为「设置页里打开开关」要立刻让搜索页
/// 多出一个来源分段，不能等下次进页面才生效。
class BiliModel extends ChangeNotifier {
  static const _enabledKey = 'bili_source_enabled_v1';
  static const _sessionKey = 'bili_session_v1';
  static const _proxyKey = 'bili_proxy_v1';
  static const _sidKey = 'bili_sid_v1';

  /// Web 版自带的默认反代地址。
  ///
  /// 浏览器直连 B站三道墙全撞：`Origin` 头绕不开、`Referer` 改不了、
  /// 跨域 `Set-Cookie` 被丢，所以网页版没有反代等于整个数据源不可用。
  /// 这里预置一个可用地址，打开网页就能搜、能扫码，不必先自己去部署一个。
  ///
  /// **只影响 Web**：桌面和移动端由 mpv 自己带请求头，媒体流还走直连，
  /// 硬塞一个第三方地址只会把请求多绕一跳。
  static const webDefaultProxy = 'https://podenco-bili.api.wsmdn.top';

  bool _enabled = false;
  BiliSession? _session;
  bool _loaded = false;

  /// 上次启动时服务端明确否掉了本地凭证，登录态已被清掉。
  ///
  /// 只为了让界面能说一句「登录已失效，请重新登录」——否则用户看到的就是
  /// 「我明明登录了，怎么清晰度只有 480P」，然后永远查不到原因。
  bool _sessionDropped = false;

  /// 用户配置的反代地址。空串表示直连B站。
  ///
  /// 这个值只是"用户的意愿"，实际是否生效要看 [proxyActive]：
  /// 反代连不上时会自动退回直连，免得配错一个字整个数据源就废掉。
  String _proxy = '';
  bool _proxyActive = false;

  /// 数据源开关。关掉时搜索页完全不出现 B站相关的东西，
  /// 也不会发任何 B站请求。
  bool get enabled => _enabled;
  bool get loaded => _loaded;

  String get proxy => _proxy;

  /// 反代是否真的在用（配置存在且服务可达）
  bool get proxyActive => _proxyActive;

  BiliSession? get session => _session;
  bool get loggedIn => _session?.isValid ?? false;

  /// 见 [_sessionDropped]。启动时验过、服务端不认的那一次为 true。
  bool get sessionDropped => _sessionDropped;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(_enabledKey) ?? false;

    // 存档里是 null 才用默认值 —— 空串表示用户主动关掉了反代（走直连），
    // 那种意愿必须尊重，不能下次启动又把默认地址塞回来。
    //
    // 反代只服务 Web：浏览器既发不出 Cookie 头，也不许跨域带 Origin 打
    // api.bilibili.com。桌面和移动端直连更快也更简单，设置项已经不再显示，
    // 所以这里的存档值一律不采纳 —— 否则老用户会卡在「开关没了、请求却还在
    // 绕反代」这种关不掉的状态里。存档本身留着不删。
    final savedProxy = prefs.getString(_proxyKey);
    _proxy = kIsWeb ? (savedProxy ?? webDefaultProxy) : '';

    // 先把本地登录态读出来：下面恢复反代时要用它把凭证补回服务端
    final raw = prefs.getString(_sessionKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final session = BiliSession.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
        _session = session.isValid ? session : null;
      } catch (_) {
        // 存档坏了就当没登录，不值得为它崩一次启动
        _session = null;
      }
    }

    // 反代要在任何B站请求之前生效，所以这里等它一次。
    //
    // 桌面/移动端只在「开了数据源且配了反代」时才等 —— 没开 B站源的人
    // 完全不受影响，否则一个填错的地址会让所有人启动都卡一下。
    //
    // Web 是例外：默认地址是随包发的，设置页首帧就要显示这条链路通不通，
    // 登录按钮、搜索入口也都靠 proxyActive 判断能不能点。不去连一次，
    // 界面会对着一个能用的地址说「不可达」。代价是反代真的挂了时启动多等
    // 一次探测（客户端 5 秒超时封顶），这个交换划算。
    if ((_enabled || kIsWeb) && _proxy.isNotEmpty) {
      // 复用上次那张票：新建的会话在服务端是空壳，
      // 而客户端的凭证是持久的，两者一错开就会出现「界面说已登录、请求却是匿名」
      _proxyActive = await BiliApi.restoreProxy(
        _proxy,
        prefs.getString(_sidKey),
      );
      if (!_proxyActive) {
        debugPrint('[bili] 反代不可用，已退回直连：$_proxy');
      } else {
        await _persistSid();
        // 服务端会话可能刚重建过（重启 / 换机器），把本地凭证推回去
        final session = _session;
        if (session != null && session.cookie.isNotEmpty) {
          await BiliApi.importSession(cookie: session.cookie, mid: session.mid);
        }
      }
    }

    // 存档里的登录态只证明「曾经登录成功」。B站 作废会话之后，界面照样显示
    // 已登录，但每个请求都是匿名的：清晰度被降到 480P、收藏空、发不出评论。
    // 所以启动后要问服务端一次 —— 但**不能等**这次请求：main() 里是
    // `await biliModel.load()`，卡 15 秒超时等于启动白屏。
    _loaded = true;
    notifyListeners();
    unawaited(_verifySession());
  }

  /// 向服务端确认本地凭证还有效，被否掉就清登录态。
  ///
  /// 判据只有一条：nav 明确回 -101「账号未登录」。断网、超时、风控
  /// （-352 之类）一律保持原状 —— 宁可留个假登录，也不能因为网络抖动
  /// 把用户踢下线。
  Future<void> _verifySession() async {
    final session = _session;
    // 反代模式跳过：凭证在服务端，本地 cookie 可能本来就是空的，
    // 清本地态等于把用户手上唯一的凭证也丢了
    if (session == null || _proxyActive) return;
    final alive = await BiliApi.probeSession();
    // 探测期间用户可能已经重新登录 / 主动退出，这时不能按旧结论办事
    if (alive != false || !identical(_session, session)) return;
    debugPrint('[bili] 服务端已不认这份凭证，清除本地登录态');
    _session = null;
    _sessionDropped = true;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_sessionKey);
  }

  /// 把 sid 存起来。不存的话每次启动都换一张新票，
  /// 服务端那份登录态就成了一座孤岛 —— 前端还以为自己登录着。
  Future<void> _persistSid() async {
    final prefs = await SharedPreferences.getInstance();
    final sid = BiliApi.sid;
    if (sid == null || sid.isEmpty) {
      await prefs.remove(_sidKey);
    } else {
      await prefs.setString(_sidKey, sid);
    }
  }

  /// 保存反代地址。返回 false 表示地址不可达，配置没写下去。
  ///
  /// 传空串是关闭反代、回到直连。
  Future<bool> setProxy(String value) async {
    final ok = await BiliApi.setProxy(value);
    if (!ok) return false;

    _proxy = BiliApi.proxyBase;
    _proxyActive = _proxy.isNotEmpty;

    final prefs = await SharedPreferences.getInstance();
    if (_proxy.isEmpty) {
      // 存空串而不是删键：Web 版把「没有配置」当成「用自带的默认反代」，
      // 删了键下次启动默认地址又会回来，用户根本关不掉。
      await prefs.setString(_proxyKey, '');
      await prefs.remove(_sidKey);
      // 关掉反代之后，凭证只剩服务端那一份。本地没有 cookie 的会话在直连
      // 模式下什么都做不了，留着只会变成「显示已登录、收藏却是空的」
      final session = _session;
      if (session != null && session.cookie.isEmpty) {
        _session = null;
        await prefs.remove(_sessionKey);
      }
    } else {
      await prefs.setString(_proxyKey, _proxy);
      await _persistSid();
      // 新反代上这张票对应的是空会话，把本地凭证补过去，免得再扫一次码
      final session = _session;
      if (session != null && session.cookie.isNotEmpty) {
        await BiliApi.importSession(cookie: session.cookie, mid: session.mid);
      }
    }

    notifyListeners();
    return true;
  }

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, value);
  }

  Future<void> setSession(BiliSession? session) async {
    _session = session;
    // 登录后顺手把开关打开 —— 用户扫完码一定是想用它
    if (session != null && !_enabled) {
      _enabled = true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_enabledKey, true);
    }
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    if (session == null) {
      await prefs.remove(_sessionKey);
    } else {
      await prefs.setString(_sessionKey, jsonEncode(session.toJson()));
    }
    // 登录成功这一刻必须确保 sid 已落盘：凭证在服务端，
    // 而凭证的钥匙是 sid，弄丢了就要重新扫码
    await _persistSid();
  }
}

/// 全局单例。
final biliModel = BiliModel();
