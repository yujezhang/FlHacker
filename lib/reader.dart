import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoSliverRefreshControl;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'hn_data.dart';

String tr(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.startsWith('zh')
        ? chinese
        : english;

Color ink(BuildContext context) => p.Theme.of(context).colorScheme.onSurface;
Color muted(BuildContext context) =>
    p.Theme.of(context).colorScheme.onSurfaceVariant;
Color accent(BuildContext context) => p.Theme.of(context).colorScheme.primary;
Color hairline(BuildContext context) => ink(context).withValues(alpha: 0.09);

class FeedPage {
  FeedPage(this.ids, this.items, this.next);
  final List<int> ids;
  final List<HnItem> items;
  int next;
}

class BarSignals {
  final ChangeNotifier updates = ChangeNotifier();
  final ValueNotifier<bool> loading = ValueNotifier<bool>(false);
  void dispose() {
    updates.dispose();
    loading.dispose();
  }
}

Future<void> openPage(BuildContext context, Widget page) =>
    Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        pageBuilder: (context, animation, secondary) => page,
        transitionsBuilder: (context, animation, secondary, child) =>
            FadeTransition(opacity: animation, child: child),
        transitionDuration: const Duration(milliseconds: 180),
      ),
    );

class Reader extends StatefulWidget {
  const Reader({
    super.key,
    required this.prefs,
    required this.themeMode,
    required this.onModeChanged,
  });
  final SharedPreferences prefs;
  final p.ThemeMode themeMode;
  final ValueChanged<p.ThemeMode> onModeChanged;
  @override
  State<Reader> createState() => _ReaderState();
}

class _ReaderState extends State<Reader> {
  static const feeds = ['top', 'new', 'best', 'ask', 'show', 'job'];
  static const enFeeds = ['Top', 'New', 'Best', 'Ask', 'Show', 'Jobs'];
  static const zhFeeds = ['热门', '最新', '精选', '问答', '展示', '招聘'];

  final HnClient api = HnClient();
  final BarSignals signals = BarSignals();
  final ScrollController scroll = ScrollController();
  final TextEditingController searchController = TextEditingController();

  final Map<int, FeedPage> feedPages = {};
  final Map<String, double> scrollPositions = {};
  final Map<int, HnItem> offlineBookmarks = {};
  List<HnItem> searchResults = [];
  List<HnItem> savedResults = [];
  List<String> recentSearches = [];
  Set<int> savedIds = {};
  Timer? debounce;
  int tab = 0, selectedFeed = 0, generation = 0, searchPage = 0;
  bool busy = false, adding = false, hasSearchMore = false;
  String error = '';

