import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:share_plus/share_plus.dart';

import 'bookshelf.dart';
import 'data.dart';
import 'readlog.dart';
import 'screens.dart';
import 'ui.dart';

// ---------- the cards on the Stats page, and the year in review ----------

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

String niceDay(int ms, {bool year = true}) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${_months[d.month - 1].substring(0, 3)} ${d.day}${year ? ', ${d.year}' : ''}';
}

/// 12345 -> "12,345".
String grouped(int n) => '$n'.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');

String _key(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// How many books this year, against the goal you set.
class GoalCard extends StatelessWidget {
  final VoidCallback onChanged;
  const GoalCard({super.key, required this.onChanged});

  Future<void> _set(BuildContext context) async {
    var n = Stats.goal == 0 ? math.max(12, Stats.finishedThisYear + 1) : Stats.goal;
    final pick = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              sheetHead('Books to read in a year'),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                IconBox(Icons.remove, tip: 'One less', onTap: () => set(() => n = math.max(1, n - 1))),
                SizedBox(width: 120, child: Text('$n', textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 46, fontWeight: FontWeight.w800, letterSpacing: -1.5))),
                IconBox(Icons.add, tip: 'One more', onTap: () => set(() => n = math.min(500, n + 1))),
              ]),
              Slider(value: n.clamp(1, 100).toDouble(), min: 1, max: 100, onChanged: (v) => set(() => n = v.round())),
              const SizedBox(height: 6),
              PillButton('Set the goal', primary: true, onTap: () => Navigator.pop(ctx, n)),
              if (Stats.goal > 0) TextButton(onPressed: () => Navigator.pop(ctx, 0), child: const Text('No goal', style: TextStyle(color: C.muted))),
            ]),
          ),
        ),
      ),
    );
    if (pick == null) return;
    Stats.goal = pick;
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final goal = Stats.goal, n = Stats.finishedThisYear, now = DateTime.now();
    final days = DateTime.utc(now.year + 1).difference(DateTime.utc(now.year)).inDays, gone = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(now.year)).inDays + 1;
    final ahead = n - (goal * gone / days).floor();
    final note = goal == 0
        ? 'Tap to set how many books you want to read this year'
        : n >= goal
            ? 'You made it!'
            : ahead > 0
                ? '$ahead ahead of your plan'
                : (ahead == 0 ? 'Right on track' : '${-ahead} behind your plan');
    return Pressable(
      onTap: () => _set(context),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
        decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: C.stroke)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(n >= goal && goal > 0 ? Icons.emoji_events : Icons.flag_outlined, size: 19, color: C.amber),
            const SizedBox(width: 9),
            Expanded(child: Text(goal == 0 ? 'Set a goal for ${now.year}' : '$n of $goal books in ${now.year}', style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w700))),
            const Icon(Icons.chevron_right, size: 20, color: C.muted),
          ]),
          if (goal > 0) ...[const SizedBox(height: 10), bar(n / goal, C.amber, height: 7)],
          const SizedBox(height: 7),
          Text(note, style: const TextStyle(color: C.muted, fontSize: 13)),
        ]),
      ),
    );
  }
}

/// A month, each day coloured by how long you read or listened. Tap a day for the details.
class ReadingCalendar extends StatefulWidget {
  const ReadingCalendar({super.key});
  @override
  State<ReadingCalendar> createState() => _ReadingCalendarState();
}

class _ReadingCalendarState extends State<ReadingCalendar> {
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  String? _day;

  static Color shade(int secs) => secs < 60 ? const Color(0xFF1A202A) : Color.lerp(const Color(0xFF14463A), C.accent, math.min(1, secs / 5400))!;

  /// Which books a day went to.
  List<String> _on(String day) {
    final out = <String, int>{};
    void add(String key, String title) {
      final s = Stats.of(key).days[day] ?? 0;
      if (s >= 60) out[title] = (out[title] ?? 0) + s;
    }

    for (final e in Store.ebooks()) {
      add('e${e.id}', e.title);
    }
    for (final b in Store.library()) {
      add('a${b.id}', b.title);
    }
    final here = {for (final e in Store.ebooks()) 'e${e.id}', for (final b in Store.library()) 'a${b.id}'};
    for (final b in Log.all()) {
      if (b.keys.any(here.contains)) continue;
      final s = b.byDay[day] ?? 0;
      if (s >= 60) out[b.title] = (out[b.title] ?? 0) + s;
    }
    final l = out.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return [for (final e in l) '${e.key}  \u00b7  ${fmtDuration(e.value * 1000)}'];
  }

