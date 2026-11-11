import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

class HnItem {
  const HnItem({
    required this.id,
    required this.title,
    required this.author,
    required this.url,
    required this.text,
    required this.score,
    required this.comments,
    required this.time,
    required this.kids,
    this.deleted = false,
  });
  final int id, score, comments, time;
  final String title, author, url, text;
  final List<int> kids;
  final bool deleted;
  static int number(dynamic x) => x is num ? x.toInt() : int.tryParse('$x') ?? 0;

  factory HnItem.from(Map<String, dynamic> x) => HnItem(
    id: number(x['id'] ?? x['objectID']),
    title: (x['title'] ?? x['story_title'] ?? '').toString(),
    author: (x['by'] ?? x['author'] ?? '').toString(),
    url: (x['url'] ?? x['story_url'] ?? '').toString(),
    text: (x['text'] ?? x['comment_text'] ?? '').toString(),
    score: number(x['score'] ?? x['points']),
    comments: number(x['descendants'] ?? x['num_comments']),
    time: number(x['time'] ?? x['created_at_i']),
    kids: (x['kids'] as List<dynamic>? ?? []).map(number).toList(),
    deleted: x['deleted'] == true || x['dead'] == true,
  );

  Map<String, dynamic> toJson() => {
    'id': id, 'title': title, 'by': author, 'url': url, 'text': text,
    'score': score, 'descendants': comments, 'time': time, 'kids': kids,
  };
}

class HnClient {
  HnClient({http.Client? client}) : client = client ?? http.Client();
  final http.Client client;
  final Map<int, HnItem> cache = {};
  static const base = 'https://hacker-news.firebaseio.com/v0';

  Future<dynamic> fetch(String url) async {
    final response = await client.get(Uri.parse(url)).timeout(
      const Duration(seconds: 18),
    );
    if (response.statusCode != 200) {
      throw Exception('Request failed: ' + response.statusCode.toString());
    }
    return jsonDecode(response.body);
  }

  Future<List<int>> feed(String name) async =>
    (await fetch('$base/' + name + 'stories.json') as List<dynamic>)
      .map(HnItem.number).toList();

  Future<HnItem?> item(int id, {bool refresh = false}) async {
    if (!refresh && cache.containsKey(id)) return cache[id];
    final data = await fetch('$base/item/' + id.toString() + '.json');
    if (data is! Map<String, dynamic>) return null;
    final result = HnItem.from(data);
    if (result.deleted) return null;
    cache[id] = result;
    return result;
  }

  Future<List<HnItem>> items(Iterable<int> ids) async {
    final results = await Future.wait(ids.map((id) async {
      try { return await item(id); }
      catch (_) { return null; }
    }));
    return results.whereType<HnItem>().toList();
  }

  Future<List<HnItem>> search(String query, int page) async {
    final uri = Uri.https('hn.algolia.com', '/api/v1/search', {
      'tags': 'story', 'hitsPerPage': '20', 'query': query, 'page': '$page',
    });
    final data = await fetch('$uri') as Map<String, dynamic>;
    final items = (data['hits'] as List<dynamic>)
      .whereType<Map<String, dynamic>>().map(HnItem.from)
      .where((item) => item.id > 0 && item.title.isNotEmpty).toList();
    for (final item in items) {
      cache.putIfAbsent(item.id, () => item);
    }
    return items;
  }

  void dispose() => client.close();
}

String age(int epoch) {
  if (epoch <= 0) return '';
  final d = DateTime.now().difference(
    DateTime.fromMillisecondsSinceEpoch(epoch * 1000),
  );
  if (d.inDays > 0) return d.inDays.toString() + 'd';
  if (d.inHours > 0) return d.inHours.toString() + 'h';
  if (d.inMinutes > 0) return d.inMinutes.toString() + 'm';
  return 'now';
}

String domain(String raw) {
  final host = Uri.tryParse(raw)?.host ?? '';
  if (host.isEmpty) return 'news.ycombinator.com';
  return host.replaceFirst(RegExp(r'^www\.'), '');
}

Uri? safeUri(String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')
      || uri.host.isEmpty) return null;
  return uri;
}

Future<bool> openExternal(String raw) async {
  final uri = safeUri(raw);
  if (uri == null) return false;
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}