  @override
  void initState() {
    super.initState();
    savedIds = widget.prefs.getStringList('saved')
            ?.map(int.tryParse)
            .whereType<int>()
            .toSet() ??
        <int>{};
    recentSearches = widget.prefs.getStringList('recentSearches') ?? [];
    try {
      final stored = widget.prefs.getString('savedItems');
      if (stored != null) {
        final decoded = jsonDecode(stored) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          offlineBookmarks[int.parse(entry.key)] =
              HnItem.from(Map<String, dynamic>.from(entry.value as Map));
        }
      }
    } catch (_) {
      offlineBookmarks.clear();
    }
    savedResults = savedIds.toList().reversed
        .map((id) => offlineBookmarks[id])
        .whereType<HnItem>()
        .toList();
    scroll.addListener(onScroll);
    unawaited(refresh());
  }

  String get positionKey => tab == 0 ? 'feed:$selectedFeed' : 'tab:$tab';
  void rememberScroll() {
    if (scroll.hasClients) scrollPositions[positionKey] = scroll.offset;
  }

  void restoreScroll(String key, {bool reset = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients || key != positionKey) return;
      final end = scroll.position.maxScrollExtent;
      final target = reset ? 0.0 : scrollPositions[key] ?? 0.0;
      scroll.jumpTo(min(max(0, target), end).toDouble());
    });
  }

  void onScroll() {
    if (!scroll.hasClients || busy || adding || error.isNotEmpty) return;
    if (scroll.position.extentAfter < 480) {
      if (tab == 0) {
        unawaited(loadMore());
      } else if (tab == 1 && hasSearchMore && searchResults.isNotEmpty) {
        unawaited(runSearch(more: true));
      }
    }
  }

  @override
  void dispose() {
    debounce?.cancel();
    searchController.dispose();
    scroll.dispose();
    signals.dispose();
    api.dispose();
    super.dispose();
  }

  Future<void> persistBookmarks() async {
    await widget.prefs.setStringList(
      'saved', savedIds.map((id) => id.toString()).toList());
    await widget.prefs.setString(
      'savedItems',
      jsonEncode(offlineBookmarks.map(
        (id, item) => MapEntry(id.toString(), item.toJson()),
      )),
    );
  }

  void toggleSaved(HnItem item) {
    setState(() {
      if (savedIds.contains(item.id)) {
        savedIds.remove(item.id);
        offlineBookmarks.remove(item.id);
      } else {
        savedIds.add(item.id);
        offlineBookmarks[item.id] = item;
      }
      if (tab == 2) {
        savedResults = savedIds.toList().reversed
            .map((id) => offlineBookmarks[id])
            .whereType<HnItem>()
            .toList();
      }
    });
    unawaited(persistBookmarks());
  }

  Future<void> refresh() async {
    final token = ++generation;
    final category = selectedFeed;
    setState(() { busy = true; adding = false; error = ''; });
    try {
      final ids = await api.feed(feeds[category]);
      final first = await api.items(ids.take(24));
      if (!mounted || token != generation) return;
      setState(() {
        feedPages[category] = FeedPage(ids, first, min(ids.length, 24));
      });
    } catch (_) {
      if (mounted && token == generation) {
        setState(() => error = tr(context, 'Unable to load stories. Retry.',
            '新闻加载失败，请重试。'));
      }
    } finally {
      if (mounted && token == generation) setState(() => busy = false);
    }
  }

  Future<void> loadMore() async {
    final page = feedPages[selectedFeed];
    if (page == null || adding || busy || page.next >= page.ids.length) return;
    final token = generation;
    final category = selectedFeed;
    final ids = page.ids.skip(page.next).take(20).toList();
    setState(() => adding = true);
    try {
      final items = await api.items(ids);
      if (!mounted || token != generation || category != selectedFeed) return;
      setState(() {
        page.items.addAll(items);
        page.next += ids.length;
        error = '';
      });
    } catch (_) {
      if (mounted && token == generation) {
        setState(() => error = tr(context, 'Failed to load more stories.',
            '加载更多新闻失败。'));
      }
    } finally {
      if (mounted && token == generation) setState(() => adding = false);
    }
  }

  void changeFeed(int index) {
    if (index == selectedFeed) return;
    rememberScroll();
    ++generation;
    setState(() {
      selectedFeed = index;
      busy = false;
      adding = false;
      error = '';
    });
    restoreScroll(positionKey);
    if (!feedPages.containsKey(index)) unawaited(refresh());
  }

  void changeTab(int index) {
    if (index == tab) return;
    rememberScroll();
    ++generation;
    setState(() { tab = index; busy = false; adding = false; error = ''; });
    restoreScroll(positionKey);
    if (index == 2) unawaited(loadSaved());
    if (index == 0 && !feedPages.containsKey(selectedFeed)) {
      unawaited(refresh());
    }
  }

  Future<void> loadSaved() async {
    final token = ++generation;
    setState(() {
      busy = true;
      error = '';
      savedResults = savedIds.toList().reversed
          .map((id) => offlineBookmarks[id])
          .whereType<HnItem>()
          .toList();
    });
    try {
      final fromNetwork = await api.items(savedIds.toList().reversed);
      if (!mounted || token != generation) return;
      final fetched = {for (final item in fromNetwork) item.id: item};
      setState(() {
        savedResults = savedIds.toList().reversed
            .map((id) => fetched[id] ?? offlineBookmarks[id])
            .whereType<HnItem>()
            .toList();
        for (final item in fromNetwork) {
          offlineBookmarks[item.id] = item;
        }
      });
      unawaited(persistBookmarks());
    } catch (_) {
      // Saved titles remain available offline.
    } finally {
      if (mounted && token == generation) setState(() => busy = false);
    }
  }

  Future<void> runSearch({bool more = false}) async {
    final query = searchController.text.trim();
    if (query.isEmpty) {
      ++generation;
      setState(() { searchResults = []; hasSearchMore = false; busy = false; });
      return;
    }
    if (more && (busy || adding || !hasSearchMore)) return;
    final token = more ? generation : ++generation;
    final requested = more ? searchPage + 1 : 0;
    setState(() {
      if (more) { adding = true; } else { busy = true; searchResults = []; }
      error = '';
    });
    try {
      final found = await api.search(query, requested);
      if (!mounted || token != generation || tab != 1) return;
      setState(() {
        searchPage = requested;
        searchResults = more ? [...searchResults, ...found] : found;
        hasSearchMore = found.length == 20;
      });
      if (!more) {
        recentSearches.remove(query);
        recentSearches.insert(0, query);
        if (recentSearches.length > 6) recentSearches.removeLast();
        unawaited(widget.prefs.setStringList('recentSearches', recentSearches));
      }
    } catch (_) {
      if (mounted && token == generation) {
        setState(() => error = tr(context, 'Search unavailable. Retry.',
            '搜索失败，请重试。'));
      }
    } finally {
      if (mounted && token == generation) {
        setState(() { busy = false; adding = false; });
      }
    }
  }

  Future<void> pullRefresh() {
    if (tab == 0) return refresh();
    if (tab == 1) return runSearch();
    return loadSaved();
  }

  void openStory(HnItem item) => unawaited(openPage(
    context,
    StoryDetail(
      story: item, api: api,
      isSaved: savedIds.contains(item.id),
      onSave: () => toggleSaved(item),
    ),
  ));

  void appearance() => unawaited(openPage(
    context, AppearancePage(
      mode: widget.themeMode, onChanged: widget.onModeChanged,
    ),
  ));

  Widget storyRow(HnItem story, int index) {
    final secondary = muted(context);
    final primary = ink(context);
    final a = accent(context);
    return Column(children: [
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => openStory(story),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 31,
              child: Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  (index + 1).toString().padLeft(2, '0'),
                  style: TextStyle(
                    fontSize: 12,
                    letterSpacing: 0.2,
                    fontWeight: FontWeight.w600,
                    color: secondary.withValues(alpha: 0.75),
                  ),
                ),
              ),
            ),
            Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(story.title.isEmpty ? tr(context, 'Untitled', '无标题') : story.title,
                  maxLines: 3, overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16.4, height: 1.3, fontWeight: FontWeight.w600,
                    letterSpacing: -0.2, color: primary,
                  )),
                const SizedBox(height: 7),
                Text(domain(story.url), maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: a)),
                const SizedBox(height: 8),
                Wrap(spacing: 9, runSpacing: 4, children: [
                  Text(story.score.toString() + ' ' +
                      tr(context, 'points', '分'),
                      style: TextStyle(fontSize: 12, color: secondary)),
                  Text(story.comments.toString() + ' ' +
                      tr(context, 'comments', '评论'),
                      style: TextStyle(fontSize: 12, color: secondary)),
                  if (story.author.isNotEmpty)
                    Text(story.author, style: TextStyle(fontSize: 12, color: secondary)),
                  Text(age(story.time), style: TextStyle(fontSize: 12, color: secondary)),
                ]),
              ],
            )),
            const SizedBox(width: 6),
            Semantics(
              button: true,
              label: savedIds.contains(story.id) ? 'Remove bookmark' : 'Bookmark story',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => toggleSaved(story),
                child: SizedBox(
                  width: 42, height: 45,
                  child: Center(child: Text(
                    savedIds.contains(story.id) ? '★' : '☆',
                    style: TextStyle(
                      fontSize: 23, color: savedIds.contains(story.id) ? a : secondary),
                  )),
                ),
              ),
            ),
          ]),
        ),
      ),
      Container(height: 0.7, color: hairline(context)),
    ]);
  }

  Widget filterBar() {
    final isChinese = Localizations.localeOf(context).languageCode == 'zh';
    return SizedBox(height: 52, child: ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      itemCount: feeds.length,
      separatorBuilder: (_, __) => const SizedBox(width: 7),
      itemBuilder: (context, index) {
        final selected = selectedFeed == index;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => changeFeed(index),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              color: selected
                ? accent(context).withValues(alpha: 0.14)
                : ink(context).withValues(alpha: 0.045),
            ),
            child: Center(child: Text(
              isChinese ? zhFeeds[index] : enFeeds[index],
              style: TextStyle(
                fontSize: 13.5, fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? accent(context) : muted(context),
              ),
            )),
          ),
        );
      },
    ));
  }

  Widget searchHeader() => Padding(
    padding: const EdgeInsets.fromLTRB(18, 20, 18, 10),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(tr(context, 'Find something interesting', '发现感兴趣的内容'),
        style: TextStyle(fontSize: 23, fontWeight: FontWeight.w700, color: ink(context))),
      const SizedBox(height: 14),
      p.SearchField(
        controller: searchController,
        hintText: tr(context, 'Stories, topics, people…', '搜索新闻、主题、作者…'),
        onChanged: (value) {
          debounce?.cancel();
          debounce = Timer(const Duration(milliseconds: 420), () {
            if (mounted && tab == 1) unawaited(runSearch());
          });
        },
        onSubmitted: () => unawaited(runSearch()),
      ),
      if (searchController.text.isNotEmpty)
        Align(alignment: Alignment.centerRight,
          child: p.TextButton(
            onPressed: () {
              debounce?.cancel();
              searchController.clear();
              ++generation;
              setState(() { searchResults = []; hasSearchMore = false; busy = false; });
            },
            child: Text(tr(context, 'Clear', '清除')),
          )),
      if (searchResults.isEmpty && searchController.text.isEmpty && recentSearches.isNotEmpty) ...[
        const SizedBox(height: 22),
        Text(tr(context, 'RECENT SEARCHES', '最近搜索'),
          style: TextStyle(fontSize: 11.5, letterSpacing: 1.0,
            fontWeight: FontWeight.w700, color: muted(context))),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8,
          children: recentSearches.map((term) => GestureDetector(
            onTap: () {
              searchController.text = term;
              unawaited(runSearch());
            },
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: ink(context).withValues(alpha: 0.055),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                child: Text(term, style: TextStyle(fontSize: 13, color: ink(context))),
              ),
            ),
          )).toList()),
      ],
    ]),
  );

  Widget emptyState() {
    final title = tab == 0
        ? tr(context, 'No stories yet', '暂无新闻')
        : tab == 1
            ? tr(context, 'Search Hacker News', '搜索 Hacker News')
            : tr(context, 'Your reading list is empty', '收藏夹还是空的');
    final detail = tab == 0
        ? tr(context, 'Pull down to retry.', '下拉即可重试。')
        : tab == 1
            ? tr(context, 'Try a topic, website or author.', '试试主题、网站或作者。')
            : tr(context, 'Tap the star on any story to save it here.',
                '点击新闻旁边的星标即可收藏。');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 90, horizontal: 20),
      child: Column(children: [
        Text(tab == 2 ? '☆' : tab == 1 ? '⌕' : 'Y',
          style: TextStyle(fontSize: 45, color: accent(context).withValues(alpha: 0.55))),
        const SizedBox(height: 12),
        Text(title, textAlign: TextAlign.center,
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ink(context))),
        const SizedBox(height: 8),
        Text(detail, textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: muted(context))),
      ]),
    );
  }

  Widget body() {
    final cache = feedPages[selectedFeed];
    final items = tab == 0 ? (cache?.items ?? <HnItem>[])
        : tab == 1 ? searchResults : savedResults;
    final paddingBottom = MediaQuery.paddingOf(context).bottom + 96;
    return CustomScrollView(
      controller: scroll,
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      slivers: [
        CupertinoSliverRefreshControl(onRefresh: pullRefresh),
        if (tab == 0)
          SliverToBoxAdapter(child: Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 10),
            child: filterBar())),
        if (tab == 1) SliverToBoxAdapter(child: searchHeader()),
        if (tab == 2) SliverToBoxAdapter(child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 22, 18, 20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr(context, 'Reading list', '阅读清单'),
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: ink(context))),
            const SizedBox(height: 7),
            Text(savedIds.length.toString() + ' ' +
                tr(context, 'saved stories · titles available offline',
                    '篇收藏 · 标题可离线查看'),
              style: TextStyle(color: muted(context), fontSize: 12.5)),
          ]),
        )),
        if (error.isNotEmpty) SliverToBoxAdapter(child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: Column(children: [
            Text(error, textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: accent(context))),
            const SizedBox(height: 8),
            p.TextButton(onPressed: () => unawaited(pullRefresh()),
              child: Text(tr(context, 'Try again', '重试'))),
          ]),
        )),
        if (busy && items.isEmpty)
          const SliverToBoxAdapter(child: Padding(
            padding: EdgeInsets.symmetric(vertical: 85),
            child: Center(child: p.ActivityIndicator(size: 27)),
          )),
        if (!busy && items.isEmpty && error.isEmpty)
          SliverToBoxAdapter(child: emptyState()),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList.builder(
            itemCount: items.length,
            itemBuilder: (context, index) => storyRow(items[index], index),
          ),
        ),
        SliverToBoxAdapter(child: Padding(
          padding: EdgeInsets.fromLTRB(18, 16, 18, paddingBottom),
          child: Center(child: adding
              ? const p.ActivityIndicator(size: 22)
              : tab == 0 && cache != null && cache.next < cache.ids.length
                ? p.TextButton(onPressed: () => unawaited(loadMore()),
                    child: Text(tr(context, 'Load more', '加载更多')))
                : tab == 1 && hasSearchMore
                  ? p.TextButton(onPressed: () => unawaited(runSearch(more: true)),
                      child: Text(tr(context, 'More results', '更多结果')))
                  : const SizedBox.shrink()),
        )),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => p.PrismScaffold(
    bar: p.ScaffoldBar(
      isCompact: false,
      listenable: signals.updates,
      loading: signals.loading,
      builder: (context) => p.AppBar(
        title: Row(mainAxisSize: MainAxisSize.min, children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFFFF6600),
              borderRadius: BorderRadius.circular(5),
            ),
            child: const SizedBox(width: 29, height: 29,
              child: Center(child: Text('Y',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700,
                  color: Color(0xFFFFFFFF))))),
          ),
          const SizedBox(width: 10),
          Text('FlHacker', style: TextStyle(
            fontWeight: FontWeight.w700, color: ink(context), fontSize: 20)),
        ]),
        actions: [
          p.TextButton(onPressed: appearance, child: Text(
            tr(context, 'Appearance', '外观'))),
          if (tab == 0)
            p.TextButton(onPressed: () => unawaited(refresh()),
              child: Text(tr(context, 'Refresh', '刷新'))),
        ],
      ),
    ),
    body: body(),
    foot: p.NavigationDock(
      selectedIndex: tab,
      onSelected: changeTab,
      destinations: [
        p.NavigationDockDestination(
          glyph: Glyphs.sort, label: tr(context, 'Stories', '新闻')),
        p.NavigationDockDestination(
          glyph: Glyphs.search, label: tr(context, 'Search', '搜索')),
        p.NavigationDockDestination(
          glyph: Glyphs.pin, label: tr(context, 'Saved', '收藏')),
      ],
    ),
  );
}