  @override
  Widget build(BuildContext context) {
    final days = Stats.days(), now = DateTime.now();
    final first = _month.weekday % 7, n = DateTime(_month.year, _month.month + 1, 0).day; // weeks start on Sunday
    final total = [for (var d = 1; d <= n; d++) days[_key(DateTime(_month.year, _month.month, d))] ?? 0];
    final sum = total.fold<int>(0, (a, b) => a + b), on = total.where((s) => s >= 60).length;
    final last = _month.year == now.year && _month.month == now.month;
    final day = _day;
    Widget arrow(IconData i, String tip, VoidCallback? f) => IconButton(tooltip: tip, onPressed: f, icon: Icon(i, color: f == null ? C.stroke : C.text));
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 14),
      decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.stroke)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          arrow(Icons.chevron_left, 'The month before', () => setState(() {
                _month = DateTime(_month.year, _month.month - 1);
                _day = null;
              })),
          Expanded(child: Text('${_months[_month.month - 1]} ${_month.year}', textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 16, fontWeight: FontWeight.w700))),
          arrow(Icons.chevron_right, 'The next month', last
              ? null
              : () => setState(() {
                    _month = DateTime(_month.year, _month.month + 1);
                    _day = null;
                  })),
        ]),
        Row(children: [for (final d in const ['S', 'M', 'T', 'W', 'T', 'F', 'S']) Expanded(child: Text(d, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 11.5)))]),
        const SizedBox(height: 5),
        for (var w = 0; w * 7 < first + n; w++)
          Row(children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: () {
                  final d = w * 7 + i - first + 1;
                  if (d < 1 || d > n) return const SizedBox(height: 42);
                  final k = _key(DateTime(_month.year, _month.month, d)), s = days[k] ?? 0;
                  return Semantics(
                    button: true,
                    label: '$d, ${s < 60 ? 'nothing read' : fmtDuration(s * 1000)}',
                    excludeSemantics: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _day = _day == k ? null : k),
                      child: Container(
                        height: 38,
                        margin: const EdgeInsets.all(2),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: shade(s), borderRadius: BorderRadius.circular(9), border: Border.all(color: k == day ? C.text : (k == _key(now) ? C.muted : Colors.transparent), width: 1.4)),
                        child: Text('$d', textScaler: TextScaler.noScaling, style: TextStyle(color: s >= 3000 ? const Color(0xFF04130D) : (s >= 60 ? C.text : C.muted), fontSize: 13, fontWeight: s >= 60 ? FontWeight.w700 : FontWeight.w400)),
                      ),
                    ),
                  );
                }(),
              ),
          ]),
        const SizedBox(height: 10),
        if (day == null)
          Text(on == 0 ? 'Nothing read this month' : '${fmtDuration(sum * 1000)} on $on ${on == 1 ? 'day' : 'days'}. Tap a day for more.', textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 13))
        else ...[
          Text('${niceDay(DateTime.parse(day).millisecondsSinceEpoch)}  \u00b7  ${(days[day] ?? 0) < 60 ? 'nothing read' : fmtDuration(days[day]! * 1000)}', textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 14, fontWeight: FontWeight.w700)),
          for (final t in _on(day).take(5)) Padding(padding: const EdgeInsets.only(top: 3), child: Text(t, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 13))),
        ],
      ]),
    );
  }
}

/// The book that took the fewest days, among those followed from start to end.
ReadBook? fastest(Iterable<ReadBook> l) {
  ReadBook? best;
  var top = 0;
  for (final b in l) {
    final t = b.took;
    if (t == 0 || b.time < 1800) continue; // opened and marked as finished isn't a record
    if (best == null || t < top || t == top && b.time < best.time) {
      best = b;
      top = t;
    }
  }
  return best;
}

ReadBook? longest(Iterable<ReadBook> l) => l.where((b) => b.pages > 0).fold(null, (m, b) => m == null || b.pages > m.pages ? b : m);

/// Your records, one line each; tapping one opens the book.
class RecordsCard extends StatelessWidget {
  const RecordsCard({super.key});

