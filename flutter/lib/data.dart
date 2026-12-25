import 'dart:math' as math;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mp4chapters.dart';

import 'covers.dart';
import 'marks.dart' show Coming;
import 'packs.dart' show editionCover;
import 'readlog.dart';

// ---------- models ----------

class Ebook {
  final int id;
  final String title;
  final String author;
  final String cover; // http(s) url, or "file:<path inside the app folder>"
  final String url; // http(s) page, "ia:<id>", "local:<path>", "pdf:<path>", "cbz:<dir>", "tbx:<kind>:<download>:<file>"

  const Ebook(this.id, this.title, this.author, this.cover, this.url);

  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'author': author, 'cover': cover, 'url': url};

  static Ebook fromJson(Map<String, dynamic> j) {
    final e = Ebook(j['id'] as int, (j['title'] ?? '') as String, (j['author'] ?? '') as String, (j['cover'] ?? '') as String, (j['url'] ?? '') as String);
    CoverFiles.belongs(e.cover, e.title, e.author);
    return e;
  }

  Ebook copyWith({String? title, String? author, String? cover}) =>
      Ebook(id, title ?? this.title, author ?? this.author, cover ?? this.cover, url);

  bool get isLocal => url.startsWith('local:') || url.startsWith('pdf:') || url.startsWith('cbz:');
}

class Book {
  final String id; // Internet Archive id, or "tbx:<kind>:<download>" for audiobooks in the user's TorBox
  final String title;
  final String author;

  const Book(this.id, this.title, this.author);

  /// A cover picked or found for this book wins; otherwise LibriVox books use their Internet Archive picture.
  String get cover {
    final c = Store.p.getString('acover_$id');
    if (c != null && c.isNotEmpty) return c;
    return id.startsWith('tbx:') ? '' : 'https://archive.org/services/img/$id';
  }

  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'author': author};

  static Book fromJson(Map<String, dynamic> j) => Book(j['id'] as String, (j['title'] ?? '') as String, (j['author'] ?? '') as String);
}

class Chapter {
  final String title;
  final String url;
  // For one long file split by its chapter markers: where this chapter starts and ends inside the file.
  final int? startMs;
  final int? endMs;
  const Chapter(this.title, this.url, {this.startMs, this.endMs});
}

/// Takes the Audible code ("[B0DM67WR2V]") and similar tags off a title or a chapter name.
String stripAsin(String s) => s
    .replaceAll(RegExp(r'[\[\(\{]\s*B0[0-9A-Z]{8}\s*[\]\)\}]'), ' ')
    .replaceAll(RegExp(r'\bB0[0-9A-Z]{8}\b'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r'^[\s\-.,;]+|[\s\-.,;]+$'), '');

class Progress {
  final int chapter;
  final int positionMs;
  const Progress(this.chapter, this.positionMs);
}

// ---------- storage (everything stays on the phone) ----------

class Store {
  static late SharedPreferences p;
  static late String docs;

  /// For what can be downloaded again: covers and answers from the book sites. The phone may clear it when it's full.
  static String get cache => _cache.isEmpty ? docs : _cache;
  static String _cache = '';

  static Future<void> init() async {
    p = await SharedPreferences.getInstance();
    docs = (await getApplicationDocumentsDirectory()).path;
    try {
      _cache = (await getApplicationCacheDirectory()).path;
    } catch (_) {}
    Stats.init();
    lockOpened();
  }

  static String path(String rel) => '$docs/$rel';

  static String get apiKey => p.getString('api_key') ?? '';
  static set apiKey(String v) => p.setString('api_key', v);

  // ebooks
  static List<Ebook> ebooks() {
    final s = p.getString('ebooks');
    if (s == null) return [];
    return (jsonDecode(s) as List).map((e) => Ebook.fromJson(e as Map<String, dynamic>)).toList();
  }

  static void _saveEbooks(List<Ebook> list) => p.setString('ebooks', jsonEncode(list.take(300).map((e) => e.toJson()).toList()));

  static void addEbook(Ebook e) {
    _saveEbooks([e, ...ebooks().where((x) => x.id != e.id)]);
    if (!p.containsKey('added_${e.id}')) p.setInt('added_${e.id}', DateTime.now().millisecondsSinceEpoch);
  }

  static void updateEbook(Ebook e) => _saveEbooks(ebooks().map((x) => x.id == e.id ? e : x).toList());

  static void removeEbook(Ebook e) {
    _saveEbooks(ebooks().where((x) => x.id != e.id).toList());
    p.remove('eprog_${e.id}');
    Log.keep('e${e.id}');
    final m = RegExp(r'^(?:local|pdf|cbz):(imports/book\d+)').firstMatch(e.url);
    if (m != null) {
      // Books split from one file share its folder: it goes with the last of them.
      if (ebooks().any((x) => RegExp('^(?:local|pdf|cbz):${m.group(1)}(?!\\d)').hasMatch(x.url))) return;
      final d = Directory(path(m.group(1)!));
      if (d.existsSync()) d.deleteSync(recursive: true);
    }
  }

  static int added(int id) => p.getInt('added_$id') ?? 0;
  static double progress(int id) => p.getDouble('eprog_$id') ?? 0;
  static void setProgress(int id, double f) {
    p.setDouble('eprog_$id', f);
    if (f >= 0.99) Stats.finish('e$id');
    p.setInt('seen_e$id', DateTime.now().millisecondsSinceEpoch);
  }

  static int lastRead(int id) => p.getInt('seen_e$id') ?? 0;

  /// Opening a book counts as reading it, so it shows in Continue reading right away.
  static void markOpened(int id) => p.setInt('seen_e$id', DateTime.now().millisecondsSinceEpoch);

  /// How Library is sorted: 0 recent, 1 title, 2 author, 3 added, 4 progress, 5 series.
  static int get librarySort => p.getInt('lib_sort') ?? 0;
  static set librarySort(int v) => p.setInt('lib_sort', v);

  /// The series a book belongs to ('' = looked up, not in one; null = not looked up yet).
  static String? seriesOf(String title, String author) => p.getString('series_${Meta.clean(title).toLowerCase()}|${author.toLowerCase()}');
  static void setSeriesOf(String title, String author, String series) =>
      p.setString('series_${Meta.clean(title).toLowerCase()}|${author.toLowerCase()}', series);

  /// A book's own series (from its file name or metadata, or set by hand): name and book number. It beats online lookups.
  static (String, int?)? ownSeries(int id) => _splitSeries(p.getString('ownser_$id'));

  static (String, int?)? _splitSeries(String? v) {
    if (v == null || v.isEmpty) return null;
    final i = v.lastIndexOf('|');
    if (i < 0) return (v, null);
    return (v.substring(0, i), int.tryParse(v.substring(i + 1)));
  }

  /// Its number in full: 2, or 2.5 for a story between two books (which [ownSeries] leaves out).
  static double? ownNumber(int id) => double.tryParse((p.getString('ownser_$id') ?? '').split('|').last);

  /// [exact] is for numbers like 2.5. One that's already there is kept when no number is given.
  static void setOwnSeries(int id, String name, int? number, {double? exact}) {
    if (name.trim().isEmpty) {
      p.remove('ownser_$id');
    } else {
      final had = ownNumber(id);
      final n = exact ?? number ?? (had != null && had != had.roundToDouble() ? had : null);
      p.setString('ownser_$id', '${name.trim()}|${n == null ? '' : (n == n.roundToDouble() ? n.round() : n)}');
    }
  }

  static List<double> bookmarks(int id) =>
      (p.getString('bm_$id') ?? '').split(',').map((s) => double.tryParse(s)).whereType<double>().toList()..sort();
  static void setBookmarks(int id, List<double> m) => p.setString('bm_$id', (m.toList()..sort()).join(','));

  /// Reading choices are remembered per book (so a PDF's zoom or one EPUB's margins never leak into the next book).
  /// The global values below are only where a book you haven't opened before starts.
  static int bookInt(int id, String key, int fallback) => p.getInt('bk_${id}_$key') ?? fallback;
  static void setBookInt(int id, String key, int v) => p.setInt('bk_${id}_$key', v);
  static bool hasBookSetting(int id, String key) => p.containsKey('bk_${id}_$key');

  /// From here on this book looks the way it does now, whatever happens to the general settings.
  static void lockBook(int id) {
    for (final (k, v) in [('size', fontSize), ('font', font), ('spacing', spacing), ('margin', margin), ('pagemode', pageMode)]) {
      if (!hasBookSetting(id, k)) setBookInt(id, k, v);
    }
  }

  /// Books opened before this was kept: they stay as they are too. Once.
  static void lockOpened() {
    if (p.getBool('bk_locked') ?? false) return;
    for (final e in ebooks()) {
      if (progress(e.id) > 0 || p.containsKey('seen_e${e.id}')) lockBook(e.id);
    }
    p.setBool('bk_locked', true);
  }

  static int get fontSize => p.getInt('read_size') ?? 19;
  static set fontSize(int v) => p.setInt('read_size', v);
  static int get theme => p.getInt('read_theme') ?? 0;
  static set theme(int v) {
    p.setInt('read_theme', v);
    // Remember the last dark and the last light theme, so a Dark/Light switch brings back exactly what you had.
    if (isDarkTheme(v)) {
      p.setInt('read_theme_dark', v);
    } else {
      p.setInt('read_theme_light', v);
    }
  }

  /// Dark, Black, Amber, Red and Gray.
  static bool isDarkTheme(int v) => const {0, 3, 4, 5, 6}.contains(v);

  // Night: how warm (0 to 1) and how much darker (0 to 0.8) pages are, always and during the night hours.
  static double get warmth => p.getDouble('warmth') ?? 0;
  static set warmth(double v) => p.setDouble('warmth', v);
  static double get extraDim => p.getDouble('extra_dim') ?? 0;
  static set extraDim(double v) => p.setDouble('extra_dim', v);
  static bool get softText => p.getBool('soft_text') ?? false;
  static set softText(bool v) => p.setBool('soft_text', v);
  static bool get nightOn => p.getBool('night_on') ?? false;
  static set nightOn(bool v) => p.setBool('night_on', v);
  static int get nightFrom => p.getInt('night_from') ?? 21 * 60; // minutes after midnight
  static set nightFrom(int v) => p.setInt('night_from', v);
  static int get nightTo => p.getInt('night_to') ?? 7 * 60;
  static set nightTo(int v) => p.setInt('night_to', v);
  static double get nightWarmth => p.getDouble('night_warmth') ?? 0.5;
  static set nightWarmth(double v) => p.setDouble('night_warmth', v);
  static double get nightDim => p.getDouble('night_dim') ?? 0.2;
  static set nightDim(double v) => p.setDouble('night_dim', v);

  // Battery.
  static bool get autoSaver => p.getBool('auto_saver') ?? false;
  static set autoSaver(bool v) => p.setBool('auto_saver', v);
  static int get autoSaverAt => p.getInt('auto_saver_at') ?? 20;
  static set autoSaverAt(int v) => p.setInt('auto_saver_at', v);
  static int get sleepMin => p.getInt('sleep_min') ?? 5;
  static set sleepMin(int v) => p.setInt('sleep_min', v);
  static int get dimAfter => p.getInt('dim_after') ?? 0; // seconds, 0 = never
  static set dimAfter(int v) => p.setInt('dim_after', v);
  static bool get liteApp => p.getBool('lite_app') ?? false;
  static set liteApp(bool v) => p.setBool('lite_app', v);

  static int get lastDarkTheme => p.getInt('read_theme_dark') ?? 0;
  static int get lastLightTheme => p.getInt('read_theme_light') ?? 2;
  static int get spacing => p.getInt('read_spacing') ?? 1;
  static set spacing(int v) => p.setInt('read_spacing', v);
  static int get font => p.getInt('read_font') ?? 0;
  static set font(int v) => p.setInt('read_font', v);
  static double get brightness => p.getDouble('read_bright') ?? -1;
  static set brightness(double v) => p.setDouble('read_bright', v);
  static int get margin => p.getInt('read_margin') ?? 1;
  static set margin(int v) => p.setInt('read_margin', v);
  // 0 = screen pages, 1 = printed page numbers when the book has them, 2 = match the printed book's page count.
  static int get pageMode => p.getInt('page_mode') ?? 1;
  static set pageMode(int v) => p.setInt('page_mode', v);
  /// Battery saver reading: instant page turns, the screen may sleep after 2 idle minutes (5 otherwise), Black theme.
  static bool get batterySaver => p.getBool('battery_saver') ?? false;
  static set batterySaver(bool v) => p.setBool('battery_saver', v);
  /// Delete an audiobook's saved audio from the phone when it is finished.
  static bool get autoClean => p.getBool('auto_clean_audio') ?? false;
  static set autoClean(bool v) => p.setBool('auto_clean_audio', v);

  /// Audiobook bookmarks: (chapter index, position in that chapter in ms).
  static List<(int, int)> audioBookmarks(String id) {
    final s = p.getString('abm_$id');
    if (s == null) return [];
    try {
      return [for (final x in jsonDecode(s) as List) ((x[0] as num).toInt(), (x[1] as num).toInt())];
    } catch (_) {
      return [];
    }
  }

  static void setAudioBookmarks(String id, List<(int, int)> l) {
    if (l.isEmpty) {
      p.remove('abm_$id');
    } else {
      p.setString('abm_$id', jsonEncode([for (final b in l) [b.$1, b.$2]]));
    }
  }

  static bool get keepAwake => p.getBool('keep_awake') ?? true;
  static set keepAwake(bool v) => p.setBool('keep_awake', v);
  static int get skipSeconds => p.getInt('skip_secs') ?? 30;
  static set skipSeconds(int v) => p.setInt('skip_secs', v);
  static int get sleepDefault => p.getInt('sleep_default') ?? 0;
  static set sleepDefault(int v) => p.setInt('sleep_default', v);
  static int printPages(int id) => p.getInt('print_pages_$id') ?? 0;
  static void setPrintPages(int id, int n) => p.setInt('print_pages_$id', n);

  /// Forgets where you are in every book (books and bookmarks stay).
  static void clearHistory() {
    for (final k in p.getKeys().toList()) {
      if (RegExp(r'^(eprog_|seen_e|seen_a|prog_)').hasMatch(k)) p.remove(k);
    }
  }

  // ---------- backup ----------
  static const _noBackup = {'api_key', 'whole_series', 'mu_files', 'mu_copies', 'mu_waits', 'mu_adds', 'mu_queue', 'mu_line', 'mu_pc', 'mu_started', 'mu_gain', 'mu_dead', 'mu_seen', 'mu_bad', 'mu_ok', 'mu_from', 'mu_checked', 'mu_jobs'};

  /// Called before a backup is made, so nothing that's about to be written is missed; and after one is put back.
  static void Function() beforeBackup = () {}, afterRestore = () {};

  /// Everything the app remembers except the TorBox key, as one JSON text.
  static String backup() {
    beforeBackup();
    final out = <String, dynamic>{'_badwolf_backup': 1, '_made': DateTime.now().toIso8601String()};
    for (final k in p.getKeys()) {
      if (_noBackup.contains(k)) continue;
      final v = p.get(k);
      out[k] = v is Set ? v.toList() : v;
    }
    return const JsonEncoder.withIndent(' ').convert(out);
  }

  /// Puts a backup back. Returns how many values were restored.
  static Future<int> restore(String text) async {
    final j = jsonDecode(text);
    if (j is! Map || j['_badwolf_backup'] == null) throw Exception("That file isn't a Bad Wolf backup");
    var n = 0;
    for (final e in j.entries) {
      final k = e.key.toString(), v = e.value;
      if (k.startsWith('_') || _noBackup.contains(k)) continue;
      if (v is bool) {
        await p.setBool(k, v);
      } else if (v is int) {
        await p.setInt(k, v);
      } else if (v is double) {
        await p.setDouble(k, v);
      } else if (v is String) {
        await p.setString(k, v);
      } else if (v is List) {
        await p.setStringList(k, v.map((x) => x.toString()).toList());
      } else {
        continue;
      }
      n++;
    }
    afterRestore();
    return n;
  }

  // audiobooks
  static List<Book> library() {
    final s = p.getString('library');
    if (s == null) return [];
    return (jsonDecode(s) as List).map((e) => Book.fromJson(e as Map<String, dynamic>)).toList();
  }

  static void addBook(Book b) =>
      p.setString('library', jsonEncode([named(b), ...library().where((x) => x.id != b.id)].take(300).map((e) => e.toJson()).toList()));

