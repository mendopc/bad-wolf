import 'dart:async';

import 'package:flutter/material.dart';

import 'catalog.dart';
import 'covers.dart';
import 'data.dart';
import 'library.dart';
import 'marks.dart';
import 'pages.dart';
import 'screens.dart';
import 'sources.dart';
import 'ui.dart';
import 'whole.dart';

// ---------- one book in a list of results ----------

bool get _hasSources => Addons.enabled().any((a) => a.sources);

/// A book from the catalog. Tapping it opens it in place and looks for copies of exactly that book.
class BookRow extends StatelessWidget {
  final CatBook b;
  final bool open;
  final VoidCallback onToggle;

  /// Search in: 0 both, 1 ebooks, 2 audiobooks (which decides the tab it opens on).
  final int mode;
  final int? number;
  const BookRow(this.b, {super.key, required this.open, required this.onToggle, this.mode = 0, this.number});

  @override
  Widget build(BuildContext context) {
    final shown = mode == 2 && b.audio != null ? b.audio! : b.e;
    final item = Item.e(shown.copyWith(cover: ownCover(b.title, b.author, shown.cover)));
    final facts = [
      if (b.year > 0) '${b.year}',
      if (b.pages > 0 && mode != 2) 'about ${b.pages} pages',
    ].join('  \u00b7  ');
    final place = number ?? b.number;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: open ? const Color(0xFF34425A) : C.stroke)),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          InkWell(
            onTap: onToggle,
            onLongPress: () => bookMenu(context, item),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                coverWithCheck(item, width: 58, height: 86, radius: 9, mark: true),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(b.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 16.5, height: 1.25, fontWeight: FontWeight.w700)),
                    if (b.author.isNotEmpty)
                      Padding(padding: const EdgeInsets.only(top: 3), child: Text(b.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 14))),
                    if (facts.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(facts, style: const TextStyle(color: C.muted, fontSize: 13))),
                    if (b.series.isNotEmpty || b.audio != null || b.text || markOf(item).kind != MarkKind.none)
                      Padding(
                        padding: const EdgeInsets.only(top: 7),
                        child: Wrap(spacing: 6, runSpacing: 6, children: [
                          if (markOf(item).finished) tag('Finished', bg: const Color(0xFF3B2F14), fg: C.amber, icon: Icons.done_all),
                          if (markOf(item).phone) tag('On this phone', bg: C.accentDim, fg: C.accent, icon: Icons.check_circle) else if (ownedWork(b) != null) tag('You have it', bg: C.accentDim, fg: C.accent, icon: Icons.check),
                          if (b.series.isNotEmpty) tag(place != null ? '${b.series}  #$place' : b.series, bg: const Color(0xFF16243A), fg: C.blue),
                          if (b.kind.isNotEmpty) tag(b.kind, bg: const Color(0xFF3B2F14), fg: C.amber, icon: Icons.brush_outlined),
                          if (b.text) tag('Ebook', fg: C.teal, icon: Icons.menu_book),
                          if (b.audio != null) tag('Audiobook', fg: C.purple, icon: Icons.headphones),
                        ]),
                      ),
                  ]),
                ),
                AnimatedRotation(turns: open ? 0.5 : 0, duration: const Duration(milliseconds: 200), child: const Icon(Icons.expand_more, color: C.muted)),
              ]),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: open ? _Opened(b, mode) : const SizedBox(width: double.infinity),
          ),
        ]),
      ),
    );
  }
}

class _Opened extends StatefulWidget {
  final CatBook b;
  final int mode;
  const _Opened(this.b, this.mode);
  @override
  State<_Opened> createState() => _OpenedState();
}

class _OpenedState extends State<_Opened> {
  CatBook get b => widget.b;
  int get mode => widget.mode;

  // Asked for once per opening, never again just because the list around it redraws.
  late final SourceFeed? feed = _hasSources ? SourceFeed.cachedFor(b.key, b.e, audioToo: mode != 1) : null;

  @override
  Widget build(BuildContext context) => Container(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.stroke))),
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (feed != null)
            CopiesPanel(feed!, key: ValueKey(b.key), title: b.title, author: b.author, cover: b.e.cover, audioCover: b.audio?.cover ?? '', series: b.series, number: b.number, startAudio: mode == 2 || !b.text, settled: mode != 0, pages: b.pages)
          else
            const Text('No addon is turned on, so there is nowhere to look for copies. Add one from the menu, under Addons.', style: TextStyle(color: C.muted, height: 1.4)),
          const SizedBox(height: 12),
          PillButton('About this book', icon: Icons.info_outline, onTap: () => openItem(context, Item.e(b.e))),
        ]),
      );
}

/// Rows of books where one at a time is open.
class BookRows extends StatefulWidget {
  final List<CatBook> books;
  final int mode;
  final bool numbered;
  const BookRows(this.books, {super.key, this.mode = 0, this.numbered = false});
  @override
  State<BookRows> createState() => _BookRowsState();
}

class _BookRowsState extends State<BookRows> {
  String? open;
  @override
  Widget build(BuildContext context) => Column(children: [
        for (var i = 0; i < widget.books.length; i++)
          BookRow(widget.books[i],
              key: ValueKey(widget.books[i].key),
              mode: widget.mode,
              number: widget.numbered ? i + 1 : null,
              open: open == widget.books[i].key,
              onToggle: () => setState(() => open = open == widget.books[i].key ? null : widget.books[i].key)),
      ]);
}

