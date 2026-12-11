import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../bili_api.dart';
import '../bili_models.dart';
import '../bili_store.dart';
import 'copyable_text.dart';

/// 视频评论区的浏览 + 发送。
///
/// 作为独立组件挂在视频下方：视频页只管播放器，评论区自己拉数据、
/// 自己分页、自己处理发送后的刷新，避免把 300 行的视频页再撑大。
class BiliReplySection extends StatefulWidget {
  const BiliReplySection({super.key, required this.bvid});

  final String bvid;

  @override
  State<BiliReplySection> createState() => BiliReplySectionState();
}

/// 公开的 State，是为了让视频页通过 GlobalKey 驱动「滚到底自动翻页」。
/// 评论区本身不是滚动源（它挂在视频页的 SingleChildScrollView 里），
/// 收不到 ScrollNotification，只能由外层把「快到底了」这个消息递进来。
class BiliReplySectionState extends State<BiliReplySection> {
  final _input = TextEditingController();
  final List<BiliReply> _replies = [];

  /// 本次进入页面后自己发过的评论。
  ///
  /// 评论列表第一页是按热度排的，刚发的那条一定落在末尾甚至第二页，
  /// 所以发完不能靠「重新拉第一页」来让它出现 —— 只能本地插一条，
  /// 并且刷新时也留着，不然用户点一下刷新自己的评论就没了。
  final List<BiliReply> _justSent = [];
  int? _nextPage;
  bool _loading = false;
  String? _error;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load(1));
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  /// 父页滚到接近底部时调用。没有下一页、或者已经在加载，就当没这回事。
  void loadMore() {
    if (_loading || _nextPage == null || _autoPageBlocked) return;
    unawaited(_load(_nextPage!));
  }

  /// 翻页失败后自动翻页就停下：失败不会清掉 _nextPage，滚动事件又几乎每帧
  /// 都来，不拦住的话断网时会一帧一个请求、错误提示来回闪。
  /// 用户点「重试」才放开。
  bool _autoPageBlocked = false;

  void _retryMore() {
    if (_loading || _nextPage == null) return;
    setState(() => _autoPageBlocked = false);
    unawaited(_load(_nextPage!));
  }

  Future<void> _load(int page) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await BiliApi.fetchReplies(widget.bvid, page: page);
      if (!mounted) return;
      setState(() {
        // 列表按 rpid 当 key，同一个 rpid 绝不能出现两次：自己刚发的那条
        // 常在后面几页又被接口返回一次，热度排序变动时前后两页也会重叠。
        if (page == 1) {
          _replies.clear();
          final seen = <String>{for (final r in result.replies) r.rpid};
          // 自己刚发的置顶保留：接口返回里已经有了就按 rpid 去重，
          // 不然会出现两条一模一样的「刚刚」。
          _replies.addAll(_justSent.where((mine) => seen.add(mine.rpid)));
          final added = <String>{};
          _replies.addAll(result.replies.where((r) => added.add(r.rpid)));
        } else {
          final seen = <String>{for (final r in _replies) r.rpid};
          _replies.addAll(result.replies.where((r) => seen.add(r.rpid)));
        }
        _nextPage = result.nextPage;
        _loading = false;
        _autoPageBlocked = false;
      });
    } on BiliException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
        if (page > 1) _autoPageBlocked = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '评论加载失败：$e';
        _loading = false;
        if (page > 1) _autoPageBlocked = true;
      });
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    if (!biliModel.loggedIn) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('需要登录后才能发评论')));
      return;
    }
    setState(() => _sending = true);
    try {
      final rpid = await BiliApi.postReply(widget.bvid, text);
      if (!mounted) return;
      _input.clear();
      // 接口确认成功后就地插一条，不去重拉列表 —— 新评论在热度排序里
      // 排在很后面，重拉的结果就是「发出去了但看不见」。
      final session = biliModel.session;
      if (session != null) {
        final mine = BiliReply(
          rpid: rpid ?? 'pending-${DateTime.now().microsecondsSinceEpoch}',
          user: session.name,
          message: text,
          like: 0,
          timeText: '刚刚',
          face: session.face,
        );
        setState(() {
          _justSent.insert(0, mine);
          _replies.insert(0, mine);
        });
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('评论发送成功')));
    } on BiliException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('评论发送失败：$e')));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: theme.colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                Icon(
                  Icons.comment_outlined,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Text('评论', style: theme.textTheme.titleMedium),
                const SizedBox(width: 6),
                Text(
                  '${_replies.length}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),

          // 发送框
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    maxLines: 2,
                    minLines: 1,
                    maxLength: 2000,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: biliModel.loggedIn ? '发一条友善的评论…' : '登录后可发评论',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _sending ? null : _send,
                  child: _sending
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('发送'),
                ),
              ],
            ),
          ),

          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error, fontSize: 13),
              ),
            ),

          // 评论列表
          if (_loading && _replies.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_replies.isEmpty && !_loading)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Center(
                child: Text(
                  '还没有评论',
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            )
          else
            // 按 rpid 给 key：往顶部插自己刚发的评论时，后面每一条的位置
            // 都会往后挪，没有 key 的话它们的「已展开楼中楼」状态会串位。
            ..._replies.map(
              (r) => _ReplyTile(key: ValueKey(r.rpid), reply: r, bvid: widget.bvid),
            ),

          if (_loading && _replies.isNotEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_autoPageBlocked && _nextPage != null)
            // 翻页失败：自动翻页已暂停，等用户手动重试
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: OutlinedButton.icon(
                  onPressed: _retryMore,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('加载失败，点此重试'),
                ),
              ),
            )
          else if (_nextPage == null && _replies.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  '没有更多评论了',
                  style: TextStyle(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ),
            ),

          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

