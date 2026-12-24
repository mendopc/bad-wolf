import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'catalog.dart';
import 'data.dart';
import 'library.dart';
import 'packs.dart';
import 'ui.dart';

// ---------- the books you've read ----------
//
// Kept on its own, apart from the Library: deleting a book there changes nothing here. A book you read as an ebook and
// heard as an audiobook is one entry; reading it again adds a date.

class ReadBook {
  final String id;
  String title, author, series, cover, note;

  /// 'ebook', 'audio' or 'paper'.
  String format;
  double? number;
  int pages;

  /// Seconds spent on it: measured by the app, or typed in by hand ([typed]).
  int secs;
  bool typed;
  int rating; // 1 to 5, 0 = not rated

  /// When it was finished, oldest first, in milliseconds; 0 when that isn't known.
  List<int> dates;

  /// The library entries it stands for: e<ebook id>, a<audiobook id>.
  Set<String> keys;

  /// Seconds on each day, for the chart.
  Map<String, int> days;

  /// Added or edited by hand: nothing automatic renames it.
  bool own;
  int color; // of its spine, 0 = not worked out yet

  ReadBook(this.id, this.title, this.author,
      {this.series = '', this.number, this.cover = '', this.note = '', this.format = 'paper', this.pages = 0, this.secs = 0, this.typed = false, this.rating = 0, List<int>? dates, Set<String>? keys, Map<String, int>? days, this.own = false, this.color = 0})
      : dates = dates ?? [],
        keys = keys ?? {},
        days = days ?? {};

  Map<String, dynamic> toJson() => {
        'id': id, 't': title, 'a': author, 's': series, 'n': number, 'c': cover, 'o': note, 'f': format, 'p': pages, 'x': secs, 'ty': typed, 'r': rating, //
        'd': dates, 'k': keys.toList(), 'y': days, 'w': own, 'co': color,
      };

  static ReadBook fromJson(Map j) {
    int i(String k) => (j[k] as num?)?.toInt() ?? 0;
    return ReadBook('${j['id']}', '${j['t'] ?? ''}', '${j['a'] ?? ''}',
        series: '${j['s'] ?? ''}', number: (j['n'] as num?)?.toDouble(), cover: '${j['c'] ?? ''}', note: '${j['o'] ?? ''}', format: '${j['f'] ?? 'paper'}', //
        pages: i('p'), secs: i('x'), typed: j['ty'] == true, rating: i('r'), own: j['w'] == true, color: i('co'),
        dates: [for (final d in (j['d'] ?? []) as List) (d as num).toInt()],
        keys: {for (final k in (j['k'] ?? []) as List) '$k'},
        days: {for (final e in ((j['y'] ?? {}) as Map).entries) '${e.key}': (e.value as num).toInt()});
  }

  /// "#2" or "#2.5"; '' without a number.
  String get label => number == null ? '' : '#${number! == number!.roundToDouble() ? number!.round() : number}';
  int get last => dates.isEmpty ? 0 : dates.last;
  int get year => last == 0 ? 0 : DateTime.fromMillisecondsSinceEpoch(last).year;
  bool readIn(int y) => dates.any((d) => d > 0 && DateTime.fromMillisecondsSinceEpoch(d).year == y);

  /// Seconds on it, with what was added since it was finished.
  int get time => typed ? secs : math.max(secs, keys.fold<int>(0, (n, k) => n + Stats.of(k).secs));

  Map<String, int> get byDay {
    final out = Map<String, int>.of(days);
    final now = <String, int>{};
    for (final k in keys) {
      Stats.of(k).days.forEach((d, s) => now[d] = (now[d] ?? 0) + s);
    }
    now.forEach((d, s) => out[d] = math.max(out[d] ?? 0, s));
    return out;
  }

  /// How many days it took the first time, first day and last day included; 0 when that wasn't followed.
  int get took {
    final d = byDay.keys.toList()..sort();
    final end = dates.where((x) => x > 0).firstOrNull;
    if (d.isEmpty || end == null) return 0;
    final from = DateTime.parse(d.first), to = DateTime.fromMillisecondsSinceEpoch(end);
    // Counted in UTC, so a change of the clocks in between doesn't lose a day.
    final n = DateTime.utc(to.year, to.month, to.day).difference(DateTime.utc(from.year, from.month, from.day)).inDays + 1;
    return n < 1 ? 0 : n;
  }
}

class Log {
  static const _k = 'read_shelf';
  static String? _raw;
  static List<ReadBook> _l = [];
  static Map<String, List<ReadBook>>? _byTitle;