  /// An audiobook under its proper name, once that's known: TorBox only gives the name of the download.
  static Book named(Book b) {
    final v = p.getString('aname_${b.id}');
    if (v == null) return b;
    try {
      final l = jsonDecode(v) as List;
      return Book(b.id, l[0] as String, l[1] as String);
    } catch (_) {
      return b;
    }
  }

  /// Gives an audiobook its proper name, in the library or not. [byHand]: you typed it, so nothing automatic changes it.
  static void nameBook(String id, String title, String author, {bool byHand = false}) {
    p.setString('aname_$id', jsonEncode([title, author]));
    if (byHand) p.setBool('aown_$id', true);
    final l = library();
    if (l.any((x) => x.id == id)) {
      p.setString('library', jsonEncode([for (final x in l) (x.id == id ? Book(id, title, author) : x).toJson()]));
    }
  }

  static bool namedByHand(String id) => p.getBool('aown_$id') ?? false;

  /// An audiobook's own series and number: from the book it was picked as, or set by hand.
  static (String, int?)? ownAudioSeries(String id) => _splitSeries(p.getString('ownaud_$id'));

  static void setOwnAudioSeries(String id, String name, int? number) =>
      name.trim().isEmpty ? p.remove('ownaud_$id') : p.setString('ownaud_$id', '${name.trim()}|${number ?? ''}');

  /// The series an audiobook is filed under; null when it hasn't been looked up, '' when it isn't in one.
  static String? audioSeries(Book b) => ownAudioSeries(b.id)?.$1 ?? seriesOf(b.title, b.author);

  static void removeBook(String id) {
    p.setString('library', jsonEncode(library().where((x) => x.id != id).map((e) => e.toJson()).toList()));
    p.remove('prog_$id');
    Log.keep('a$id');
  }

  static Progress? audioProgress(String id) {
    final s = p.getString('prog_$id');
    if (s == null) return null;
    final parts = s.split('|');
    return Progress(int.tryParse(parts[0]) ?? 0, parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0);
  }

  static void saveAudioProgress(String id, int chapter, int ms) {
    p.setString('prog_$id', '$chapter|$ms');
    p.setInt('seen_a$id', DateTime.now().millisecondsSinceEpoch);
  }

  static void clearAudioProgress(String id) => p.remove('prog_$id');
  static int lastPlayed(String id) => p.getInt('seen_a$id') ?? 0;
  static int chapterCount(String id) => p.getInt('count_$id') ?? 0;
  static void setChapterCount(String id, int n) => p.setInt('count_$id', n);

  static List<String> recentSearches() => p.getStringList('recent_searches') ?? [];
  static void addSearch(String q) =>
      p.setStringList('recent_searches', [q, ...recentSearches().where((x) => x.toLowerCase() != q.toLowerCase())].take(10).toList());
  static void clearSearches() => p.remove('recent_searches');

  /// The order you put Home's rows in, by key. Rows that aren't in it keep their usual place at the end.
  static List<String> get homeOrder => p.getStringList('home_order') ?? [];
  static set homeOrder(List<String> v) => p.setStringList('home_order', v);

  /// Search in: 0 both, 1 ebooks, 2 audiobooks.
  static int get searchIn => p.getInt('search_in') ?? 0;
  static set searchIn(int v) => p.setInt('search_in', v);

  /// Library as a grid of covers (true) or a list.
  /// Library: series as rows, and the books of a series you don't have.
  static bool get librarySeries => p.getBool('lib_series') ?? true;
  static set librarySeries(bool v) => p.setBool('lib_series', v);
  static bool get libraryMissing => p.getBool('lib_missing') ?? true;
  static set libraryMissing(bool v) => p.setBool('lib_missing', v);

  static bool get libraryGrid => p.getBool('lib_grid') ?? true;
  static set libraryGrid(bool v) => p.setBool('lib_grid', v);

  static double get speed => p.getDouble('speed') ?? 1.0;
  static set speed(double v) => p.setDouble('speed', v);

  static Set<String> hiddenRows() => (p.getStringList('hidden_rows') ?? []).toSet();
  static void setRowHidden(String key, bool hidden) {
    final s = hiddenRows();
    hidden ? s.add(key) : s.remove(key);
    p.setStringList('hidden_rows', s.toList());
  }
}

// ---------- reading stats (counted on this phone) ----------

/// The last 100 things that went wrong (playback, downloads, chapters, splitting), newest first, shown in Settings.
/// Keys and tokens are blanked out so a copied log can be shared safely.
class Problems {
  static const _k = 'problems_log';
  static String _clean(String s) => s
      .replaceAllMapped(RegExp(r'(api_?key|apikey|token|key|auth)=[^&\s\x27")]+', caseSensitive: false), (m) => '${m.group(1)}=…')
      // An addon's address holds its password.
      .replaceAllMapped(RegExp(r'(https?://[^/\s]+/)[A-Za-z0-9_-]{16,}(?=/)'), (m) => '${m.group(1)}…')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static List<String> all() => [for (final x in Store.p.getStringList(_k) ?? const <String>[]) x.replaceAllMapped(RegExp(r'(https?://[^/\s]+/)[A-Za-z0-9_-]{16,}(?=/)'), (m) => '${m.group(1)}…')];

  static void add(String area, String msg) {
    try {
      final m = _clean(msg);
      final l = all();
      final tail = '  [$area] $m';
      // The same thing again: one line, with how often.
      var n = 1;
      for (var i = 0; i < l.length && i < 25; i++) {
        final x = RegExp(r'^(.*?)(?: \((\d+) times\))?$').firstMatch(l[i])!;
        if (!x.group(1)!.endsWith(tail)) continue;
        n = (int.tryParse(x.group(2) ?? '') ?? 1) + 1;
        l.removeAt(i);
        break;
      }
      final t = DateTime.now();
      final hh = t.hour.toString().padLeft(2, '0'), mm = t.minute.toString().padLeft(2, '0');
      l.insert(0, '${t.month}/${t.day} $hh:$mm$tail${n > 1 ? ' ($n times)' : ''}');
      Store.p.setStringList(_k, l.take(100).toList());
    } catch (_) {}
  }

  static void clear() => Store.p.remove(_k);
}

/// What was counted for one book: time, how much of it went by, new pages, and the time on each day.
class BookStat {
  int secs, pages;
  double seen; // 0 to 1
  final Map<String, int> days;
  BookStat({this.secs = 0, this.pages = 0, this.seen = 0, Map<String, int>? days}) : days = days ?? {};
}

class Stats {
  static SharedPreferences get p => Store.p;

  /// The counters of one library entry: e<ebook id> or a<audiobook id>.
  static BookStat of(String key) {
    try {
      final s = p.getString('st_b_$key');
      if (s == null) return BookStat();
      final j = jsonDecode(s) as Map;
      return BookStat(
          secs: (j['s'] as num).toInt(), pages: (j['p'] as num).toInt(), seen: (j['q'] as num).toDouble(), days: {for (final e in (j['d'] as Map).entries) '${e.key}': (e.value as num).toInt()});
    } catch (_) {
      return BookStat();
    }
  }

  static void _count(String? key, {int secs = 0, int pages = 0, double seen = 0}) {
    if (key == null) return;
    final b = of(key);
    b.secs += secs;
    b.pages += pages;
    b.seen += seen;
    if (secs > 0) {
      final d = _day(DateTime.now());
      b.days[d] = (b.days[d] ?? 0) + secs;
    }
    p.setString('st_b_$key', jsonEncode({'s': b.secs, 'p': b.pages, 'q': b.seen, 'd': b.days}));
  }

  /// Pages an hour, over every ebook: the printed book's pages where they're known, else screens. 0 = too early to say.
  static int get speed {
    var secs = 0, pages = 0.0;
    for (final k in p.getKeys().where((k) => k.startsWith('st_b_e'))) {
      final b = of(k.substring(5)), print = Store.printPages(int.tryParse(k.substring(6)) ?? 0);
      if (b.seen < 0.01) continue;
      secs += b.secs;
      pages += print > 0 ? b.seen * print : b.pages;
    }
    return secs < 900 ? 0 : (pages * 3600 / secs).round();
  }

  /// How long the rest of an ebook takes at the speed you've read it so far, in milliseconds. Null until you've read
  /// five minutes and a few pages of it.
  static int? timeLeft(int id) {
    final b = of('e$id'), at = Store.progress(id);
    if (b.secs < 300 || b.seen < 0.02 || at >= 0.99) return null;
    return (b.secs / b.seen * (1 - at) * 1000).round();
  }

  /// Books to finish in a year; 0 = no goal.
  static int get goal => p.getInt('read_goal') ?? 0;
  static set goal(int n) => n <= 0 ? p.remove('read_goal') : p.setInt('read_goal', n);

  /// Every book ever marked as finished, still in the library or not, and when.
  static Map<String, int> doneTimes() => _done();

  static void init() {
    // Books already finished before stats existed still count.
    if (!p.containsKey('st_done')) {
      final done = <String, int>{};
      for (final k in p.getKeys()) {
        if (k.startsWith('eprog_') && (p.getDouble(k) ?? 0) >= 0.99) done['e${k.substring(6)}'] = 0;
      }
      p.setString('st_done', jsonEncode(done));
    }
    Log.begin();
  }