Widget _bookSkeletons([int n = 5]) => Shimmer(child: Column(children: [
      for (var i = 0; i < n; i++)
        Container(
          height: 110,
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.stroke)),
          child: Row(children: [
            Container(width: 58, height: 86, decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(9))),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                FractionallySizedBox(widthFactor: 0.7, child: Container(height: 14, decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(6)))),
                const SizedBox(height: 10),
                FractionallySizedBox(widthFactor: 0.4, child: Container(height: 11, decoration: BoxDecoration(color: C.card, borderRadius: BorderRadius.circular(6)))),
              ]),
            ),
          ]),
        ),
    ]));

// ---------- Search ----------

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final input = TextEditingController();
  final focus = FocusNode();
  final scroll = ScrollController();
  CatalogSearch? cat;
  int tab = 0; // 0 all, 1 books, 2 series, 3 authors
  String? open;
  List<CatBook> _held = const []; // the order on screen, kept still while a book is open
  final _extra = <String, List<Item>>{};
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    input.addListener(() => setState(() {}));
    // Start fetching your TorBox list as soon as Search opens, so it's ready by the time you search.
    if (Store.apiKey.isNotEmpty) TorBox.files(Store.apiKey).catchError((_) => <TbFile>[]);
  }

  @override
  void dispose() {
    cat?.dispose();
    input.dispose();
    focus.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _go([String? text]) {
    if (text != null) input.text = text;
    final q = input.text.trim();
    focus.unfocus();
    if (q.isEmpty || linkKind(q) != null) return;
    Store.addSearch(q);
    cat?.dispose();
    final gen = ++_gen;
    setState(() {
      open = null;
      _held = const [];
      tab = 0;
      _extra.clear();
      cat = CatalogSearch(q)..addListener(() {
          if (mounted && gen == _gen) setState(() {});
        });
    });
    if (scroll.hasClients) scroll.jumpTo(0);
    void extra(String name, Future<List<Item>> f) => f.timeout(const Duration(seconds: 15)).then((l) {
          if (mounted && gen == _gen && l.isNotEmpty) setState(() => _extra[name] = l);
        }).catchError((_) {});
    if (Store.apiKey.isNotEmpty) extra('In your TorBox', _torbox(q));
    extra('Free ebooks', Gutenberg.search(q).then((l) => l.map(Item.e).toList()));
    extra('Free audiobooks', IA.search(q).then((l) => l.map(Item.a).toList()));
  }

  void _clear() {
    cat?.dispose();
    _gen++;
    setState(() {
      cat = null;
      open = null;
      input.clear();
    });
    focus.requestFocus();
  }

  static Future<List<Item>> _torbox(String q) async {
    final seen = <String>{};
    final out = <Item>[];
    for (final f in await TorBox.files(Store.apiKey)) {
      if (!(TorBox.matches(q, f.name) || TorBox.matches(q, f.downloadName))) continue;
      if (isAudio(f.name)) {
        final id = 'tbx:${f.kind}:${f.downloadId}';
        if (seen.add(id)) out.add(Item.a(Store.named(Book(id, f.downloadName, 'In your TorBox'))));
      } else {
        out.add(Item.e(Ebook(f.fileId + 1500000000, f.name.replaceAll(RegExp(r'\.[^.]+$'), ''), 'In your TorBox', '', 'tbx:${f.kind}:${f.downloadId}:${f.fileId}')));
      }
    }
    return out;
  }

  List<Item> _mine(String q, int mode) => [
        if (mode != 2)
          for (final e in Store.ebooks())
            if (TorBox.matches(q, '${e.title} ${e.author}')) Item.e(e),
        if (mode != 1)
          for (final b in Store.library())
            if (TorBox.matches(q, '${b.title} ${b.author}')) Item.a(b),
      ];

  /// The books to show. While one is open the ones already on screen stay where they are and new ones go below.
  List<CatBook> _rows(int mode) {
    final now = cat!.of(mode);
    if (open == null) return _held = now;
    final have = {for (final b in _held) b.key};
    return _held = [..._held, ...now.where((b) => !have.contains(b.key))];
  }

  void _files() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => FilesPage(input.text.trim(), audio: Store.searchIn == 2)));

  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: TextField(
            controller: input,
            focusNode: focus,
            textInputAction: TextInputAction.search,
            autocorrect: false,
            onSubmitted: (_) => _go(),
            decoration: InputDecoration(
              hintText: 'Title, author, series or a link',
              prefixIcon: const Icon(Icons.search, color: C.muted),
              suffixIcon: input.text.isEmpty ? null : IconButton(tooltip: 'Clear', icon: const Icon(Icons.close, color: C.muted), onPressed: _clear),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Segments(const ['Both', 'Ebooks', 'Audiobooks'], Store.searchIn, (i) => setState(() {
                Store.searchIn = i;
                open = null;
              }), icons: const [Icons.auto_stories, Icons.menu_book, Icons.headphones]),
        ),
        const SizedBox(height: 10),
        if (cat != null && cat!.pending > 0) const LinearProgressIndicator(minHeight: 2, backgroundColor: Colors.transparent) else const SizedBox(height: 2),
        Expanded(child: linkKind(input.text) != null ? _pasted() : (cat == null ? _start() : _results())),
      ]);

  Widget _start() {
    final recent = Store.recentSearches();
    return ListView(padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom), keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, children: [
      if (recent.isNotEmpty) ...[
        sectionTitle('Recent searches', action: 'Clear', onAction: () => setState(Store.clearSearches)),
        chipRow([for (final q in recent) pickChip(q.length > 28 ? '${q.substring(0, 27)}\u2026' : q, false, () => _go(q), icon: Icons.history)]),
      ],
      sectionTitle('Browse'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: LayoutBuilder(builder: (context, box) {
          final w = (box.maxWidth - 12) / 2;
          return Wrap(spacing: 12, runSpacing: 12, children: [for (final g in browseGenres) SizedBox(width: w, child: _GenreTile(g))]);
        }),
      ),
    ]);
  }

  /// Something typed that is really a link: say what it is and offer to use it.
  Widget _pasted() => ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        LinkCard(input.text, onDone: _clear),
        const Padding(
            padding: EdgeInsets.fromLTRB(20, 14, 20, 0), child: Text('Only add books you have the right to.', textAlign: TextAlign.center, style: TextStyle(color: C.muted, fontSize: 12.5))),
      ]);

  Widget _results() {
    final c = cat!;
    final mode = Store.searchIn;
    final books = _rows(mode);
    final series = c.series, authors = c.authors;
    final mine = _mine(c.q, mode);
    final busy = c.pending > 0;
    void toggle(CatBook b) => setState(() => open = open == b.key ? null : b.key);
    Widget row(CatBook b) => BookRow(b, key: ValueKey(b.key), mode: mode, open: open == b.key, onToggle: () => toggle(b));

    final sorted = sortResults(c.q, books, series);
    final rows = <Widget Function()>[
      () => Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 8),
            child: chipRow([
              pickChip('Best results', tab == 0, () => setState(() => tab = 0)),
              pickChip('Books (${books.length})', tab == 1, () => setState(() => tab = 1)),
              // An empty tab is only worth showing while something may still turn up in it.
              if (series.isNotEmpty || tab == 2) pickChip('Series (${series.length})', tab == 2, () => setState(() => tab = 2)),
              if (authors.isNotEmpty || tab == 3) pickChip('Authors (${authors.length})', tab == 3, () => setState(() => tab = 3)),
            ]),
          ),
    ];
    void none() {
      if (busy) {
        rows.add(() => Padding(padding: const EdgeInsets.only(top: 10), child: _bookSkeletons()));
      } else {
        rows.add(() => EmptyNote(Icons.search_off, 'No book by that name',
            c.failed.length >= 2 ? "The book catalogs didn't answer. Check your connection and try again." : "The catalogs don't know it. You can still look for files with that name.",
            action: PillButton('Find files by title', primary: true, icon: Icons.travel_explore, onTap: _files)));
      }
    }

    if (tab == 0) {
      final top = sorted.top;
      if (top == null) {
        none();
        if (mine.isNotEmpty) {
          rows.add(() => sectionTitle('In your library'));
          rows.add(() => coverRow(context, mine.take(12).toList(), note: readLabel, mark: false));
        }
      } else {
        rows.add(() => TopMatch(top, key: ValueKey('top${top.key}'), mode: mode, open: open == top.key, onToggle: () => toggle(top)));
        final s = sorted.series;
        if (s != null) rows.add(() => SeriesCard(s, key: ValueKey('s${s.name}'), current: top));
        if (sorted.more.isNotEmpty) {
          rows.add(() => sectionTitle('Also matching'));
          for (final b in sorted.more.take(4)) {
            rows.add(() => row(b));
          }
        }
        if (books.length > 1) {
          rows.add(() => Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 0), child: PillButton('All ${books.length} books', onTap: () => setState(() => tab = 1))));
        }
        final others = mine.where((i) => titleKey(i.title) != titleKey(top.title)).toList();
        if (others.isNotEmpty) {
          rows.add(() => sectionTitle('In your library'));
          rows.add(() => coverRow(context, others.take(12).toList(), note: readLabel, mark: false));
        }
        if (authors.isNotEmpty) {
          rows.add(() => sectionTitle(authors.length == 1 ? 'Author' : 'Authors', action: authors.length > 2 ? 'See all' : null, onAction: () => setState(() => tab = 3)));
          rows.add(() => _authorGrid(context, authors.take(2).toList()));
        }
      }
      for (final name in const ['In your TorBox', 'Free ebooks', 'Free audiobooks']) {
        // Only ones that really are what was typed.
        final l = _extra[name]?.where((i) => (mode == 0 || isAudiobook(i) == (mode == 2)) && TorBox.matches(c.q, '${i.title} ${i.author}')).toList() ?? const <Item>[];
        if (l.isEmpty) continue;
        rows.add(() => sectionTitle(name));
        rows.add(() => coverRow(context, l.take(20).toList()));
      }
      if (top != null) {
        rows.add(() => Padding(
              padding: const EdgeInsets.fromLTRB(16, 26, 16, 0),
              child: Column(children: [
                const Text("Not what you're after?", style: TextStyle(color: C.muted)),
                const SizedBox(height: 10),
                PillButton('Find files by title', icon: Icons.travel_explore, onTap: _files),
              ]),
            ));
      }
      if (c.failed.isNotEmpty && books.isNotEmpty) {
        rows.add(() => Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Text("${c.failed.join(' and ')} didn't answer this time.", textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 13))));
      }
    } else if (tab == 1) {
      if (books.isEmpty) none();
      for (final b in books) {
        rows.add(() => row(b));
      }
    } else if (tab == 2) {
      if (series.isEmpty) rows.add(() => EmptyNote(Icons.collections_bookmark_outlined, busy ? 'Looking up series\u2026' : 'No series found', busy ? 'This can take a few seconds.' : 'These books don\'t say they belong to one.'));
      for (final s in series.take(40)) {
        rows.add(() => _SeriesTile(s));
      }
    } else {
      if (authors.isEmpty) rows.add(() => EmptyNote(Icons.person_outline, busy ? 'Looking up authors\u2026' : 'No authors found', ''));
      rows.add(() => _authorGrid(context, authors.take(24).toList()));
    }
    return ListView.builder(
        controller: scroll,
        padding: EdgeInsets.only(bottom: 28 + MediaQuery.paddingOf(context).bottom),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemCount: rows.length,
        itemBuilder: (_, k) => rows[k]());
  }
}