  static List<ReadBook> all() {
    final s = Store.p.getString(_k) ?? '[]';
    if (s == _raw) return _l;
    _raw = s;
    _byTitle = null;
    try {
      _l = [for (final x in jsonDecode(s) as List) ReadBook.fromJson(x as Map)];
    } catch (x) {
      Problems.add('Books read', '$x');
      _l = [];
    }
    return _l;
  }

  static void save() {
    _raw = jsonEncode([for (final b in _l) b.toJson()]);
    _byTitle = null;
    Store.p.setString(_k, _raw!);
  }

  static void add(ReadBook b) {
    all();
    _l = [..._l.where((x) => x.id != b.id), b];
    save();
  }

  static void remove(ReadBook b) {
    all();
    _l = _l.where((x) => x.id != b.id).toList();
    final f = _own(b.cover);
    if (f != null && f.existsSync()) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
    save();
  }

  static int _n = 0;
  static String newId() => 'r${DateTime.now().microsecondsSinceEpoch}_${_n++}';

  static File? _own(String cover) => cover.startsWith('file:read_covers/') ? File(Store.path(cover.substring(5))) : null;

  /// A cover that lives in the book's own folder would go with the book: this keeps a copy.
  static String keepCover(String cover, String id) {
    if (!cover.startsWith('file:') || _own(cover) != null) return cover;
    try {
      final f = File(Store.path(cover.substring(5)));
      if (!f.existsSync()) return '';
      final ext = RegExp(r'\.\w{2,4}$').firstMatch(f.path)?.group(0) ?? '.jpg';
      final to = File(Store.path('read_covers/$id$ext'))..parent.createSync(recursive: true);
      f.copySync(to.path);
      return 'file:read_covers/$id$ext';
    } catch (_) {
      return '';
    }
  }

  static bool same(ReadBook a, String title, String author, double? number) =>
      titleKey(a.title) == titleKey(title) &&
      (a.author.isNotEmpty && author.isNotEmpty ? sameWriter(a.author, author) : a.author == author) &&
      (a.number == null || number == null || a.number == number);

  /// What the library knows about one of its entries.
  static ReadBook? _draft(String key) {
    if (key.startsWith('e')) {
      final e = Store.ebooks().where((x) => 'e${x.id}' == key).firstOrNull;
      if (e == null) return null;
      final own = Store.ownSeries(e.id);
      return ReadBook(newId(), e.title, e.author,
          series: own?.$1 ?? Store.seriesOf(e.title, e.author) ?? '', number: Store.ownNumber(e.id) ?? own?.$2?.toDouble(), cover: e.cover, format: 'ebook', pages: Store.printPages(e.id), keys: {key});
    }
    final b = Store.library().where((x) => 'a${x.id}' == key).firstOrNull;
    if (b == null) return null;
    return ReadBook(newId(), b.title, b.author == 'In your TorBox' ? '' : b.author,
        series: Store.audioSeries(b) ?? '', number: Store.ownAudioSeries(b.id)?.$2?.toDouble(), cover: b.cover, format: 'audio', keys: {key});
  }

  /// A book was finished: it goes on the shelf, or gets another date when it's there already.
  static void finished(String key, {int? at}) {
    final d = _draft(key);
    if (d == null) return;
    final when = at ?? DateTime.now().millisecondsSinceEpoch;
    final old = all().where((x) => x.keys.contains(key)).firstOrNull ?? all().where((x) => same(x, d.title, d.author, d.number)).firstOrNull;
    if (old == null) {
      d.dates = [when];
      d.cover = keepCover(d.cover, d.id);
      add(d);
      keep(key);
      return;
    }
    // Read it and listened to it side by side: that's one time through, not two.
    final apart = Duration(days: old.keys.contains(key) || old.keys.isEmpty ? 1 : 14).inMilliseconds;
    if (when > 0 && !old.dates.any((x) => x > 0 && (x - when).abs() < apart)) old.dates = [...old.dates.where((x) => x > 0), when]..sort();
    if (old.dates.isEmpty) old.dates = [when];
    old.keys.add(key);
    if (old.cover.isEmpty) old.cover = keepCover(d.cover, old.id);
    if (old.series.isEmpty && !old.own) old.series = d.series;
    old.number ??= d.series == old.series ? d.number : null;
    if (old.pages == 0) old.pages = d.pages;
    save();
    keep(key);
  }

  /// Writes down the time and days counted for a library entry, so they stay when the counters are cleared.
  static void keep(String key) {
    final b = all().where((x) => x.keys.contains(key)).firstOrNull;
    if (b == null) return;
    if (!b.typed) b.secs = b.time;
    b.days = b.byDay;
    save();
  }

