import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'data.dart';
import 'importer.dart';
import 'player.dart';
import 'reader.dart';
import 'screens.dart';
import 'ui.dart';

// ---------- Search ----------

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  static String lastQuery = '';
  static List<(String, List<Item>)>? lastResults;
  final input = TextEditingController(text: lastQuery);
  String status = 'Searches every book in Open Library, your TorBox, and the free libraries.';
  bool busy = false;

  Future<void> _go() async {
    final q = input.text.trim();
    FocusScope.of(context).unfocus();
    if (q.isEmpty) return;
    lastQuery = q;
    setState(() {
      busy = true;
      status = 'Searching…';
    });
    final failed = <String>[];
    Future<List<Item>> safe(String name, Future<List<Item>> f) =>
        f.timeout(const Duration(seconds: 25)).catchError((_) {
          failed.add(name);
          return <Item>[];
        });
    Future<List<Item>> torbox() async {
      if (Store.apiKey.isEmpty) return [];
      final files = await TorBox.files(Store.apiKey);
      final seen = <String>{};
      final out = <Item>[];
      for (final f in files) {
        if (!(TorBox.matches(q, f.name) || TorBox.matches(q, f.downloadName))) continue;
        if (isAudio(f.name)) {
          final id = 'tbx:${f.kind}:${f.downloadId}';
          if (seen.add(id)) out.add(Item.a(Book(id, f.downloadName, 'In your TorBox')));
        } else {
          out.add(Item.e(Ebook(f.fileId + 1500000000, f.name.replaceAll(RegExp(r'\.[^.]+$'), ''), 'In your TorBox', '',
              'tbx:${f.kind}:${f.downloadId}:${f.fileId}')));
        }
      }
      return out;
    }

    final r = await Future.wait([
      safe('TorBox', torbox()),
      safe('Open Library', OL.search(q).then((l) => l.map(Item.e).toList())),
      safe('LibriVox', IA.search(q).then((l) => l.map(Item.a).toList())),
      safe('Project Gutenberg', Gutenberg.search(q).then((l) => l.map(Item.e).toList())),
    ]);
    lastResults = [('In your TorBox', r[0]), ('Books', r[1]), ('Free audiobooks', r[2]), ('Free ebooks', r[3])];
    if (mounted) {
      setState(() {
        busy = false;
        final n = r.fold<int>(0, (n, l) => n + l.length);
        status = '$n results' + (failed.isEmpty ? '' : '  ·  ${failed.join(', ')} didn\'t answer');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final res = lastResults;
    return ListView(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: input,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _go(),
              decoration: const InputDecoration(hintText: 'Search audiobooks and ebooks'),
            ),
          ),
          const SizedBox(width: 8),
          PillButton('Go', primary: true, onTap: _go),
        ]),
      ),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(status, style: const TextStyle(color: C.muted, fontSize: 13))),
      if (busy) const LinearProgressIndicator(),
      if (res != null)
        for (final (title, items) in res)
          if (items.isNotEmpty) ...[
            sectionTitle(title),
            for (final i in items) listEntry(context, i, i.author.isEmpty ? (i.audio != null ? 'Audiobook' : 'Ebook') : i.author),
          ],
    ]);
  }
}

// ---------- Library ----------

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key});

  String _ebookLabel(Ebook e) => '${(Store.progress(e.id) * 100).round()}% read${e.author.isNotEmpty ? '  ·  ${e.author}' : ''}';

  String _audioLabel(Book b) {
    final pr = Store.audioProgress(b.id);
    if (pr == null) return b.author;
    final total = Store.chapterCount(b.id);
    return 'Chapter ${pr.chapter + 1}${total > 0 ? ' of $total' : ''}  ·  ${fmtMs(pr.positionMs)}';
  }

  @override
  Widget build(BuildContext context) {
    final ebooks = Store.ebooks();
    final local = ebooks.where((e) => e.isLocal).toList()..sort((a, b) => Store.lastRead(b.id).compareTo(Store.lastRead(a.id)));
    final online = ebooks.where((e) => !e.isLocal).toList();
    final audio = Store.library();
    final recent = recentItems().take(15).toList();
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 0),
        child: Row(children: [
          const Expanded(child: Text('Your Library', style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold))),
          PillButton('+ Add books', onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddBooksScreen()))),
        ]),
      ),
      if (recent.isNotEmpty) ...[sectionTitle('Recently read'), coverRow(context, recent, note: readLabel)],
      sectionTitle('On this device'),
      if (local.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Text('No books on this phone yet. Tap + Add books to import your own files.', style: TextStyle(color: C.muted)),
        ),
      for (final e in local) listEntry(context, Item.e(e), _ebookLabel(e)),
      if (online.isNotEmpty || audio.isNotEmpty) ...[
        sectionTitle('Saved, not downloaded'),
        for (final e in online) listEntry(context, Item.e(e), _ebookLabel(e)),
        for (final b in audio) listEntry(context, Item.a(b), _audioLabel(b)),
      ],
    ]);
  }
}

