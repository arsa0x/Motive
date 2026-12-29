// Motive's own settings pages (not in AM): storage, backup, fonts, language, usage, the error
// log, updates and the developer.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'am_color_picker.dart' show AmIntPref, AmPref;
import 'am_fonts.dart' show fontsFolder, importFont;
import 'am_ui.dart';
import 'core/am_render.dart' show backupZip, dedupeMedia;
import 'core/project_source.dart';
import 'core/project_store.dart';

/// The version this build is; a test keeps it equal to pubspec.yaml's.
const appVersion = '0.1.1';

const _repo = 'coflyn/Motive';

// ---- Language

final _langPref = AmPref('lang_id', false);

/// Whether the home screen and Motive's own pages are in Indonesian; the editor stays in AM's
/// English.
final appIndonesian = ValueNotifier<bool>(false);

Future<void> loadLanguage() async {
  await _langPref.ready;
  appIndonesian.value = _langPref.value;
}

void setIndonesian(bool on) {
  _langPref.set(on);
  appIndonesian.value = on;
}

/// Switches the language without saving it, for tests.
@visibleForTesting
void setIndonesianForTest(bool on) => appIndonesian.value = on;

/// [en] in the app's language: the Indonesian below, or [en] when it has none.
String tr(String en) => appIndonesian.value ? (_id[en] ?? en) : en;