  static String _day(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static Map<String, int> days() {
    try {
      return (jsonDecode(p.getString('st_days') ?? '{}') as Map).map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  static void _addDay(int seconds) {
    final d = days();
    final k = _day(DateTime.now());
    d[k] = (d[k] ?? 0) + seconds;
    final keys = d.keys.toList()..sort();
    for (final old in keys.take((keys.length - 800).clamp(0, 1 << 20).toInt())) {
      d.remove(old);
    }
    p.setString('st_days', jsonEncode(d));
  }

  static int get readMs => p.getInt('st_read_ms') ?? 0;
  static int get listenMs => p.getInt('st_listen_ms') ?? 0;
  static int get pages => p.getInt('st_pages') ?? 0;

  /// Time spent on a page, capped so a book left open does not count.
  static void addReading(Duration d, [int? id]) {
    final ms = d.inMilliseconds.clamp(0, 180000).toInt();
    if (ms < 1000) return;
    p.setInt('st_read_ms', readMs + ms);
    _addDay(ms ~/ 1000);
    _count(id == null ? null : 'e$id', secs: ms ~/ 1000);
  }

  static void addListening(Duration d, [String? id]) {
    final ms = d.inMilliseconds;
    if (ms <= 0) return;
    p.setInt('st_listen_ms', listenMs + ms);
    _addDay(ms ~/ 1000);
    _count(id == null ? null : 'a$id', secs: ms ~/ 1000);
  }

  /// Counts pages only the first time you reach them.
  static void reachedPage(int id, int page, int total) {
    if (total < 2) return;
    final f = page / (total - 1);
    final best = p.getDouble('st_far_$id') ?? -1;
    if (f <= best) return;
    final gained = best < 0 ? 1 : ((f - best) * (total - 1)).round().clamp(1, 50).toInt();
    p.setDouble('st_far_$id', f);
    p.setInt('st_pages', pages + gained);
    _count('e$id', pages: gained, seen: best < 0 ? 0 : gained / (total - 1));
  }

  static Map<String, int> _done() {
    try {
      return (jsonDecode(p.getString('st_done') ?? '{}') as Map).map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  /// Called with the audiobook id the first time an audiobook is finished.
  static void Function(String id)? onAudioFinished;

  static void finish(String key) {
    final d = _done(), again = p.getBool('again_$key') ?? false;
    if (d.containsKey(key) && !again) return;
    if (again) p.remove('again_$key');
    d[key] = DateTime.now().millisecondsSinceEpoch;
    p.setString('st_done', jsonEncode(d));
    Log.finished(key);
    if (key.startsWith('a')) onAudioFinished?.call(key.substring(1));
  }

  static void unfinish(String key) {
    final d = _done();
    if (d.remove(key) == null) return;
    p.setString('st_done', jsonEncode(d));
  }

  /// Starting a finished book over: finishing it again counts as reading it again.
  static void startOver(String key) {
    if (isFinished(key)) p.setBool('again_$key', true);
  }

  static bool isFinished(String key) => _done().containsKey(key);

  /// Finished books, newest first: keys are e<ebook id> or a<audiobook id>.
  static List<String> finishedKeys() {
    final d = _done().entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return d.map((e) => e.key).toList();
  }

  /// Books read, deleted ones and ones you added yourself included: each counts once.
  static int get finished => Log.all().length;
  static int finishedAs(String format) => Log.all().where((b) => b.format == format).length;
  static int finishedIn(int year) => Log.all().where((b) => b.readIn(year)).length;
  static int get finishedThisYear => finishedIn(DateTime.now().year);

  static bool _active(Map<String, int> d, DateTime day) => (d[_day(day)] ?? 0) >= 60;

  static int get streak {
    final d = days();
    var day = DateTime.now();
    if (!_active(d, day)) day = day.subtract(const Duration(days: 1));
    var n = 0;
    while (_active(d, day)) {
      n++;
      day = day.subtract(const Duration(days: 1));
    }
    return n;
  }

  static int get longestStreak {
    final keys = days().entries.where((e) => e.value >= 60).map((e) => DateTime.parse(e.key)).toList()..sort();
    var best = 0, run = 0;
    DateTime? prev;
    for (final k in keys) {
      run = (prev != null && k.difference(prev).inHours.abs() <= 25) ? run + 1 : 1;
      if (run > best) best = run;
      prev = k;
    }
    return best;
  }

  /// Seconds read or listened on each of the last [n] days, oldest first.
  static List<(String, int)> lastDays(int n) {
    final d = days();
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return [
      for (var i = n - 1; i >= 0; i--)
        () {
          final day = DateTime.now().subtract(Duration(days: i));
          return (names[day.weekday - 1], d[_day(day)] ?? 0);
        }()
    ];
  }

  /// The author of most of the books you've read or started.
  static String favoriteAuthor() {
    final count = <String, int>{};
    void add(String a) => a.isEmpty || a == 'In your TorBox' ? null : count[a] = (count[a] ?? 0) + 1;
    final read = {for (final b in Log.all()) ...b.keys};
    for (final b in Log.all()) {
      add(b.author);
    }
    for (final e in Store.ebooks()) {
      if (Store.progress(e.id) > 0 && !read.contains('e${e.id}')) add(e.author);
    }
    for (final b in Store.library()) {
      if (Store.audioProgress(b.id) != null && !read.contains('a${b.id}')) add(b.author);
    }
    if (count.isEmpty) return '';
    return count.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  }

  static void reset() {
    for (final k in {for (final b in Log.all()) ...b.keys}) {
      Log.keep(k); // the shelf keeps what it knows
    }
    for (final k in p.getKeys().toList()) {
      if (k.startsWith('st_')) p.remove(k);
    }
    p.setString('st_done', '{}');
  }
}

String fmtDuration(int ms) {
  final m = ms ~/ 60000;
  if (m < 60) return '${m}m';
  return '${m ~/ 60}h ${m % 60}m';
}

// ---------- addons (catalogs you add by link, like Nuvio) ----------

class AddonCatalog {
  final String id, name, type;
  const AddonCatalog(this.id, this.name, this.type);
}

class Addon {
  final String url, id, name, description, version;
  final List<AddonCatalog> catalogs;
  final bool search, sources, on;

  /// Finds songs too (the addon on your PC, from version 2).
  final bool music;

  /// Fetches songs by itself while the phone sleeps (from version 2.1, once it has a TorBox key).
  final bool fetch;
  const Addon(this.url, this.id, this.name, this.description, this.version, this.catalogs, this.search, this.on, {this.sources = false, this.music = false, this.fetch = false});
  String get base => url.substring(0, url.lastIndexOf('/') + 1);
}

class Addons {
  static List<Map<String, dynamic>> _saved() {
    try {
      return (jsonDecode(Store.p.getString('addons') ?? '[]') as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  static void _save(List<Map<String, dynamic>> l) => Store.p.setString('addons', jsonEncode(l));

  static Addon _parse(String url, Map<String, dynamic> j, bool on) {
    final cats = <AddonCatalog>[];
    for (final c in ((j['catalogs'] ?? []) as List)) {
      if (c is! Map || c['id'] == null) continue;
      final id = c['id'].toString();
      final type = (c['type'] ?? 'ebook').toString();
      cats.add(AddonCatalog(id, (c['name'] ?? id).toString(), type == 'audiobook' ? 'audiobook' : 'ebook'));
    }
    final id = j['id'].toString();
    return Addon(url, id, (j['name'] ?? id).toString(), (j['description'] ?? '').toString(), (j['version'] ?? '').toString(), cats,
        j['search'] == true, on,
        sources: j['sources'] == true, music: j['music'] == true, fetch: j['fetch'] == true);
  }

  static List<Addon> all() {
    final out = <Addon>[];
    for (final o in _saved()) {
      try {
        out.add(_parse(o['url'] as String, (o['manifest'] as Map).cast<String, dynamic>(), o['on'] != false));
      } catch (_) {}
    }
    return out;
  }

  static List<Addon> enabled() => all().where((a) => a.on).toList();
  static Addon? find(String id) => all().where((a) => a.id == id).firstOrNull;

  /// Reads the addon's manifest.json and keeps it. Accepts the manifest link or the folder that holds it.
  static Future<Addon> install(String raw) async {
    var url = raw.trim();
    if (url.startsWith('badwolf://')) url = 'https://${url.substring(10)}';
    if (url.startsWith('stremio://')) url = 'https://${url.substring(10)}';
    if (!url.startsWith('http')) url = 'https://$url';
    if (!url.endsWith('.json')) url = '${url.replaceAll(RegExp(r'/+$'), '')}/manifest.json';
    Map<String, dynamic> j;
    final local = RegExp(r'^http://(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|[^/]*\.local[:/])').hasMatch(url);
    try {
      final body = await Net.client.get(Uri.parse(url), headers: Net.ua).timeout(Duration(seconds: local ? 12 : 30));
      if (body.statusCode != 200) throw Exception('HTTP ${body.statusCode}');
      j = (jsonDecode(body.body) as Map).cast<String, dynamic>();
    } catch (x) {
      if (local && (x is TimeoutException || x is SocketException || x is http.ClientException)) {
        throw Exception("Couldn't reach your computer. Check the phone is on the same Wi-Fi, Bad Wolf is allowed under "
            'Local Network in your phone\'s privacy settings, and the PC\'s network is set to Private.');
      }
      throw Exception("Couldn't read an addon at that link");
    }
    if (j['id'] == null) throw Exception("That link isn't a Bad Wolf addon (its manifest has no id)");
    final a = _parse(url, j, true);
    if (a.catalogs.isEmpty && !a.search && !a.sources) throw Exception('That addon has no catalogs, search or sources');
    final l = _saved().where((o) => o['url'] != url && (o['manifest'] as Map?)?['id'] != a.id).toList()
      ..add({'url': url, 'manifest': j, 'on': true});
    _save(l);
    return a;
  }

  /// Reads each addon's manifest again, so one that was updated on the PC is known for what it can do now.
  static Future<bool> renew() async {
    var changed = false;
    await Future.wait([
      for (final a in enabled())
        () async {
          try {
            final r = await Net.client.get(Uri.parse(a.url), headers: Net.ua).timeout(const Duration(seconds: 6));
            if (r.statusCode != 200) return;
            final j = (jsonDecode(r.body) as Map).cast<String, dynamic>();
            if (j['id'] != a.id || ('${j['version'] ?? ''}' == a.version && (j['music'] == true) == a.music)) return;
            final l = _saved();
            for (final o in l) {
              if (o['url'] == a.url) o['manifest'] = j;
            }
            _save(l);
            changed = true;
          } catch (_) {}
        }(),
    ]);
    return changed;
  }

  static void setOn(String id, bool on) {
    final l = _saved();
    for (final o in l) {
      if ((o['manifest'] as Map?)?['id'] == id) o['on'] = on;
    }
    _save(l);
  }

  static void remove(String id) => _save(_saved().where((o) => (o['manifest'] as Map?)?['id'] != id).toList());

  /// Moves an addon up or down, which changes where its rows sit on Home.
  static void move(String id, int by) {
    final l = _saved();
    final i = l.indexWhere((o) => (o['manifest'] as Map?)?['id'] == id);
    final j = i + by;
    if (i < 0 || j < 0 || j >= l.length) return;
    final x = l.removeAt(i);
    l.insert(j, x);
    _save(l);
  }

  // Stable number for an addon item, so progress and the library remember it.
  static int _num(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0x7fffffff;
    }
    return 1700000000 + h % 300000000;
  }

  // The type ("ebook" or "audiobook") each addon item came with, keyed by its url, so its page can ask for the right sources.
  static final Map<String, String> _types = {};
  static String typeOf(Ebook e) => _types[e.url] ?? 'ebook';

  /// Marks a catalog book (e.g. an Apple Books audiobook) as an audiobook, so its page asks addons for audiobook copies.
  static void markAudiobook(String url) => _types[url] = 'audiobook';

  static List<(String, Ebook)> _items(Addon a, String body) {
    final j = jsonDecode(body);
    final list = (j is Map ? (j['items'] ?? j['metas'] ?? []) : j) as List;
    final out = <(String, Ebook)>[];
    for (final o in list) {
      if (o is! Map || o['id'] == null) continue;
      final id = o['id'].toString();
      final type = (o['type'] ?? 'ebook').toString();
      _types['addon:${a.id}:$id'] = type == 'audiobook' ? 'audiobook' : 'ebook';
      out.add((
        type,
        Ebook(_num('${a.id}:$id'), (o['title'] ?? o['name'] ?? '').toString(), (o['author'] ?? '').toString(),
            (o['cover'] ?? o['poster'] ?? '').toString(), 'addon:${a.id}:$id')
      ));
    }
    return out;
  }

  static Future<List<(String, Ebook)>> catalog(Addon a, AddonCatalog c) async =>
      _items(a, await Net.text('${a.base}catalog/${Uri.encodeComponent(c.type)}/${Uri.encodeComponent(c.id)}.json'));

  static Future<List<(String, Ebook)>> searchType(Addon a, String type, String q) async =>
      _items(a, await Net.text('${a.base}search/$type.json?q=${Uri.encodeQueryComponent(q)}'));

  /// Asks one addon where this book can be read or heard. `id` is the addon's own id for its items,
  /// or pg:<n>, ia:<id>, lv:<id>, ol:<key> for built-in books.
  /// Gives copies in batches as they arrive: an addon that streams (one JSON line per indexer, see ADDONS.md)
  /// shows each indexer's copies right away; any other addon gives one batch with everything.
  /// Titles with a curly apostrophe ("Carl’s") miss most indexer results. Ask with the plain one first; if few copies
  /// turn up, ask once more with the apostrophe left out ("Carls"), and merge what comes back.
  static Stream<List<AddonSource>> sources(Addon a, String type, String id, String title, String author, {SourceHealth? health, List<String> only = const []}) async* {
    final plain = title.replaceAll('\u2019', "'").replaceAll('\u2018', "'");
    final seen = <String>{};
    var count = 0;
    await for (final batch in _sourcesOne(a, type, id, plain, author, health, only)) {
      final fresh = [for (final x in batch) if (seen.add(x.url)) x];
      count += fresh.length;
      yield fresh; // also when empty: the addon may have said how its indexers are doing
    }
    final bare = plain.replaceAll("'", '');
    if (bare != plain && count < 5 && only.isEmpty) {
      try {
        await for (final batch in _sourcesOne(a, type, id, bare, author, health, only)) {
          final fresh = [for (final x in batch) if (seen.add(x.url)) x];
          if (fresh.isNotEmpty) yield fresh;
        }
      } catch (_) {}
    }
  }

  static Stream<List<AddonSource>> _sourcesOne(Addon a, String type, String id, String title, String author, SourceHealth? health, List<String> only) async* {
    final u = Uri.parse('${a.base}sources/${Uri.encodeComponent(type)}/${Uri.encodeComponent(id)}.json')
        .replace(queryParameters: {'title': title, 'author': author, 'stream': '1', if (only.isNotEmpty) 'only': only.join('|')});
    final r = await Net.client.send(http.Request('GET', u)..headers.addAll(Net.ua)).timeout(const Duration(seconds: 30));
    if (r.statusCode >= 400) throw Exception('HTTP ${r.statusCode}');
    final text = r.stream.transform(const Utf8Decoder(allowMalformed: true));
    if ((r.headers['content-type'] ?? '').contains('ndjson')) {
      await for (final line in text.transform(const LineSplitter())) {
        if (line.trim().isEmpty) continue;
        try {
          final j = jsonDecode(line);
          if (j is Map && j['status'] is Map) health?.update('${a.id}/$type${only.isEmpty ? '' : '/again'}', j['status'] as Map);
          yield _parseSources(a, j);
        } catch (_) {} // one bad line doesn't lose the rest
      }
    } else {
      yield _parseSources(a, jsonDecode(await text.join()));
    }
  }

  static List<AddonSource> _parseSources(Addon a, Object? j) {
    final out = <AddonSource>[];
    for (final o in ((j is Map ? j['sources'] : null) ?? []) as List) {
      if (o is! Map) continue;
      final kind = (o['kind'] ?? 'epub').toString();
      final chs = <Chapter>[];
      final ca = o['chapters'];
      if (ca is List) {
        for (var k = 0; k < ca.length; k++) {
          final c = ca[k];
          if (c is Map && c['url'] != null) chs.add(Chapter((c['title'] ?? 'Part ${k + 1}').toString(), c['url'].toString()));
        }
      }
      final url = (o['url'] ?? '').toString();
      if (url.isEmpty && chs.isEmpty) continue;
      num? n(Object? v) => v is num ? v : num.tryParse('${v ?? ''}');
      var hash = (o['infoHash'] ?? '').toString().toLowerCase();
      if (hash.isEmpty && kind == 'magnet') hash = TorBox.hashOf(url);
      out.add(AddonSource(a, (o['name'] ?? a.name).toString(), kind, url, (o['detail'] ?? '').toString(), chs,
          infoHash: hash,
          seeders: n(o['seeders'])?.toInt(),
          size: n(o['size'])?.toInt(),
          format: (o['format'] ?? '').toString(),
          language: (o['language'] ?? '').toString(),
          files: o['files'] is List ? [for (final f in o['files'] as List) '$f'] : const [],
          formats: [for (final f in (o['formats'] is List ? o['formats'] as List : const [])) '$f'],
          pack: o['pack'] == true,
          check: (o['check'] ?? '').toString(),
          release: (o['title'] ?? '').toString(),
          indexer: (o['indexer'] ?? '').toString(),
          score: n(o['score'])?.toDouble()));
    }
    return out;
  }

  /// One stream per addon with sources, so each batch of copies can be shown the moment it arrives.
  static List<Stream<List<AddonSource>>> sourceJobs(String type, String Function(Addon) idFor, String title, String author, {SourceHealth? health, List<String> only = const []}) => [
        for (final a in enabled().where((a) => a.sources)) sources(a, type, idFor(a), title, author, health: health, only: only),
      ];

  /// Whether an addon answers right now (null while it isn't known).
  static Future<bool> reachable(Addon a) async {
    try {
      final r = await Net.client.get(Uri.parse(a.url), headers: Net.ua).timeout(const Duration(seconds: 6));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}

/// Every format among some files, best first: ["Dune.epub", "Dune.azw3"] -> [EPUB, Kindle].
List<String> formatsIn(Iterable<String> files) {
  const kinds = {
    'epub': 'EPUB', 'pdf': 'PDF', 'azw': 'Kindle', 'azw3': 'Kindle', 'mobi': 'Kindle', 'kfx': 'Kindle', 'prc': 'Kindle', 'cbz': 'Comic', 'cbr': 'Comic', //
    'm4b': 'M4B', 'mp3': 'MP3', 'm4a': 'M4A', 'aac': 'AAC', 'flac': 'FLAC', 'ogg': 'OGG', 'opus': 'OPUS',
  };
  const order = ['EPUB', 'PDF', 'Kindle', 'M4B', 'MP3', 'M4A', 'AAC', 'FLAC', 'OGG', 'OPUS', 'Comic'];
  final got = {for (final f in files) kinds[f.trim().split('.').last.toLowerCase()]};
  return order.where(got.contains).toList();
}

/// How the places an addon searches are doing, by name. An addon that doesn't report leaves this empty.
class SourceHealth {
  final _by = <String, Map>{};
  void update(String who, Map status) => _by[who] = status;

  List<String> _names(String k) => {for (final m in _by.values) if (m[k] is List) for (final n in m[k] as List) '$n'}.toList()..sort();
  List<String> get answered => _names('answered');
  // The same place can be asked by two searches: one answer is enough.
  List<String> _but(String k) => _names(k).where((n) => !answered.contains(n)).toList();
  List<String> get waiting => _but('waiting');
  List<String> get failed => _but('failed').where((n) => !waiting.contains(n)).toList();
  List<String> get slow => _but('slow').where((n) => !waiting.contains(n) && !failed.contains(n)).toList();
  /// How many copies a place had, when the addon counts them.
  int? foundBy(String name) {
    int? n;
    for (final m in _by.values) {
      final f = m['found'];
      if (f is Map && f[name] is num) n = math.max(n ?? 0, (f[name] as num).toInt());
    }
    return n;
  }

  int get total => answered.length + waiting.length + failed.length + slow.length;
  int get unavailable => failed.length + slow.length;
}

class AddonSource {
  final Addon addon;
  final String name, kind, url, detail;
  final List<Chapter> chapters;
  // Optional extras an addon can send so the app can rank copies by how soon they'll be ready.
  final String infoHash, format, _release, _indexer;

  /// The language the source itself gives, '' when it doesn't.
  final String language;

  /// The names of the files inside, when the addon could look.
  final List<String> files;

  /// Every format found among its files, best first (empty when nobody has looked inside).
  final List<String> formats;

  /// The addon says it holds several books.
  final bool pack;

  /// A Usenet copy: asks the addon to look inside for the format.
  final String check;
  final int? seeders, size;
  final double? score;
  const AddonSource(this.addon, this.name, this.kind, this.url, this.detail, this.chapters,
      {this.infoHash = '', this.format = '', this.formats = const [], this.pack = false, this.check = '', this.language = '', this.files = const [], String release = '', String indexer = '', this.seeders, this.size, this.score})
      : _release = release,
        _indexer = indexer;

  AddonSource withFormats(List<String> f) => AddonSource(addon, name, kind, url, detail, chapters,
      infoHash: infoHash, format: f.first, formats: f, pack: pack, check: check, release: _release, indexer: _indexer, seeders: seeders, size: size, language: language, files: files);

  Map<String, dynamic> toJson() => {
        'n': name, 'k': kind, 'u': url, 'd': detail, 'h': infoHash, 'f': format, 'fs': formats, 'p': pack, 'r': _release, 'i': _indexer, 's': seeders, 'z': size, 'l': language, //
        if (files.isNotEmpty) 'in': files.take(80).toList(),
      };

  static AddonSource fromJson(Map j) => AddonSource(const Addon('', 'past', 'An earlier search', '', '', [], false, true), '${j['n']}', '${j['k']}', '${j['u']}', '${j['d']}', const [],
      infoHash: '${j['h']}', format: '${j['f']}', formats: [for (final f in (j['fs'] ?? []) as List) '$f'], pack: j['p'] == true, release: '${j['r']}', indexer: '${j['i']}',
      seeders: j['s'] as int?, size: j['z'] as int?, language: '${j['l'] ?? ''}', files: [for (final f in (j['in'] ?? []) as List) '$f']);

  /// The copy's own full name. Addons that don't send it put it last in their details line.
  String get release {
    if (_release.trim().isNotEmpty) return _release.trim();
    final last = detail.split('  \u00b7  ').last.trim();
    return last.isNotEmpty ? last : name;
  }

  /// Where it was found: "Prowlarr · 1337x" -> "1337x".
  String get indexer => _indexer.trim().isNotEmpty ? _indexer.trim() : name.split(' \u00b7 ').last.trim();

  bool get toTorBox => kind == 'magnet' || kind == 'torrent';
  bool get usenet => kind == 'nzb';
}

// ---------- network ----------

class Net {
  static http.Client client = http.Client();
  static const ua = {'User-Agent': 'BadWolf/0.2'};

  static Future<String> text(String url, {String? auth}) async {
    final h = Map<String, String>.from(ua);
    if (auth != null) h['Authorization'] = 'Bearer $auth';
    final r = await client.get(Uri.parse(url), headers: h).timeout(const Duration(seconds: 30));
    if (r.statusCode >= 400) throw Exception('HTTP ${r.statusCode}');
    return utf8.decode(r.bodyBytes, allowMalformed: true);
  }

  static Future<List<int>> bytes(String url) async {
    final r = await client.get(Uri.parse(url), headers: ua).timeout(const Duration(minutes: 5));
    if (r.statusCode >= 400) throw Exception('HTTP ${r.statusCode}');
    return r.bodyBytes;
  }

  static Future<void> download(String url, File out) async {
    final req = http.Request('GET', Uri.parse(url))..headers.addAll(ua);
    final r = await client.send(req);
    if (r.statusCode >= 400) throw Exception('HTTP ${r.statusCode}');
    final sink = out.openWrite();
    await r.stream.pipe(sink);
  }
}

String _str(dynamic v) {
  if (v == null) return '';
  if (v is List) return v.isEmpty ? '' : v.first.toString();
  return v.toString();
}

// ---------- free libraries ----------

class Gutenberg {
  static Future<List<Ebook>> search(String query, {String? topic}) async {
    final params = {'languages': 'en'};
    if (query.trim().isNotEmpty) params['search'] = query.trim();
    if (topic != null) params['topic'] = topic;
    final j = jsonDecode(await Net.text(Uri.https('gutendex.com', '/books/', params).toString())) as Map<String, dynamic>;
    final out = <Ebook>[];
    for (final r in (j['results'] as List)) {
      final formats = (r['formats'] ?? {}) as Map<String, dynamic>;
      final html = (formats['text/html'] ?? '') as String;
      if (html.isEmpty) continue;
      final authors = (r['authors'] ?? []) as List;
      var author = authors.isEmpty ? '' : (authors.first['name'] ?? '') as String;
      final parts = author.split(', ');
      if (parts.length == 2) author = '${parts[1]} ${parts[0]}';
      out.add(Ebook(r['id'] as int, (r['title'] ?? '') as String, author, (formats['image/jpeg'] ?? '') as String, html));
    }
    return out;
  }

  static String epubUrl(int id) => 'https://www.gutenberg.org/ebooks/$id.epub3.images';
}

class IA {
  static String _clean(String q) => q.replaceAll(RegExp(r'[^A-Za-z0-9 ]'), ' ').trim();

  static Future<List<Map<String, dynamic>>> _search(String q, int rows) async {
    final u = Uri.https('archive.org', '/advancedsearch.php', {
      'q': q,
      'fl[]': ['identifier', 'title', 'creator'],
      'sort[]': 'downloads desc',
      'rows': '$rows',
      'output': 'json',
    });
    final j = jsonDecode(await Net.text(u.toString())) as Map<String, dynamic>;
    return ((j['response']['docs']) as List).cast<Map<String, dynamic>>();
  }

  static Future<List<Book>> search(String query, {String? subject}) async {
    final words = _clean(query);
    var q = 'mediatype:audio AND (collection:librivoxaudio OR (collection:audio_bookspoetry AND licenseurl:*creativecommons*))';
    if (subject != null) q += ' AND subject:($subject)';
    if (words.isNotEmpty) q += ' AND (title:($words) OR creator:($words))';
    final docs = await _search(q, 60);
    return docs.map((d) => Book(d['identifier'] as String, _str(d['title']), _str(d['creator']))).toList();
  }

  static Future<List<Ebook>> searchTexts(String query) async {
    final words = _clean(query);
    var q = 'mediatype:texts AND format:EPUB AND year:[1 TO 1930] AND NOT collection:inlibrary AND NOT collection:printdisabled AND NOT collection:lendinglibrary';
    if (words.isNotEmpty) q += ' AND (title:($words) OR creator:($words))';
    final docs = await _search(q, 30);
    return docs.map((d) {
      final id = d['identifier'] as String;
      return Ebook(0, _str(d['title']), _str(d['creator']), 'https://archive.org/services/img/$id', 'ia:$id');
    }).toList();
  }

  static Future<List<Chapter>> chapters(String id) async {
    final meta = jsonDecode(await Net.text('https://archive.org/metadata/$id')) as Map<String, dynamic>;
    final files = ((meta['files'] ?? []) as List).cast<Map<String, dynamic>>();
    final mp3 = files.where((f) => (f['name'] as String).toLowerCase().endsWith('.mp3')).toList();
    final low = mp3.where((f) => f['format'] == '64Kbps MP3').toList();
    final pick = (low.isNotEmpty ? low : mp3)..sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));
    return pick.map((f) {
      final name = f['name'] as String;
      final t = _str(f['title']);
      return Chapter(t.isNotEmpty ? t : name.split('/').last.replaceAll('.mp3', ''), directUrl(id, name));
    }).toList();
  }

  static String directUrl(String id, String name) =>
      'https://archive.org/download/$id/${name.split('/').map(Uri.encodeComponent).join('/')}';

  static Future<List<int>> epubBytes(String id) async {
    final meta = jsonDecode(await Net.text('https://archive.org/metadata/$id')) as Map<String, dynamic>;
    final files = ((meta['files'] ?? []) as List).cast<Map<String, dynamic>>();
    final f = files.firstWhere((f) => (f['name'] as String).toLowerCase().endsWith('.epub') && f['private'] != 'true',
        orElse: () => throw Exception('This book has no EPUB to download'));
    return Net.bytes(directUrl(id, f['name'] as String));
  }
}

bool isAudio(String name) {
  final n = name.toLowerCase();
  return ['.mp3', '.m4a', '.m4b', '.ogg', '.opus', '.flac', '.aac', '.wav'].any(n.endsWith);
}

// ---------- Open Library: the book catalog for Home (like Cinemeta for films) ----------
// Catalog only: titles, authors, covers and descriptions. Copies come from the user's TorBox and the free libraries.

class OL {
  static int _id(String key) => 1000000000 + (int.tryParse(RegExp(r'\d+').firstMatch(key)?.group(0) ?? '') ?? key.length);

  static int idOf(String key) => _id(key);

  /// [title] and [author] say whose cover it is, so it can be found somewhere else when this site doesn't answer.
  static String coverUrl(int id, [String title = '', String author = '']) {
    final u = 'https://covers.openlibrary.org/b/id/$id-L.jpg';
    CoverFiles.belongs(u, title, author);
    return u;
  }

  static Ebook? _work(Map<String, dynamic> w) {
    final key = (w['key'] ?? '') as String;
    final cover = (w['cover_i'] ?? w['cover_id'] ?? 0) as int;
    final title = (w['title'] ?? '') as String;
    if (key.isEmpty || title.isEmpty || cover <= 0) return null;
    var author = '';
    final an = w['author_name'];
    if (an is List && an.isNotEmpty) author = an.first.toString();
    final au = w['authors'];
    if (author.isEmpty && au is List && au.isNotEmpty) author = (au.first['name'] ?? '').toString();
    return Ebook(_id(key), title, author, coverUrl(cover, title, author), 'ol:$key');
  }

  static Future<List<Ebook>> _list(String url) async {
    final j = jsonDecode(await Net.text(url)) as Map<String, dynamic>;
    final works = ((j['works'] ?? j['docs'] ?? []) as List).cast<Map<String, dynamic>>();
    final seen = <String>{};
    return works.map(_work).whereType<Ebook>().where((e) => seen.add(e.title.toLowerCase())).toList();
  }

  static Future<List<Ebook>> trending(String period) => _list('https://openlibrary.org/trending/$period.json?limit=30');

  static Future<List<Ebook>> subject(String s) =>
      _list('https://openlibrary.org/subjects/${Uri.encodeComponent(s)}.json?limit=30&sort=rating');

  static Future<List<Ebook>> byAuthor(String a) => _list(Uri.https('openlibrary.org', '/search.json', {
        'author': a,
        'limit': '30',
        'sort': 'rating',
        'fields': 'key,title,author_name,cover_i',
      }).toString());

  static Future<List<Ebook>> search(String q) => _list(Uri.https('openlibrary.org', '/search.json', {
        'q': q,
        'limit': '40',
        'fields': 'key,title,author_name,cover_i',
      }).toString());

  /// Project Gutenberg copies Open Library knows about for this book.
  static Future<List<Ebook>> gutenbergCopies(String workKey, String title, String author) async {
    final params = {'title': title, 'fields': 'key,title,id_project_gutenberg', 'limit': '10'};
    if (author.isNotEmpty) params['author'] = author;
    final j = jsonDecode(await Net.text(Uri.https('openlibrary.org', '/search.json', params).toString())) as Map<String, dynamic>;
    final docs = ((j['docs'] ?? []) as List).cast<Map<String, dynamic>>();
    docs.sort((a, b) => (a['key'] == workKey ? 0 : 1) - (b['key'] == workKey ? 0 : 1));
    final ids = <int>[];
    for (final d in docs) {
      for (final g in (d['id_project_gutenberg'] ?? []) as List) {
        final n = int.tryParse(g.toString());
        if (n != null && !ids.contains(n)) ids.add(n);
      }
      if (ids.isNotEmpty) break;
    }
    return ids
        .take(2)
        .map((n) => Ebook(n, title, author, 'https://www.gutenberg.org/cache/epub/$n/pg$n.cover.medium.jpg',
            'https://www.gutenberg.org/ebooks/$n.html.images'))
        .toList();
  }

  /// How many pages the printed book has, from Open Library (0 when unknown).
  static Future<int> printedPages(String title, String author) async {
    author = mainAuthor(author);
    final kept = Kept.read('pages|$title|$author', days: 60);
    if (kept != null) return kept.$1 as int;
    final params = {'title': title, 'fields': 'number_of_pages_median', 'limit': '5'};
    if (author.isNotEmpty) params['author'] = author;
    final j = jsonDecode(await Net.text(Uri.https('openlibrary.org', '/search.json', params).toString())) as Map<String, dynamic>;
    for (final d in ((j['docs'] ?? []) as List)) {
      final n = (d['number_of_pages_median'] ?? 0) as num;
      if (n > 20) {
        unawaited(Kept.write('pages|$title|$author', n.toInt()));
        return n.toInt();
      }
    }
    return 0;
  }

  /// The Open Library work for a title and author ("" when not found).
  static Future<String> findWork(String title, String author) async {
    author = mainAuthor(author);
    final params = {'title': title, 'fields': 'key', 'limit': '1'};
    if (author.isNotEmpty) params['author'] = author;
    final j = jsonDecode(await Net.text(Uri.https('openlibrary.org', '/search.json', params).toString())) as Map<String, dynamic>;
    final docs = (j['docs'] ?? []) as List;
    return docs.isEmpty ? '' : (docs.first['key'] ?? '').toString();
  }

  /// When an Open Library work was first published, as they write it ("1965", "August 1, 1965"); "" if unknown.
  static Future<String> firstPublished(String workKey) async {
    try {
      final j = jsonDecode(await Net.text('https://openlibrary.org$workKey.json').timeout(const Duration(seconds: 10)));
      return j is Map ? '${j['first_publish_date'] ?? ''}'.trim() : '';
    } catch (_) {
      return '';
    }
  }

  static Future<String> description(String workKey) async {
    final j = jsonDecode(await Net.text('https://openlibrary.org$workKey.json')) as Map<String, dynamic>;
    final d = j['description'];
    if (d is String) return d;
    if (d is Map) return (d['value'] ?? '').toString();
    return '';
  }
}

// ---------- tidy names with Open Library ----------

class BookMatch {
  final String title, author, cover;
  const BookMatch(this.title, this.author, this.cover);
}

class Meta {
  static String decode(String s) {
    if (!s.contains('&')) return s;
    return s
        .replaceAllMapped(RegExp(r'&#(\d+);'), (m) => String.fromCharCode(int.parse(m.group(1)!)))
        .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)))
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&');
  }

  static final _ext = RegExp(r'\.(epub|pdf|cbz|cbr|txt|html?|mobi|azw3?|m4b|mp3)$', caseSensitive: false);
  static final _junk = RegExp(
      r'\b(epub|pdf|mobi|azw3?|cbz|cbr|txt|retail|ebook|e-book|audiobook|unabridged|abridged|mp3|m4b|aac|\d{2,3} ?kbps|librivox|ocr|\d{3,4}p|x26[45]|hevc|webrip|bluray|z-library|libgen)\b',
      caseSensitive: false);

  static String clean(String raw) {
    var s = decode(raw).trim().replaceAll(_ext, '');
    s = s.replaceAll(RegExp(r'[\[{].*?[\]}]'), ' ').replaceAll('_', ' ');
    if (!s.contains(' ') && '-'.allMatches(s).length >= 2) s = s.replaceAll('-', ' ');
    if (!s.contains(' ') && '.'.allMatches(s).length >= 2) s = s.replaceAll('.', ' ');
    s = s.replaceAll(_junk, ' ');
    s = s.replaceAll(RegExp(r'\s+-\s+|--+'), ' - ').replaceAll(RegExp(r'\s+'), ' ');
    return s.replaceAll(RegExp(r'^[\s\-.,;]+|[\s\-.,;]+$'), '');
  }

  static const _stop = {'the', 'and', 'of', 'a', 'an', 'by', 'in', 'to'};

  static Set<String> words(String s) =>
      s.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)).where((w) => w.length > 1 && !_stop.contains(w)).toSet();

  static bool similar(String found, String raw) {
    final f = words(found);
    if (f.isEmpty) return false;
    final r = words(raw);
    return f.where(r.contains).length * 3 >= f.length * 2;
  }

  static String _norm(String s) => (words(s).toList()..sort()).join(' ');

  static bool differs(String title, String author, BookMatch m) =>
      title.trim() != m.title.trim() || (m.author.isNotEmpty && _norm(author) != _norm(m.author));

  static Future<BookMatch?> lookup(String raw, {String author = '', int maxQueries = 4}) async {
    final c = clean(raw);
    if (c.length < 3) return null;
    final queries = <String>{};
    final by = c.split(RegExp(r'\s+by\s+', caseSensitive: false));
    if (by.length >= 2) queries.add('${by[0]} ${by.sublist(1).join(' ')}');
    queries.add('$c $author'.trim());
    final parts = c.split(' - ').map((s) => s.trim()).where((s) => s.length > 2).toList();
    if (parts.length > 1) {
      final longest = parts.reduce((a, b) => a.length >= b.length ? a : b);
      queries.add('$longest ${parts.first}');
      queries.add(longest);
    }
    queries.add(c.replaceAll(RegExp(r'\b\d{1,2}\b'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim());
    // Words that identify the book. Short numbers ("18", "01") are usually site or file numbers, not part of the title.
    final want = words(c).where((w) => !RegExp(r'^\d{1,3}$').hasMatch(w)).toSet();
    if (want.isEmpty) return null;
    final picks = <String, (double, BookMatch)>{};
    Future<void> one(String q) async {
      try {
        final u = Uri.https('openlibrary.org', '/search.json',
            {'q': q, 'limit': '10', 'fields': 'title,author_name,cover_i,edition_count'});
        final docs = (jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 20)))['docs'] as List)
            .cast<Map<String, dynamic>>();
        for (final d in docs) {
          final t = (d['title'] ?? '') as String;
          if (t.isEmpty) continue;
          final al = d['author_name'] as List?;
          final a = (al == null || al.isEmpty) ? '' : al.first.toString();
          final tw = words(t);
          if (tw.isEmpty) continue;
          // How much of the user's name this book explains (title or author), and how much of the book's title the user's name has.
          final covered = want.where((w) => tw.contains(w) || words(a).contains(w)).length / want.length;
          final precise = tw.where(want.contains).length / tw.length;
          if (precise < 0.6 || covered < 0.5) continue;
          final cov = (d['cover_i'] ?? 0) as int;
          final eds = ((d['edition_count'] ?? 0) as num).toDouble();
          final score = covered * 3 + precise + math.log(eds + 1) * 0.15 + (cov > 0 ? 0.3 : 0);
          final m = BookMatch(t, a, cov > 0 ? 'https://covers.openlibrary.org/b/id/$cov-L.jpg' : '');
          final k = '${t.toLowerCase()}|${a.toLowerCase()}';
          if (!picks.containsKey(k) || picks[k]!.$1 < score) picks[k] = (score, m);
        }
      } catch (_) {}
    }

    await Future.wait(queries.where((q) => q.length >= 3).take(maxQueries).map(one));
    if (picks.isEmpty) return null;
    final best = picks.values.reduce((x, y) => x.$1 >= y.$1 ? x : y);
    return best.$2;
  }
}

// ---------- series: which series a book is in, and the other books in it (Open Library) ----------

/// Reads a series name and book number out of text like "The Blood Traitor (The Prison Healer, #3)",
/// "[Dungeon Crawler Carl 02] - Carl's Doomsday Scenario" or "Dungeon Crawler Carl, Book 2: Carl's Doomsday Scenario".
class SeriesHint {
  final String series;
  final int? number;
  final String title; // the book's own title as that text gives it
  const SeriesHint(this.series, this.number, this.title);