/// Results sorted into what to show first: the one book that was most likely meant, its series, and a few others that
/// really fit. Study guides, other languages, box sets and unrelated books are left for the full list.
({CatBook? top, CatSeries? series, List<CatBook> more}) sortResults(String q, List<CatBook> books, List<CatSeries> all) {
  final top = books.firstOrNull;
  if (top == null) return (top: null, series: null, more: const []);
  final s = all.where((s) => s.books.length > 1 && s.books.any((b) => b.key == top.key)).firstOrNull;
  final inSeries = {for (final b in s?.books ?? const <CatBook>[]) b.key};
  final more = [
    for (final b in books.skip(1))
      if (!inSeries.contains(b.key) && b.english && !isAboutBook(b.title) && !isBoxSet(b.title) && b.kind.isEmpty && fit(b, q) >= 0.85) b,
  ];
  return (top: top, series: s, more: more);
}

/// The copy of a catalog book that's in your library, if any.
Work? ownedWork(CatBook b, [List<Work>? works]) {
  final k = titleKey(b.title);
  return (works ?? shelfWorks(0)).where((w) => titleKey(w.title) == k && sameWriter(w.author, b.author)).firstOrNull;
}

/// The best match, big: what it is, whether you have it, and one button to get it.
class TopMatch extends StatelessWidget {
  final CatBook b;
  final int mode;
  final bool open;
  final VoidCallback onToggle;
  const TopMatch(this.b, {super.key, required this.mode, required this.open, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    final shown = mode == 2 && b.audio != null ? b.audio! : b.e;
    final item = Item.e(shown.copyWith(cover: ownCover(b.title, b.author, shown.cover)));
    final mine = ownedWork(b);
    final facts = [if (b.year > 0) '${b.year}', if (b.pages > 0 && mode != 2) 'about ${b.pages} pages'].join('  \u00b7  ');
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 2, 12, 12),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0x4434D399)),
        gradient: const LinearGradient(colors: [Color(0xFF12291F), Color(0xFF10141B), Color(0xFF131A2A)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              GestureDetector(
                onTap: () => openItem(context, item),
                onLongPress: () => bookMenu(context, item),
                child: DecoratedBox(
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), boxShadow: const [BoxShadow(color: Color(0x88000000), blurRadius: 18, offset: Offset(0, 8))]),
                    child: coverWithCheck(item, width: 112, height: 168, mark: true)),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('BEST MATCH', style: TextStyle(color: C.accent, fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1.4)),
                  const SizedBox(height: 6),
                  Text(b.title, maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 21, height: 1.18, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
                  if (b.author.isNotEmpty)
                    GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => openAuthor(context, mainAuthor(b.author)),
                        child: Padding(padding: const EdgeInsets.only(top: 5), child: Text(b.author, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 14.5)))),
                  if (facts.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 3), child: Text(facts, style: const TextStyle(color: C.muted, fontSize: 13))),
                  const SizedBox(height: 10),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    if (b.series.isNotEmpty) tag(b.number != null ? '${b.series}  #${b.number}' : b.series, bg: const Color(0xFF16243A), fg: C.blue),
                    if (b.kind.isNotEmpty) tag(b.kind, bg: const Color(0xFF3B2F14), fg: C.amber, icon: Icons.brush_outlined),
                    if (markOf(item).finished) tag('Finished', bg: const Color(0xFF3B2F14), fg: C.amber, icon: Icons.done_all),
                    if (mine != null) tag(mine.both ? 'You have both' : (mine.e != null ? 'You have the ebook' : 'You have the audiobook'), bg: C.accentDim, fg: C.accent, icon: Icons.check),
                  ]),
                ]),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Row(children: [
              if (mine?.e != null && mode != 2) ...[
                Expanded(child: PillButton('Read', primary: true, icon: Icons.menu_book, onTap: () => resumeWork(context, Item.e(mine!.e!)))),
                const SizedBox(width: 8),
              ],
              if (mine?.b != null && mode != 1) ...[
                Expanded(child: PillButton('Listen', primary: mine?.e == null || mode == 2, icon: Icons.headphones, onTap: () => resumeWork(context, Item.a(mine!.b!)))),
                const SizedBox(width: 8),
              ],
              if (!(mine?.both ?? false) || open)
                Expanded(child: PillButton(open ? 'Hide copies' : (mine == null ? 'Get this book' : 'Get'), primary: mine == null && !open, icon: open ? Icons.expand_less : Icons.download, onTap: onToggle))
              else
                IconBox(Icons.download, tip: 'Get another copy', onTap: onToggle),
            ]),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: open ? _Opened(b, mode) : const SizedBox(width: double.infinity),
          ),
        ]),
      ),
    );
  }
}