// ---------- Add books ----------

class AddBooksScreen extends StatefulWidget {
  const AddBooksScreen({super.key});
  @override
  State<AddBooksScreen> createState() => _AddBooksScreenState();
}

class _AddBooksScreenState extends State<AddBooksScreen> {
  final fileLink = TextEditingController();
  final torLink = TextEditingController();

  Future<void> _import() async {
    final f = await openFile();
    if (f == null || !mounted) return;
    await addAndOpen(context, () async => Importer.importBytes(await f.readAsBytes(), f.name), 'Importing…');
  }

  Future<void> _download() async {
    final url = fileLink.text.trim();
    if (!url.startsWith('http')) {
      toast(context, 'Paste a link that starts with http');
      return;
    }
    await addAndOpen(context, () async {
      final dir = await Directory.systemTemp.createTemp('dl');
      try {
        final name = Uri.decodeComponent(url.split('?').first.split('/').last);
        final f = File(p.join(dir.path, name.isEmpty ? 'book' : name.replaceAll('/', '_')));
        await Net.download(url, f);
        return await Importer.importFile(f.path);
      } finally {
        dir.delete(recursive: true);
      }
    }, 'Downloading…');
  }

  Future<void> _sendToTorBox() async {
    final link = torLink.text.trim();
    if (Store.apiKey.isEmpty) {
      toast(context, 'Save your TorBox key in Settings first');
      return;
    }
    if (link.isEmpty) return;
    toast(context, 'Sending to TorBox…');
    try {
      if (link.startsWith('magnet:')) {
        await TorBox.addMagnet(Store.apiKey, link);
      } else {
        final name = link.split('/').last.split('?').first.replaceAll('.torrent', '');
        await TorBox.addTorrentFile(Store.apiKey, await Net.bytes(link), name.isEmpty ? 'link' : name);
      }
      if (mounted) toast(context, 'Sent. It will show under Downloading now on Home.');
      torLink.clear();
      refreshApp();
    } catch (x) {
      if (mounted) toast(context, 'TorBox: ${x.toString().replaceFirst('Exception: ', '')}');
    }
  }

  @override
  Widget build(BuildContext context) {
    const h = TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold);
    const m = TextStyle(color: C.muted, fontSize: 14);
    return Scaffold(
      appBar: AppBar(title: const Text('Add books')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Import from this phone', style: h),
        const Text('Pick an EPUB, PDF, CBZ, TXT or HTML file you own.', style: m),
        const SizedBox(height: 8),
        PillButton('Import book', primary: true, onTap: _import),
        const SizedBox(height: 28),
        const Text('Download from a link', style: h),
        const Text('Paste a direct link to a PDF, EPUB, CBZ, TXT or HTML file.', style: m),
        TextField(controller: fileLink, decoration: const InputDecoration(hintText: 'https://.../book.pdf')),
        const SizedBox(height: 8),
        PillButton('Download and import', primary: true, onTap: _download),
        const SizedBox(height: 28),
        const Text('Send a link to TorBox', style: h),
        const Text('Paste a magnet or .torrent link you have. It downloads in your TorBox account and shows up on Home.', style: m),
        TextField(controller: torLink, decoration: const InputDecoration(hintText: 'magnet:?xt=... or https://...torrent')),
        const SizedBox(height: 8),
        PillButton('Send to TorBox', primary: true, onTap: _sendToTorBox),
      ]),
    );
  }
}

// ---------- Settings ----------

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final keyCtl = TextEditingController(text: Store.apiKey);

  @override
  Widget build(BuildContext context) {
    final hidden = Store.hiddenRows();
    final seen = <String>{};
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('TorBox', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
      const Text('Paste your TorBox API key (torbox.app, Settings, API). It is only stored on this phone.', style: TextStyle(color: C.muted)),
      TextField(controller: keyCtl, obscureText: true, decoration: const InputDecoration(hintText: 'API key')),
      const SizedBox(height: 8),
      PillButton('Save', primary: true, onTap: () {
        Store.apiKey = keyCtl.text.trim();
        FocusScope.of(context).unfocus();
        rowCache.clear();
        toast(context, 'Saved');
        refreshApp();
      }),
      const SizedBox(height: 24),
      const Text('Home screen', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
      const Text('Choose which rows show on Home.', style: TextStyle(color: C.muted)),
      for (final r in homeRows())
        if (seen.add(r.key))
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(r.key == 'e:author:' ? 'Because you read…' : r.title, style: const TextStyle(color: Colors.white)),
            value: !hidden.contains(r.key),
            onChanged: (v) => setState(() => Store.setRowHidden(r.key, !v)),
          ),
    ]);
  }
}