  static final _paren = RegExp(
      r'^(.*?)\s*[(\[]\s*([^()\[\]]*?[A-Za-z][^()\[\]]*?)\s*[,;:]?\s*(?:#|no\.?\s*|book\s*|bk\.?\s*|vol(?:ume)?\.?\s*|part\s*)\s*(\d{1,2})\s*[)\]]',
      caseSensitive: false);
  static final _bare = RegExp(r'^(.*?)\s*[(\[]\s*([A-Za-z][^()\[\]]*?)\s+0?(\d{1,2})\s*[)\]]\s*[-\u2013\u2014:]?\s*(.*)$', caseSensitive: false);
  static final _prefix = RegExp(r'^(.+?)\s*,?\s*(?:book|bk\.?|vol(?:ume)?\.?)\s*(\d{1,2})\s*[:\-\u2013\u2014]\s*(.+)$', caseSensitive: false);
  static final _noise = RegExp(
      r'\b(edition|unabridged|abridged|kindle|ebook|epub|pdf|mobi|retail|audio|audiobook|illustrated|anna|zlib|libgen|isbn|v\d)\b',
      caseSensitive: false);

  static String? _clean(String raw) {
    var n = raw.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    n = n.replaceAll(RegExp(r'^[\s\-\u2013\u2014,:;]+|[\s\-\u2013\u2014,:;]+$'), '');
    if (n.length < 2 || n.length > 60 || RegExp(r'^[\d\s]+$').hasMatch(n) || _noise.hasMatch(n)) return null;
    return n;
  }