/// 头像：优先网络图片，加载失败/空地址回退到首字母。
/// cacheWidth 限制解码尺寸——评论头像原始图可能有 200px，列表里只需要 64px。
class _Avatar extends StatelessWidget {
  const _Avatar({required this.face, required this.name, this.radius = 16});

  final String face;
  final String name;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final letter = name.isEmpty ? '?' : name.substring(0, 1);
    final fallback = CircleAvatar(
      radius: radius,
      backgroundColor: theme.colorScheme.primaryContainer,
      child: Text(
        letter,
        style: TextStyle(
          color: theme.colorScheme.onPrimaryContainer,
          fontSize: 13,
        ),
      ),
    );
    if (face.isEmpty) return fallback;
    return CircleAvatar(
      radius: radius,
      backgroundColor: theme.colorScheme.primaryContainer,
      child: ClipOval(
        child: Image.network(
          face,
          width: radius * 2,
          height: radius * 2,
          fit: BoxFit.cover,
          // 评论头像列表里只显示 32px，别把原图整张解码进内存
          cacheWidth: 96,
          errorBuilder: (_, _, _) => fallback,
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            return SizedBox(
              width: radius * 2,
              height: radius * 2,
              child: Center(
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  value: progress.expectedTotalBytes == null
                      ? null
                      : progress.cumulativeBytesLoaded /
                            progress.expectedTotalBytes!,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ReplyTile extends StatefulWidget {
  const _ReplyTile({super.key, required this.reply, required this.bvid});

  final BiliReply reply;
  final String bvid;

  @override
  State<_ReplyTile> createState() => _ReplyTileState();
}

class _ReplyTileState extends State<_ReplyTile> {
  bool _expanded = false;
  bool _loadingSubs = false;
  List<BiliReply>? _allSubs;
  String? _subError;
  int _subPage = 1;
  bool _subHasMore = true;

  /// 这一楼里自己刚发的回复。楼中楼接口按时间正序、只给前几条，
  /// 自己刚发的那条不在里面，所以本地留着并在合并时补回去。
  final List<BiliReply> _myReplies = [];

  /// 楼中楼的输入框：点「回复」才展开，避免整页铺满输入框
  final _replyInput = TextEditingController();
  bool _replying = false;
  bool _sendingReply = false;

  @override
  void dispose() {
    _replyInput.dispose();
    super.dispose();
  }

  /// 回复这一条。走的是同一个发评论接口，只是多带一个 root/parent 指向本楼。
  Future<void> _sendReply() async {
    final text = _replyInput.text.trim();
    if (text.isEmpty) return;
    if (!biliModel.loggedIn) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('需要登录后才能回复')));
      return;
    }
    setState(() => _sendingReply = true);
    try {
      final rpid = await BiliApi.postReply(
        widget.bvid,
        text,
        parentRpid: widget.reply.rpid,
      );
      if (!mounted) return;
      _replyInput.clear();
      // 同主评论：楼中楼接口也只给前几条，重拉看不到自己刚发的，
      // 所以展开楼中楼并就地补一条。
      final session = biliModel.session;
      setState(() {
        _replying = false;
        _expanded = true;
        if (session != null) {
          final mine = BiliReply(
            rpid: rpid ?? 'pending-${DateTime.now().microsecondsSinceEpoch}',
            user: session.name,
            message: text,
            like: 0,
            timeText: '刚刚',
            face: session.face,
          );
          _myReplies.add(mine);
          _allSubs = [...(_allSubs ?? widget.reply.replies), mine];
        }
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('回复已发送')));
    } on BiliException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('回复发送失败：$e')));
    } finally {
      if (mounted) setState(() => _sendingReply = false);
    }
  }

