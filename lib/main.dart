
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:prism_ui/prism_ui.dart' as p;
import 'package:prism_ui/icons/icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final pref = await SharedPreferences.getInstance();
  runApp(HackerApp(prefs: pref));
}
class HackerApp extends StatefulWidget {
  const HackerApp({super.key, required this.prefs});
  final SharedPreferences prefs;
  @override State<HackerApp> createState() => _HackerAppState();
}
class _HackerAppState extends State<HackerApp> {
  p.ThemeMode mode = p.ThemeMode.system;
  @override void initState() {
    super.initState();
    mode = p.ThemeMode.values.firstWhere(
      (m) => m.name == widget.prefs.getString('theme'),
      orElse: () => p.ThemeMode.system);
  }
  void changeTheme() {
    setState(() => mode = p.ThemeMode.values[(mode.index + 1) % p.ThemeMode.values.length]);
    unawaited(widget.prefs.setString('theme', mode.name));
  }
  @override Widget build(BuildContext context) => p.PrismApp(
    title: 'FlHacker',
    themeMode: mode,
    theme: p.ThemeData(colorScheme: p.ColorScheme.fromSeed(
      seedColor: const Color(0xffff6600), brightness: Brightness.light, style: p.ColorStyle.vivid)),
    darkTheme: p.ThemeData(colorScheme: p.ColorScheme.fromSeed(
      seedColor: const Color(0xffff6600), brightness: Brightness.dark, style: p.ColorStyle.soft)),
    localizationsDelegates: const [LabelsDelegate()],
    supportedLocales: const [Locale('en'), Locale('zh')],
    builder: (context, child) {
      final size = MediaQuery.sizeOf(context);
      return p.ViewScope(size: size, isMobile: size.width < 600, child: child!);
    },
    home: Reader(prefs: widget.prefs, onTheme: changeTheme),
  );
}
class Labels extends p.UiLocalizations {
  @override String get back => 'Back';
  @override String get cancel => 'Cancel';
  @override String get clearSearch => 'Clear search';
  @override String get close => 'Close';
  @override String get copy => 'Copy';
  @override String get cut => 'Cut';
  @override String get dialog => 'Dialog';
  @override String get hidePassword => 'Hide password';
  @override String get more => 'More';
  @override String get noSearchResults => 'No results';
  @override String get paste => 'Paste';
  @override String get reset => 'Reset';
  @override String get select => 'Select';
  @override String get search => 'Search';
  @override String get selectAll => 'Select all';
  @override String get showLess => 'Show less';
  @override String get showMore => 'Show more';
  @override String get showPassword => 'Show password';
  @override String get sort => 'Sort';
  @override String get submit => 'Submit';
}
class LabelsDelegate extends LocalizationsDelegate<p.UiLocalizations> {
  const LabelsDelegate();
  @override bool isSupported(Locale locale) => true;
  @override Future<p.UiLocalizations> load(Locale locale) => SynchronousFuture<p.UiLocalizations>(Labels());
  @override bool shouldReload(LabelsDelegate old) => false;
}
class HnItem {
  const HnItem({required this.id, required this.title, required this.author,
    required this.url, required this.text, required this.score, required this.comments,
    required this.time, required this.kids});
  final int id, score, comments, time;
  final String title, author, url, text;
  final List<int> kids;
  static int n(dynamic x) => x is num ? x.toInt() : int.tryParse(x.toString()) ?? 0;
  factory HnItem.from(Map<String,dynamic> x) => HnItem(
    id: n(x['id'] ?? x['objectID']),
    title: (x['title'] ?? x['story_title'] ?? '').toString(),
    author: (x['by'] ?? x['author'] ?? '').toString(),
    url: (x['url'] ?? x['story_url'] ?? '').toString(),
    text: (x['text'] ?? x['comment_text'] ?? '').toString(),
    score: n(x['score'] ?? x['points']), comments: n(x['descendants'] ?? x['num_comments']),
    time: n(x['time'] ?? x['created_at_i']),
    kids: (x['kids'] as List<dynamic>? ?? []).map(n).toList(),
  );
}
class HnApi {
  final http.Client client = http.Client();
  final cache = <int,HnItem>{};
  Future<dynamic> get(String url) async {
    final response = await client.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) throw Exception('HTTP error');
    return jsonDecode(response.body);
  }
  Future<List<int>> feed(String name) async =>
      (await get('https://hacker-news.firebaseio.com/v0/' + name + 'stories.json') as List<dynamic>)
        .map(HnItem.n).toList();
  Future<HnItem?> item(int id, {bool refresh = false}) async {
    if (!refresh && cache.containsKey(id)) return cache[id];
    final data = await get('https://hacker-news.firebaseio.com/v0/item/' + id.toString() + '.json');
    if (data is! Map<String,dynamic>) return null;
    final value = HnItem.from(data);
    cache[id] = value;
    return value;
  }
  Future<List<HnItem>> items(Iterable<int> ids) async {
    final all = await Future.wait(ids.map((id) => item(id).catchError((Object _) => null)));
    return all.whereType<HnItem>().toList();
  }
  Future<List<HnItem>> search(String query, int page) async {
    final data = await get('https://hn.algolia.com/api/v1/search?tags=story&hitsPerPage=20&query='
      + Uri.encodeQueryComponent(query) + '&page=' + page.toString()) as Map<String,dynamic>;
    return (data['hits'] as List<dynamic>).whereType<Map<String,dynamic>>()
      .map(HnItem.from).where((e) => e.id > 0 && e.title.isNotEmpty).toList();
  }
  void close() => client.close();
}
class Reader extends StatefulWidget {
  const Reader({super.key, required this.prefs, required this.onTheme});
  final SharedPreferences prefs;
  final VoidCallback onTheme;
  @override State<Reader> createState() => _ReaderState();
}
class _ReaderState extends State<Reader> {
  static const feeds = ['top','new','best','ask','show','job'];
  final api = HnApi();
  final search = TextEditingController();
  Timer? timer;
  int tab = 0, selectedFeed = 0, offset = 0, page = 0, request = 0;
  bool busy = false, loadingMore = false, hasMore = true;
  List<int> ids = [];
  List<HnItem> stories = [], results = [], saved = [];
  Set<int> bookmarks = {};
  String error = '';
  @override void initState() {
    super.initState();
    bookmarks = widget.prefs.getStringList('saved')?.map(int.parse).toSet() ?? {};
    refresh();
  }
  @override void dispose() {
    timer?.cancel(); search.dispose(); api.close(); super.dispose();
  }
  void toggle(int id) {
    setState(() { if (!bookmarks.add(id)) bookmarks.remove(id); });
    unawaited(widget.prefs.setStringList('saved', bookmarks.map((x) => x.toString()).toList()));
    if (tab == 2) loadSaved();
  }
  Future<void> refresh() async {
    final ticket = ++request;
    setState(() { busy = true; stories = []; ids = []; offset = 0; error = ''; });
    try {
      final fetched = await api.feed(feeds[selectedFeed]);
      if (!mounted || ticket != request) return;
      ids = fetched;
      await moreStories();
    } catch (_) {
      if (mounted && ticket == request) setState(() => error = 'Could not load stories. Check your connection.');
    } finally {
      if (mounted && ticket == request) setState(() => busy = false);
    }
  }
  Future<void> moreStories() async {
    if (loadingMore || offset >= ids.length) return;
    final ticket = request;
    final nextIds = ids.skip(offset).take(20).toList();
    setState(() => loadingMore = true);
    try {
      final fetched = await api.items(nextIds);
      if (mounted && ticket == request) setState(() { stories.addAll(fetched); offset += nextIds.length; });
    } catch (_) {
      if (mounted && ticket == request) setState(() => error = 'Could not load more stories.');
    } finally {
      if (mounted && ticket == request) setState(() => loadingMore = false);
    }
  }
  Future<void> doSearch({bool append = false}) async {
    final term = search.text.trim();
    if (term.isEmpty) { setState(() => results = []); return; }
    final ticket = ++request;
    final index = append ? page + 1 : 0;
    setState(() { busy = true; error = ''; if (!append) results = []; });
    try {
      final found = await api.search(term, index);
      if (!mounted || ticket != request) return;
      setState(() { page = index; results = append ? [...results, ...found] : found; hasMore = found.length == 20; });
    } catch (_) {
      if (mounted && ticket == request) setState(() => error = 'Search is unavailable.');
    } finally {
      if (mounted && ticket == request) setState(() => busy = false);
    }
  }
  Future<void> loadSaved() async {
    final ticket = ++request;
    setState(() { busy = true; error = ''; });
    try {
      final fetched = await api.items(bookmarks.toList().reversed);
      if (mounted && ticket == request) setState(() => saved = fetched);
    } catch (_) {
      if (mounted && ticket == request) setState(() => error = 'Bookmarks could not be loaded.');
    } finally {
      if (mounted && ticket == request) setState(() => busy = false);
    }
  }
  void changeTab(int i) {
    if (tab == i) return;
    ++request;
    setState(() { tab = i; busy = false; error = ''; });
    if (i == 2) loadSaved();
    if (i == 0 && stories.isEmpty) refresh();
  }
  void open(HnItem item) => Navigator.of(context).push(PageRouteBuilder<void>(
    pageBuilder: (context, a, b) => Detail(item: item, api: api,
      marked: bookmarks.contains(item.id), onMark: () => toggle(item.id)),
    transitionsBuilder: (context, a, b, child) => FadeTransition(opacity: a, child: child)));
  Widget tile(HnItem item) {
    final scheme = p.Theme.of(context).colorScheme;
    return Padding(padding: const EdgeInsets.only(bottom: 10), child: p.Card(
      onPressed: () => open(item),
      child: Padding(padding: const EdgeInsets.all(15), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(item.title, style: p.AppTextStyle.headline.of(context).copyWith(color: scheme.onSurface)),
          const SizedBox(height: 10),
          Text(item.score.toString() + ' points · ' + item.comments.toString() +
            ' comments · by ' + item.author, style: p.AppTextStyle.footnote.of(context)
              .copyWith(color: scheme.onSurfaceVariant)),
          Row(children: [
            Expanded(child: Text(age(item.time), style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant))),
            GestureDetector(onTap: () => toggle(item.id), child: Padding(
              padding: const EdgeInsets.all(10),
              child: Text(bookmarks.contains(item.id) ? '★ Saved' : '☆ Save',
                style: TextStyle(color: scheme.primary)))),
          ]),
        ])),
    ));
  }
  @override Widget build(BuildContext context) {
    final scheme = p.Theme.of(context).colorScheme;
    final list = tab == 0 ? stories : tab == 1 ? results : saved;
    return p.PrismScaffold(
      bar: p.ScaffoldBar(isCompact: false, listenable: ChangeNotifier(), loading: ValueNotifier(false), builder: (context) => p.AppBar(
        title: Text(tab == 0 ? 'FlHacker' : tab == 1 ? 'Search' : 'Saved'),
        actions: [
          p.TextButton(onPressed: widget.onTheme, child: const Text('Theme')),
          if (tab == 0) p.TextButton(onPressed: refresh, child: const Text('Refresh')),
        ])),
      body: ListView(padding: EdgeInsets.fromLTRB(16, MediaQuery.paddingOf(context).top + 12,
        16, MediaQuery.paddingOf(context).bottom + 96), children: [
        if (tab == 0) ...[
          SizedBox(height: 48, child: ListView.separated(
            scrollDirection: Axis.horizontal, itemCount: feeds.length,
            separatorBuilder: (a,b) => const SizedBox(width: 8),
            itemBuilder: (context, i) => p.Card(
              onPressed: () { selectedFeed = i; refresh(); },
              isSelected: selectedFeed == i,
              child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Center(child: Text(feeds[i].toUpperCase(), style: TextStyle(
                  color: selectedFeed == i ? scheme.primary : scheme.onSurface)))),
            ),
          )),
          const SizedBox(height: 18),
        ],
        if (tab == 1) ...[
          p.SearchField(controller: search, hintText: 'Search Hacker News',
            onChanged: (value) {
              timer?.cancel();
              timer = Timer(const Duration(milliseconds: 400), () => doSearch());
            },
            onSubmitted: () => doSearch()),
          const SizedBox(height: 20),
        ],
        if (error.isNotEmpty) Text(error, style: TextStyle(color: scheme.primary)),
        if (busy && list.isEmpty) const Padding(padding: EdgeInsets.all(40),
          child: Center(child: p.ActivityIndicator(size: 24))),
        if (!busy && list.isEmpty) Padding(padding: const EdgeInsets.all(40),
          child: Center(child: Text(tab == 2 ? 'No saved stories' : tab == 1
            ? 'Search Hacker News' : 'No stories'))),
        for (final item in list) tile(item),
        if (tab == 0 && offset < ids.length && !busy)
          p.OutlinedButton(onPressed: loadingMore ? null : moreStories,
            child: Text(loadingMore ? 'Loading…' : 'Load more')),
        if (tab == 1 && results.isNotEmpty && hasMore && !busy)
          p.OutlinedButton(onPressed: () => doSearch(append: true),
            child: const Text('More results')),
      ]),
      foot: p.NavigationDock(selectedIndex: tab, onSelected: changeTab,
        destinations: const [
          p.NavigationDockDestination(glyph: Glyphs.sort, label: 'Stories'),
          p.NavigationDockDestination(glyph: Glyphs.search, label: 'Search'),
          p.NavigationDockDestination(glyph: Glyphs.pin, label: 'Saved'),
        ]),
    );
  }
}
class Detail extends StatefulWidget {
  const Detail({super.key, required this.item, required this.api,
    required this.marked, required this.onMark});
  final HnItem item;
  final HnApi api;
  final bool marked;
  final VoidCallback onMark;
  @override State<Detail> createState() => _DetailState();
}
class _DetailState extends State<Detail> {
  bool loading = true;
  late bool marked = widget.marked;
  List<HnItem> replies = [];
  @override void initState() { super.initState(); fetch(); }
  Future<void> fetch() async {
    try {
      final latest = await widget.api.item(widget.item.id, refresh: true) ?? widget.item;
      final data = await widget.api.items(latest.kids.take(30));
      if (mounted) setState(() { replies = data; loading = false; });
    } catch (_) { if (mounted) setState(() => loading = false); }
  }
  Future<void> open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }
  @override Widget build(BuildContext context) {
    final scheme = p.Theme.of(context).colorScheme;
    final item = widget.item;
    return p.PrismScaffold(
      bar: p.ScaffoldBar(isCompact: false, listenable: ChangeNotifier(), loading: ValueNotifier(false), builder: (context) => p.AppBar(
        title: const Text('Story'),
        leading: p.IconButton(icon: const Text('‹', style: TextStyle(fontSize: 28)),
          onPressed: () => Navigator.of(context).pop()))),
      body: ListView(padding: EdgeInsets.fromLTRB(16, MediaQuery.paddingOf(context).top + 16,
        16, MediaQuery.paddingOf(context).bottom + 40), children: [
        Text(item.title, style: p.AppTextStyle.title1.of(context).copyWith(color: scheme.onSurface)),
        const SizedBox(height: 10),
        Text(item.score.toString() + ' points · ' + item.comments.toString() +
          ' comments · ' + item.author + ' · ' + age(item.time),
          style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 18),
        Row(children: [
          Expanded(child: p.FilledButton(onPressed: () => open(item.url.isEmpty
            ? 'https://news.ycombinator.com/item?id=' + item.id.toString() : item.url),
            child: const Text('Open article'))),
          const SizedBox(width: 10),
          p.OutlinedButton(onPressed: () {
            widget.onMark(); setState(() => marked = !marked);
          }, child: Text(marked ? '★ Saved' : '☆ Save')),
        ]),
        if (item.text.isNotEmpty) ...[const SizedBox(height: 20),
          Text(clean(item.text), style: TextStyle(color: scheme.onSurface))],
        const SizedBox(height: 24),
        Text('Comments', style: p.AppTextStyle.title2.of(context)),
        const SizedBox(height: 12),
        if (loading) const Center(child: p.ActivityIndicator(size: 24)),
        for (final reply in replies) Comment(item: reply, api: widget.api),
        if (!loading && replies.isEmpty) const Text('No comments yet'),
        if (!loading && item.comments > replies.length)
          p.OutlinedButton(onPressed: () => open('https://news.ycombinator.com/item?id='
            + item.id.toString()), child: const Text('More on Hacker News')),
      ]),
    );
  }
}
class Comment extends StatefulWidget {
  const Comment({super.key, required this.item, required this.api, this.level = 0});
  final HnItem item;
  final HnApi api;
  final int level;
  @override State<Comment> createState() => _CommentState();
}
class _CommentState extends State<Comment> {
  bool shown = false, busy = false;
  List<HnItem> children = [];
  Future<void> expand() async {
    if (shown) { setState(() => shown = false); return; }
    if (children.isNotEmpty) { setState(() => shown = true); return; }
    setState(() => busy = true);
    try {
      final found = await widget.api.items(widget.item.kids.take(15));
      if (mounted) setState(() { children = found; shown = true; });
    } catch (_) {
      // Keep comment visible when a network request fails.
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
  @override Widget build(BuildContext context) {
    final scheme = p.Theme.of(context).colorScheme;
    return Padding(padding: EdgeInsets.only(left: widget.level * 9.0, bottom: 8),
      child: p.Card(child: Padding(padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.item.author + ' · ' + age(widget.item.time),
            style: TextStyle(color: scheme.primary, fontSize: 12)),
          const SizedBox(height: 8),
          Text(clean(widget.item.text), style: TextStyle(color: scheme.onSurface, height: 1.45)),
          if (widget.item.kids.isNotEmpty && widget.level < 4)
            p.TextButton(onPressed: busy ? null : expand,
              child: Text(busy ? 'Loading…' : shown ? 'Hide replies'
                : widget.item.kids.length.toString() + ' replies')),
          if (shown) for (final child in children)
            Comment(item: child, api: widget.api, level: widget.level + 1),
        ]))),
    );
  }
}
String age(int time) {
  if (time <= 0) return '';
  final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(time * 1000));
  if (d.inDays > 0) return d.inDays.toString() + 'd ago';
  if (d.inHours > 0) return d.inHours.toString() + 'h ago';
  return d.inMinutes.toString() + 'm ago';
}
String clean(String text) => text
  .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
  .replaceAll(RegExp(r'</p>', caseSensitive: false), '\n\n')
  .replaceAll(RegExp(r'<[^>]+>'), '')
  .replaceAll('&gt;', '>').replaceAll('&lt;', '<')
  .replaceAll('&quot;', '"').replaceAll('&#x27;', "'")
  .replaceAll('&amp;', '&');