/// A series as one card: its books in reading order in a row you swipe, with the ones you have marked.
class SeriesCard extends StatelessWidget {
  final CatSeries s;
  final CatBook? current;
  const SeriesCard(this.s, {super.key, this.current});

  @override
  Widget build(BuildContext context) {
    final works = shelfWorks(0);
    final books = s.books.toList();
    if (books.every((b) => b.number != null)) books.sort((a, b) => a.number!.compareTo(b.number!));
    final own = {for (final b in books) b.key: ownedWork(b, works)};
    final n = own.values.where((w) => w != null).length;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      padding: const EdgeInsets.fromLTRB(0, 14, 0, 14),
      decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(24), border: Border.all(color: C.stroke)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesPage(s))),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 12, 12),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.3)),
                  const SizedBox(height: 2),
                  Text(['${books.length} books', if (n > 0) 'you have $n'].join('  \u00b7  '), style: const TextStyle(color: C.muted, fontSize: 13)),
                ]),
              ),
              const Icon(Icons.chevron_right, color: C.muted),
            ]),
          ),
        ),
        SizedBox(
          height: 128 + 8 + MediaQuery.textScalerOf(context).scale(34),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: books.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, i) {
              final b = books[i], w = own[b.key];
              return Pressable(
                onTap: () => w != null
                    ? openWork(context, w)
                    : Navigator.of(context).push(MaterialPageRoute(builder: (_) => EbookDetail(b.e, series: s.name, number: b.number?.toDouble()))),
                child: SizedBox(
                  width: 85,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Stack(children: [
                      Container(
                        foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: b.key == current?.key ? Border.all(color: C.accent, width: 2) : null),
                        child: Cover(ownCover(b.title, b.author, b.e.cover), width: 85, height: 128, radius: 10),
                      ),
                      if (b.number != null)
                        Positioned(
                          top: 5,
                          left: 5,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(color: const Color(0xD90A0D12), borderRadius: BorderRadius.circular(7)),
                            child: Text('#${b.number}', textScaler: TextScaler.noScaling, style: const TextStyle(color: C.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
                          ),
                        ),
                      Positioned(top: 5, right: 5, child: MarkDot(() => markOf(Item.e(b.e)), cover: 85)),
                    ]),
                    const SizedBox(height: 6),
                    Text(b.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 12, height: 1.2, fontWeight: FontWeight.w600)),
                  ]),
                ),
              );
            },
          ),
        ),
        if (_hasSources)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: PillButton('Get the whole series', height: 46, icon: Icons.playlist_add, onTap: () => _openWhole(context, s.name, books)),
          ),
      ]),
    );
  }
}