class AppearancePage extends StatefulWidget {
  const AppearancePage({super.key, required this.mode, required this.onChanged});
  final p.ThemeMode mode;
  final ValueChanged<p.ThemeMode> onChanged;
  @override
  State<AppearancePage> createState() => _AppearancePageState();
}

class _AppearancePageState extends State<AppearancePage> {
  final signals = BarSignals();
  late p.ThemeMode selection = widget.mode;
  @override
  void dispose() { signals.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    final modes = [p.ThemeMode.system, p.ThemeMode.light, p.ThemeMode.dark];
    final titles = [
      tr(context, 'Follow system', '跟随系统'),
      tr(context, 'Light', '浅色'),
      tr(context, 'Dark', '深色'),
    ];
    return p.PrismScaffold(
      bar: p.ScaffoldBar(
        isCompact: false, listenable: signals.updates, loading: signals.loading,
        builder: (context) => p.AppBar(
          leading: p.TextButton(onPressed: () => Navigator.of(context).pop(),
            child: Text(tr(context, 'Back', '返回'))),
          title: Text(tr(context, 'Appearance', '外观')),
        ),
      ),
      body: ListView(padding: EdgeInsets.fromLTRB(20,
        MediaQuery.paddingOf(context).top + 24, 20, 24), children: [
        Text(tr(context, 'Choose a theme', '选择主题'),
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: ink(context))),
        const SizedBox(height: 8),
        Text(tr(context, 'Your preference is saved on this device.',
          '你的选择将保存在此设备上。'),
          style: TextStyle(fontSize: 13, color: muted(context))),
        const SizedBox(height: 24),
        for (int i = 0; i < modes.length; i++)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              setState(() => selection = modes[i]);
              widget.onChanged(modes[i]);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 4),
              child: Row(children: [
                Expanded(child: Text(titles[i],
                  style: TextStyle(fontSize: 16, color: ink(context)))),
                Text(selection == modes[i] ? '✓' : '○',
                  style: TextStyle(fontSize: 21,
                    color: selection == modes[i] ? accent(context) : muted(context))),
              ]),
            ),
          ),
      ]),
    );
  }
}