const _id = {
  // Home
  'Import project': 'Impor project',
  'Import': 'Impor',
  'Projects': 'Project',
  'Templates': 'Template',
  'Elements': 'Elemen',
  'Your projects': 'Project kamu',
  'Your templates': 'Template kamu',
  'Your elements': 'Elemen kamu',
  'Name': 'Nama',
  'Date': 'Tanggal',
  'Sort by Date': 'Urut tanggal',
  'Sort by Name': 'Urut nama',
  'Home': 'Beranda',
  'Tools': 'Alat',
  'Compress Video': 'Kompres Video',
  'Resolution': 'Resolusi',
  'Quality': 'Kualitas',
  'Frame rate': 'Frame rate',
  'Low': 'Rendah',
  'Medium': 'Sedang',
  'High': 'Tinggi',
  'about': 'sekitar',
  'Compress': 'Kompres',
  'Starting...': 'Memulai...',
  'Could not make the video:': 'Gagal membuat video:',
  'Trim Video': 'Potong Video',
  'Back': 'Kembali',
  'Play': 'Putar',
  'Pause': 'Jeda',
  'Change Ratio': 'Ubah Rasio',
  'Merge Videos': 'Gabung Video',
  'Trim': 'Potong',
  'Convert': 'Ubah',
  'Merge': 'Gabung',
  'Part': 'Bagian',
  'Ratio': 'Rasio',
  'Fit': 'Penyesuaian',
  'Fill (crop)': 'Penuhi (tepi terpotong)',
  'Fit (bars)': 'Muat (dengan latar)',
  'Order': 'Urutan',
  'Drag to change the order.': 'Seret untuk mengubah urutan.',
  'videos': 'video',
  'Pick at least two videos to merge.':
      'Pilih minimal dua video untuk digabung.',
  'Keep only part of a video: pick where it starts and ends.':
      'Ambil sebagian video saja: pilih titik awal dan akhirnya.',
  'Turn a video into 9:16, 1:1, 4:5 or 16:9, filled or with bars.':
      'Ubah video jadi 9:16, 1:1, 4:5 atau 16:9, penuh atau dengan latar.',
  'Join several videos into one, in the order you choose.':
      'Gabungkan beberapa video jadi satu, dengan urutan pilihanmu.',
  'Make a video smaller: pick its resolution and quality, then save or share it.':
      'Perkecil ukuran video: pilih resolusi dan kualitasnya, lalu simpan atau bagikan.',
  'New project': 'Project baru',
  'Select': 'Pilih',
  'Export': 'Ekspor',
  'Duplicate': 'Duplikat',
  'Delete': 'Hapus',
  'Version History': 'Riwayat Versi',
  'CANCEL': 'BATAL',
  'DELETE': 'HAPUS',
  'DUPLICATE': 'DUPLIKAT',
  'RESTORE': 'PULIHKAN',
  'CLOSE': 'TUTUP',
  'Restore this version?': 'Pulihkan versi ini?',
  'The project as it is now stays in the history, so you can go back.':
      'Kondisi project sekarang tetap tersimpan di riwayat, jadi bisa kembali lagi.',
  'Today': 'Hari ini',
  'Yesterday': 'Kemarin',
  // Drawer
  'Settings': 'Pengaturan',
  'Default Layer Duration': 'Durasi Layer Default',
  'Language': 'Bahasa',
  'Storage': 'Penyimpanan',
  'Backup & Restore': 'Backup & Pulihkan',
  'Fonts': 'Font',
  'Usage Stats': 'Statistik Pemakaian',
  'Error Log': 'Log Error',
  'Check for Updates': 'Cek Update',
  'Developer': 'Developer',
  'About': 'Tentang',
  'Open Source Libraries': 'Library Open Source',
  // Storage
  'Project files': 'File project',
  'Media': 'Media',
  'Version history': 'Riwayat versi',
  'Downloaded fonts': 'Font download',
  'Imported fonts': 'Font impor',
  'Cache': 'Cache',
  'Total': 'Total',
  'Clean Up': 'Bersihkan',
  'Cleaning...': 'Membersihkan...',
  'Reading...': 'Membaca...',
  'Clean Up removes media no project uses and the cache. Projects stay as they are.':
      'Bersihkan menghapus media yang tidak dipakai project mana pun dan cache. Project tidak berubah.',
  // Backup
  'Back Up All Projects': 'Backup Semua Project',
  'Restore from Backup': 'Pulihkan dari Backup',
  'A backup holds every project with its media in one ZIP file. Restoring adds the projects in it beside the ones you have; nothing is replaced.':
      'Backup berisi semua project beserta medianya dalam satu file ZIP. Pulihkan menambahkan project dari backup di samping project yang sudah ada, tanpa menimpa apa pun.',
  'Working...': 'Memproses...',
  // Fonts
  'Import Font': 'Impor Font',
  'No fonts here yet.': 'Belum ada font.',
  'Delete All Downloaded': 'Hapus Semua Font Download',
  'Downloaded fonts come back by themselves when a project needs them.':
      'Font download akan diunduh lagi otomatis saat project membutuhkannya.',
  // Usage
  'Total edit time': 'Total waktu edit',
  'Exports': 'Ekspor',
  'Layers': 'Layer',
  'Most used effects': 'Efek paling sering dipakai',
  'No effects yet.': 'Belum ada efek.',
  // Error log
  'No errors logged.': 'Belum ada error tercatat.',
  'Copy': 'Salin',
  'Clear': 'Hapus',
  'Copied': 'Tersalin',
  // Updates
  'This version': 'Versi ini',
  'New version': 'Versi baru',
  'Update available': 'Ada update',
  'LATER': 'NANTI',
  'OPEN GITHUB': 'BUKA GITHUB',
  'Checking...': 'Mengecek...',
  'Motive is up to date.': 'Motive sudah versi terbaru.',
  'There is no public release yet.': 'Belum ada rilis publik.',
  'Open Release Page': 'Buka Halaman Rilis',
  'Check Again': 'Cek Lagi',
  // Developer
  'Made by': 'Dibuat oleh',
  'Motive source code': 'Kode sumber Motive',
};

// ---- Error log

const _logLines = 400;

Future<File> _logFile() async =>
    File('${(await getApplicationSupportDirectory()).path}/errors.log');

/// Adds [what] to the error log with the time; the log keeps its last [_logLines] lines.
Future<void> logError(String what) async {
  try {
    final f = await _logFile();
    final old = f.existsSync() ? await f.readAsLines() : <String>[];
    final lines = [
      ...old,
      '[${DateTime.now().toIso8601String().substring(0, 19)}] $what',
    ];
    await f.writeAsString(
      '${lines.skip((lines.length - _logLines).clamp(0, lines.length)).join('\n')}\n',
    );
  } catch (_) {} // The log must never be the thing that fails.
}