  Future<void> _toggleExpand() async {
    if (_expanded) {
      setState(() => _expanded = false);
      return;
    }
    setState(() => _expanded = true);
    // 前 3 条主接口已经带了，只有回复数更多时才需要补拉
    if (widget.reply.rcount <= widget.reply.replies.length ||
        _allSubs != null) {
      return;
    }
    await _loadSubs(1, append: false);
  }

  Future<void> _loadSubs(int page, {required bool append}) async {
    if (_loadingSubs) return;
    setState(() {
      _loadingSubs = true;
      _subError = null;
    });
    try {
      final items = await BiliApi.fetchSubReplies(
        widget.bvid,
        widget.reply.rpid,
        page: page,
      );
      if (!mounted) return;
      setState(() {
        // 接口返回的往往包含主接口已带的前 3 条，按 rpid 去重后再合并
        final merged = <String, BiliReply>{};
        if (!append) {
          for (final s in widget.reply.replies) {
            merged[s.rpid] = s;
          }
        } else {
          for (final s in _allSubs ?? const <BiliReply>[]) {
            merged[s.rpid] = s;
          }
        }
        for (final s in items) {
          merged[s.rpid] = s;
        }
        // 自己刚发的那些接口不会返回（它们排在最后、还没进这一页），
        // 合并时补回去，不然一刷新就消失。
        for (final mine in _myReplies) {
          merged.putIfAbsent(mine.rpid, () => mine);
        }
        _allSubs = merged.values.toList();
        _subPage = page;
        _subHasMore = items.length >= 10;
        _loadingSubs = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _subError = '回复加载失败：$e';
        _loadingSubs = false;
        if (!append) {
          _allSubs = [...widget.reply.replies, ..._myReplies];
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reply = widget.reply;
    // 展开后用拉全的列表，没展开用主接口自带的前几条
    final subs = _expanded ? (_allSubs ?? reply.replies) : reply.replies;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Avatar(face: reply.face, name: reply.user),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      reply.user,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      reply.timeText,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                // 长按 / 右键可复制：评论区里经常要引用别人的话
                CopyableText(
                  reply.message,
                  label: '评论',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(
                      Icons.thumb_up_outlined,
                      size: 14,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${reply.like}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 18),
                    // 回复入口：展开一个只针对本楼的小输入框
                    InkWell(
                      onTap: () => setState(() => _replying = !_replying),
                      borderRadius: BorderRadius.circular(4),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.reply,
                              size: 14,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              _replying ? '取消回复' : '回复',
                              style: TextStyle(
                                color: theme.colorScheme.primary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                if (_replying) ...[
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _replyInput,
                          maxLines: 3,
                          minLines: 1,
                          maxLength: 1000,
                          autofocus: true,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '回复 @${reply.user}',
                            counterText: '',
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _sendingReply ? null : _sendReply,
                        child: _sendingReply
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('发送'),
                      ),
                    ],
                  ),
                ],
                // 楼中楼：只在有回复时才显示展开入口
                if (reply.rcount > 0 || subs.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  InkWell(
                    onTap: _toggleExpand,
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _expanded ? Icons.expand_less : Icons.expand_more,
                            size: 15,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            _expanded ? '收起回复' : '展开 ${reply.rcount} 条回复',
                            style: TextStyle(
                              color: theme.colorScheme.primary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (_expanded) ...[
                  if (_subError != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        _subError!,
                        style: TextStyle(
                          color: theme.colorScheme.error,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  for (final sub in subs) _SubReply(sub: sub),
                  if (_loadingSubs)
                    const Padding(
                      padding: EdgeInsets.all(8),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else if (_subHasMore && (subs.length < reply.rcount))
                    TextButton(
                      onPressed: () => _loadSubs(_subPage + 1, append: true),
                      child: const Text('加载更多回复'),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SubReply extends StatelessWidget {
  const _SubReply({required this.sub});

  final BiliReply sub;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Avatar(face: sub.face, name: sub.user, radius: 11),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sub.user,
                  style: TextStyle(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 2),
                CopyableText(
                  sub.message,
                  label: '回复',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