class StoryDetail extends StatefulWidget {
  const StoryDetail({super.key, required this.story, required this.api,
    required this.isSaved, required this.onSave});
  final HnItem story;
  final HnClient api;
  final bool isSaved;
  final VoidCallback onSave;
  @override
  State<StoryDetail> createState() => _StoryDetailState();
}

class _StoryDetailState extends State<StoryDetail> {
  final signals = BarSignals();
  List<HnItem> topComments = [];
  late bool isSaved = widget.isSaved;
  bool loading = true, failed = false;
  HnItem? latest;

  @override
  void initState() { super.initState(); unawaited(load()); }
  @override
  void dispose() { signals.dispose(); super.dispose(); }

  Future<void> load() async {
    setState(() { loading = true; failed = false; });
    try {
      final item = await widget.api.item(widget.story.id, refresh: true)
          ?? widget.story;
      final replies = await widget.api.items(item.kids.take(35));
      if (mounted) setState(() { latest = item; topComments = replies; });
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void openArticle() {
    final item = latest ?? widget.story;
    final raw = item.url.isNotEmpty
        ? item.url
        : 'https://news.ycombinator.com/item?id=' + item.id.toString();
    final uri = safeUri(raw);
    if (uri != null) {
      unawaited(openPage(context, WebReaderPage(uri: uri, title: item.title)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final story = latest ?? widget.story;
    final secondary = muted(context);
    return p.PrismScaffold(
      bar: p.ScaffoldBar(
        isCompact: false, listenable: signals.updates, loading: signals.loading,
        builder: (context) => p.AppBar(
          title: Text(tr(context, 'Story', '文章')),
          leading: p.TextButton(onPressed: () => Navigator.of(context).pop(),
            child: Text(tr(context, 'Back', '返回'))),
          actions: [
            p.TextButton(onPressed: () {
              widget.onSave();
              setState(() => isSaved = !isSaved);
            }, child: Text(isSaved ? '★' : '☆')),
          ],
        ),
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: Padding(
            padding: EdgeInsets.fromLTRB(20,
              MediaQuery.paddingOf(context).top + 22, 20, 18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(domain(story.url).toUpperCase(),
                style: TextStyle(fontSize: 11.5, letterSpacing: 1.1,
                  fontWeight: FontWeight.w700, color: accent(context))),
              const SizedBox(height: 12),
              Text(story.title.isEmpty ? tr(context, 'Discussion', '讨论') : story.title,
                style: TextStyle(fontSize: 25.5, height: 1.23,
                  letterSpacing: -0.6, fontWeight: FontWeight.w700,
                  color: ink(context))),
              const SizedBox(height: 15),
              Wrap(spacing: 12, runSpacing: 6, children: [
                Text('▲ ' + story.score.toString() + ' ' +
                    tr(context, 'points', '分'),
                  style: TextStyle(fontSize: 12.5, color: secondary)),
                Text('◉ ' + story.comments.toString() + ' ' +
                    tr(context, 'comments', '评论'),
                  style: TextStyle(fontSize: 12.5, color: secondary)),
                Text(story.author + ' · ' + age(story.time),
                  style: TextStyle(fontSize: 12.5, color: secondary)),
              ]),
              const SizedBox(height: 22),
              Row(children: [
                Expanded(child: p.FilledButton(
                  onPressed: openArticle,
                  child: Text(tr(context, 'Read article', '阅读原文')))),
                const SizedBox(width: 10),
                p.OutlinedButton(
                  onPressed: () {
                    widget.onSave();
                    setState(() => isSaved = !isSaved);
                  },
                  child: Text(isSaved
                      ? tr(context, 'Saved', '已收藏')
                      : tr(context, 'Save', '收藏')),
                ),
              ]),
              if (story.text.isNotEmpty) ...[
                const SizedBox(height: 22),
                HnHtml(text: story.text, size: 15),
              ],
              const SizedBox(height: 26),
              Container(height: 0.8, color: hairline(context)),
              const SizedBox(height: 22),
              Row(children: [
                Expanded(child: Text(tr(context, 'DISCUSSION', '评论讨论'),
                  style: TextStyle(fontSize: 13, letterSpacing: 1,
                    fontWeight: FontWeight.w800, color: ink(context)))),
                Text(story.comments.toString(), style: TextStyle(
                    color: muted(context), fontSize: 13)),
              ]),
              const SizedBox(height: 14),
              if (failed)
                p.TextButton(onPressed: () => unawaited(load()),
                  child: Text(tr(context, 'Retry loading comments', '重新加载评论'))),
              if (loading) const Padding(padding: EdgeInsets.all(24),
                child: Center(child: p.ActivityIndicator(size: 24))),
              if (!loading && topComments.isEmpty)
                Padding(padding: const EdgeInsets.only(top: 14),
                  child: Text(tr(context, 'No comments to show', '暂无评论'),
                    style: TextStyle(color: secondary))),
            ]),
          )),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            sliver: SliverList.builder(
              itemCount: topComments.length,
              itemBuilder: (context, i) =>
                  ThreadComment(key: ValueKey(topComments[i].id),
                    item: topComments[i], api: widget.api),
            ),
          ),
          SliverToBoxAdapter(child: Padding(
            padding: EdgeInsets.fromLTRB(20, 18, 20,
              MediaQuery.paddingOf(context).bottom + 70),
            child: story.comments > topComments.length && !loading
                ? p.OutlinedButton(
                    onPressed: () => unawaited(openExternal(
                      'https://news.ycombinator.com/item?id=' + story.id.toString())),
                    child: Text(tr(context, 'View all on Hacker News',
                      '在 Hacker News 查看全部评论')))
                : const SizedBox.shrink(),
          )),
        ],
      ),
    );
  }
}

class HnHtml extends StatelessWidget {
  const HnHtml({super.key, required this.text, this.size = 14.2});
  final String text;
  final double size;
  @override
  Widget build(BuildContext context) => HtmlWidget(
    text,
    textStyle: TextStyle(
      fontSize: size, height: 1.54, color: ink(context),
    ),
    customStylesBuilder: (element) {
      if (element.localName == 'pre') {
        return {
          'font-family': 'monospace',
          'white-space': 'pre',
          'font-size': '12px',
        };
      }
      if (element.localName == 'code') {
        return {'font-family': 'monospace'};
      }
      return null;
    },
    onTapUrl: openExternal,
  );
}

class ThreadComment extends StatefulWidget {
  const ThreadComment({super.key, required this.item, required this.api,
    this.depth = 0});
  final HnItem item;
  final HnClient api;
  final int depth;
  @override
  State<ThreadComment> createState() => _ThreadCommentState();
}

class _ThreadCommentState extends State<ThreadComment> {
  bool collapsed = false, repliesVisible = false, fetching = false;
  List<HnItem> replies = [];
  String error = '';