// ---------- book pages ----------

class EbookDetail extends StatefulWidget {
  final Ebook book;
  const EbookDetail(this.book, {super.key});
  @override
  State<EbookDetail> createState() => _EbookDetailState();
}

Widget detailHeader(String cover, String title, String author, String kind) => Column(children: [
      const SizedBox(height: 8),
      Cover(cover, width: 170, height: 245),
      const SizedBox(height: 12),
      Text(title, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
      if (author.isNotEmpty) Text(author, textAlign: TextAlign.center, style: const TextStyle(color: C.muted)),
      Text(kind, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 12)),
    ]);

class _EbookDetailState extends State<EbookDetail> {
  Future<List<TbFile>>? matches;
  Future<String>? about;
  Future<List<Ebook>>? freeCopies;
  Future<List<Book>>? freeAudio;

  Ebook get e => widget.book;

  @override
  void initState() {
    super.initState();
    if (Store.apiKey.isNotEmpty && !e.isLocal && !e.url.startsWith('tbx:')) {
      matches = TorBox.files(Store.apiKey).then((fs) =>
          fs.where((f) => !isAudio(f.name) && (TorBox.matches(e.title, f.name) || TorBox.matches(e.title, f.downloadName))).toList());
    }
    if (e.url.startsWith('ol:')) {
      // A catalog book: look for copies the user can read for free.
      about = OL.description(e.url.substring(3)).catchError((_) => '');
      // Titles differ ("Moby Dick" vs "Moby Dick; or, The Whale"), so a match in either direction counts.
      bool same(String a) => Meta.similar(a, e.title) || Meta.similar(e.title, a);
      final short = e.title.split(RegExp(r'[:;(]')).first.trim();
      freeCopies = OL
          .gutenbergCopies(e.url.substring(3), e.title, e.author)
          .timeout(const Duration(seconds: 25))
          .catchError((_) => <Ebook>[])
          .then((l) async => l.isNotEmpty
              ? l
              : (await Gutenberg.search('$short ${e.author}'.trim()).timeout(const Duration(seconds: 25)).catchError((_) => <Ebook>[]))
                  .where((x) => same(x.title))
                  .take(3)
                  .toList());
      freeAudio = IA
          .search('$short ${e.author}'.trim())
          .then((l) async => l.isNotEmpty ? l : await IA.search(short))
          .then((l) => l.where((x) => same(x.title)).take(3).toList())
          .timeout(const Duration(seconds: 30))
          .catchError((_) => <Book>[]);
    }
  }

  Future<Ebook> _fromTorBox(String kind, int dl, int file, String name) async {
    final bytes = await Net.bytes(TorBox.fileUrl(Store.apiKey, kind, dl, file));
    return Importer.importBytes(bytes, name);
  }