void _openWhole(BuildContext context, String name, List<CatBook> books, {bool ordered = false}) {
  final works = shelfWorks(0);
  openSeriesGet(
      context,
      SeriesGet.of(name, [
        for (final (i, b) in books.indexed)
          if (ownedWork(b, works) case final w)
            (book: b.e, number: (b.number ?? (ordered && books.every((x) => x.number == null) ? i + 1 : null))?.toDouble(), year: b.year, ebook: w?.e != null, audio: w?.b != null),
      ]));
}

void _openPacks(BuildContext context, CatSeries s) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesPacksPage(s)));

/// Packs of a whole series: pick one, then choose which of its books to add.
class SeriesPacksPage extends StatefulWidget {
  final CatSeries s;
  const SeriesPacksPage(this.s, {super.key});
  @override
  State<SeriesPacksPage> createState() => _SeriesPacksPageState();
}

class _SeriesPacksPageState extends State<SeriesPacksPage> {
  late final CatBook first = (widget.s.books.toList()..sort((a, b) => (a.number ?? 99).compareTo(b.number ?? 99))).first;
  late final feed = SourceFeed.cachedFor(first.key, first.e, audioToo: true);

  @override
  Widget build(BuildContext context) => glow(Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(backgroundColor: Colors.transparent),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
          Center(child: coverFan([for (final b in widget.s.books) ownCover(b.title, b.author, b.e.cover)], height: 120)),
          const SizedBox(height: 16),
          Text(widget.s.name, textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
          const SizedBox(height: 6),
          const Text('One download with several books in it. You choose which ones to add.', textAlign: TextAlign.center, style: TextStyle(color: C.muted, height: 1.4)),
          const SizedBox(height: 18),
          CopiesPanel(feed, title: first.title, author: first.author, cover: first.e.cover, series: widget.s.name, number: first.number, packsOnly: true),
        ]),
      ));
}

// ---------- browse by genre ----------

/// Name, Apple Books' genre number, Open Library's subject (the backup), an icon and two colours.
const browseGenres = [
  ('Fantasy', 10044, 'fantasy', Icons.auto_awesome, Color(0xFF7C4DFF), Color(0xFF3B1E8F)),
  ('Science fiction', 10063, 'science_fiction', Icons.rocket_launch, Color(0xFF2E7BFF), Color(0xFF12307A)),
  ('Mystery & thriller', 9032, 'mystery_and_detective_stories', Icons.fingerprint, Color(0xFFE0474C), Color(0xFF6A1420)),
  ('Horror', 10048, 'horror', Icons.nightlight_round, Color(0xFF5A6477), Color(0xFF1D222C)),
  ('Romance', 9003, 'romance', Icons.favorite, Color(0xFFF0568F), Color(0xFF7D1C47)),
  ('Fiction', 9031, 'fiction', Icons.menu_book, Color(0xFF12A594), Color(0xFF0B4A48)),
  ('Kids & teens', 9010, 'young_adult_fiction', Icons.emoji_nature, Color(0xFFF08A24), Color(0xFF7A3B0A)),
  ('Biography', 9008, 'biography', Icons.person, Color(0xFF3FA34D), Color(0xFF17491F)),
  ('Self-improvement', 10119, 'self-help', Icons.trending_up, Color(0xFFD6A21E), Color(0xFF624706)),
  ('History', 9015, 'history', Icons.account_balance, Color(0xFFA9744F), Color(0xFF4A2C18)),
];