  @override
  Widget build(BuildContext context) {
    final all = Log.all();
    final fast = fastest(all), long = longest(all), most = all.where((b) => b.time >= 600).fold<ReadBook?>(null, (m, b) => m == null || b.time > m.time ? b : m);
    final days = Stats.days().entries.where((e) => e.value >= 60).fold<MapEntry<String, int>?>(null, (m, e) => m == null || e.value > m.value ? e : m);
    Widget line(IconData i, Color c, String t, String big, String sub, [ReadBook? b]) => InkWell(
          onTap: b == null ? null : () => openBook(context, [b], 0),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(children: [
              iconTile(i, c, size: 36),
              const SizedBox(width: 13),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t, style: const TextStyle(color: C.muted, fontSize: 12.5)),
                  Text(big, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w700)),
                ]),
              ),
              const SizedBox(width: 8),
              Text(sub, style: const TextStyle(color: C.muted, fontSize: 13)),
            ]),
          ),
        );
    final speed = Stats.speed;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.stroke)),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(children: [
          line(Icons.speed, C.accent, 'Reading speed', speed == 0 ? 'Read a little more first' : '$speed pages an hour', speed == 0 ? '' : 'ebooks'),
          if (fast != null) line(Icons.bolt, C.amber, 'Fastest read', fast.title, '${fast.took} ${fast.took == 1 ? 'day' : 'days'}', fast),
          if (long != null) line(Icons.straighten, C.blue, 'Longest book', long.title, '${grouped(long.pages)} pages', long),
          if (most != null) line(Icons.timer_outlined, C.purple, 'Most time on one book', most.title, fmtDuration(most.time * 1000), most),
          if (days != null) line(Icons.calendar_today, C.pink, 'Best day', niceDay(DateTime.parse(days.key).millisecondsSinceEpoch), fmtDuration(days.value * 1000)),
        ]),
      ),
    );
  }
}

// ---------- the year in review ----------

class YearFacts {
  final int year, secs, pages, days;
  final List<ReadBook> books;
  final String author, month;
  final int byAuthor, monthSecs;
  final List<int> months; // seconds in each month
  const YearFacts(this.year, this.books, this.pages, this.secs, this.days, this.author, this.byAuthor, this.month, this.monthSecs, this.months);

  factory YearFacts.of(int year) {
    final books = Log.all().where((b) => b.readIn(year)).toList()..sort((a, b) => a.last.compareTo(b.last));
    final months = List<int>.filled(12, 0);
    var secs = 0, days = 0;
    Stats.days().forEach((k, s) {
      if (!k.startsWith('$year-')) return;
      months[int.parse(k.substring(5, 7)) - 1] += s;
      secs += s;
      if (s >= 60) days++;
    });
    final who = <String, int>{};
    for (final b in books) {
      if (b.author.isNotEmpty) who[b.author] = (who[b.author] ?? 0) + 1;
    }
    final top = who.entries.fold<MapEntry<String, int>?>(null, (m, e) => m == null || e.value > m.value ? e : m);
    var best = 0;
    for (var i = 1; i < 12; i++) {
      if (months[i] > months[best]) best = i;
    }
    return YearFacts(year, books, books.fold(0, (n, b) => n + b.pages), secs, days, top?.key ?? '', top?.value ?? 0, months[best] == 0 ? '' : _months[best], months[best], months);
  }

  /// The years there is something to say about, newest first.
  static List<int> years() {
    final out = {
      DateTime.now().year,
      for (final k in Stats.days().keys) int.parse(k.substring(0, 4)),
      for (final b in Log.all()) for (final d in b.dates) if (d > 0) DateTime.fromMillisecondsSinceEpoch(d).year,
    }.toList()
      ..sort((a, b) => b.compareTo(a));
    return out;
  }
}

class YearPage extends StatefulWidget {
  const YearPage({super.key});
  @override
  State<YearPage> createState() => _YearPageState();
}

class _YearPageState extends State<YearPage> {
  final _poster = GlobalKey();
  late int _year = DateTime.now().year;
  bool _busy = false;