  /// Marked as unread: it comes off again, unless there's something of yours on it.
  static void unread(String key) {
    final b = all().where((x) => x.keys.contains(key)).firstOrNull;
    if (b == null) return;
    if (b.keys.length == 1 && !b.own && b.rating == 0 && b.note.isEmpty) return remove(b);
    keep(key);
    b.keys.remove(key);
    save();
  }

  /// Whether a book of a series is on the shelf.
  static bool has(String title, String author, String series) {
    final l = all();
    if (l.isEmpty) return false;
    final m = _byTitle ??= () {
      final out = <String, List<ReadBook>>{};
      for (final b in l) {
        (out[bookKey(b.title, b.series)] ??= []).add(b);
      }
      return out;
    }();
    return (m[bookKey(title, series)] ?? const <ReadBook>[])
        .any((b) => sameWriter(b.author, author) && (b.series.isEmpty || series.isEmpty || seriesKey(b.series) == seriesKey(series) || titleKey(b.title) == titleKey(title)));
  }

  /// The first time: everything marked as finished that is still in the library.
  static void begin() {
    if (Store.p.getBool('read_made') ?? false) return;
    Store.p.setBool('read_made', true);
    var lost = 0;
    for (final e in Stats.doneTimes().entries) {
      if (_draft(e.key) == null) {
        lost++;
      } else {
        finished(e.key, at: e.value);
      }
    }
    if (lost > 0) Store.p.setInt('read_lost', lost);
  }

  /// Finished books that were deleted before this shelf existed: their names are gone.
  static int get lost => Store.p.getInt('read_lost') ?? 0;
  static set lost(int n) => n <= 0 ? Store.p.remove('read_lost') : Store.p.setInt('read_lost', n);

  /// Takes over better names, series and covers from the library for the ones you didn't edit.
  static bool tidy() {
    var changed = false;
    for (final b in all()) {
      if (b.own || b.keys.isEmpty) continue;
      final d = b.keys.map(_draft).whereType<ReadBook>().firstOrNull;
      if (d == null) continue;
      if (d.title != b.title || d.author != b.author && d.author.isNotEmpty) {
        b.title = d.title;
        if (d.author.isNotEmpty) b.author = d.author;
        changed = true;
      }
      if (d.series.isNotEmpty && (d.series != b.series || d.number != null && d.number != b.number)) {
        b.series = d.series;
        b.number = d.number ?? b.number;
        changed = true;
      }
      if (b.pages == 0 && d.pages > 0) {
        b.pages = d.pages;
        changed = true;
      }
      if (d.cover.isNotEmpty && d.cover != b.cover && !(d.cover.startsWith('file:') && _own(b.cover) != null)) {
        b.cover = keepCover(d.cover, b.id);
        b.color = 0;
        changed = true;
      }
    }
    if (changed) save();
    return changed;
  }

  static bool _busy = false;
  static final _asked = <String>{};

  /// Looks up what's missing, one book at a time: pages, a cover, the series and the books in it.
  static Future<void> fill() async {
    if (_busy) return;
    _busy = true;
    try {
      for (final b in all().toList()) {
        if (!_asked.add(b.id) || _asked.length > 60) continue;
        var changed = false, asked = false;
        try {
          if (b.pages == 0) {
            asked = true;
            final n = await OL.printedPages(b.title.split(RegExp(r'[:;(]')).first.trim(), b.author).timeout(const Duration(seconds: 20));
            if (n > 0 && b.pages == 0) {
              b.pages = n;
              changed = true;
            }
          }
          if (b.cover.isEmpty) {
            asked = true;
            final c = await editionCover(b.title, b.author);
            if (c.isNotEmpty && b.cover.isEmpty) {
              b.cover = c;
              b.color = 0;
              changed = true;
            }
          }
          if (b.author.isNotEmpty && (b.series.isEmpty ? !b.own : SeriesLists.of(b.series).isEmpty)) {
            asked = true;
            final info = await Series.of(b.title, b.author, background: true).timeout(const Duration(seconds: 60));
            if (info != null && info.books.length > 1) {
              if (b.series.isEmpty) {
                b.series = info.name;
                b.number ??= info.books.where((x) => x.current).firstOrNull?.number;
                changed = true;
              }
              if (await SeriesLists.learn(b.series, info)) changed = true;
            }
          }
        } catch (_) {}
        if (changed && all().any((x) => identical(x, b))) {
          save();
          refreshApp();
        }
        if (asked) await Future.delayed(const Duration(milliseconds: 400));
      }
    } finally {
      _busy = false;
    }
  }
}