class _GenreTile extends StatelessWidget {
  final (String, int, String, IconData, Color, Color) g;
  const _GenreTile(this.g);
  @override
  Widget build(BuildContext context) => Pressable(
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => GenrePage(g.$1, g.$2, g.$3, g.$5))),
        child: Container(
          height: 92,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(20), gradient: LinearGradient(colors: [g.$5, g.$6], begin: Alignment.topLeft, end: Alignment.bottomRight)),
          child: Stack(children: [
            Positioned(right: -10, bottom: -14, child: Transform.rotate(angle: -0.2, child: Icon(g.$4, size: 78, color: const Color(0x3DFFFFFF)))),
            Padding(
                padding: const EdgeInsets.fromLTRB(14, 13, 40, 12),
                child: Text(g.$1, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 16.5, height: 1.15, fontWeight: FontWeight.w800, letterSpacing: -0.3))),
          ]),
        ),
      );
}

/// What's popular in a genre, as a wall of covers.
class GenrePage extends StatefulWidget {
  final String name, subject;
  final int genre;
  final Color color;
  const GenrePage(this.name, this.genre, this.subject, this.color, {super.key});
  @override
  State<GenrePage> createState() => _GenrePageState();
}

class _GenrePageState extends State<GenrePage> {
  late Future<List<Ebook>> books = _load();
  Future<List<Ebook>> _load() async =>
      (await appleFirst(() => AppleBooks.chart(genre: widget.genre), () => OL.subject(widget.subject))).where(englishEdition).toList();

  @override
  Widget build(BuildContext context) => Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(backgroundColor: overPicture),
        body: FutureBuilder<List<Ebook>>(
          future: books,
          builder: (context, s) {
            final l = s.data;
            return CustomScrollView(slivers: [
              SliverToBoxAdapter(
                child: Container(
                  padding: EdgeInsets.fromLTRB(16, MediaQuery.paddingOf(context).top + kToolbarHeight, 16, 18),
                  decoration: BoxDecoration(gradient: LinearGradient(colors: [widget.color.withValues(alpha: 0.45), C.bg.withValues(alpha: 0)], begin: Alignment.topCenter, end: Alignment.bottomCenter)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(widget.name, style: const TextStyle(color: C.text, fontSize: 32, fontWeight: FontWeight.w800, letterSpacing: -1)),
                    const Text('Popular right now', style: TextStyle(color: C.muted, fontSize: 15)),
                  ]),
                ),
              ),
              if (s.connectionState != ConnectionState.done)
                const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())))
              else if (l == null || l.isEmpty)
                SliverToBoxAdapter(
                    child: EmptyNote(Icons.cloud_off_outlined, "Couldn't load this", 'Check your connection and try again.',
                        action: PillButton('Try again', icon: Icons.refresh, onTap: () => setState(() => books = _load()))))
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
                  sliver: SliverLayoutBuilder(builder: (context, box) {
                    final n = (box.crossAxisExtent / 125).floor().clamp(2, 6).toInt();
                    final w = (box.crossAxisExtent - 12 * (n - 1)) / n;
                    return SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: n, crossAxisSpacing: 12, mainAxisSpacing: 16, mainAxisExtent: w * 1.5 + 60),
                      itemCount: l.length,
                      itemBuilder: (context, i) => gridCover(context, Item.e(l[i]), w),
                    );
                  }),
                ),
            ]);
          },
        ),
      );
}

/// A stack of covers fanned out, the way books sit in a hand.
Widget coverFan(List<String> covers, {double height = 84, bool audio = false}) {
  final l = covers.take(3).toList();
  while (l.length < 3) {
    l.add('');
  }
  final w = height * 0.68;
  Widget at(int i, double x, double turn) => Transform.translate(offset: Offset(x, turn == 0 ? 0 : height * 0.05), child: Transform.rotate(angle: turn, child: Cover(l[i], width: w, height: height, radius: 8)));
  return SizedBox(
    height: height * 1.16,
    width: w * 2.1,
    child: Stack(alignment: Alignment.center, children: [at(2, w * 0.45, 0.16), at(1, -w * 0.45, -0.16), at(0, 0, 0)]),
  );
}

class _SeriesTile extends StatelessWidget {
  final CatSeries s;
  const _SeriesTile(this.s);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        child: Pressable(
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesPage(s))),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.stroke)),
            child: Row(children: [
              coverFan([for (final b in s.books) ownCover(b.title, b.author, b.e.cover)], height: 68),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 16, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text([if (s.author.isNotEmpty) s.author, '${s.books.length} ${s.books.length == 1 ? 'book' : 'books'} here'].join('  \u00b7  '),
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
                ]),
              ),
              const Icon(Icons.chevron_right, color: C.muted),
            ]),
          ),
        ),
      );
}