  static SeriesHint? parse(String raw) {
    var s = raw.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    s = s.replaceAll(RegExp(r'\.(epub|pdf|mobi|azw3?|cbz|txt|fb2)$', caseSensitive: false), '');
    var m = _paren.firstMatch(s);
    if (m != null) {
      final name = _clean(m.group(2)!);
      if (name != null) {
        final head = m.group(1)!.trim();
        return SeriesHint(name, int.tryParse(m.group(3)!), head.isNotEmpty ? head : s.substring(m.end).replaceAll(RegExp(r'^[\s\-\u2013\u2014:]+'), ''));
      }
    }
    m = _bare.firstMatch(s);
    if (m != null) {
      final name = _clean(m.group(2)!);
      if (name != null && name.split(' ').length >= 2) {
        final head = m.group(1)!.trim();
        return SeriesHint(name, int.tryParse(m.group(3)!), head.isNotEmpty ? head : m.group(4)!.trim());
      }
    }
    m = _prefix.firstMatch(s);
    if (m != null) {
      final name = _clean(m.group(1)!);
      if (name != null) return SeriesHint(name, int.tryParse(m.group(2)!), m.group(3)!.trim());
    }
    return null;
  }
}

/// The main author of a book credited to several people ("Max Brallier & Douglas Holgate" -> "Max Brallier"): catalogs
/// and file names often list only them. "Herbert, Frank" is one person and stays as it is.
String mainAuthor(String author) {
  final a = author.split(RegExp(r'\s*[&;]\s*|\s+(?:and|with)\s+', caseSensitive: false)).first.trim();
  final parts = a.split(RegExp(r'\s*,\s*'));
  return parts.length > 1 && parts.first.contains(' ') ? parts.first : a;
}

class SeriesBook {
  final Ebook book;
  final int year;
  final bool current;
  final double? number; // its number in the series, when the catalog gives one
  const SeriesBook(this.book, this.year, this.current, {this.number});
}

class SeriesInfo {
  final String name;
  final List<SeriesBook> books; // in publishing order
  const SeriesInfo(this.name, this.books);
  Map<String, dynamic> toJson() => {'n': name, 'b': [for (final x in books) {'b': x.book.toJson(), 'y': x.year, 'c': x.current, 'n': x.number}]};
  static SeriesInfo fromJson(Map j) => SeriesInfo('${j['n']}', [
        for (final x in j['b'] as List) SeriesBook(Ebook.fromJson((x['b'] as Map).cast<String, dynamic>()), x['y'] as int, x['c'] == true, number: (x['n'] as num?)?.toDouble()),
      ]);
  SeriesBook? get next {
    final i = books.indexWhere((b) => b.current);
    return i >= 0 && i + 1 < books.length ? books[i + 1] : null;
  }
}

/// "The Dune Series" and "Dune" are one series.
String seriesKey(String s) {
  // "Percy Jackson & the Olympians" and "Percy Jackson and the Olympians" too.
  s = s.toLowerCase().replaceAll('&', ' and ').replaceAll(RegExp(r"['\u2019]"), '').replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();
  final k = s.replaceFirst(RegExp(r'^the\s+'), '').replaceFirst(RegExp(r'\s+(series|saga|trilogy|novels)$'), '');
  return k.isEmpty ? s : k;
}

class Series {
  static final Map<String, Future<SeriesInfo?>> _cache = {};
  static const _fields = 'key,title,author_name,cover_i,series_name,first_publish_year';

  static String? _seriesName(Map<String, dynamic> d) {
    final s = d['series_name'];
    final v = s is List && s.isNotEmpty ? s.first.toString() : (s is String ? s : null);
    if (v != null && Meta.words(v).isNotEmpty) return v.replaceAll(RegExp(r'\s*[#(].*$'), '').trim();
    // Some records only carry it in the title: "Wilder - The Renegades #1".
    return RegExp(r' - (.+?)\s*#\s*\d+\s*$').firstMatch((d['title'] ?? '').toString())?.group(1);
  }

  static final _seriesPrefix = RegExp(r'(\bbook|\bvol(ume)?\.?|\bpart|#)\s*(\d+|one|two|three|four|five|six|seven|eight|nine|ten)\s*$', caseSensitive: false);

  /// "Dungeon Crawler Carl, Book 2: Carl's Doomsday Scenario" -> "Carl's Doomsday Scenario"; other titles as they are.
  static String withoutPrefix(String t) {
    final i = t.indexOf(':');
    if (i <= 0 || !_seriesPrefix.hasMatch(t.substring(0, i).trim())) return t;
    final rest = t.substring(i + 1).trim();
    return rest.isEmpty ? t : rest;
  }

  /// The part of a title that names the book: "Dune: Messiah" -> "Dune", but "Percy Jackson and the Olympians,
  /// Book One: The Lightning Thief" starts with the series, so the book is what follows the colon.
  static String shortTitle(String t) => _short(t);

  static String _short(String t) {
    final i = t.indexOf(':');
    if (i > 0 && _seriesPrefix.hasMatch(t.substring(0, i).trim())) {
      final rest = t.substring(i + 1).split(RegExp(r'[:;(]')).first.trim();
      if (rest.isNotEmpty) return rest;
    }
    return t.split(RegExp(r'[:;(]')).first.trim();
  }

  /// Wikidata: the series and its books with their numbers ("Silo": Wool, Shift...). Null if it doesn't know.
  static Future<(String, List<(String, double?, int, String)>)?> _wikidata(String title, String author) async {
    author = mainAuthor(author);
    final t = _short(title).replaceAll('"', '\\"');
    final ln = Meta.words(author).where((w) => w.length > 2).toList();
    if (t.isEmpty || ln.isEmpty) return null;
    final q = 'SELECT ?seriesLabel ?memberLabel ?ord ?date WHERE { '
        // Books are tied to a series as "in the series" (P179) or "part of" (P361), and series list their
        // books as "has part" (P527): Dust is only linked to Silo the second and third ways.
        '?book rdfs:label "$t"@en; wdt:P50 ?a; (wdt:P179|wdt:P361) ?series. ?series wdt:P31/wdt:P279* wd:Q277759. '
        '?a rdfs:label ?al. FILTER(LANG(?al)="en" && CONTAINS(LCASE(?al), "${ln.last}")) '
        '{ ?member wdt:P179 ?series } UNION { ?member wdt:P361 ?series } UNION { ?series wdt:P527 ?member } '
        'OPTIONAL { ?member p:P179 ?st. ?st ps:P179 ?series; pq:P1545 ?ord. } '
        'OPTIONAL { ?member wdt:P577 ?date. } SERVICE wikibase:label { bd:serviceParam wikibase:language "en". } } LIMIT 80';
    Future<List<Map<String, dynamic>>> run(String query) async {
      final u = Uri.https('query.wikidata.org', '/sparql', {'format': 'json', 'query': query});
      final j = jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 12))) as Map<String, dynamic>;
      return (((j['results'] ?? {})['bindings'] ?? []) as List).cast<Map<String, dynamic>>();
    }

    var rows = await run(q);
    String v(Map<String, dynamic> r, String k) => ((r[k] ?? {})['value'] ?? '').toString();
    // Many sequels aren't filed as a series at all, only as "follows" / "followed by" (Ready Player One and Two).
    // Follow those links from the book, in both directions, keeping books by the same author.
    var chained = false;
    if (rows.length < 2) {
      final cq = 'SELECT ?memberLabel ?date WHERE { '
          '?book rdfs:label "$t"@en; wdt:P50 ?a; (wdt:P155|wdt:P156) ?link. '
          '?a rdfs:label ?al. FILTER(LANG(?al)="en" && CONTAINS(LCASE(?al), "${ln.last}")) '
          '?book (wdt:P155|wdt:P156)* ?member. ?member wdt:P50 ?b. '
          'OPTIONAL { ?member wdt:P577 ?date. } SERVICE wikibase:label { bd:serviceParam wikibase:language "en". } } LIMIT 40';
      rows = await run(cq);
      chained = true;
    }
    if (rows.isEmpty) return null;
    var name = chained ? '' : v(rows.first, 'seriesLabel');
    if (RegExp(r'^Q\d+$').hasMatch(name)) name = ''; // no English name for the series
    final byName = <String, (String, double?, int, String)>{};
    for (final r in rows) {
      final m = v(r, 'memberLabel');
      final k = Meta.words(m).join(' ');
      if (m.isEmpty || RegExp(r'^Q\d+$').hasMatch(m)) continue;
      final date = v(r, 'date');
      final e = (m, double.tryParse(v(r, 'ord')), int.tryParse(date.split('-').first) ?? 9999, date.isEmpty ? '9999' : date);
      final old = byName[k];
      if (old == null || (old.$3 == 9999 && e.$3 != 9999)) byName[k] = e; // keep the copy that knows its date
    }
    final books = byName.values.toList();
    if (chained && books.length >= 2) {
      books.sort((a, b) => a.$4.compareTo(b.$4));
      name = '${books.first.$1} series';
    }
    return books.length < 2 ? null : (name, books);
  }

  static Future<String> _olName(String title, String author) async {
    author = mainAuthor(author);
    final u = Uri.https('openlibrary.org', '/search.json', {'title': _short(title), if (author.isNotEmpty) 'author': author, 'limit': '5', 'fields': _fields});
    final j = jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 12))) as Map<String, dynamic>;
    for (final d in ((j['docs'] ?? []) as List).cast<Map<String, dynamic>>()) {
      final n = _seriesName(d);
      if (n != null && n.isNotEmpty) return n;
    }
    return '';
  }

  /// Just the series name ('' if the book isn't in one). Open Library first, then Wikidata. Remembered on the phone.
  static Future<String> nameOf(String title, String author) async {
    final known = Store.seriesOf(title, author);
    if (known != null && known.isNotEmpty) return known;
    final failedBefore = _failed;
    var name = await _olName(title, author).catchError((_) {
      _failed++;
      return '';
    });
    if (name.isEmpty) {
      final wd = await _wikidata(title, author).catchError((_) {
      _failed++;
      return null;
    });
      if (wd != null) name = wd.$1.isNotEmpty ? wd.$1 : 'Series';
    }
    if (name.isEmpty) {
      // Last resort: some listings put the series in the title ("Draekora (The Medoran Chronicles, #3)").
      final h = await _hintOnline(title, author).catchError((_) {
        _failed++;
        return null;
      });
      if (h != null) {
        name = h.series;
        if (h.number != null) Store.p.setInt('spos_${posKey(title)}', h.number! - 1);
      }
    }
    if (name.isNotEmpty || _failed == failedBefore) Store.setSeriesOf(title, author, name);
    return name;
  }

  /// Looks for the book's series in listing titles on Open Library and Apple Books, only where the title is clearly this book.
  static Future<SeriesHint?> _hintOnline(String title, String author) async {
    author = mainAuthor(author);
    final mine = Meta.words(_short(title));
    if (mine.isEmpty) return null;
    final aw = Meta.words(author);
    final names = <String>[];
    try {
      final u = Uri.https('openlibrary.org', '/search.json', {'title': _short(title), if (author.isNotEmpty) 'author': author, 'limit': '10', 'fields': 'title'});
      final j = jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 12)));
      for (final d in ((j is Map ? j['docs'] : null) ?? []) as List) {
        if (d is Map) names.add('${d['title'] ?? ''}');
      }
    } catch (_) {
      _failed++;
    }
    try {
      for (final h in await AppleBooks.search('${_short(title)} $author').timeout(const Duration(seconds: 12))) {
        if (aw.isEmpty || Meta.words(h.author).any(aw.contains)) names.add(h.title);
      }
    } catch (_) {}
    for (final t in names) {
      final h = SeriesHint.parse(t);
      if (h == null) continue;
      final w = Meta.words(_short(h.title));
      if (w.length == mine.length && w.containsAll(mine)) return h;
    }
    return null;
  }

  // Lookups that failed on the network (as opposed to finding nothing) are counted, so "no series" is only remembered
  // when the services really answered.
  static int _failed = 0;
  static bool _migrated = false;
  static Future<void> _tail = Future.value();

  /// Earlier versions remembered failed lookups as "no series" (for hours, or for good). Forget those once.
  static void _migrate() {
    if (_migrated) return;
    _migrated = true;
    if (Store.p.getBool('series_fix4') == true) return;
    for (final k in Store.p.getKeys().toList()) {
      // get(), not getString(): keys like series_fix3 hold true/false, and reading those as text throws.
      if (k.startsWith('sernone_') || (k.startsWith('series_') && Store.p.get(k) == '')) Store.p.remove(k);
    }
    Store.p.setBool('series_fix4', true);
  }

  /// Background lookups go one at a time with a pause, so they don't flood Open Library and Wikidata.
  static Future<T> _queued<T>(Future<T> Function() job) {
    final c = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        c.complete(await job());
      } catch (e, s) {
        c.completeError(e, s);
      }
      await Future.delayed(const Duration(milliseconds: 500));
    });
    return c.future;
  }

  /// The book's series with every book in it, in order, oldest first when there are no numbers. Null if none.
  /// [background] lookups wait their turn; the book page you are looking at does not.
  static Future<SeriesInfo?> of(String title, String author, {bool background = false}) {
    if (author.trim().isEmpty) return Future.value(null);
    try {
      _migrate();
    } catch (x) {
      Problems.add('Series', '$x'); // tidying up must never stop a book from opening
    }
    final k = '${title.toLowerCase()}|${author.toLowerCase()}';
    return _cache[k] ??= () async {
      final before = _failed;
      SeriesInfo? info;
      // The books of a series hardly ever change: what was found in the last two weeks is shown right away.
      final kept = Kept.read('series|$k');
      SeriesInfo? old;
      try {
        if (kept != null) old = SeriesInfo.fromJson(kept.$1 as Map);
      } catch (_) {}
      if (old != null && kept!.$2) return old;
      try {
        info = background ? await _queued(() => _ofWithAlts(title, author)) : await _ofWithAlts(title, author);
      } catch (_) {
        _cache.remove(k);
        return old;
      }
      if (info == null && old != null && _failed != before) return old;
      if (info != null) {
        final found = info;
        unawaited(_keep('series|$k', found));
        // Remember each book's place in its series so Library can list them in reading order.
        for (var i = 0; i < info.books.length; i++) {
          Store.p.setInt('spos_${posKey(info.books[i].book.title)}', i);
        }
      } else if (_failed != before) {
        _cache.remove(k); // a failure isn't an answer: try again next time
      }
      return info;
    }();
  }

  /// Saves a series, first with the covers the site didn't have from Apple.
  static Future<void> _keep(String key, SeriesInfo info) async {
    await Kept.write(key, info.toJson());
    final books = info.books.toList();
    var got = false;
    for (var i = 0; i < books.length && i < 20; i++) {
      final b = books[i];
      if (b.book.cover.isNotEmpty) continue;
      final c = await editionCover(b.book.title, b.book.author);
      if (c.isEmpty) continue;
      books[i] = SeriesBook(b.book.copyWith(cover: c), b.year, b.current, number: b.number);
      got = true;
    }
    if (got) await Kept.write(key, SeriesInfo(info.name, books).toJson());
  }

  /// The same book under its other regional title ("Sorcerer's Stone" / "Philosopher's Stone"), if it has one.
  static List<String> _altTitles(String t) {
    final s = t.replaceAll('\u2019', "'");
    final out = <String>[];
    const pairs = [
      ["sorcerer's stone", "philosopher's stone"],
      ["the golden compass", "northern lights"],
      ["the subtle knife", "the subtle knife"],
    ];
    for (final p in pairs) {
      if (p[0] == p[1]) continue;
      for (var i = 0; i < 2; i++) {
        final a = p[i], b = p[1 - i];
        final at = s.toLowerCase().indexOf(a);
        if (at >= 0) out.add(s.substring(0, at) + b + s.substring(at + a.length));
      }
    }
    // Without a leading "The", and without a subtitle or edition note.
    final noThe = s.replaceFirst(RegExp(r'^the\s+', caseSensitive: false), '');
    if (noThe != s) out.add(noThe);
    final base = s.split(RegExp(r'\s[-\u2013\u2014]\s|:|\(')).first.trim();
    if (base.isNotEmpty && base != s) out.add(base);
    return out;
  }

  /// Tries the title as given, then its alternate titles. A lookup that found nothing is not repeated for six hours.
  static Future<SeriesInfo?> _ofWithAlts(String title, String author) async {
    final nk = 'sernone_${title.toLowerCase()}|${author.toLowerCase()}';
    final when = Store.p.getInt(nk);
    if (when != null && DateTime.now().millisecondsSinceEpoch - when < 6 * 3600 * 1000) return null;
    final failedBefore = _failed;
    var info = await _of(title, author);
    if (info == null) {
      for (final alt in _altTitles(title)) {
        info = await _of(alt, author);
        if (info != null) {
          Store.setSeriesOf(title, author, info.name);
          final i = info.books.indexWhere((b) => posKey(b.book.title) == posKey(alt));
          if (i >= 0) Store.p.setInt('spos_${posKey(title)}', i);
          break;
        }
      }
    }
    if (info == null && _failed == failedBefore) Store.p.setInt(nk, DateTime.now().millisecondsSinceEpoch);
    return info;
  }

  static String posKey(String title) {
    // Regional titles of one book share a key, so Sorcerer's Stone sorts as Philosopher's Stone.
    final t = _short(title).toLowerCase().replaceAll('\u2019', "'").replaceAll(RegExp(r"sorcerer'?s"), "philosopher's").replaceAll('the golden compass', 'northern lights');
    return (Meta.words(t).toList()..sort()).join(' ');
  }

  /// This book's place in its series (0 = first), or null if not looked up yet.
  static int? position(String title) => Store.p.getInt('spos_${posKey(title)}');

  static Future<SeriesInfo?> _of(String title, String author) async {
    final mine = Meta.words(_short(title));
    bool isMine(String t) {
      final tw = Meta.words(_short(t));
      return tw.length == mine.length && tw.containsAll(mine);
    }

    // The author's books on Open Library: covers and pages to open, and Open Library's own series names.
    final u = Uri.https('openlibrary.org', '/search.json', {'author': mainAuthor(author), 'limit': '100', 'fields': _fields});
    final docs = ((jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 15)))['docs'] ?? []) as List)
        .cast<Map<String, dynamic>>();
    Ebook? toBook(Map<String, dynamic> d, String t) {
      final key = (d['key'] ?? '').toString();
      if (key.isEmpty) return null;
      final cov = (d['cover_i'] ?? 0) as int;
      final al = d['author_name'];
      return Ebook(OL._id(key), t, al is List && al.isNotEmpty ? al.first.toString() : author, cov > 0 ? OL.coverUrl(cov, t, al is List && al.isNotEmpty ? al.first.toString() : author) : '', 'ol:$key');
    }

    final byTitle = <String, Map<String, dynamic>>{};
    for (final d in docs) {
      byTitle.putIfAbsent(Meta.words(_short((d['title'] ?? '').toString())).join(' '), () => d);
    }

    // 1. Wikidata: knows the order (book numbers) for many series Open Library doesn't, like Silo or Harry Potter.
    final wd = await _wikidata(title, author).catchError((_) {
      _failed++;
      return null;
    });
    if (wd != null) {
      final olName = await _olName(title, author).catchError((_) {
      _failed++;
      return '';
    });
      final name = olName.isNotEmpty ? olName : (wd.$1.isNotEmpty ? wd.$1 : 'Series');
      final list = <(SeriesBook, double, String)>[];
      for (final (t, ord, year, date) in wd.$2) {
        final d = byTitle[Meta.words(_short(t)).join(' ')];
        final e = d != null ? toBook(d, (d['title'] ?? t).toString()) : null;
        if (e == null && !isMine(t)) continue; // nothing to open for it
        final book = e ?? Ebook(OL._id(t), t, author, '', 'ol:');
        list.add((SeriesBook(book, year, isMine(t), number: ord), ord ?? year.toDouble() + 10000, date));
      }
      // Books with no number that share a year with another (Wikidata often has only the year: Shift and Dust
      // are both "2013"): use Apple Books' exact release date to put them in order.
      final years = <int, int>{};
      for (final x in list) {
        if (x.$2 >= 10000) years[x.$1.year] = (years[x.$1.year] ?? 0) + 1;
      }
      for (var i = 0; i < list.length; i++) {
        final x = list[i];
        if (x.$2 < 10000 || (years[x.$1.year] ?? 0) < 2) continue;
        try {
          final want = Meta.words(_short(x.$1.book.title));
          final hits = await AppleBooks.search('${_short(x.$1.book.title)} $author').timeout(const Duration(seconds: 8));
          final m = hits.where((h) => Meta.words(_short(h.title)).length == want.length && Meta.words(_short(h.title)).containsAll(want));
          final d = m.isEmpty ? null : AppleBooks.released[m.first.url];
          if (d != null && d.year == x.$1.year) list[i] = (x.$1, x.$2, d.toIso8601String());
        } catch (_) {}
      }
      // Book numbers first; books without one by release date (Shift, Jan 2013, before Dust, Aug 2013).
      list.sort((a, b) {
        final c = a.$2.compareTo(b.$2);
        return c != 0 && (a.$2 < 10000 || b.$2 < 10000) ? c : a.$3.compareTo(b.$3);
      });
      if (list.length >= 2 && list.any((x) => x.$1.current)) {
        Store.setSeriesOf(title, author, name);
        return SeriesInfo(name, [for (final x in list) x.$1]);
      }
    }

    // 2. Open Library's own series names.
    final name = await nameOf(title, author);
    if (name.isEmpty) return null;
    final want = Meta.words(name);
    final seen = <String>{};
    final out = <SeriesBook>[];
    for (final d in docs) {
      final n = _seriesName(d);
      if (n == null || !Meta.words(n).containsAll(want)) continue;
      final t = (d['title'] ?? '').toString().replaceAll(RegExp(r' - .+?#\s*\d+\s*$'), '').trim();
      if (t.isEmpty || !seen.add(Meta.words(t).join(' '))) continue;
      final e = toBook(d, t);
      if (e != null) out.add(SeriesBook(e, ((d['first_publish_year'] ?? 9999) as num).toInt(), isMine(t)));
    }
    if (out.length < 2) return null;
    out.sort((a, b) => a.year.compareTo(b.year));
    return SeriesInfo(name, out);
  }
}