  Future<void> toggleReplies() async {
    if (repliesVisible) {
      setState(() => repliesVisible = false);
      return;
    }
    if (replies.isNotEmpty) {
      setState(() => repliesVisible = true);
      return;
    }
    setState(() { fetching = true; error = ''; });
    try {
      final found = await widget.api.items(widget.item.kids.take(20));
      if (mounted) setState(() { replies = found; repliesVisible = true; });
    } catch (_) {
      if (mounted) setState(() => error = tr(context,
        'Unable to load replies.', '回复加载失败。'));
    } finally {
      if (mounted) setState(() => fetching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final secondary = muted(context);
    return Container(
      margin: EdgeInsets.only(left: widget.depth > 0 ? 11 : 0, bottom: 0),
      padding: EdgeInsets.only(left: widget.depth > 0 ? 12 : 0),
      decoration: widget.depth > 0
          ? BoxDecoration(border: Border(
              left: BorderSide(width: 2,
                color: accent(context).withValues(alpha: 0.22))))
          : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => collapsed = !collapsed),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(children: [
              Container(
                width: 5, height: 5,
                decoration: BoxDecoration(color: accent(context),
                  borderRadius: BorderRadius.circular(4)),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(
                (widget.item.author.isEmpty ? 'HN user' : widget.item.author) +
                    '  ·  ' + age(widget.item.time),
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600,
                  color: accent(context)),
              )),
              Text(collapsed ? '＋' : '－',
                style: TextStyle(color: secondary, fontSize: 18)),
            ]),
          ),
        ),
        if (!collapsed) ...[
          HnHtml(text: widget.item.text.isEmpty
            ? tr(context, '[deleted]', '[已删除]') : widget.item.text),
          if (widget.item.kids.isNotEmpty && widget.depth < 5)
            Padding(padding: const EdgeInsets.only(top: 6, bottom: 8),
              child: p.TextButton(
                onPressed: fetching ? null : () => unawaited(toggleReplies()),
                child: Text(fetching
                  ? tr(context, 'Loading…', '加载中…')
                  : repliesVisible ? tr(context, 'Hide replies', '收起回复')
                  : widget.item.kids.length.toString() + ' ' +
                      tr(context, 'replies  ↓', '条回复  ↓')),
              ),
            ),
          if (error.isNotEmpty) Text(error,
            style: TextStyle(color: accent(context), fontSize: 12)),
          if (repliesVisible)
            for (final item in replies)
              ThreadComment(key: ValueKey(item.id),
                item: item, api: widget.api, depth: widget.depth + 1),
          if (repliesVisible && widget.item.kids.length > 20)
            p.TextButton(onPressed: () => unawaited(openExternal(
              'https://news.ycombinator.com/item?id=' +
                  widget.item.id.toString())),
              child: Text(tr(context, 'Continue on HN', '在 HN 查看更多'))),
        ],
        if (widget.depth == 0) ...[
          const SizedBox(height: 12),
          Container(height: 0.7, color: hairline(context)),
        ],
      ]),
    );
  }
}