Widget authorFace(String name, String photo, double size) {
  final letters = name.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).map((w) => w[0].toUpperCase()).toList();
  final initials = letters.isEmpty ? '?' : (letters.length == 1 ? letters.first : letters.first + letters.last);
  final plain = Container(
    color: C.card,
    alignment: Alignment.center,
    child: Text(initials, style: TextStyle(color: C.accent, fontSize: size * 0.34, fontWeight: FontWeight.w700)),
  );
  return ClipOval(
    child: SizedBox(
      width: size,
      height: size,
      child: photo.isEmpty
          ? plain
          : Image.network(photo, fit: BoxFit.cover, alignment: Alignment.topCenter, errorBuilder: (_, __, ___) => plain, loadingBuilder: (_, child, p) => p == null ? child : plain),
    ),
  );
}

Widget _authorGrid(BuildContext context, List<CatAuthor> authors) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth - 10) / 2;
        return Wrap(spacing: 10, runSpacing: 10, children: [
          for (final a in authors)
            SizedBox(
              width: w,
              child: Pressable(
                onTap: () => openAuthor(context, a.name, key: a.key),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: C.stroke)),
                  child: Row(children: [
                    authorFace(a.name, a.photo, 44),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(a.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14, height: 1.2, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text(a.works > 0 ? '${a.works} works' : '${a.here} ${a.here == 1 ? 'book' : 'books'} here', style: const TextStyle(color: C.muted, fontSize: 12.5)),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
        ]);
      }),
    );

void openAuthor(BuildContext context, String name, {String key = ''}) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => AuthorPage(name, authorKey: key.isNotEmpty ? key : (authorKeys[name.toLowerCase()] ?? ''))));

// ---------- a series ----------

class SeriesPage extends StatefulWidget {
  final CatSeries s;
  const SeriesPage(this.s, {super.key});
  @override
  State<SeriesPage> createState() => _SeriesPageState();
}

class _SeriesPageState extends State<SeriesPage> {
  late List<CatBook> books = widget.s.books;
  bool busy = true, ordered = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    SeriesInfo? info;
    try {
      info = await Series.of(widget.s.books.first.title, widget.s.author).timeout(const Duration(seconds: 25));
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      busy = false;
      final i = info;
      if (i == null || i.books.length < widget.s.books.length) {
        books = widget.s.books.toList()..sort((a, b) => (a.number ?? (a.year > 0 ? a.year : 9999)).compareTo(b.number ?? (b.year > 0 ? b.year : 9999)));
        return;
      }
      ordered = true;
      books = [
        for (final x in i.books)
          widget.s.books.where((b) => titleKey(b.title) == titleKey(x.book.title)).firstOrNull ?? CatBook(x.book, year: x.year < 9999 ? x.year : 0, series: i.name),
      ];
    });
  }

  @override
  Widget build(BuildContext context) => glow(Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(backgroundColor: Colors.transparent),
        body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
          Center(child: coverFan([for (final b in books) ownCover(b.title, b.author, b.e.cover)], height: 130)),
          const SizedBox(height: 18),
          Text(widget.s.name, textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
          if (widget.s.author.isNotEmpty)
            TextButton(onPressed: () => openAuthor(context, widget.s.author), child: Text(widget.s.author, style: const TextStyle(fontSize: 15))),
          Text(busy ? 'Finding the reading order\u2026' : '${books.length} books${ordered ? ' in reading order' : ''}', textAlign: TextAlign.center, style: const TextStyle(color: C.muted)),
          const SizedBox(height: 18),
          if (!busy && _hasSources && books.length > 1)
            Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 14), child: Row(children: [
              Expanded(child: PillButton('Get the whole series', primary: true, icon: Icons.playlist_add, onTap: () => _openWhole(context, widget.s.name, books, ordered: ordered))),
              const SizedBox(width: 8),
              IconBox(Icons.library_books_outlined, tip: 'Series packs', onTap: () => _openPacks(context, CatSeries(widget.s.name, widget.s.author, books))),
            ])),
          BookRows(books, numbered: ordered, mode: Store.searchIn),
        ]),
      ));
}

// ---------- an author ----------

class AuthorPage extends StatefulWidget {
  final String name, authorKey;
  const AuthorPage(this.name, {super.key, this.authorKey = ''});
  @override
  State<AuthorPage> createState() => _AuthorPageState();
}

class _AuthorPageState extends State<AuthorPage> {
  late final Future<List<CatBook>> books = booksBy(widget.name);
  int sort = 0; // 0 best known, 1 newest, 2 title
  int show = 20;

  @override
  Widget build(BuildContext context) => glow(Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(backgroundColor: Colors.transparent),
        body: FutureBuilder<List<CatBook>>(
          future: books,
          builder: (context, s) {
            final all = s.data?.toList();
            if (sort == 1) all?.sort((a, b) => b.year.compareTo(a.year));
            if (sort == 2) all?.sort((a, b) => titleKey(a.title).compareTo(titleKey(b.title)));
            return ListView(padding: const EdgeInsets.only(bottom: 32), children: [
              Center(child: authorFace(widget.name, CatAuthor(widget.name, key: widget.authorKey).photo, 104)),
              const SizedBox(height: 14),
              Text(widget.name, textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
              const SizedBox(height: 4),
              Text(all == null ? 'Finding their books\u2026' : '${all.length} ${all.length == 1 ? 'book' : 'books'}', textAlign: TextAlign.center, style: const TextStyle(color: C.muted)),
              const SizedBox(height: 18),
              if (all == null)
                _bookSkeletons()
              else if (all.isEmpty)
                const EmptyNote(Icons.menu_book_outlined, 'No books found', "The book catalogs didn't return anything for this author.")
              else ...[
                Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14), child: Segments(const ['Best known', 'Newest', 'Title'], sort, (i) => setState(() => sort = i))),
                BookRows(all.take(show).toList(), mode: Store.searchIn),
                if (all.length > show) Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: PillButton('Show more (${all.length - show} remaining)', onTap: () => setState(() => show += 30))),
              ],
            ]);
          },
        ),
      ));
}