// ---------- Apple Books: fast, free catalog for search, charts, genres and authors ----------

class AppleBooks {
  /// Descriptions for Apple books, by their url, so the book page can show one without another lookup.
  static final Map<String, String> about = {};

  /// Release dates for Apple books, by their url. A date in the future means it's a pre-order: not out yet.
  static final Map<String, DateTime> released = {};

  static bool isEnglish(String url) => looksEnglish(about[url] ?? '');

  /// How many ratings each Apple book has, by its url: a rough "how popular is it".
  static final Map<String, int> ratings = {};

  /// When this Apple book comes out, if that's still in the future (null if it's out, or unknown).
  static Future<DateTime?> notOutUntil(String url) async {
    final d = await releaseDate(url);
    return d != null && d.isAfter(DateTime.now()) ? d : null;
  }

  /// This Apple book's release date (past or future), looked up once if the catalog didn't include it.
  static Future<DateTime?> releaseDate(String url) async {
    if (!url.startsWith('apple:')) return null;
    var d = released[url];
    if (d == null) {
      try {
        final j = jsonDecode(await Net.text('https://itunes.apple.com/lookup?country=us&id=${Uri.encodeComponent(url.substring(6))}')
            .timeout(const Duration(seconds: 8)));
        final r = (j is Map ? j['results'] : null) as List?;
        if (r != null && r.isNotEmpty && r.first is Map) d = DateTime.tryParse('${r.first['releaseDate'] ?? ''}');
        if (d != null) released[url] = d;
      } catch (_) {}
    }
    return d;
  }

  static String niceDate(DateTime d) {
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final l = d.toLocal();
    return '${m[l.month - 1]} ${l.day}, ${l.year}';
  }

  static int _id(String k) {
    var h = 0x811c9dc5;
    for (final c in k.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0x7fffffff;
    }
    return 1200000000 + h % 100000000;
  }

  static String _big(String art) => art.replaceFirst(RegExp(r'/\d+x\d+bb\.'), '/400x600bb.');

  static String _plain(String html) => Meta.decode(html
          .replaceAll(RegExp(r'<br\s*/?>|</p>', caseSensitive: false), '\n')
          .replaceAll(RegExp(r'<[^>]+>'), ''))
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();

  static Ebook? _book(String id, String title, String author, String art, String description, [String release = '']) {
    if (id.isEmpty || title.isEmpty || art.isEmpty) return null;
    title = editionless(title);
    final url = 'apple:$id';
    if (description.isNotEmpty) about[url] = _plain(description);
    final when = DateTime.tryParse(release);
    if (when != null) released[url] = when;
    return Ebook(_id(url), title, author, _big(art), url);
  }

  static List<Ebook> _unique(Iterable<Ebook?> l) {
    final seen = <String>{};
    return l.whereType<Ebook>().where((e) => seen.add('${e.title.toLowerCase()}|${e.author.toLowerCase()}')).toList();
  }

  static Future<List<Ebook>> _search(Map<String, String> params) async {
    final u = Uri.https('itunes.apple.com', '/search', {'media': 'ebook', 'entity': 'ebook', 'country': 'us', ...params});
    final j = jsonDecode(await Net.text(u.toString()));
    final list = ((j is Map ? j['results'] : null) ?? []) as List;
    for (final x in list.whereType<Map>()) {
      final n = x['userRatingCount'];
      if (n is num && x['trackId'] != null) ratings['apple:${x['trackId']}'] = n.toInt();
    }
    // The English edition of a book comes before its translations, so it is the one that is kept.
    final maps = list.whereType<Map>().toList();
    // English editions first; among those, the one most people have rated (the main edition, with the usual cover).
    int rated(Map x) => x['userRatingCount'] is num ? (x['userRatingCount'] as num).toInt() : 0;
    final eng = maps.where((x) => looksEnglish('${x['description'] ?? ''}')).toList()..sort((a, b) => rated(b).compareTo(rated(a)));
    final other = maps.where((x) => !looksEnglish('${x['description'] ?? ''}')).toList()..sort((a, b) => rated(b).compareTo(rated(a)));
    final ordered = [...eng, ...other];
    return _unique(ordered.map((x) => _book('${x['trackId'] ?? ''}', '${x['trackName'] ?? ''}', '${x['artistName'] ?? ''}',
        '${x['artworkUrl100'] ?? x['artworkUrl60'] ?? ''}', '${x['description'] ?? ''}', '${x['releaseDate'] ?? ''}')));
  }

  /// Audiobooks in Apple's catalog, most relevant first. They're catalog entries: their page finds copies to play.
  static Future<List<Ebook>> audiobooks(String q) async {
    final u = Uri.https('itunes.apple.com', '/search', {'media': 'audiobook', 'entity': 'audiobook', 'country': 'us', 'term': q, 'limit': '25'});
    final j = jsonDecode(await Net.text(u.toString()));
    final list = ((j is Map ? j['results'] : null) ?? []) as List;
    final out = _unique(list.whereType<Map>().map((x) => _book('${x['collectionId'] ?? ''}', Meta.decode('${x['collectionName'] ?? ''}').replaceAll(RegExp(r'\s*\((Unabridged|Abridged)\)\s*$', caseSensitive: false), ''),
        '${x['artistName'] ?? ''}', '${x['artworkUrl100'] ?? x['artworkUrl60'] ?? ''}', '${x['description'] ?? ''}', '${x['releaseDate'] ?? ''}')));
    for (final e in out) {
      Addons.markAudiobook(e.url);
    }
    return out;
  }

  static Future<List<Ebook>> search(String q) => _search({'term': q, 'limit': '40'});

  static Future<List<Ebook>> byAuthor(String author) async {
    final last = Meta.words(author);
    final l = await _search({'term': author, 'attribute': 'authorTerm', 'limit': '40'});
    // Keep this author's books, not everyone who shares a first name.
    return l.where((e) => Meta.words(e.author).any(last.contains) && englishEdition(e)).toList();
  }

  /// Apple Books top charts: paid (what's selling now) or free, optionally for one genre.
  static Future<List<Ebook>> chart({bool free = false, int? genre}) async {
    final u = 'https://itunes.apple.com/us/rss/${free ? 'topfreeebooks' : 'toppaidebooks'}/limit=40${genre != null ? '/genre=$genre' : ''}/json';
    final j = jsonDecode(await Net.text(u));
    final e = (j is Map && j['feed'] is Map) ? j['feed']['entry'] : null;
    final list = e is List ? e : (e is Map ? [e] : const []);
    String l(Object? v) => v is Map ? '${v['label'] ?? ''}' : '';
    return _unique(list.whereType<Map>().map((x) {
      final imgs = x['im:image'];
      final art = imgs is List && imgs.isNotEmpty ? l(imgs.last) : '';
      final idAttr = x['id'] is Map ? x['id']['attributes'] : null;
      final id = idAttr is Map ? '${idAttr['im:id'] ?? ''}' : '';
      return _book(id, l(x['im:name']), l(x['im:artist']), art, l(x['summary']), l(x['im:releaseDate']));
    }));
  }
}

/// Tries Apple first and falls back to another source if Apple fails, is slow or has nothing.
Future<List<Ebook>> appleFirst(Future<List<Ebook>> Function() apple, Future<List<Ebook>> Function() backup) async {
  try {
    final l = await apple().timeout(const Duration(seconds: 10));
    if (l.isNotEmpty) return l;
  } catch (_) {}
  return backup().timeout(const Duration(seconds: 10));
}

// ---------- covers for books that came without one ----------
// Apple's book search first (free, no key, reliable), Open Library as a backup.