class WebReaderPage extends StatefulWidget {
  const WebReaderPage({super.key, required this.uri, required this.title});
  final Uri uri;
  final String title;
  @override State<WebReaderPage> createState() => _WebReaderPageState();
}

class _WebReaderPageState extends State<WebReaderPage> {
  final signals = BarSignals();
  late final WebViewController controller;
  bool loading = true;
  String error = '';

  @override
  void initState() {
    super.initState();
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) {
          if (mounted) setState(() { loading = true; error = ''; });
        },
        onPageFinished: (_) {
          if (mounted) setState(() => loading = false);
        },
        onWebResourceError: (failure) {
          if (mounted && failure.isForMainFrame == true) {
            setState(() {
              error = failure.description;
              loading = false;
            });
          }
        },
      ))
      ..loadRequest(widget.uri);
  }

  @override
  void dispose() { signals.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => p.PrismScaffold(
    bar: p.ScaffoldBar(
      isCompact: false, listenable: signals.updates, loading: signals.loading,
      builder: (context) => p.AppBar(
        title: Text(domain(widget.uri.toString()), maxLines: 1,
          overflow: TextOverflow.ellipsis),
        leading: p.TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr(context, 'Back', '返回'))),
        actions: [
          p.TextButton(onPressed: () => unawaited(controller.reload()),
            child: Text(tr(context, 'Reload', '重载'))),
          p.TextButton(onPressed: () => unawaited(openExternal(widget.uri.toString())),
            child: Text(tr(context, 'Browser', '浏览器'))),
        ],
      ),
    ),
    body: Padding(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: Stack(children: [
        WebViewWidget(controller: controller),
        if (loading) const Positioned(top: 10, left: 0, right: 0,
          child: Center(child: p.ActivityIndicator(size: 23))),
        if (error.isNotEmpty)
          Positioned(left: 20, right: 20, bottom: 30,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: p.Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(padding: const EdgeInsets.all(16),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(tr(context, 'Unable to display this website.',
                    '网页无法显示。'), style: TextStyle(color: ink(context))),
                  const SizedBox(height: 8),
                  p.OutlinedButton(
                    onPressed: () => unawaited(openExternal(widget.uri.toString())),
                    child: Text(tr(context, 'Open in browser', '在浏览器中打开'))),
                ]),
              ),
            ),
          ),
      ]),
    ),
  );
}