  Future<void> _share(BuildContext from) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final img = await (_poster.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 3);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      final f = File('${Store.cache}/My $_year in books.png');
      await f.writeAsBytes(data!.buffer.asUint8List());
      if (!from.mounted) return;
      final box = from.findRenderObject() as RenderBox?;
      await Share.shareXFiles([XFile(f.path, mimeType: 'image/png')], sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size);
    } catch (x) {
      if (mounted) toast(context, "Couldn't make the picture: $x");
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final years = YearFacts.years(), f = YearFacts.of(_year);
    return Scaffold(
      appBar: AppBar(title: const Text('Year in review')),
      body: ListView(padding: EdgeInsets.fromLTRB(0, 4, 0, 32 + MediaQuery.paddingOf(context).bottom), children: [
        if (years.length > 1) Padding(padding: const EdgeInsets.only(bottom: 14), child: chipRow([for (final y in years) pickChip('$y', y == _year, () => setState(() => _year = y))])),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: RepaintBoundary(key: _poster, child: MediaQuery.withNoTextScaling(child: _Poster(f)))),
          ),
        ),
        const SizedBox(height: 18),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Builder(builder: (c) => PillButton(_busy ? 'Making the picture\u2026' : 'Share as a picture', primary: true, icon: Icons.ios_share, onTap: () => _share(c))),
        ),
      ]),
    );
  }
}

class _Poster extends StatelessWidget {
  final YearFacts f;
  const _Poster(this.f);

  Widget _big(String v, String t, Color c) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(v, style: TextStyle(color: c, fontSize: 30, height: 1.1, fontWeight: FontWeight.w900, letterSpacing: -1))),
          Text(t, style: const TextStyle(color: Color(0xFFB9C4D2), fontSize: 13)),
        ]),
      );

  Widget _line(String a, String v, String sub) => Padding(
        padding: const EdgeInsets.only(top: 11),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(a, style: const TextStyle(color: Color(0xFFB9C4D2), fontSize: 12.5)),
              Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 16.5, fontWeight: FontWeight.w700)),
            ]),
          ),
          const SizedBox(width: 10),
          Text(sub, style: const TextStyle(color: Color(0xFFB9C4D2), fontSize: 13)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final long = longest(f.books), fast = fastest(f.books);
    final covers = f.books.where((b) => b.cover.isNotEmpty).toList().reversed.take(10).toList();
    final most = f.months.reduce(math.max);
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: const Color(0x33FFFFFF)),
        gradient: const LinearGradient(colors: [Color(0xFF14503F), Color(0xFF17294A), Color(0xFF2C1A47)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('My year in books', style: TextStyle(color: Color(0xFFB9C4D2), fontSize: 14, fontWeight: FontWeight.w600)),
        Text('${f.year}', style: const TextStyle(color: C.text, fontSize: 58, height: 1.05, fontWeight: FontWeight.w900, letterSpacing: -2.5)),
        const SizedBox(height: 16),
        Row(children: [_big('${f.books.length}', f.books.length == 1 ? 'book' : 'books', C.accent), _big(grouped(f.pages), 'pages', C.amber), _big('${f.secs ~/ 3600}h', 'on ${f.days} ${f.days == 1 ? 'day' : 'days'}', C.blue)]),
        const SizedBox(height: 18),
        if (covers.isNotEmpty)
          LayoutBuilder(builder: (context, box) {
            final w = (box.maxWidth - 4 * 7) / 5;
            return Wrap(spacing: 7, runSpacing: 7, children: [for (final b in covers) Cover(b.cover, width: w, height: w * 1.5, radius: 6)]);
          }),
        const SizedBox(height: 4),
        if (f.author.isNotEmpty) _line('Top author', f.author, '${f.byAuthor} ${f.byAuthor == 1 ? 'book' : 'books'}'),
        if (long != null) _line('Longest book', long.title, '${grouped(long.pages)} pages'),
        if (fast != null) _line('Fastest read', fast.title, '${fast.took} ${fast.took == 1 ? 'day' : 'days'}'),
        if (f.month.isNotEmpty) _line('Best month', f.month, fmtDuration(f.monthSecs * 1000)),
        if (most > 0) ...[
          const SizedBox(height: 18),
          SizedBox(
            height: 46,
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              for (final s in f.months)
                Expanded(
                  child: Container(
                      height: 3 + 43 * s / most, margin: const EdgeInsets.symmetric(horizontal: 2), decoration: BoxDecoration(color: s == most ? C.amber : const Color(0x88FFFFFF), borderRadius: BorderRadius.circular(3))),
                ),
            ]),
          ),
          const SizedBox(height: 4),
          Row(children: [for (final m in _months) Expanded(child: Text(m[0], textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFB9C4D2), fontSize: 11)))]),
        ],
        const SizedBox(height: 16),
        const Text.rich(TextSpan(children: [TextSpan(text: 'Bad ', style: TextStyle(color: C.text)), TextSpan(text: 'Wolf', style: TextStyle(color: C.accent))]), textAlign: TextAlign.right, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
      ]),
    );
  }
}