/// Sends uncaught Flutter and Dart errors to the log as well.
void installErrorLog() {
  final shown = FlutterError.onError;
  FlutterError.onError = (d) {
    shown?.call(d);
    logError(
      '${d.exceptionAsString()}\n${d.stack.toString().split('\n').take(8).join('\n')}',
    );
  };
  ui.PlatformDispatcher.instance.onError = (e, s) {
    logError('$e\n${s.toString().split('\n').take(8).join('\n')}');
    return false;
  };
}

// ---- Opening links

const _media = MethodChannel('motive/media');

Future<void> openUrl(String url) async {
  if (Platform.isAndroid || Platform.isIOS) {
    await _media.invokeMethod<void>('openUrl', url);
  } else {
    await Process.run(
      Platform.isMacOS
          ? 'open'
          : Platform.isWindows
          ? 'explorer'
          : 'xdg-open',
      [url],
    );
  }
}

// ---- Sizes

/// The bytes of every file under [d], none when it does not exist.
Future<int> folderBytes(Directory d) async {
  if (!d.existsSync()) return 0;
  var n = 0;
  await for (final e in d.list(recursive: true, followLinks: false)) {
    if (e is File) n += await e.length();
  }
  return n;
}

String bytesLabel(int b) => b >= 1 << 30
    ? '${(b / (1 << 30)).toStringAsFixed(2)} GB'
    : b >= 1 << 20
    ? '${(b / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(b / 1024).toStringAsFixed(0)} KB';

// ---- Page frame

const _ink = Color(0xff1e2239);
const _card = Color(0xffeaeaec);
const _body = TextStyle(fontSize: 13, color: _ink, height: 1.4);
const _head = TextStyle(fontSize: 15, color: _ink, fontWeight: FontWeight.w700);