  @override
  Widget build(BuildContext context) {
    final kind = e.isLocal
        ? 'Ebook  ·  on this device'
        : e.url.startsWith('ia:')
            ? 'Scanned book  ·  Internet Archive'
            : e.url.startsWith('tbx:')
                ? 'Ebook  ·  in your TorBox'
                : e.url.startsWith('ol:')
                    ? 'Book  ·  Open Library'
                    : 'Ebook  ·  Project Gutenberg';
    final pct = (Store.progress(e.id) * 100).round();
    final buttons = <Widget>[];
    if (e.isLocal) {
      buttons.add(PillButton(pct > 0 ? 'Resume ($pct%)' : 'Read', primary: true, onTap: () => openReader(context, e)));
    } else if (e.url.startsWith('ia:')) {
      buttons.add(PillButton('Download from Internet Archive', primary: true, onTap: () {
        addAndOpen(context, () async => Importer.importBytes(await IA.epubBytes(e.url.substring(3)), '${e.title}.epub'), 'Downloading…');
      }));
    } else if (e.url.startsWith('tbx:')) {
      final parts = e.url.split(':');
      buttons.add(PillButton('Download from your TorBox', primary: true, onTap: () {
        addAndOpen(context, () => _fromTorBox(parts[1], int.parse(parts[2]), int.parse(parts[3]), e.title), 'Downloading from TorBox…');
      }));
    } else if (e.url.startsWith('ol:')) {
      // Copies are listed below as they are found.
    } else {
      buttons.add(PillButton('Read online (Project Gutenberg)', primary: true, onTap: () => openReader(context, e)));
      buttons.add(PillButton('Download to this device', onTap: () {
        addAndOpen(context, () async => Importer.importBytes(await Net.bytes(Gutenberg.epubUrl(e.id)), '${e.title}.epub'), 'Downloading…');
      }));
    }
    return Scaffold(
      appBar: AppBar(),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        detailHeader(e.cover, e.title, e.author, kind),
        if (pct > 0) Text('$pct% read', textAlign: TextAlign.center, style: const TextStyle(color: C.accent)),
        const SizedBox(height: 16),
        for (final b in buttons) Padding(padding: const EdgeInsets.only(bottom: 8), child: b),
        if (about != null)
          FutureBuilder<String>(
            future: about,
            builder: (_, s) => (s.data ?? '').isEmpty
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(s.data!.split('\n').first, maxLines: 8, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, height: 1.4)),
                  ),
          ),
        if (freeCopies != null)
          FutureBuilder<List<Ebook>>(
            future: freeCopies,
            builder: (_, s) {
              if (!s.hasData) return const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Looking for free copies…', style: TextStyle(color: C.muted)));
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final x in s.data!)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: PillButton('Free ebook: ${x.title}', primary: true, onTap: () => openItem(context, Item.e(x))),
                  ),
              ]);
            },
          ),
        if (freeAudio != null)
          FutureBuilder<List<Book>>(
            future: freeAudio,
            builder: (_, s) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final x in s.data ?? <Book>[])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: PillButton('Free audiobook: ${x.title}', onTap: () => openItem(context, Item.a(x))),
                ),
            ]),
          ),
        if (e.url.startsWith('ol:'))
          FutureBuilder<List<Object>>(
            future: Future.wait<Object>([freeCopies ?? Future.value(<Ebook>[]), freeAudio ?? Future.value(<Book>[]), matches ?? Future.value(<TbFile>[])]),
            builder: (_, s) {
              if (!s.hasData) return const SizedBox.shrink();
              final none = s.data!.every((l) => (l as List).isEmpty);
              return none
                  ? const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('No free copy found, and nothing matching in your TorBox. You can import your own copy from Library, + Add books.',
                          style: TextStyle(color: C.muted)),
                    )
                  : const SizedBox.shrink();
            },
          ),
        if (matches != null)
          FutureBuilder<List<TbFile>>(
            future: matches,
            builder: (_, s) {
              final list = s.data ?? [];
              if (list.isEmpty) return const SizedBox.shrink();
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Padding(padding: EdgeInsets.only(top: 12, bottom: 6), child: Text('Also in your TorBox', style: TextStyle(color: C.muted))),
                for (final f in list.take(5))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: PillButton(f.name, onTap: () {
                      addAndOpen(context, () => _fromTorBox(f.kind, f.downloadId, f.fileId, f.name), 'Downloading from TorBox…');
                    }),
                  ),
              ]);
            },
          ),
      ]),
    );
  }
}

class AudioDetail extends StatefulWidget {
  final Book book;
  const AudioDetail(this.book, {super.key});
  @override
  State<AudioDetail> createState() => _AudioDetailState();
}

class _AudioDetailState extends State<AudioDetail> {
  late Future<List<Chapter>> chapters;

  Book get b => widget.book;

  @override
  void initState() {
    super.initState();
    chapters = _load();
  }

  Future<List<Chapter>> _load() {
    if (b.id.startsWith('tbx:')) {
      final parts = b.id.split(':');
      return TorBox.audioChapters(Store.apiKey, parts[1], int.parse(parts[2]));
    }
    return IA.chapters(b.id);
  }

  @override
  Widget build(BuildContext context) {
    final pr = Store.audioProgress(b.id);
    return Scaffold(
      appBar: AppBar(),
      body: FutureBuilder<List<Chapter>>(
        future: chapters,
        builder: (context, s) {
          final chs = s.data ?? [];
          return ListView(padding: const EdgeInsets.all(16), children: [
            detailHeader(b.cover, b.title, b.author, b.id.startsWith('tbx:') ? 'Audiobook  ·  in your TorBox' : 'Audiobook  ·  LibriVox / Internet Archive'),
            const SizedBox(height: 16),
            if (s.hasError) Text("Couldn't load chapters: ${s.error}", style: const TextStyle(color: C.red)),
            if (!s.hasData && !s.hasError) const Center(child: CircularProgressIndicator()),
            if (chs.isNotEmpty) ...[
              PillButton(pr != null ? 'Resume chapter ${pr.chapter + 1}' : 'Play', primary: true, onTap: () {
                Audio.play(b, chs, pr?.chapter ?? 0, pr?.positionMs ?? 0);
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlayerScreen()));
              }),
              sectionTitle('Chapters'),
              for (var i = 0; i < chs.length; i++)
                ListTile(
                  dense: true,
                  title: Text(chs[i].title, style: const TextStyle(color: Colors.white)),
                  leading: Text('${i + 1}', style: const TextStyle(color: C.muted)),
                  onTap: () {
                    Audio.play(b, chs, i, 0);
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlayerScreen()));
                  },
                ),
            ],
          ]);
        },
      ),
    );
  }
}