class Covers {
  /// Study guides, summaries, quizzes and the like have their own covers; never use those for the real book.
  static final notTheBook = RegExp(r'summary|study guide|quiz|trivia|unofficial|companion|workbook|analysis|easy reads|cliffs|sparknotes|\bguide to\b|conversation starters|book club', caseSensitive: false);
  /// A cover image address for this book, or '' if none was found.
  static Future<String> find(String title, String author, {bool audio = false}) async {
    final t = Meta.clean(title).split(RegExp(r'[:;(\[]')).first.trim();
    if (t.isEmpty) return '';
    final want = Meta.words(t);
    try {
      final media = audio ? 'audiobook' : 'ebook';
      final u = Uri.https('itunes.apple.com', '/search', {'term': '$t $author'.trim(), 'media': media, 'entity': media, 'limit': '5'});
      final j = jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 8)));
      Map? best;
      var bestScore = -1.0;
      for (final x in ((j is Map ? j['results'] : null) ?? []) as List) {
        if (x is! Map) continue;
        final tn = '${x['trackName'] ?? x['collectionName'] ?? ''}';
        if (notTheBook.hasMatch(tn) && !notTheBook.hasMatch(title)) continue;
        final have = Meta.words(tn);
        final hits = want.where(have.contains).length;
        if (want.isEmpty || hits < (want.length * 0.6).ceil()) continue;
        final score = hits / want.length - 0.04 * (have.length - hits);
        if (score > bestScore) {
          best = x;
          bestScore = score;
        }
      }
      final art = (best?['artworkUrl100'] ?? best?['artworkUrl60'] ?? '').toString();
      if (art.isNotEmpty) return art.replaceFirst(RegExp(r'/\d+x\d+bb\.'), '/400x600bb.');
    } catch (_) {}
    try {
      final u = Uri.https('openlibrary.org', '/search.json', {'title': t, if (author.isNotEmpty) 'author': author, 'limit': '3', 'fields': 'cover_i'});
      final j = jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 8)));
      for (final d in ((j is Map ? j['docs'] : null) ?? []) as List) {
        if (d is Map && d['cover_i'] != null) return 'https://covers.openlibrary.org/b/id/${d['cover_i']}-M.jpg';
      }
    } catch (_) {}
    return '';
  }

  /// Several cover choices for a book, for "Change cover". Apple first, then Open Library.
  static Future<List<String>> options(String title, String author, {bool audio = false}) async {
    final t = Meta.clean(stripAsin(title)).split(RegExp(r'[:;(\[]')).first.trim();
    final out = <String>[];
    // Audiobooks: Apple's square audiobook covers first, then the ebook covers.
    for (final media in audio ? const ['audiobook', 'ebook'] : const ['ebook']) {
      try {
        final u = Uri.https('itunes.apple.com', '/search', {'term': '$t $author'.trim(), 'media': media, 'entity': media, 'limit': '12'});
        final j = jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 8)));
        for (final x in ((j is Map ? j['results'] : null) ?? []) as List) {
          final art = (x is Map ? (x['artworkUrl100'] ?? '') : '').toString();
          if (art.isNotEmpty) out.add(art.replaceFirst(RegExp(r'/\d+x\d+bb\.'), media == 'audiobook' ? '/600x600bb.' : '/400x600bb.'));
        }
      } catch (_) {}
    }
    try {
      final u = Uri.https('openlibrary.org', '/search.json', {'title': t, if (author.isNotEmpty) 'author': author, 'limit': '8', 'fields': 'cover_i'});
      final j = jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 6)));
      for (final d in ((j is Map ? j['docs'] : null) ?? []) as List) {
        if (d is Map && d['cover_i'] != null) out.add('https://covers.openlibrary.org/b/id/${d['cover_i']}-M.jpg');
      }
    } catch (_) {}
    return out.toSet().take(16).toList();
  }

  static bool _missing(Ebook e) {
    if (e.cover.isEmpty) return true;
    if (e.cover.startsWith('file:')) return !File(Store.path(e.cover.substring(5))).existsSync();
    return false;
  }

  /// Fills in covers for books in the library that have none. Books with no match are retried a day later.
  /// Returns true if any cover changed.
  static Future<bool> backfill() async {
    Map<String, dynamic> tried;
    try {
      tried = (jsonDecode(Store.p.getString('cover_tried') ?? '{}') as Map).cast<String, dynamic>();
    } catch (_) {
      tried = {};
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final e in Store.ebooks()) {
      if (!_missing(e)) continue;
      final last = tried['${e.id}'];
      if (last is int && now - last < 24 * 3600 * 1000) continue;
      final url = await find(e.title, e.author);
      if (url.isNotEmpty) {
        Store.updateEbook(e.copyWith(cover: url));
        tried.remove('${e.id}');
        changed = true;
      } else {
        tried['${e.id}'] = now;
      }
    }
    Store.p.setString('cover_tried', jsonEncode(tried));
    return changed;
  }

  /// For a book that was just added: give it a cover if it came without one.
  static Future<bool> fill(Ebook e) async {
    if (!_missing(e)) return false;
    final current = Store.ebooks().where((x) => x.id == e.id).firstOrNull ?? e;
    if (!_missing(current)) return false;
    final url = await find(current.title, current.author);
    if (url.isEmpty) return false;
    Store.updateEbook(current.copyWith(cover: url));
    return true;
  }
}

// ---------- TorBox (the user's own account) ----------

/// TorBox gave up on a download: it will never finish.
class TorBoxFailed implements Exception {
  final String state, kind;
  const TorBoxFailed(this.state, this.kind);

  static bool isFailed(String state) => RegExp(r'fail|error|abort|cannot be completed|missing', caseSensitive: false).hasMatch(state);

  @override
  String toString() => kind == 'usenet' && RegExp(r'abort|cannot be completed|incomplete|missing|repair', caseSensitive: false).hasMatch(state)
      ? 'This copy is broken: parts of it are gone from Usenet, so TorBox stopped'
      : 'TorBox couldn\'t finish this copy (${state.split(' - ').first})';
}

/// Copies that failed in TorBox, so they aren't picked again.
class BadCopies {
  static String key(AddonSource s) => s.infoHash.isNotEmpty ? s.infoHash : '${s.release}|${s.size}'.toLowerCase();
  static List<String> _all() => Store.p.getStringList('bad_copies') ?? [];
  static bool has(AddonSource s) => _all().contains(key(s));
  static void add(AddonSource s) {
    final k = key(s);
    if (k.length > 1) Store.p.setStringList('bad_copies', [k, ..._all().where((x) => x != k)].take(300).toList());
  }
}

class TbDownload {
  final String kind;
  final int id;
  final String name;
  final double progress;
  final int size;
  final String state;
  final bool finished;
  final String created;
  const TbDownload(this.kind, this.id, this.name, this.progress, this.size, this.state, this.finished, this.created);

  bool get failed {
    return !finished && TorBoxFailed.isFailed(state);
  }
}

class AudioGroup {
  final String name;
  final List<TbFile> files;
  const AudioGroup(this.name, this.files);
}

/// Compares names the way people read them: "Chapter 2" before "Chapter 10".
int naturalCompare(String a, String b) {
  final re = RegExp(r'(\d+)|(\D+)');
  final x = re.allMatches(a.toLowerCase()).map((m) => m.group(0)!).toList(), y = re.allMatches(b.toLowerCase()).map((m) => m.group(0)!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final nx = int.tryParse(x[i]), ny = int.tryParse(y[i]);
    final c = nx != null && ny != null ? nx.compareTo(ny) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

class TbFile {
  final String kind;
  final int downloadId;
  final String downloadName;
  final int fileId;
  final String name;
  const TbFile(this.kind, this.downloadId, this.downloadName, this.fileId, this.name);
}

class TorBox {
  static const base = 'https://api.torbox.app/v1/api';
  static List<Map<String, dynamic>>? _raw;
  static int _rawAt = 0;

  // ---- downloads made through Bad Wolf (Home only shows these, not the rest of your TorBox) ----
  static Set<String> _mine() => (Store.p.getStringList('tb_mine') ?? const <String>[]).toSet();
  static void remember(String kind, int id) {
    final m = _mine()..add('$kind:$id');
    Store.p.setStringList('tb_mine', m.toList());
  }

  static bool isMine(Map<String, dynamic> d) => _mine().contains('${d['_kind']}:${d['id']}');

  static bool _bookFile(String name) =>
      isAudio(name) || RegExp(r'\.(epub|pdf|cbz|cbr|mobi|azw3?|kfx|fb2|djvu)$', caseSensitive: false).hasMatch(name);

  // First run after this update: downloads already in TorBox that contain books or audiobooks count as Bad Wolf's,
  // so books you got before keep showing. Everything after this is tracked as it's sent.
  static void _adoptExisting(List<Map<String, dynamic>> all) {
    if (Store.p.getBool('tb_mine_init') == true) return;
    final m = _mine();
    for (final d in all) {
      final files = (d['files'] ?? []) as List;
      if (files.any((f) => f is Map && _bookFile('${f['short_name'] ?? f['name'] ?? ''}'))) m.add('${d['_kind']}:${d['id']}');
    }
    Store.p.setStringList('tb_mine', m.toList());
    Store.p.setBool('tb_mine_init', true);
  }

  static Future<List<Map<String, dynamic>>> _mylist(String key, {bool refresh = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!refresh && _raw != null && now - _rawAt < 60000) return _raw!;
    final out = <Map<String, dynamic>>[];
    var ok = false;
    for (final kind in ['torrents', 'usenet', 'webdl']) {
      try {
        final j = jsonDecode(await Net.text('$base/$kind/mylist?bypass_cache=true', auth: key)) as Map<String, dynamic>;
        ok = true;
        for (final d in ((j['data'] ?? []) as List)) {
          out.add({...(d as Map<String, dynamic>), '_kind': kind});
        }
      } catch (_) {}
    }
    if (!ok) throw Exception("Couldn't reach TorBox");
    _adoptExisting(out);
    _raw = out;
    _rawAt = now;
    return out;
  }

  static Future<List<TbDownload>> downloads(String key, {bool refresh = false}) async {
    final raw = (await _mylist(key, refresh: refresh)).where(isMine).toList();
    final list = raw
        .map((d) => TbDownload(
              d['_kind'] as String,
              (d['id'] ?? 0) as int,
              stripAsin(Meta.decode((d['name'] ?? '') as String)),
              ((d['progress'] ?? 0) as num).toDouble(),
              ((d['size'] ?? 0) as num).toInt(),
              (d['download_state'] ?? '') as String,
              d['download_finished'] == true || d['download_present'] == true,
              (d['created_at'] ?? '') as String,
            ))
        .toList();
    list.sort((a, b) => b.created.compareTo(a.created));
    Coming.take(list);
    return list;
  }

  static Future<List<TbFile>> files(String key, {bool refresh = false}) async {
    final raw = (await _mylist(key, refresh: refresh)).where(isMine).toList();
    final out = <TbFile>[];
    for (final d in raw) {
      if (!(d['download_finished'] == true || d['download_present'] == true)) continue;
      for (final f in ((d['files'] ?? []) as List)) {
        final full = (f['name'] ?? '') as String;
        final short = (f['short_name'] ?? '') as String;
        final name = short.isNotEmpty ? short : full.split('/').last;
        if (isAudio(name) || RegExp(r'\.(epub|pdf|mobi|azw3?|prc)$', caseSensitive: false).hasMatch(name)) {
          out.add(TbFile(d['_kind'] as String, d['id'] as int, stripAsin(Meta.decode((d['name'] ?? '') as String)), f['id'] as int, name));
        }
      }
    }
    return out;
  }

  static String fileUrl(String key, String kind, int downloadId, int fileId) {
    final idParam = kind == 'usenet' ? 'usenet_id' : (kind == 'webdl' ? 'web_id' : 'torrent_id');
    return '$base/$kind/requestdl?token=$key&$idParam=$downloadId&file_id=$fileId&redirect=true';
  }

  /// The books inside an audio download: one per folder (disc folders count as their book), or one per .m4b file.
  /// One entry means it's a single audiobook.
  static List<AudioGroup> groupAudio(List<TbFile> all) {
    final fs = all.where((f) => isAudio(f.name)).toList()..sort((a, b) => naturalCompare(a.name, b.name));
    if (fs.isEmpty) return const [];
    String base(String n) => n.split('/').last.replaceAll(RegExp(r'\.[^.]+$'), '');
    final single = fs.where((f) => RegExp(r'\.(m4b|m4a)$', caseSensitive: false).hasMatch(f.name)).toList();
    if (single.length >= 2 && single.length == fs.length) {
      return [for (final f in single) AudioGroup(Meta.clean(base(f.name)), [f])];
    }
    final by = <String, List<TbFile>>{};
    for (final f in fs) {
      var dir = f.name.contains('/') ? f.name.substring(0, f.name.lastIndexOf('/')) : '';
      if (RegExp(r'^(cd|disc|disk|part)\s*\d+$', caseSensitive: false).hasMatch(dir.split('/').last)) {
        dir = dir.contains('/') ? dir.substring(0, dir.lastIndexOf('/')) : '';
      }
      (by[dir] ??= []).add(f);
    }
    final keys = by.keys.toList()..sort(naturalCompare);
    return [for (final k in keys) AudioGroup(Meta.clean(k.isEmpty ? fs.first.downloadName : k.split('/').last), by[k]!)];
  }

  /// The chapters of a download's audio, in natural order (2 before 10). With [group], only that book of a pack.
  static Future<List<Chapter>> audioChapters(String key, String kind, int downloadId, {int? group}) async {
    var fs = (await files(key)).where((f) => f.kind == kind && f.downloadId == downloadId && isAudio(f.name)).toList();
    if (group != null) {
      final gs = groupAudio(fs);
      fs = group >= 0 && group < gs.length ? gs[group].files : <TbFile>[];
    }
    fs.sort((a, b) => naturalCompare(a.name, b.name));
    if (fs.isEmpty) throw Exception('No audio files in this TorBox download');
    if (fs.length == 1 && RegExp(r'\.(m4b|m4a|mp4)$', caseSensitive: false).hasMatch(fs.first.name)) {
      final url = fileUrl(key, kind, downloadId, fs.first.fileId);
      final marks = await Mp4Chapters.cached('$kind:$downloadId:${fs.first.fileId}', url, diag: '$kind:$downloadId');
      if (marks.length >= 2) return marks;
    }
    return fs.map((f) => Chapter(stripAsin(f.name.split('/').last.replaceAll(RegExp(r'\.[^.]+$'), '')), fileUrl(key, kind, downloadId, f.fileId))).toList();
  }

  /// Returns the TorBox torrent id when TorBox gives one.
  static Future<int?> addMagnet(String key, String magnet) async {
    final req = http.MultipartRequest('POST', Uri.parse('$base/torrents/createtorrent'))
      ..headers['Authorization'] = 'Bearer $key'
      ..fields['magnet'] = magnet;
    final id = await _send(req);
    if (id != null) remember('torrents', id);
    return id;
  }

  static Future<int?> addTorrentFile(String key, List<int> bytes, String name) async {
    final req = http.MultipartRequest('POST', Uri.parse('$base/torrents/createtorrent'))
      ..headers['Authorization'] = 'Bearer $key'
      ..fields['name'] = name
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: '$name.torrent'));
    final id = await _send(req);
    if (id != null) remember('torrents', id);
    return id;
  }

  /// Sends an NZB file to TorBox's Usenet downloader (needs a TorBox plan with Usenet). Returns its Usenet download id.
  static Future<int?> addNzbFile(String key, List<int> bytes, String name) async {
    final req = http.MultipartRequest('POST', Uri.parse('$base/usenet/createusenetdownload'))
      ..headers['Authorization'] = 'Bearer $key'
      ..fields['name'] = name
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: '$name.nzb'));
    final id = await _send(req);
    if (id != null) remember('usenet', id);
    return id;
  }

  /// The account behind a key: its plan and when it runs out. Throws when TorBox doesn't accept the key.
  static Future<(String, DateTime?)> account(String key) async {
    final j = jsonDecode(await Net.text('$base/user/me?settings=false', auth: key).timeout(const Duration(seconds: 15)));
    final d = j is Map ? j['data'] : null;
    if (d is! Map) throw Exception('TorBox did not accept this key');
    const plans = {0: 'Free', 1: 'Essential', 2: 'Pro', 3: 'Standard'};
    return (plans[d['plan']] ?? '', DateTime.tryParse('${d['premium_expires_at'] ?? ''}')?.toLocal());
  }

  /// Everything finished in your TorBox, whatever it was added for. Refreshed at most every minute.
  static Future<List<Map<String, dynamic>>> everything(String key, {bool refresh = false}) => _mylist(key, refresh: refresh);

  static final speeds = <String, num>{}; // how fast TorBox was getting it, last time it was asked
  static final sharing = <String, int>{}; // how many people TorBox found for a torrent, last time it was asked

  /// Takes something out of the queue TorBox keeps for when all spots are taken. It never starts those by itself.
  static Future<void> cancelQueued(String key, int id) async {
    await Net.client
        .post(Uri.parse('$base/queued/controlqueued'), headers: {'Authorization': 'Bearer $key', 'Content-Type': 'application/json'}, body: jsonEncode({'queued_id': id, 'operation': 'delete'}))
        .timeout(const Duration(seconds: 15));
  }

  /// How many people share a torrent, before it's added. Null when TorBox can't tell.
  static Future<(int, int)?> sharedBy(String key, String hash) async {
    try {
      final j = jsonDecode(await Net.text('$base/torrents/torrentinfo?timeout=10&hash=$hash', auth: key).timeout(const Duration(seconds: 16)));
      final d = j is Map ? j['data'] : null;
      return d is Map && d['seeds'] is num ? ((d['seeds'] as num).toInt(), d['size'] is num ? (d['size'] as num).toInt() : 0) : null;
    } catch (_) {
      return null;
    }
  }

  /// Downloads that aren't getting anywhere: ten minutes old with nobody sharing, or left in TorBox's queue.
  /// (kind, number, name); kind 'queued' for the queue. Never anything Bad Wolf got as a book.
  static Future<List<(String, int, String)>> stuck(String key) async {
    final out = <(String, int, String)>[];
    for (final d in await _mylist(key, refresh: true)) {
      if (d['_kind'] == 'webdl' || d['download_finished'] == true || d['download_present'] == true || isMine(d) || d['id'] is! num) continue;
      if (((d['seeds'] ?? 0) as num) > 0 || (((d['progress'] ?? 0) as num) > 0 && !'${d['download_state']}'.startsWith('stalled'))) continue;
      final at = DateTime.tryParse('${d['created_at'] ?? ''}');
      if (at == null || DateTime.now().difference(at).inMinutes < 10) continue;
      out.add((d['_kind'] as String, (d['id'] as num).toInt(), Meta.decode('${d['name'] ?? ''}')));
    }
    try {
      final j = jsonDecode(await Net.text('$base/queued/getqueued?bypass_cache=true', auth: key).timeout(const Duration(seconds: 15)));
      for (final d in ((j is Map ? j['data'] : null) ?? const []) as List) {
        if (d is Map && d['id'] is num) out.add(('queued', (d['id'] as num).toInt(), Meta.decode('${d['name'] ?? ''}')));
      }
    } catch (_) {}
    return out;
  }

  /// Takes an unfinished download out of TorBox again, to free its spot.
  static Future<void> cancel(String key, String kind, int id) async {
    final usenet = kind == 'usenet';
    final r = await Net.client
        .post(Uri.parse('$base/$kind/${usenet ? 'controlusenetdownload' : 'controltorrent'}'),
            headers: {'Authorization': 'Bearer $key', 'Content-Type': 'application/json'}, body: jsonEncode({usenet ? 'usenet_id' : 'torrent_id': id, 'operation': 'delete'}))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode >= 400) throw Exception('HTTP ${r.statusCode}');
    _raw = null;
  }

  /// [quiet]: the list of downloads needn't be read again for this.
  static Future<int?> send(http.MultipartRequest req) => _send(req, quiet: true);

  static Future<int?> _send(http.MultipartRequest req, {bool quiet = false}) async {
    final r = await http.Response.fromStream(await req.send());
    if (r.statusCode == 429) throw Exception('Too many requests: TorBox wants a short break');
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    if (j['success'] != true) throw Exception((j['detail'] ?? 'TorBox refused the link').toString());
    if (!quiet) _raw = null;
    final d = j['data'];
    if (quiet && d is Map && d['queued_id'] is num && d['torrent_id'] == null && d['usenetdownload_id'] == null) {
      final k = (req.headers['Authorization'] ?? '').replaceFirst('Bearer ', '');
      await cancelQueued(k, (d['queued_id'] as num).toInt()).catchError((_) {});
      throw Exception('No free spot: active download limit');
    }
    final id = d is Map ? (d['torrent_id'] ?? d['usenetdownload_id'] ?? d['id']) : null;
    return id is num ? id.toInt() : int.tryParse('${id ?? ''}');
  }

  /// One torrent (or Usenet download, kind 'usenet') in the user's TorBox: how far along it is, and its files once it's done.
  static Future<(bool ready, double progress, String name, List<TbFile> files)> torrent(String key, int id, {String kind = 'torrents'}) async {
    final j = jsonDecode(await Net.text('$base/$kind/mylist?bypass_cache=true&id=$id', auth: key)) as Map<String, dynamic>;
    if (j['success'] != true) throw Exception((j['detail'] ?? 'TorBox error').toString());
    var d = j['data'];
    if (d is List) d = d.isEmpty ? null : d.first;
    if (d is Map) speeds['$kind:$id'] = d['download_speed'] is num ? d['download_speed'] as num : 0;
    if (d is Map) sharing['$kind:$id'] = ((d['seeds'] ?? 0) as num).toInt() + ('${d['download_state']}'.startsWith('stalled') ? 0 : ((d['peers'] ?? 0) as num).toInt());
    if (d is! Map) throw Exception(kind == 'usenet' ? 'That Usenet download is not in your TorBox' : 'That torrent is not in your TorBox');
    final name = Meta.decode((d['name'] ?? '').toString());
    final ready = d['download_finished'] == true || d['download_present'] == true;
    final state = '${d['download_state'] ?? ''}';
    // A download that failed can still say 100%: only its state gives it away.
    if (!(d['download_present'] == true && ((d['files'] ?? const []) as List).isNotEmpty) && TorBoxFailed.isFailed(state)) throw TorBoxFailed(state, kind);
    final files = <TbFile>[];
    for (final f in ((d['files'] ?? []) as List)) {
      if (f is! Map) continue;
      final short = (f['short_name'] ?? '').toString();
      files.add(TbFile(kind, id, name, (f['id'] as num).toInt(), short.isNotEmpty ? short : (f['name'] ?? '').toString().split('/').last));
    }
    return (ready, ((d['progress'] ?? 0) as num).toDouble(), name, files);
  }

  /// Info hash (40 lowercase hex) from a magnet link, hex or base32 form. Empty if there isn't one.
  static String hashOf(String magnet) {
    final m = RegExp(r'xt=urn:btih:([A-Za-z0-9]+)').firstMatch(magnet);
    if (m == null) return '';
    final h = m.group(1)!;
    if (RegExp(r'^[A-Fa-f0-9]{40}$').hasMatch(h)) return h.toLowerCase();
    if (RegExp(r'^[A-Za-z2-7]{32}$').hasMatch(h)) {
      const abc = 'abcdefghijklmnopqrstuvwxyz234567';
      final bits = StringBuffer();
      for (final c in h.toLowerCase().split('')) {
        bits.write(abc.indexOf(c).toRadixString(2).padLeft(5, '0'));
      }
      final b = bits.toString();
      final hex = StringBuffer();
      for (var i = 0; i + 4 <= b.length && hex.length < 40; i += 4) {
        hex.write(int.parse(b.substring(i, i + 4), radix: 2).toRadixString(16));
      }
      return hex.toString();
    }
    return '';
  }

  /// Which of these torrents TorBox already has cached (they're ready in seconds, whatever the seeders).
  /// The names of the files inside a torrent, by info hash, once TorBox has said. They give the format when the
  /// release name doesn't.
  static final Map<String, List<String>> filesOf = {};

  static void _keepFiles(String hash, Object? files) {
    if (files is! List || files.isEmpty) return;
    final l = [for (final f in files.take(400)) f is Map ? '${f['name'] ?? f['short_name'] ?? ''}' : '$f'].where((n) => n.isNotEmpty).toList();
    if (l.isNotEmpty) filesOf[hash] = l;
  }

  static Future<Set<String>> cached(String key, Iterable<String> hashes) async {
    final list = hashes.where((h) => h.length == 40).toSet().toList();
    final out = <String>{};
    for (var i = 0; i < list.length; i += 50) {
      final chunk = list.sublist(i, math.min(i + 50, list.length));
      try {
        String url(bool files) => '$base/torrents/checkcached?hash=${chunk.join(',')}&format=list&list_files=$files';
        // Ask for the file names too; if that's too much for TorBox, just ask which ones it has.
        final j = jsonDecode(await Net.text(url(true), auth: key).timeout(const Duration(seconds: 8)).catchError((_) => Net.text(url(false), auth: key)));
        final d = j is Map ? j['data'] : null;
        if (d is List) {
          for (final x in d) {
            if (x is Map && x['hash'] != null) {
              final h = x['hash'].toString().toLowerCase();
              out.add(h);
              _keepFiles(h, x['files']);
            }
          }
        } else if (d is Map) {
          for (final e in d.entries) {
            if (e.value != null && e.value != false) {
              final h = e.key.toString().toLowerCase();
              out.add(h);
              if (e.value is Map) _keepFiles(h, (e.value as Map)['files']);
            }
          }
        }
      } catch (_) {}
    }
    return out;
  }

  /// Finished torrents already in the user's TorBox, by info hash, with their TorBox id.
  static Future<Map<String, int>> ownedReady(String key) async {
    final out = <String, int>{};
    try {
      for (final d in await _mylist(key)) {
        if (d['_kind'] != 'torrents') continue;
        if (!(d['download_finished'] == true || d['download_present'] == true)) continue;
        final h = (d['hash'] ?? '').toString().toLowerCase();
        final id = d['id'];
        if (h.length == 40 && id is num) {
          out[h] = id.toInt();
          _keepFiles(h, d['files']);
        }
      }
    } catch (_) {}
    return out;
  }

  static const _filler = {
    'the', 'a', 'an', 'of', 'and', 'series', 'complete', 'collection', 'collections', 'edition', 'book', 'books', 'omnibus', 'box', 'boxed',
    'set', 'trilogy', 'saga', 'novel', 'novels', 'volume', 'vol', 'part', 'epub', 'pdf', 'mobi', 'ebook', 'ebooks', 'audiobook', 'unabridged',
  };

  /// Does this file or download name belong to this book? The words that make the title *this* book (Divergent, not
  /// "series" or "complete collection") all have to be there.
  static bool matches(String title, String name) {
    final t = Meta.words(title.split(':').first.split(';').first);
    if (t.isEmpty) return false;
    var key = t.where((w) => !_filler.contains(w)).toList();
    if (key.isEmpty) key = t.toList();
    final n = Meta.words(name);
    final hit = key.where(n.contains).length;
    return hit >= (key.length * 0.8).ceil().clamp(1, 1000);
  }
}