// ---------- files by title ----------

/// Skips the book catalogs and looks for files with these words in their name, for books the catalogs don't know.
class FilesPage extends StatefulWidget {
  final String query;
  final bool audio;
  const FilesPage(this.query, {super.key, this.audio = false});
  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  late final input = TextEditingController(text: widget.query);
  late int kind = widget.audio ? 1 : 0;
  final _found = <String, List<(Addon, Ebook)>>{};
  final _failed = <String>{};
  String asked = '';
  int pending = 0, _gen = 0;
  String? opening;

  @override
  void initState() {
    super.initState();
    if (widget.query.isNotEmpty) _go();
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void _go() {
    final q = input.text.trim();
    if (q.isEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final gen = ++_gen;
    final addons = Addons.enabled().where((a) => a.search).toList();
    setState(() {
      asked = q;
      _found.clear();
      _failed.clear();
      pending = addons.length * 2;
    });
    for (final type in const ['ebook', 'audiobook']) {
      for (final a in addons) {
        Addons.searchType(a, type, q).then((l) {
          if (gen != _gen) return;
          (_found[type] ??= []).addAll([for (final x in l) (a, x.$2)]);
        }).catchError((_) {
          if (gen == _gen) _failed.add(a.name);
        }).whenComplete(() {
          if (mounted && gen == _gen) setState(() => pending--);
        });
      }
    }
  }

  Future<void> _open(Addon a, Ebook e) async {
    final id = sourceIdFor(a, e);
    if (!id.startsWith('r_')) return openItem(context, Item.e(e)); // an addon with book pages of its own
    setState(() => opening = e.url);
    var ranked = <RankedSource>[];
    try {
      final l = <AddonSource>[];
      await for (final x in Addons.sources(a, kind == 1 ? 'audiobook' : 'ebook', id, e.title, '').timeout(const Duration(seconds: 25))) {
        l.addAll(x);
      }
      var cached = <String>{};
      final hashes = {for (final s in l) if (s.infoHash.isNotEmpty) s.infoHash};
      if (Store.apiKey.isNotEmpty && hashes.isNotEmpty) {
        try {
          cached = (await TorBox.cached(Store.apiKey, hashes).timeout(const Duration(seconds: 8))).toSet();
        } catch (_) {}
      }
      final (good, slow) = rankWith(l, cached, const {});
      ranked = [...good, ...slow];
    } catch (_) {}
    if (!mounted) return;
    setState(() => opening = null);
    if (ranked.isEmpty) return toast(context, "Couldn't open that file's details. Search again and retry.");
    await showSourceSheet(context, ranked.first, Meta.clean(e.title), '', '', kind == 1);
  }

  @override
  Widget build(BuildContext context) {
    final l = _found[kind == 1 ? 'audiobook' : 'ebook'] ?? const <(Addon, Ebook)>[];
    final none = !Addons.enabled().any((a) => a.search);
    return Scaffold(
      appBar: AppBar(title: const Text('Find files by title')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: TextField(
            controller: input,
            textInputAction: TextInputAction.search,
            autocorrect: false,
            onSubmitted: (_) => _go(),
            decoration: InputDecoration(
                hintText: 'Words in the file name', prefixIcon: const Icon(Icons.travel_explore, color: C.muted), suffixIcon: IconButton(tooltip: 'Search', icon: const Icon(Icons.arrow_forward, color: C.accent), onPressed: _go)),
          ),
        ),
        Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Segments(['Ebooks  ${_found['ebook']?.length ?? 0}', 'Audiobooks  ${_found['audiobook']?.length ?? 0}'], kind, (i) => setState(() => kind = i), icons: const [Icons.menu_book, Icons.headphones])),
        if (pending > 0) const LinearProgressIndicator(minHeight: 2, backgroundColor: Colors.transparent) else const SizedBox(height: 2),
        Expanded(
          child: none
              ? const EmptyNote(Icons.extension_outlined, 'No addon can search', 'Add an addon with search from the menu, under Addons.')
              : l.isEmpty
                  ? EmptyNote(pending > 0 ? Icons.hourglass_top : Icons.search_off, pending > 0 ? 'Asking your sources\u2026' : (asked.isEmpty ? 'Search for a file' : 'Nothing found'),
                      pending > 0
                          ? 'This can take up to half a minute.'
                          : _failed.isNotEmpty
                              ? "${_failed.join(', ')} didn't answer. Is your PC on?"
                              : 'These results come straight from your sources, so names can be messy.')
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 28),
                      itemCount: l.length,
                      itemBuilder: (_, i) {
                        final (a, e) = l[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Material(
                            color: C.panel,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: C.stroke)),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: opening == null ? () => _open(a, e) : null,
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Row(children: [
                                  coverWithCheck(Item.e(e), width: 42, height: 62, radius: 7, mark: true),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                      Text(e.title, style: const TextStyle(color: C.text, fontSize: 14.5, height: 1.3, fontWeight: FontWeight.w600)),
                                      if (e.author.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(e.author, style: const TextStyle(color: C.muted, fontSize: 13))),
                                    ]),
                                  ),
                                  const SizedBox(width: 8),
                                  opening == e.url
                                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                                      : const Icon(Icons.chevron_right, color: C.muted),
                                ]),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ]),
    );
  }
}
