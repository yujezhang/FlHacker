import 'package:flutter_test/flutter_test.dart';
import 'package:flhacker/hn_data.dart';

void main() {
  group('Hacker News item', () {
    test('parses Firebase stories', () {
      final item = HnItem.from({
        'id': 101, 'title': 'Hello Flutter', 'by': 'alice',
        'score': 42, 'descendants': 12,
        'kids': [102, 103], 'time': 1720000000,
      });
      expect(item.id, 101);
      expect(item.kids, [102, 103]);
      expect(item.comments, 12);
      expect(HnItem.from(item.toJson()).title, 'Hello Flutter');
    });
    test('parses Algolia results', () {
      final item = HnItem.from({
        'objectID': '900', 'title': 'Search result', 'author': 'bob',
        'points': 3, 'num_comments': 5, 'created_at_i': 1700000000,
      });
      expect(item.id, 900);
      expect(item.comments, 5);
    });
    test('validates links and normalizes host', () {
      expect(domain('https://www.example.com/article'), 'example.com');
      expect(domain(''), 'news.ycombinator.com');
      expect(safeUri('javascript:alert(1)'), isNull);
      expect(safeUri('https://example.com'), isNotNull);
    });
    test('handles unknown timestamps', () => expect(age(0), ''));
  });
}