String sizeLabel(int bytes) => bytes >= 1000000000 ? '${(bytes / 1e9).toStringAsFixed(1)} GB' : '${(bytes / 1e6).round()} MB';

String fmtMs(int ms) {
  final s = ms ~/ 1000;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '$m:${two(sec)}';
}


/// A title without its edition note ("(Enhanced Edition)", "- Illustrated Edition"), so every edition of a book is
/// looked up, matched and listed as the same book.
String editionless(String t) {
  var s = t.replaceAll(
      RegExp(r'\s*[\(\[][^)\]]*\b(edition|illustrated|enhanced|unabridged|annotated|deluxe|anniversary|tie-in|reissue)\b[^)\]]*[\)\]]', caseSensitive: false), '');
  s = s.replaceAll(RegExp(r"\s*[:\-\u2013]\s*(the\s+)?(enhanced|illustrated|deluxe|anniversary|special|collector.?s|movie tie-in)\s+edition\s*$", caseSensitive: false), '');
  s = s.trim();
  return s.isEmpty ? t : s;
}

/// Rough check that a piece of text is English: enough common English words and almost no accented letters.
bool looksEnglish(String s) {
  final w = RegExp(r"[A-Za-z']+").allMatches(s.toLowerCase()).map((m) => m.group(0)!).toList();
  if (w.length < 8) return true;
  const common = {'the', 'and', 'of', 'to', 'a', 'in', 'is', 'that', 'it', 'with', 'as', 'for', 'was', 'his', 'her', 'he', 'she', 'on', 'by', 'an', 'are', 'from', 'at', 'be', 'this', 'who', 'but', 'not', 'they', 'their'};
  final hits = w.where(common.contains).length;
  final odd = s.runes.where((r) => r > 127 && r != 0x2019 && r != 0x201C && r != 0x201D && r != 0x2014 && r != 0x2013 && r != 0x2026).length;
  return hits / w.length >= 0.16 && odd / s.length < 0.03;
}

/// True when a catalog entry reads as English: its title isn't mostly accented or Spanish/French/German/Italian/
/// Portuguese function words, and its description (when Apple gives one) is English.
bool englishEdition(Ebook e) {
  final t = e.title;
  final letters = t.runes.where((r) => r > 127).length;
  if (t.isNotEmpty && letters / t.length > 0.06) return false;
  final w = RegExp(r"[A-Za-z']+").allMatches(t.toLowerCase()).map((m) => m.group(0)!).toList();
  const foreign = {'el', 'los', 'las', 'del', 'una', 'un', 'y', 'le', 'les', 'des', 'une', 'et', 'der', 'die', 'das', 'und', 'ein', 'il', 'della', 'dei', 'gli', 'uma', 'os', 'dos', 'nas', 'em', 'um', 'por', 'para', 'con', 'sin', 'ou'};
  const en = {'the', 'of', 'and', 'a', 'to', 'in', 'for', 'on', 'with', 'is', 'my', 'your', 'you', 'we', 'i', 'at'};
  if (w.length >= 3 && w.where(foreign.contains).length >= 2 && !w.any(en.contains)) return false;
  final d = AppleBooks.about[e.url];
  if (d != null && d.length >= 80 && !looksEnglish(d)) return false;
  return true;
}

/// A description for a book: English, and about this book. Apple's first, then Open Library, then Google Books.
/// Remembered on the phone.
class Blurb {
  static final Map<String, Future<String>> _mem = {};

  /// Promotions ("now a streaming series", "coming this Christmas") are not descriptions of the book.
  static final _promo = RegExp(
      r'\b(HBO|Apple TV|Netflix|Amazon Prime|streaming|coming (this|soon|to)|now a (major|#?1|hit)|major motion picture|the basis for|new york times best|#1 bestsell|soon to be)\b',
      caseSensitive: false);

  /// Keeps the paragraphs that describe the book; drops promotions and headline lines. '' if nothing is left.
  static String clean(String s) {
    final paras = s.split(RegExp(r'\n+')).map((x) => x.trim()).where((x) => x.isNotEmpty).toList();
    final keep = [
      for (final x in paras)
        if (!_promo.hasMatch(x) && !(x == x.toUpperCase() && x.length < 160)) x,
    ];
    final out = keep.join('\n\n');
    return out.length < 80 ? '' : out;
  }

  static bool _good(String s, String title) {
    final t = s.trim();
    if (t.length < 80 || !looksEnglish(t)) return false;
    final wide = RegExp(r'\b(all (three|four|five|six|seven|\d+) (books|novels)|box(ed)? set|complete collection|omnibus)\b', caseSensitive: false);
    if (wide.hasMatch(t) && !wide.hasMatch(title)) return false; // describes a boxed set, not this book
    return true;
  }

  static Future<String> find(String title, String author, {String apple = '', String? olWork}) {
    final key = 'about2_${Meta.clean(title).toLowerCase()}|${author.toLowerCase()}';
    final saved = Store.p.getString(key);
    if (saved != null && saved.isNotEmpty && looksEnglish(saved)) return Future.value(saved);
    return _mem[key] ??= _find(title, author, apple, olWork).then((s) {
      if (s.isNotEmpty) Store.p.setString(key, s);
      return s;
    }).catchError((_) => '');
  }

  static Future<String> _find(String title, String author, String apple, String? olWork) async {
    final ap = clean(apple);
    if (_good(ap, title)) return ap;
    try {
      var k = olWork ?? '';
      if (k.isEmpty) k = await OL.findWork(Meta.clean(title), author).timeout(const Duration(seconds: 12));
      if (k.isNotEmpty) {
        final w = k.startsWith('/') ? k : '/works/$k';
        final s = clean(await OL.description(w).timeout(const Duration(seconds: 12)));
        if (_good(s, title)) return s;
      }
    } catch (_) {}
    // Apple's catalog, searched by title and author (works for books that came from your own files).
    try {
      final want = Meta.words(editionless(title).split(RegExp(r'[:;(]')).first);
      for (final h in await AppleBooks.search('${Meta.clean(title)} $author'.trim()).timeout(const Duration(seconds: 10))) {
        final hw = Meta.words(editionless(h.title).split(RegExp(r'[:;(]')).first);
        if (hw.length != want.length || !hw.containsAll(want)) continue;
        final s = clean(AppleBooks.about[h.url] ?? '');
        if (_good(s, title)) return s;
      }
    } catch (_) {}
    try {
      final q = 'intitle:${Meta.clean(title)}${author.isNotEmpty ? '+inauthor:$author' : ''}';
      final u = Uri.https('www.googleapis.com', '/books/v1/volumes', {'q': q, 'langRestrict': 'en', 'maxResults': '6'});
      final j = jsonDecode(await Net.text(u.toString()).timeout(const Duration(seconds: 12))) as Map<String, dynamic>;
      for (final it in ((j['items'] ?? []) as List).whereType<Map>()) {
        final v = it['volumeInfo'];
        if (v is! Map) continue;
        final t = '${v['title'] ?? ''}';
        if (!Meta.similar(t, title) || !Meta.similar(title, t)) continue;
        final s = clean('${v['description'] ?? ''}'.replaceAll(RegExp(r'<[^>]+>'), ' ').replaceAll(RegExp(r'[ \t]+'), ' ').trim());
        if (_good(s, title)) return s;
      }
    } catch (_) {}
    return '';
  }
}