/// The white page Motive's settings open: a dark bar with Back and the title.
class _Page extends StatelessWidget {
  const _Page({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => PhoneWidth(
    child: AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Column(
          children: [
            Container(
              color: _ink,
              child: SafeArea(
                bottom: false,
                child: SizedBox(
                  height: 56,
                  child: Row(
                    children: [
                      SizedBox.square(
                        dimension: 50,
                        child: IconButton(
                          tooltip: 'Back',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const AmIcon('ac_ic_back', color: Colors.white),
                        ),
                      ),
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: SafeArea(
                top: false,
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: children,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _button(String label, VoidCallback? onTap) => Padding(
  padding: const EdgeInsets.only(top: 12),
  child: SizedBox(
    height: 48,
    child: FilledButton(
      style: FilledButton.styleFrom(
        backgroundColor: _ink,
        foregroundColor: Colors.white,
        disabledBackgroundColor: _card,
        disabledForegroundColor: const Color(0xff5c5f70),
      ),
      onPressed: onTap,
      child: Text(label),
    ),
  ),
);

Widget _line(String label, String value) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 6),
  child: Row(
    children: [
      Expanded(child: Text(label, style: _body)),
      Text(value, style: _body.copyWith(fontWeight: FontWeight.w700)),
    ],
  ),
);

void _say(BuildContext context, String m) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

// ---- Storage

class StoragePage extends StatefulWidget {
  const StoragePage({super.key, required this.store});
  final DiskProjectStore store;

  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<StoragePage> {
  List<(String, int)>? _sizes;
  bool _cleaning = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<void> _measure() async {
    try {
      final root = widget.store.root;
      var media = 0, versions = 0, rest = 0;
      if (root.existsSync()) {
        for (final p in root.listSync().whereType<Directory>()) {
          for (final e in p.listSync()) {
            final name = e.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
            final b = e is File
                ? await e.length()
                : await folderBytes(Directory(e.path));
            if (name == 'media') {
              media += b;
            } else if (name == 'versions') {
              versions += b;
            } else {
              rest += b;
            }
          }
        }
      }
      // Project media are links to one copy each in the pool; files that are not links count too.
      media += await folderBytes(Directory(widget.store.pool));
      final sizes = [
        (tr('Project files'), rest),
        (tr('Media'), media),
        (tr('Version history'), versions),
        (
          tr('Downloaded fonts'),
          await folderBytes(await fontsFolder(imported: false)),
        ),
        (
          tr('Imported fonts'),
          await folderBytes(await fontsFolder(imported: true)),
        ),
        (tr('Cache'), await folderBytes(await getApplicationCacheDirectory())),
      ];
      if (mounted) setState(() => _sizes = sizes);
    } catch (e) {
      logError('Storage: $e');
      if (mounted) setState(() => _error = '$e');
    }
  }

  int get _total => (_sizes ?? const []).fold(0, (n, s) => n + s.$2);

  Future<void> _clean() async {
    setState(() => _cleaning = true);
    final before = _total;
    try {
      await dedupeMedia(widget.store.root.path, widget.store.pool);
      await FilePicker.clearTemporaryFiles();
      final cache = await getApplicationCacheDirectory();
      if (cache.existsSync()) {
        for (final e in cache.listSync()) {
          await e.delete(recursive: true);
        }
      }
      await _measure();
      if (mounted) {
        _say(context, '${bytesLabel((before - _total).clamp(0, before))} ✓');
      }
    } catch (e) {
      logError('Clean up: $e');
      if (mounted) _say(context, '$e');
    } finally {
      if (mounted) setState(() => _cleaning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sizes = _sizes;
    return _Page(
      title: tr('Storage'),
      children: [
        if (_error != null)
          Text(_error!, style: _body.copyWith(color: Colors.red.shade800))
        else if (sizes == null)
          Text(tr('Reading...'), style: _body)
        else ...[
          for (final (label, b) in sizes) _line(label, bytesLabel(b)),
          const Divider(),
          _line(tr('Total'), bytesLabel(_total)),
        ],
        const SizedBox(height: 12),
        Text(
          tr(
            'Clean Up removes media no project uses and the cache. Projects stay as they are.',
          ),
          style: _body,
        ),
        _button(
          _cleaning ? tr('Cleaning...') : tr('Clean Up'),
          _cleaning || sizes == null ? null : _clean,
        ),
      ],
    );
  }
}

// ---- Backup

/// Writes every project into a ZIP; Android saves it to Download/Motive, iOS and a desk to a
/// picked folder. Returns where it went, or null when the person cancelled.
Future<String?> backUpProjects(DiskProjectStore store) async {
  final d = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final name =
      'Motive-backup-${d.year}${two(d.month)}${two(d.day)}-${two(d.hour)}${two(d.minute)}.zip';
  final tmp = File('${(await getApplicationCacheDirectory()).path}/$name');
  await tmp.parent.create(recursive: true);
  try {
    await backupZip(store.root.path, tmp.path, write: true);
    if (Platform.isAndroid || Platform.isIOS) {
      final where = await _media.invokeMethod<String>('saveMedia', {
        'path': tmp.path,
        'name': name,
        'mime': 'application/zip',
      });
      // iOS asks where in Files; null when cancelled there.
      if (Platform.isIOS) return where;
      return 'Download/Motive/$name';
    }
    final dir = await FilePicker.pickDirectory(dialogTitle: 'Save $name to');
    if (dir == null) return null;
    final to = '${dir.toFilePath()}/$name';
    await tmp.copy(to);
    return to;
  } finally {
    if (tmp.existsSync()) await tmp.delete();
  }
}

/// Adds every project in the backup [zip] as a new one, with its media and edit time; the
/// count added.
Future<int> restoreProjects(ProjectStore store, String zip) async {
  final dest = Directory(
    '${(await getApplicationCacheDirectory()).path}/restore-${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    await backupZip(zip, dest.path, write: false);
    var n = 0;
    for (final d in dest.listSync().whereType<Directory>()) {
      final xml = File('${d.path}/project.xml');
      if (!xml.existsSync()) continue;
      final media = Directory('${d.path}/media');
      final p = await store.add(
        PickedProject(
          'project.xml',
          await xml.readAsBytes(),
          mediaDir: media.existsSync() ? media.path : null,
        ),
      );
      final time = File('${d.path}/edit_time');
      if (time.existsSync() && p.mediaDir != null) {
        await time.copy('${Directory(p.mediaDir!).parent.path}/edit_time');
      }
      n++;
    }
    if (n == 0) throw 'this file is not a Motive backup';
    // Restored media are plain files; put each content in the pool once, as the app keeps them.
    if (store is DiskProjectStore) {
      await dedupeMedia(store.root.path, store.pool);
    }
    return n;
  } finally {
    if (dest.existsSync()) await dest.delete(recursive: true);
  }
}

class BackupPage extends StatefulWidget {
  const BackupPage({super.key, required this.store, required this.onRestored});
  final DiskProjectStore store;
  final VoidCallback onRestored;

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  bool _busy = false;
  String? _result;

  Future<void> _run(Future<String?> Function() job) async {
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final r = await job();
      if (mounted && r != null) setState(() => _result = r);
    } catch (e) {
      logError('Backup: $e');
      if (mounted) setState(() => _result = '✗ $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _Page(
    title: tr('Backup & Restore'),
    children: [
      Text(
        tr(
          'A backup holds every project with its media in one ZIP file. Restoring adds the projects in it beside the ones you have; nothing is replaced.',
        ),
        style: _body,
      ),
      _button(
        _busy ? tr('Working...') : tr('Back Up All Projects'),
        _busy
            ? null
            : () => _run(() async {
                final to = await backUpProjects(widget.store);
                return to == null ? null : '✓ $to';
              }),
      ),
      _button(
        _busy ? tr('Working...') : tr('Restore from Backup'),
        _busy
            ? null
            : () => _run(() async {
                final f = await FilePicker.pickFile();
                final path = f?.xFile.path;
                if (path == null) return null;
                final n = await restoreProjects(widget.store, path);
                widget.onRestored();
                return '✓ $n ${tr('Projects').toLowerCase()}';
              }),
      ),
      if (_result case final r?)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: SelectableText(r, style: _body),
        ),
    ],
  );
}

// ---- Fonts

class FontsPage extends StatefulWidget {
  const FontsPage({super.key});

  @override
  State<FontsPage> createState() => _FontsPageState();
}

class _FontsPageState extends State<FontsPage> {
  List<File>? _imported, _downloaded;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<List<File>> _list(bool imported) async =>
      (await fontsFolder(imported: imported))
          .listSync()
          .whereType<File>()
          .where((f) => !f.path.endsWith('.part'))
          .toList()
        ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));

  Future<void> _read() async {
    final i = await _list(true), d = await _list(false);
    if (mounted) {
      setState(() {
        _imported = i;
        _downloaded = d;
      });
    }
  }

  Future<void> _import() async {
    final picked = await FilePicker.pickFiles();
    for (final f in picked) {
      final n = f.name.toLowerCase();
      if (n.endsWith('.ttf') || n.endsWith('.otf')) {
        await importFont(f.name, f.xFile.openRead());
      } else if (mounted) {
        _say(context, '${f.name}: .ttf / .otf');
      }
    }
    await _read();
  }

  Future<void> _delete(List<File> files) async {
    for (final f in files) {
      if (f.existsSync()) await f.delete();
    }
    await _read();
  }

  Widget _rows(List<File>? files) => files == null
      ? Text(tr('Reading...'), style: _body)
      : files.isEmpty
      ? Text(tr('No fonts here yet.'), style: _body)
      : Column(
          children: [
            for (final f in files)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(f.uri.pathSegments.last, style: _body),
                subtitle: Text(
                  bytesLabel(f.lengthSync()),
                  style: _body.copyWith(fontSize: 11),
                ),
                trailing: IconButton(
                  tooltip: tr('Delete'),
                  icon: const Icon(Icons.delete_outline, color: _ink),
                  onPressed: () => _delete([f]),
                ),
              ),
          ],
        );

  @override
  Widget build(BuildContext context) => _Page(
    title: tr('Fonts'),
    children: [
      Text(tr('Imported fonts'), style: _head),
      _rows(_imported),
      _button(tr('Import Font'), _import),
      const SizedBox(height: 28),
      Text(tr('Downloaded fonts'), style: _head),
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          tr(
            'Downloaded fonts come back by themselves when a project needs them.',
          ),
          style: _body.copyWith(fontSize: 12),
        ),
      ),
      _rows(_downloaded),
      if (_downloaded?.isNotEmpty ?? false)
        _button(tr('Delete All Downloaded'), () => _delete(_downloaded!)),
    ],
  );
}

// ---- Usage

/// Exports finished, counted by the editor.
final exportCount = AmIntPref('export_count', 0);

/// Counts over every stored project's XML: layers by their tags, effects by id.
({int layers, Map<String, int> effects}) countXml(String xml) {
  final effects = <String, int>{};
  for (final m in RegExp(r'<effect\s[^>]*id="([^"]+)"').allMatches(xml)) {
    final id = m.group(1)!.split('.').last;
    effects[id] = (effects[id] ?? 0) + 1;
  }
  final layers = RegExp(
    r'<(shape|text|embedScene|audio|drawing|nullobj|camera)[\s>]',
  ).allMatches(xml).length;
  return (layers: layers, effects: effects);
}

String durationLabel(int ms) {
  final m = ms ~/ 60000;
  return m >= 60 ? '${m ~/ 60} h ${m % 60} m' : '$m m';
}

class UsageStatsPage extends StatefulWidget {
  const UsageStatsPage({super.key, required this.store});
  final DiskProjectStore store;

  @override
  State<UsageStatsPage> createState() => _UsageStatsPageState();
}

class _UsageStatsPageState extends State<UsageStatsPage> {
  ({int projects, int editMs, int layers, Map<String, int> effects})? _s;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    await exportCount.ready;
    var editMs = 0, layers = 0, projects = 0;
    final effects = <String, int>{};
    for (final p in await widget.store.list()) {
      projects++;
      final dir = Directory(p.mediaDir!).parent.path;
      final t = File('$dir/edit_time');
      if (t.existsSync()) editMs += int.tryParse(await t.readAsString()) ?? 0;
      try {
        final c = countXml(
          utf8.decode(await widget.store.read(p), allowMalformed: true),
        );
        layers += c.layers;
        c.effects.forEach((k, v) => effects[k] = (effects[k] ?? 0) + v);
      } catch (_) {} // A project that cannot be read counts as no layers.
    }
    if (mounted) {
      setState(
        () => _s = (
          projects: projects,
          editMs: editMs,
          layers: layers,
          effects: effects,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final top = s == null
        ? const <MapEntry<String, int>>[]
        : (s.effects.entries.toList()
            ..sort((a, b) => b.value.compareTo(a.value)));
    return _Page(
      title: tr('Usage Stats'),
      children: s == null
          ? [Text(tr('Reading...'), style: _body)]
          : [
              _line(tr('Projects'), '${s.projects}'),
              _line(tr('Total edit time'), durationLabel(s.editMs)),
              _line(tr('Exports'), '${exportCount.value}'),
              _line(tr('Layers'), '${s.layers}'),
              const SizedBox(height: 20),
              Text(tr('Most used effects'), style: _head),
              if (top.isEmpty) Text(tr('No effects yet.'), style: _body),
              for (final e in top.take(10)) _line(e.key, '${e.value}x'),
            ],
    );
  }
}

// ---- Error log page

class ErrorLogPage extends StatefulWidget {
  const ErrorLogPage({super.key});

  @override
  State<ErrorLogPage> createState() => _ErrorLogPageState();
}

class _ErrorLogPageState extends State<ErrorLogPage> {
  String? _text;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    final f = await _logFile();
    final t = f.existsSync() ? await f.readAsString() : '';
    if (mounted) setState(() => _text = t.trim());
  }

  @override
  Widget build(BuildContext context) {
    final t = _text;
    return _Page(
      title: tr('Error Log'),
      children: [
        if (t == null)
          Text(tr('Reading...'), style: _body)
        else if (t.isEmpty)
          Text(tr('No errors logged.'), style: _body)
        else ...[
          _button(tr('Copy'), () {
            Clipboard.setData(ClipboardData(text: '$appVersion\n$t'));
            _say(context, tr('Copied'));
          }),
          _button(tr('Clear'), () async {
            final f = await _logFile();
            if (f.existsSync()) await f.delete();
            await _read();
          }),
          const SizedBox(height: 16),
          SelectableText(
            t,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 11,
              color: _ink,
            ),
          ),
        ],
      ],
    );
  }
}

// ---- Updates

/// Whether release tag [tag] (v1.2.3) is newer than [mine] (1.2.0).
bool isNewer(String tag, String mine) {
  List<int> parts(String v) => [
    for (final p
        in v.replaceFirst(RegExp(r'^[vV]'), '').split(RegExp(r'[.+-]')).take(3))
      int.tryParse(p) ?? 0,
  ];
  final a = parts(tag), b = parts(mine);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

typedef Release = ({String tag, String url});

/// The latest release on GitHub; null when there is none or the repository is private.
Future<Release?> latestRelease() async {
  final c = HttpClient()..userAgent = 'Motive';
  try {
    final r = await (await c.getUrl(
      Uri.parse('https://api.github.com/repos/$_repo/releases/latest'),
    )).close();
    final body = await r.transform(utf8.decoder).join();
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode}';
    final j = jsonDecode(body) as Map<String, dynamic>;
    return (tag: j['tag_name'] as String, url: j['html_url'] as String);
  } finally {
    c.close();
  }
}

/// The release to offer at launch: null when this one is the latest or GitHub cannot be asked,
/// such as offline.
Future<Release?> newerRelease() async {
  try {
    final r = await latestRelease();
    return r != null && isNewer(r.tag, appVersion) ? r : null;
  } catch (_) {
    return null;
  }
}

class UpdatePage extends StatefulWidget {
  const UpdatePage({super.key});

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> {
  String? _status, _url;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _status = null;
      _url = null;
    });
    try {
      final r = await latestRelease();
      if (r == null) {
        _status = tr('There is no public release yet.');
      } else if (isNewer(r.tag, appVersion)) {
        _status = '${r.tag} ✓';
        _url = r.url;
      } else {
        _status = tr('Motive is up to date.');
      }
    } catch (e) {
      logError('Update check: $e');
      _status = '✗ $e';
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => _Page(
    title: tr('Check for Updates'),
    children: [
      _line(tr('This version'), appVersion),
      const SizedBox(height: 12),
      Text(_checking ? tr('Checking...') : _status ?? '', style: _body),
      if (_url case final url?)
        _button(tr('Open Release Page'), () => openUrl(url)),
      _button(tr('Check Again'), _checking ? null : _check),
    ],
  );
}

// ---- Developer

const developerLinks = [
  ('Instagram', '@_coflyn', 'https://www.instagram.com/_coflyn'),
  ('TikTok', '@_coflyn', 'https://www.tiktok.com/@_coflyn'),
  ('GitHub', 'coflyn', 'https://github.com/coflyn'),
  ('Motive source code', 'coflyn/Motive', 'https://github.com/$_repo'),
];

class DeveloperPage extends StatelessWidget {
  const DeveloperPage({super.key});

  @override
  Widget build(BuildContext context) => _Page(
    title: tr('Developer'),
    children: [
      Text(tr('Made by'), style: _body),
      const Text(
        'coflyn',
        style: TextStyle(
          fontSize: 28,
          fontWeight: FontWeight.w700,
          color: _ink,
        ),
      ),
      const SizedBox(height: 16),
      for (final (site, handle, url) in developerLinks)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Material(
            color: _card,
            borderRadius: BorderRadius.circular(6),
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => openUrl(url).catchError((Object e) {
                logError('Open $url: $e');
                if (context.mounted) _say(context, '$e');
              }),
              onLongPress: () {
                Clipboard.setData(ClipboardData(text: url));
                _say(context, tr('Copied'));
              },
              child: SizedBox(
                height: 56,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 15),
                  child: Row(
                    children: [
                      Expanded(child: Text(tr(site), style: _body)),
                      Text(
                        handle,
                        style: _body.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}
