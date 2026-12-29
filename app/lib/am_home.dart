// AM's home screen (MainActivity in 5.0.273), the parts that work without AM's servers.
// Sizes, colors and strings follow re/notes/home-spec.md; section numbers below point there.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'am_color_picker.dart' show AmPref, defaultLayerDuration;
import 'am_ui.dart';
import 'core/am_core.dart';
import 'core/am_render.dart' show Viewer;
import 'core/project_source.dart';
import 'video_tool_page.dart';
import 'core/project_store.dart';
import 'media_import.dart';
import 'editor_page.dart';
import 'new_project.dart';
import 'template_editor_page.dart';
import 'motive_settings.dart';

typedef Inspector = Future<Inspection> Function(Uint8List bytes);
typedef Thumbnailer =
    Future<ui.Image> Function(Uint8List bytes, String? mediaDir);

/// Colors of AM's home (1.7, 2.x).
abstract final class _H {
  static const background = Color(0xfff6f6f6);
  static const ink = Color(0xff1f2238);
  static const grey = Color(0xff8d8d8d);
  static const thumbBack = Color(0xffd5d5d5);
  static const uploadButton = Color(0xffd8dcff);
  // AM writes the details in #bbbbbb, under 2:1 on white; this grey reaches WCAG AA.
  static const detailText = Color(0xff6b6d76);
  static const selectionBar = Color(0xff43486b);
  static const menuShade = Color(0xccededed);
  static const radio = Color(0xff03dac6);
  static const error = Color(0xffc62828);
  static const shadow = Color(0x0c1f2238);

  static final theme = ThemeData(
    brightness: Brightness.light,
    fontFamily: 'SpaceGrotesk',
    scaffoldBackgroundColor: background,
    colorScheme: ColorScheme.fromSeed(
      seedColor: ink,
      primary: ink,
      surface: background,
      onSurface: ink,
    ),
  );
}

/// AM's Space Grotesk styles (T/Db, T/Tuh): size and line height in sp.
TextStyle _sg(
  double size,
  FontWeight weight,
  double line, {
  Color color = _H.ink,
}) => TextStyle(
  fontFamily: 'SpaceGrotesk',
  fontSize: size,
  fontWeight: weight,
  height: line / size,
  color: color,
);

const _b = FontWeight.w700, _m = FontWeight.w500, _r = FontWeight.w400;

/// The card shadow AM's shadow helper draws (blur 12 dp).
List<BoxShadow> _shadow([Color c = _H.shadow, double blur = 12]) => [
  BoxShadow(color: c, blurRadius: blur),
];

// 2.4: projectSortOrder; Date (newest first) unless Name was picked.
final _sortByName = AmPref('project_sort_name', false);

/// A stored project as the list shows it.
class _Entry {
  _Entry(this.project);
  StoredProject project;
  Uint8List bytes = Uint8List(0);

  /// Null while it is read, or when it cannot be read ([error] says why).
  Inspection? inspection;
  String? error;
  ui.Image? thumbnail;
  final key = GlobalKey();

  bool get isElement => inspection?.scene.type?.toLowerCase() == 'element';

  /// The sub tab AM lists it under (KS:71-87): an import's original is a template.
  _Kind get kind => isElement
      ? _Kind.element
      : (inspection?.scene.templateLink ?? '').isNotEmpty
      ? _Kind.template
      : _Kind.project;

  /// The title as AM shows it; "(No Title)" when blank (2.6).
  String get title {
    final t = inspection?.scene.title ?? '';
    return t.trim().isEmpty ? '(No Title)' : t;
  }
}

/// Home holds AM's Projects tab; Tools is Motive's own.
enum _Tab { home, tools }

/// The Projects tab's sub tabs in AM's order (2.3), with their list titles.
enum _Kind {
  project('Projects', 'Your projects'),
  template('Templates', 'Your templates'),
  element('Elements', 'Your elements');

  const _Kind(this.chip, this.title);
  final String chip, title;
}

class ProjectsPage extends StatefulWidget {
  const ProjectsPage({
    super.key,
    required this.source,
    required this.inspector,
    required this.store,
    this.opener = openEditor,
    this.thumbnailer,
    this.mediaPicker = pickMedia,
    this.updates,
  });

  final ProjectSource source;
  final Inspector inspector;
  final Future<ProjectStore> store;
  final EditorOpener opener;
  final Thumbnailer? thumbnailer;

  /// Compress Video's picker.
  final MediaPicker mediaPicker;

  /// Asks at launch for a newer release, to offer it; null asks nothing.
  final Future<Release?> Function()? updates;

  @override
  State<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends State<ProjectsPage> {
  /// Null until the stored projects are listed.
  List<_Entry>? _entries;
  String? _busy, _failure;

  /// Bytes received and the size (null if unknown) of the link being downloaded.
  (int, int?)? _download;
  DateTime _downloadShown = DateTime(0);

  // Saves run one after another, so an older one never lands last.
  Future<void> _writes = Future.value();

  // AM starts on Projects (1.6, Il()).
  var _tab = _Tab.home;
  final _pager = PageController();

  /// A chip tap's slide is running; the pages it passes must not light their chips.
  bool _sliding = false;
  var _page = 0; // an index into _Kind
  final _selected = <_Entry>{};
  _Entry? _menuFor;
  var _sortOpen = false;
  var _drawerOpen = false;
  final _scaffold = GlobalKey<ScaffoldState>();
  final _tabBox = GlobalKey();

  bool get _selecting => _selected.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _sortByName.ready.then((_) => mounted ? setState(() {}) : null);
    _list();
    widget.updates?.call().then(_offerUpdate).ignore();
  }

  Future<void> _offerUpdate(Release? r) async {
    // Not over a project opened meanwhile; the next launch asks again.
    if (r == null || !mounted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (!await _confirm(
      tr('Update available'),
      '${tr('New version')}: ${r.tag}\n${tr('This version')}: $appVersion',
      'OPEN GITHUB',
      cancel: 'LATER',
    )) {
      return;
    }
    try {
      await openUrl(r.url);
    } catch (e) {
      _fail('Could not open ${r.url}: $e');
    }
  }

  @override
  void dispose() {
    for (final e in _entries ?? const <_Entry>[]) {
      e.thumbnail?.dispose();
    }
    _pager.dispose();
    super.dispose();
  }

  Future<void> _list() async {
    try {
      final all = await (await widget.store).list();
      final entries = [for (final p in all) _Entry(p)];
      // Details of every card first, then the kept pictures, then the ones that need a render:
      // no card waits for another card's render.
      await Future.wait(entries.map(_inspect));
      if (!mounted) return;
      setState(() => _entries = entries);
      await Future.wait(entries.map((e) => _thumb(e, render: false)));
      for (final e in entries) {
        if (e.thumbnail == null) await _thumb(e);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _entries = [];
          _failure = 'Could not list your projects: $e';
        });
      }
    }
  }

  Future<void> _inspect(_Entry e) async {
    try {
      e.bytes = await (await widget.store).read(e.project);
      e.inspection = await widget.inspector(e.bytes);
      e.error = null;
    } catch (err) {
      e.inspection = null;
      e.error = 'Cannot read this project: $err';
    }
  }

  /// Reads [e]'s file again and redraws its card.
  Future<void> _read(_Entry e) async {
    await _inspect(e);
    if (!mounted) return;
    setState(() {});
    await _thumb(e);
  }

  /// Shows [e]'s kept picture; without one, and with [render], draws it and keeps it.
  Future<void> _thumb(_Entry e, {bool render = true}) async {
    final draw = widget.thumbnailer;
    if (draw == null || e.inspection == null) return;
    try {
      final store = await widget.store;
      final kept = await store.thumbnail(e.project);
      if (kept == null && !render) return;
      final image = kept == null
          ? await draw(e.bytes, e.project.mediaDir)
          : (await (await ui.instantiateImageCodec(kept)).getNextFrame()).image;
      if (kept == null) {
        // Not awaited: the card does not wait for the file.
        image
            .toByteData(format: ui.ImageByteFormat.png)
            .then((png) {
              if (png != null) {
                return store.keepThumbnail(e.project, png.buffer.asUint8List());
              }
            })
            .catchError((Object _) {});
      }
      if (!mounted) return image.dispose();
      setState(() {
        e.thumbnail?.dispose();
        e.thumbnail = image;
      });
    } catch (_) {} // A thumbnail that fails to draw leaves the plain square.
  }

  /// Takes the stores' modification times again, so the list order follows the files (2.14).
  Future<void> _restamp() async {
    final fresh = {for (final p in await (await widget.store).list()) p.id: p};
    for (final e in _entries ?? const <_Entry>[]) {
      e.project = fresh[e.project.id] ?? e.project;
    }
  }

  /// The Import card: a link to an XML export or project package, or a file on the phone.
  Future<void> _open() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (_) => const _ImportDialog(),
    );
    if (choice == null || !mounted) return;
    if (choice == _ImportDialog.file) {
      return _landTemplates(
        await _import(widget.source.pick, asTemplate: true),
      );
    }
    setState(() {
      _busy = 'Downloading…';
      _failure = null;
      _download = (0, null);
    });
    final added = await _import(
      () => widget.source.link(
        choice,
        onProgress: (got, total) {
          _download = (got, total);
          // A frame's worth of updates is enough for the bar.
          final now = DateTime.now();
          if (got != total &&
              now.difference(_downloadShown).inMilliseconds < 50) {
            return;
          }
          _downloadShown = now;
          if (mounted) setState(() {});
        },
      ),
      asTemplate: true,
    );
    await _landTemplates(added);
  }

  /// AM after an import (MA:4070-4090): one template opens in the template editor; more stay
  /// under Your Templates.
  Future<void> _landTemplates(List<_Entry> added) async {
    if (added.isEmpty || !mounted) return;
    // Exit from the template editor comes back to the template.
    _showKind(_Kind.template);
    if (added.length == 1) await _openTemplate(added.single);
  }

  void _showKind(_Kind k) {
    _showTab(_Tab.home);
    _page = k.index;
    // The pager may only be built in the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pager.hasClients) _pager.jumpToPage(k.index);
    });
  }

  /// Opening a template (MA.XMy, bi6): its pictures and videos can be swapped in AM's template
  /// editor first, on a copy without the templateLink. Only Continue to Timeline keeps that
  /// copy, under Projects; Exit drops it. A template with no media goes straight to the
  /// timeline, as in AM.
  Future<void> _openTemplate(_Entry e) async {
    if (_opening) return;
    _opening = true;
    final copy = setSceneAttr(e.bytes, 'templateLink', null);
    Viewer? viewer;
    var media = false;
    try {
      viewer = await _openViewer(e, copy);
      media = mediaSlots(await viewer.layers(0)).isNotEmpty;
    } catch (err) {
      viewer?.close();
      _opening = false;
      return _fail('Could not open ${e.title}: $err');
    }
    _opening = false;
    if (!mounted || !media) {
      viewer.close();
      if (mounted) await _keepFromTemplate(e, copy, const {});
      return;
    }
    final result = await Navigator.of(context).push<TemplateResult>(
      MaterialPageRoute(
        builder: (_) =>
            TemplateEditorPage(viewer: viewer!, mediaDir: e.project.mediaDir),
      ),
    );
    if (result != null && mounted) {
      await _keepFromTemplate(e, result.xml, result.files);
    }
  }

  /// Continue to Timeline: [xml] becomes a project with the template's media and the [files]
  /// picked in the template editor, and opens in the editor.
  Future<void> _keepFromTemplate(
    _Entry template,
    Uint8List xml,
    Map<String, String> files,
  ) async {
    final _Entry added;
    try {
      final store = await widget.store;
      final p = await store.duplicate(template.project, xml);
      for (final f in files.entries) {
        final to = File('${p.mediaDir}/${f.key}');
        await to.parent.create(recursive: true);
        // Moved, not copied: the cache and the projects share a file system on a phone.
        try {
          await File(f.value).rename(to.path);
        } on FileSystemException {
          await File(f.value).copy(to.path);
          await File(f.value).delete();
        }
      }
      added = _Entry(p)..bytes = xml;
      await _inspect(added);
    } catch (err) {
      return _fail('Could not keep the project: $err');
    }
    if (!mounted) return;
    setState(() => _entries = [added, ...?_entries]);
    _thumb(added);
    _showKind(_Kind.project);
    await _edit(added);
  }

  /// AM's create-project sheet: an empty project, opened in the editor at once as AM does.
  Future<void> _create() async {
    final taken = {for (final e in _entries ?? const <_Entry>[]) e.title};
    final added = await _import(
      () => showNewProjectSheet(context, taken: taken),
    );
    if (added.isNotEmpty && mounted) await _edit(added.single);
  }

  /// Keeps the projects [pick] gives as new stored projects; none if cancelled or unreadable.
  /// With [asTemplate], AM's import: each is kept under Your Templates with a templateLink.
  Future<List<_Entry>> _import(
    Future<PickedProject?> Function() pick, {
    bool asTemplate = false,
  }) async {
    try {
      final picked = await pick();
      setState(() => _download = null);
      if (picked == null) return const []; // Cancelled: keep what was shown.
      setState(() {
        _busy = 'Reading ${picked.name}…';
        _failure = null;
      });
      // Refuses what AM could not read.
      for (final x in [picked.bytes, ...picked.more]) {
        await widget.inspector(x);
      }
      final store = await widget.store;
      final link = picked.name.toLowerCase().endsWith('.xml')
          ? 'xml:${picked.name}'
          : 'package:${picked.name}';
      final original = asTemplate
          ? setSceneAttr(picked.bytes, 'templateLink', link)
          : picked.bytes;
      final first = await store.add(
        PickedProject(picked.name, original, mediaDir: picked.mediaDir),
      );
      final added = [_Entry(first)..bytes = original];
      // A package's other projects, each with its own copy of the package's media.
      for (final x in picked.more) {
        final xOriginal = asTemplate
            ? setSceneAttr(x, 'templateLink', link)
            : x;
        added.add(
          _Entry(await store.duplicate(first, xOriginal))..bytes = xOriginal,
        );
      }
      for (final e in added) {
        await _inspect(e);
      }
      if (!mounted) return const [];
      setState(() {
        _busy = null;
        _entries = [...added.reversed, ...?_entries];
      });
      added.forEach(_thumb);
      return added;
    } on InspectFailure catch (e) {
      _fail('Not a readable Alight Motion XML export: $e');
    } on LinkFailure catch (e) {
      _fail(e.message);
    } on ProjectTooLarge catch (e) {
      _fail(e.toString());
    } catch (e) {
      _fail('Could not open the file: $e');
    } finally {
      if (mounted && _download != null) setState(() => _download = null);
    }
    return const [];
  }

  void _fail(String message) {
    logError('Home: $message');
    if (mounted) {
      setState(() {
        _busy = null;
        _failure = message;
      });
    }
  }

  bool _opening = false;

  /// Opens [bytes], [e]'s XML. Taps do nothing meanwhile, so a slow open shows the busy card.
  Future<Viewer> _openViewer(_Entry e, Uint8List bytes) async {
    final slow = Timer(const Duration(milliseconds: 300), () {
      if (mounted) setState(() => _busy = 'Opening ${e.title}…');
    });
    try {
      return await widget.opener(bytes, e.project.mediaDir);
    } finally {
      if (!slow.isActive && mounted) setState(() => _busy = null);
      slow.cancel();
    }
  }

  Future<void> _edit(_Entry e, {bool export = false}) async {
    if (_opening) return; // A second tap while the first project loads.
    _opening = true;
    final store = await widget.store;
    // AM loads the project before its editor slides in; on failure the editor opens it again
    // and shows why.
    Viewer? viewer;
    try {
      viewer = await _openViewer(e, e.bytes);
    } catch (_) {}
    _opening = false;
    if (!mounted) {
      viewer?.close();
      return;
    }
    await Navigator.of(context).push(
      reshapeRoute<void>(
        (_) => EditorPage(
          viewer: viewer,
          name: '${e.title}.xml',
          bytes: e.bytes,
          mediaDir: e.project.mediaDir,
          opener: widget.opener,
          startWithExport: export,
          onChanged: (xml) =>
              _writes = _writes.then((_) => store.write(e.project, xml)),
        ),
      ),
    );
    await _writes.catchError(
      (Object err) => _fail('Could not keep edits: $err'),
    );
    if (!mounted) return;
    // Only a written file moves up the list, as in AM: its time is the file's.
    await _restamp();
    await _read(e);
  }

  // ---- Selection, row menu and their actions (2.9 to 2.12)

  void _toggle(_Entry e) => setState(() {
    _menuFor = null;
    if (!_selected.remove(e)) _selected.add(e);
  });

  void _clearSelection() => setState(_selected.clear);

  List<_Entry> _targets() => _selected.isEmpty
      ? [?_menuFor]
      : [
          for (final e in _entries ?? const <_Entry>[])
            if (_selected.contains(e)) e,
        ];

  /// AM's message under the dialog title: the titles, at most 15 with "…" in the middle.
  static String _titles(List<_Entry> es) {
    final t = [for (final e in es) e.title];
    if (t.length <= 15) return t.join('\n');
    return [...t.take(7), '…', ...t.skip(t.length - 7)].join('\n');
  }

  static String _count(String verb, List<_Entry> es) {
    final kinds = es.map((e) => e.kind).toSet();
    final noun = kinds.length == 1 && kinds.single != _Kind.project
        ? kinds.single.name
        : 'project';
    return '$verb ${es.length} $noun${es.length == 1 ? '' : 's'}';
  }

  Future<bool> _confirm(
    String title,
    String message,
    String action, {
    String cancel = 'CANCEL',
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
          // The app theme is dark; this white dialog needs dark text (Android's light alert).
          title: Text(
            title,
            style: const TextStyle(fontSize: 20, color: Color(0xde000000)),
          ),
          content: Text(
            message,
            style: const TextStyle(fontSize: 16, color: Color(0x8a000000)),
          ),
          actions: [
            for (final (label, value) in [(cancel, false), (action, true)])
              TextButton(
                onPressed: () => Navigator.of(c).pop(value),
                style: TextButton.styleFrom(foregroundColor: _H.radio),
                child: Text(tr(label)),
              ),
          ],
        ),
      ) ==
      true;

  Future<void> _deleteSelected() async {
    final es = _targets();
    setState(() => _menuFor = null);
    if (es.isEmpty ||
        !await _confirm(_count('Delete', es), _titles(es), 'DELETE')) {
      return;
    }
    final store = await widget.store;
    try {
      for (final e in es) {
        await store.delete(e.project);
      }
    } catch (err) {
      _fail('Could not delete: $err');
    }
    if (!mounted) return;
    setState(() {
      for (final e in es) {
        e.thumbnail?.dispose();
      }
      _entries = _entries?.where((x) => !es.contains(x)).toList();
      _selected.clear();
    });
  }

  /// AM's Duplicate: "<title> Copy", or the first free "<title> Copy N" (2.10.1).
  /// Motive's version history (not in AM): the copies the store kept while [e] was edited;
  /// picking one puts it back, after keeping the project as it is now.
  Future<void> _versionHistory(_Entry e) async {
    setState(() => _menuFor = null);
    final store = await widget.store;
    final List<DateTime> versions;
    try {
      versions = await store.versions(e.project);
    } catch (err) {
      _fail('Could not read the history: $err');
      return;
    }
    if (!mounted) return;
    const dark = Color(0xde000000), dim = Color(0x8a000000);
    final pick = await showDialog<DateTime>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
        title: Text(
          tr('Version History'),
          style: TextStyle(fontSize: 20, color: dark),
        ),
        content: versions.isEmpty
            ? Text(
                'No earlier versions yet. While you edit, Motive keeps one '
                'every ${versionEvery.inMinutes} minutes, up to $versionsKept.',
                style: const TextStyle(fontSize: 16, color: dim),
              )
            : SizedBox(
                width: double.maxFinite,
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final v in versions)
                      ListTile(
                        title: Text(
                          versionLabel(v, DateTime.now()),
                          style: const TextStyle(fontSize: 16, color: dark),
                        ),
                        onTap: () => Navigator.of(c).pop(v),
                      ),
                  ],
                ),
              ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(),
            style: TextButton.styleFrom(foregroundColor: _H.radio),
            child: Text(tr('CLOSE')),
          ),
        ],
      ),
    );
    if (pick == null ||
        !mounted ||
        !await _confirm(
          tr('Restore this version?'),
          tr(
            'The project as it is now stays in the history, so you can go back.',
          ),
          'RESTORE',
        )) {
      return;
    }
    try {
      await store.restore(e.project, pick);
      e.project = StoredProject(e.project.id, mediaDir: e.project.mediaDir);
      e.thumbnail = null;
      await _read(e);
    } catch (err) {
      _fail('Could not restore: $err');
    }
  }

  Future<void> _duplicateSelected() async {
    final es = _targets();
    setState(() => _menuFor = null);
    if (es.isEmpty ||
        !await _confirm(_count('Duplicate', es), _titles(es), 'DUPLICATE')) {
      return;
    }
    final store = await widget.store;
    final taken = {for (final e in _entries ?? const <_Entry>[]) e.title};
    try {
      for (final e in es) {
        final name = duplicateTitle(e.title, taken);
        taken.add(name);
        final xml = retitle(e.bytes, name);
        final p = await store.duplicate(e.project, xml);
        final copy = _Entry(p)..bytes = xml;
        await _inspect(copy);
        if (!mounted) return;
        setState(() => _entries = [copy, ...?_entries]);
        _thumb(copy);
      }
    } catch (err) {
      _fail('Could not duplicate: $err');
    }
  }

  /// One project: AM's Export & Share. Several: AM offers only XML for those, so each is
  /// saved as XML.
  Future<void> _exportSelected() async {
    final es = _targets();
    setState(() => _menuFor = null);
    if (es.length == 1) return _edit(es.single, export: true);
    for (final e in es) {
      try {
        if (!await saveProject('${e.title}.xml', e.bytes)) return;
      } catch (err) {
        _fail('Could not save ${e.title}: $err');
        return;
      }
    }
  }

  void _showTab(_Tab t) => setState(() {
    _tab = t;
    _selected.clear();
    _menuFor = null;
    _sortOpen = false;
  });

  Future<void> _showPage(int i) async {
    setState(() {
      _page = i;
      _sortOpen = false;
    });
    _sliding = true;
    await _pager.animateToPage(
      i,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
    _sliding = false;
  }

  List<_Entry> _sorted(Iterable<_Entry> es) {
    final out = es.toList();
    if (_sortByName.value) {
      out.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
    } else {
      out.sort((a, b) => b.project.modified.compareTo(a.project.modified));
    }
    return out;
  }

  // ---- Build

  @override
  Widget build(BuildContext context) {
    // Back closes these first (1.7); the drawer is counted here, or Android's back would leave
    // the app with the drawer open.
    final busy = _menuFor != null || _sortOpen || _selecting || _drawerOpen;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return PhoneWidth(
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.dark.copyWith(
          statusBarColor: _H.background,
          systemNavigationBarColor: Colors.transparent,
        ),
        child: Theme(
          data: _H.theme,
          child: PopScope(
            canPop: !busy,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) return;
              setState(() {
                if (_drawerOpen) {
                  _scaffold.currentState?.closeDrawer();
                } else if (_menuFor != null) {
                  _menuFor = null;
                } else if (_sortOpen) {
                  _sortOpen = false;
                } else {
                  _selected.clear();
                }
              });
            },
            child: Scaffold(
              key: _scaffold,
              backgroundColor: _H.background,
              drawer: _SettingsDrawer(store: widget.store, onRestored: _list),
              onDrawerChanged: (open) => setState(() => _drawerOpen = open),
              // The bars run down under the gesture strip, so no grey band shows below them.
              body: SafeArea(
                bottom: false,
                child: Stack(
                  children: [
                    Column(
                      children: [
                        _selecting
                            ? _SelectionHeader(
                                count: _selected.length,
                                onCancel: _clearSelection,
                              )
                            : _TopBar(
                                onMenu: () =>
                                    _scaffold.currentState?.openDrawer(),
                              ),
                        Expanded(
                          child: IndexedStack(
                            index: _tab.index,
                            children: [_projectsTab(), _toolsTab()],
                          ),
                        ),
                        SizedBox(height: 72 + bottomInset),
                      ],
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _selecting
                              ? _SelectionBar(
                                  onExport: _exportSelected,
                                  onDuplicate: _duplicateSelected,
                                  onDelete: _deleteSelected,
                                )
                              : _TabBar(
                                  tab: _tab,
                                  onTab: _showTab,
                                  onCreate: _create,
                                ),
                          Container(
                            height: bottomInset,
                            color: _selecting ? _H.selectionBar : Colors.white,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---- Tools: Motive's own, not in AM

  VideoTool? _toolBusy;

  Widget _toolsTab() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      for (final (tool, icon, text) in const [
        (
          VideoTool.compress,
          Icons.compress,
          'Make a video smaller: pick its resolution and quality, then save or share it.',
        ),
        (
          VideoTool.trim,
          Icons.content_cut,
          'Keep only part of a video: pick where it starts and ends.',
        ),
        (
          VideoTool.ratio,
          Icons.aspect_ratio,
          'Turn a video into 9:16, 1:1, 4:5 or 16:9, filled or with bars.',
        ),
        (
          VideoTool.merge,
          Icons.video_library_outlined,
          'Join several videos into one, in the order you choose.',
        ),
      ])
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _ToolCard(
            icon: icon,
            title: tr(tool.title),
            text: tr(text),
            busy: _toolBusy == tool,
            onTap: () => _openTool(tool),
          ),
        ),
    ],
  );

  /// Copies the picked videos (several for Merge) into a temporary folder and opens [tool] on
  /// them. Nothing is kept as a project, and the folder goes when the tool's page closes.
  Future<void> _openTool(VideoTool tool) async {
    if (_toolBusy != null || _opening) return;
    final List<({String name, Stream<List<int>> data})> picked;
    try {
      if (tool == VideoTool.merge) {
        final files = await FilePicker.pickFiles(type: FileType.video);
        picked = [
          for (final f in files) (name: f.name, data: f.xFile.openRead()),
        ];
      } else {
        final one = await widget.mediaPicker(false);
        picked = [?one];
      }
    } catch (e) {
      return _toolFailed('Could not open the file picker: $e');
    }
    if (picked.isEmpty || !mounted) return;
    if (tool == VideoTool.merge && picked.length < 2) {
      return _toolFailed(tr('Pick at least two videos to merge.'));
    }
    setState(() => _toolBusy = tool);
    final dir = Directory(
      '${(await getApplicationCacheDirectory()).path}/tool-${DateTime.now().millisecondsSinceEpoch}',
    )..createSync(recursive: true);
    try {
      final videos = <ToolVideo>[];
      for (final (i, p) in picked.indexed) {
        final safe = p.name.replaceAll(RegExp(r'[/\\:]'), '_');
        // Numbered, so two picks with one name stay two files.
        videos.add(
          await copyToolVideo(
            p.name,
            picked.length > 1 ? '${i}_$safe' : safe,
            p.data,
            dir,
          ),
        );
      }
      if (!mounted) return;
      setState(() => _toolBusy = null);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => VideoToolPage(
            tool: tool,
            videos: videos,
            opener: widget.opener,
            dir: dir,
          ),
        ),
      );
    } catch (e) {
      _toolFailed('${tr('Could not make the video:')} $e');
    } finally {
      if (mounted && _toolBusy != null) setState(() => _toolBusy = null);
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  }

  void _toolFailed(String message) {
    logError('Tools: $message');
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _projectsTab() {
    return Stack(
      key: _tabBox,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _sortOpen ? () => setState(() => _sortOpen = false) : null,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _UploadCard(onUpload: _open),
              ),
              if (_busy != null || _failure != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _busy != null
                      ? _Card(
                          child: Row(
                            children: [
                              if (_download == null) ...[
                                const SizedBox.square(
                                  dimension: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 3,
                                  ),
                                ),
                                const SizedBox(width: 16),
                              ],
                              Expanded(
                                child: switch (_download) {
                                  null => _BodyText(_busy!),
                                  (final got, final total) => _DownloadBar(
                                    got: got,
                                    total: total,
                                  ),
                                },
                              ),
                            ],
                          ),
                        )
                      : _ErrorCard(_failure!),
                ),
              const SizedBox(height: 24),
              Align(
                alignment: Alignment.centerLeft,
                child: _SubTabs(
                  page: _page,
                  enabled: !_selecting,
                  onPage: _showPage,
                ),
              ),
              const SizedBox(height: 24),
              Expanded(
                child: PageView(
                  controller: _pager,
                  physics: _selecting
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  onPageChanged: (i) {
                    if (_sliding) return;
                    setState(() {
                      _page = i;
                      _sortOpen = false;
                    });
                  },
                  children: [for (final k in _Kind.values) _listPage(k)],
                ),
              ),
            ],
          ),
        ),
        if (_menuFor case final e?) _rowMenu(e),
      ],
    );
  }

  Widget _listPage(_Kind kind) {
    final all = _entries;
    if (all == null) return const Center(child: CircularProgressIndicator());
    final items = _sorted(
      all.where(
        (e) => e.inspection == null ? kind == _Kind.project : e.kind == kind,
      ),
    );
    final elements = kind == _Kind.element;
    // AM's empty Your Templates keeps its header (2.13); its Explore Templates button is online.
    if (items.isEmpty && kind != _Kind.template) {
      return _busy != null ? const SizedBox() : _EmptyState(elements: elements);
    }
    final byDate = !_sortByName.value;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SizedBox(
            height: 24,
            child: Row(
              children: [
                Expanded(child: Text(tr(kind.title), style: _sg(18, _b, 24))),
                InkWell(
                  onTap: _selecting
                      ? null
                      : () => setState(() => _sortOpen = !_sortOpen),
                  child: Row(
                    children: [
                      Text(
                        tr(byDate ? 'Sort by Date' : 'Sort by Name'),
                        style: _sg(14, _r, 16),
                      ),
                      const SizedBox(width: 4),
                      const AmIcon(
                        'ic_project_list_sort_menu',
                        width: 16,
                        height: 16,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: Stack(
            children: [
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 24,
                  ),
                  child: Text('No templates found.', style: _sg(16, _r, 20)),
                ),
              _ProjectList(
                items: items,
                byDate: byDate,
                scrollable: !_sortOpen && _menuFor == null,
                row: (e) => _ProjectRow(
                  key: e.key,
                  entry: e,
                  selecting: _selecting,
                  selected: _selected.contains(e),
                  onTap: _sortOpen || _menuFor != null
                      ? null
                      : _selecting
                      ? () => _toggle(e)
                      : e.inspection == null
                      ? null
                      : e.kind == _Kind.template
                      ? () => _openTemplate(e)
                      : () => _edit(e),
                  onLongPress: _sortOpen || _menuFor != null
                      ? null
                      : () => _toggle(e),
                  onMenu: () => setState(() {
                    _sortOpen = false;
                    _menuFor = e;
                  }),
                ),
              ),
              if (_sortOpen)
                Positioned(
                  top: 0,
                  right: 16,
                  child: LayoutBuilder(
                    builder: (context, _) => _SortMenu(
                      width: (MediaQuery.sizeOf(context).width - 32) * 0.6,
                      byName: _sortByName.value,
                      onPick: (name) => setState(() {
                        _sortByName.set(name);
                        _sortOpen = false;
                      }),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 2.9: the tab dimmed, a copy of the row where it was, and the menu under it, or above it
  /// when there is no room below.
  Widget _rowMenu(_Entry e) {
    final row = e.key.currentContext?.findRenderObject() as RenderBox?;
    final box = _tabBox.currentContext?.findRenderObject() as RenderBox?;
    if (row == null || box == null || !row.attached) return const SizedBox();
    final top = row.localToGlobal(Offset.zero, ancestor: box).dy;
    final items = [
      ('Select', 'ic_project_list_menu_select', () => _toggle(e)),
      ('Export', 'ic_project_list_menu_export', _exportSelected),
      ('Duplicate', 'ic_project_list_menu_duplicate', _duplicateSelected),
      ('Version History', 'ic_clock_black_24dp', () => _versionHistory(e)),
      ('Delete', 'ic_project_list_menu_delete', _deleteSelected),
    ];
    final menuHeight = 48.0 * items.length;
    final below = top + 104 + menuHeight <= box.size.height;
    final width = (box.size.width - 32) * 0.7;
    void close() => setState(() => _menuFor = null);
    return Positioned.fill(
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: close,
              child: const ColoredBox(color: _H.menuShade),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            top: top,
            child: _ProjectRow(entry: e, onMenu: close),
          ),
          Positioned(
            right: 16,
            top: below ? top + 104 : top - 8 - menuHeight,
            width: width,
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                boxShadow: _shadow(),
              ),
              clipBehavior: Clip.antiAlias,
              child: Material(
                color: Colors.white,
                child: Column(
                  children: [
                    for (final (label, icon, act) in items)
                      InkWell(
                        onTap: act,
                        child: SizedBox(
                          height: 48,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    tr(label),
                                    style: _sg(16, _m, 20),
                                  ),
                                ),
                                AmIcon(icon, width: 24, height: 24),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A version's time as the history lists it: "Today 15:42", "Yesterday 09:05" or
/// "13 Dec 2026 15:42".
String versionLabel(DateTime v, DateTime now) {
  String two(int n) => n.toString().padLeft(2, '0');
  final time = '${two(v.hour)}:${two(v.minute)}';
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(v.year, v.month, v.day)).inDays;
  if (days == 0) return '${tr('Today')} $time';
  if (days == 1) return '${tr('Yesterday')} $time';
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${v.day} ${months[v.month - 1]} ${v.year} $time';
}

/// AM's duplicate name: "<title> Copy", then "<title> Copy 2" and up.
// shortcut: AM's second pattern hides in a pairip constant; "Copy N" is a guess, check on AM.
String duplicateTitle(String title, Set<String> taken) {
  final first = '$title Copy';
  if (!taken.contains(first)) return first;
  for (var n = 2; n <= 1000; n++) {
    if (!taken.contains('$first $n')) return '$first $n';
  }
  return first;
}

/// [xml] with the root scene's `title` set to [title].
Uint8List retitle(Uint8List xml, String title) =>
    setSceneAttr(xml, 'title', title);

/// [xml] with the root scene's attribute [name] set to [value], escaped, or removed when null.
Uint8List setSceneAttr(Uint8List xml, String name, String? value) {
  final s = String.fromCharCodes(xml);
  final open = RegExp(r'<scene\b[^>]*>').firstMatch(s);
  if (open == null) return xml;
  final tag = open.group(0)!;
  final attr = RegExp('\\s$name\\s*=\\s*("[^"]*"|\'[^\']*\')');
  final esc = value
      ?.replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;');
  final next = esc == null
      ? tag.replaceFirst(attr, '')
      : attr.hasMatch(tag)
      ? tag.replaceFirst(attr, ' $name="$esc"')
      : tag.replaceFirst('<scene', '<scene $name="$esc"');
  return Uint8List.fromList(
    s.replaceRange(open.start, open.end, next).codeUnits,
  );
}

/// "December 11, 2026", as FormatStyle.LONG writes the date in English (2.5).
String longDate(DateTime d) {
  const months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July', //
    'August', 'September', 'October', 'November', 'December',
  ];
  return '${months[d.month - 1]} ${d.day}, ${d.year}';
}

/// AM's size label (Av.Hf9): 876b, 1.3KB, 12KB; a decimal only when it is not zero and the
/// whole part is under 1000.
String sizeLabel(int bytes) {
  if (bytes < 1024) return '${bytes}b';
  var v = bytes / 1024;
  var unit = 'KB';
  for (final u in ['MB', 'GB']) {
    if (v < 1024) break;
    v /= 1024;
    unit = u;
  }
  final tenth = (v * 10).floor() / 10;
  final whole = tenth.floor();
  return tenth != whole && whole < 1000
      ? '${tenth.toStringAsFixed(1)}$unit'
      : '$whole$unit';
}

// ---- Bars

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onMenu});

  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 57,
    child: Row(
      children: [
        SizedBox.square(
          dimension: 50,
          child: IconButton(
            tooltip: 'Menu',
            onPressed: onMenu,
            icon: const AmIcon(
              'ac_ic_hamburger_menu',
              width: 18,
              height: 13,
              color: Color(0xff0f1418),
            ),
          ),
        ),
        // AM's logo sits here; Motive has no logo yet, so its name stands in.
        Expanded(
          child: Center(child: Text('Motive', style: _sg(24, _b, 30))),
        ),
        const SizedBox(width: 50),
      ],
    ),
  );
}

/// 1.5: replaces the top bar while projects are selected.
class _SelectionHeader extends StatelessWidget {
  const _SelectionHeader({required this.count, required this.onCancel});

  final int count;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => Container(
    height: 57,
    color: _H.background,
    alignment: Alignment.bottomCenter,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    child: Row(
      children: [
        Text('$count selected', style: _sg(18, _b, 24)),
        const Spacer(),
        InkWell(
          onTap: onCancel,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('Cancel', style: _sg(18, _r, 24)),
          ),
        ),
      ],
    ),
  );
}

/// 1.4: the bottom tab bar and the add button over its middle.
class _TabBar extends StatelessWidget {
  const _TabBar({
    required this.tab,
    required this.onTab,
    required this.onCreate,
  });

  final _Tab tab;
  final ValueChanged<_Tab> onTab;
  final VoidCallback onCreate;

  Widget _item(_Tab t, String label, Widget on, Widget off) => Flexible(
    child: SizedBox(
      width: 158,
      child: InkWell(
        onTap: () => onTab(t),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            t == tab ? on : off,
            const SizedBox(height: 8),
            Text(
              tr(label),
              maxLines: 1,
              style: _sg(12, _m, 16, color: const Color(0xff1f2239)),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 88,
    child: Stack(
      alignment: Alignment.bottomCenter,
      children: [
        Container(
          height: 72,
          decoration: BoxDecoration(
            color: Colors.white,
            boxShadow: _shadow(const Color(0x261f2238), 30),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _item(
                _Tab.home,
                'Home',
                const AmIcon('ic_home_on', width: 24, height: 24),
                const AmIcon('ic_home_off', width: 24, height: 24),
              ),
              const SizedBox(width: 56),
              // AM has no tools icon; Material's, in the tab bar's ink.
              _item(
                _Tab.tools,
                'Tools',
                const Icon(Icons.handyman, size: 24, color: _H.ink),
                const Icon(Icons.handyman_outlined, size: 24, color: _H.ink),
              ),
            ],
          ),
        ),
        Positioned(
          bottom: 32,
          child: Tooltip(
            message: tr('New project'),
            child: GestureDetector(
              onTap: onCreate,
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: _shadow(const Color(0x2601ffa8), 30),
                ),
                child: const AmIcon(
                  'ic_create_project_big',
                  width: 56,
                  height: 56,
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// 1.5: the action bar while projects are selected.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.onExport,
    required this.onDuplicate,
    required this.onDelete,
  });

  final VoidCallback onExport, onDuplicate, onDelete;

  @override
  Widget build(BuildContext context) => Container(
    height: 72,
    color: _H.selectionBar,
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
    child: Row(
      children: [
        for (final (icon, label, act) in [
          ('ic_project_export', 'Export', onExport),
          ('ic_project_duplicate', 'Duplicate', onDuplicate),
          ('ic_project_delete', 'Delete', onDelete),
        ])
          Expanded(
            child: InkWell(
              onTap: act,
              child: SizedBox(
                height: 48,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    AmIcon(icon, width: 24, height: 24),
                    Text(
                      tr(label),
                      maxLines: 1,
                      style: _sg(12, _m, 16, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

// ---- Projects tab parts

/// 2.3: Projects and Elements; AM's Your Templates and Cloud need its servers.
class _SubTabs extends StatelessWidget {
  const _SubTabs({
    required this.page,
    required this.enabled,
    required this.onPage,
  });

  final int page;
  final bool enabled;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(
      spacing: 12,
      children: [
        for (final (i, label) in [
          for (final k in _Kind.values) (k.index, tr(k.chip)),
        ])
          Expanded(
            child: Container(
              height: 40,
              decoration: BoxDecoration(
                color: i == page && enabled
                    ? _H.ink
                    : enabled
                    ? Colors.white
                    : const Color(0xffdddddd),
                borderRadius: BorderRadius.circular(12),
                boxShadow: _shadow(
                  i == page && enabled ? const Color(0x331f2238) : _H.shadow,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: enabled ? () => onPage(i) : null,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 2),
                    child: Center(
                      child: Text(
                        label,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.fade,
                        style: _sg(
                          16,
                          _m,
                          20,
                          color: i == page && enabled ? Colors.white : _H.grey,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _SortMenu extends StatelessWidget {
  const _SortMenu({
    required this.width,
    required this.byName,
    required this.onPick,
  });

  final double width;
  final bool byName;
  final ValueChanged<bool> onPick;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      boxShadow: _shadow(const Color(0x331f2238)),
    ),
    clipBehavior: Clip.antiAlias,
    child: Material(
      color: Colors.white,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (label, name) in [('Name', true), ('Date', false)])
            InkWell(
              onTap: () => onPick(name),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Text(tr(label), style: _sg(16, _m, 20)),
                    const Spacer(),
                    SizedBox.square(
                      dimension: 24,
                      child: RadioGroup<bool>(
                        groupValue: byName,
                        onChanged: (_) => onPick(name),
                        child: Radio<bool>(
                          value: name,
                          activeColor: _H.radio,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// 2.5: rows 12 dp apart, a date over the first row of each day when sorted by date, and a
/// shadow at the top once scrolled.
class _ProjectList extends StatefulWidget {
  const _ProjectList({
    required this.items,
    required this.byDate,
    required this.scrollable,
    required this.row,
  });

  final List<_Entry> items;
  final bool byDate, scrollable;
  final Widget Function(_Entry) row;

  @override
  State<_ProjectList> createState() => _ProjectListState();
}

class _ProjectListState extends State<_ProjectList> {
  var _scrolled = false;

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    String day(int i) => longDate(items[i].project.modified);
    return Stack(
      children: [
        NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) {
            final s = n.metrics.pixels > 0;
            if (s != _scrolled) setState(() => _scrolled = s);
            return false;
          },
          child: ListView.separated(
            physics: widget.scrollable
                ? null
                : const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (_, i) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.byDate && (i == 0 || day(i) != day(i - 1)))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(day(i), style: _sg(14, _r, 20)),
                  ),
                widget.row(items[i]),
              ],
            ),
          ),
        ),
        if (_scrolled)
          const Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 25,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x261f2238), Color(0x001f2238)],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 2.6 to 2.8: one project card, 96 dp high.
class _ProjectRow extends StatelessWidget {
  const _ProjectRow({
    super.key,
    required this.entry,
    this.selecting = false,
    this.selected = false,
    this.onTap,
    this.onLongPress,
    this.onMenu,
  });

  final _Entry entry;
  final bool selecting, selected;
  final VoidCallback? onTap, onLongPress, onMenu;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    if (e.error case final err?) {
      return _ErrorCard(err, onDelete: onLongPress);
    }
    final scene = e.inspection?.scene;
    final w = int.tryParse(scene?.width ?? '');
    final h = int.tryParse(scene?.height ?? '');
    final (ratio, res) = _ratio(w, h);
    final fps = double.tryParse(scene?.fps ?? '');
    final ms = int.tryParse(scene?.totalTime ?? '');
    final card = Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: _shadow(),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.white,
        child: Stack(
          children: [
            Semantics(
              button: true,
              label: 'Edit ${e.title}',
              excludeSemantics: true,
              child: InkWell(
                onTap: onTap,
                onLongPress: onLongPress,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(8, 8, 36, 8),
                  child: Row(
                    children: [
                      _Thumb(
                        image: e.thumbnail,
                        ms: ms,
                        xml: (scene?.templateLink ?? '').startsWith('xml:'),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              e.inspection == null ? '' : e.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: _sg(16, _b, 20),
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: 168,
                              child: Column(
                                spacing: 4,
                                children: [
                                  Row(
                                    children: [
                                      if (ratio != null)
                                        _Detail('ic_project_list_ratio', ratio),
                                      _Detail('ic_project_list_res', res),
                                    ],
                                  ),
                                  Row(
                                    children: [
                                      _Detail(
                                        'ic_project_list_size',
                                        sizeLabel(e.bytes.length),
                                      ),
                                      _Detail(
                                        'ic_project_list_fps',
                                        fps == null
                                            ? '?fps'
                                            : '${fps == fps.roundToDouble() ? fps.round() : fps.toStringAsFixed(2)}fps',
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              right: 0,
              top: 24,
              width: 48,
              height: 48,
              child: IconButton(
                tooltip: 'More',
                onPressed: selecting ? null : onMenu,
                icon: const AmIcon(
                  'ic_more_horiz_white_24dp',
                  width: 24,
                  height: 24,
                  color: _H.grey,
                ),
              ),
            ),
            if (selecting && !selected)
              Positioned.fill(
                right: 36,
                child: const IgnorePointer(
                  child: ColoredBox(color: Color(0x80ffffff)),
                ),
              ),
          ],
        ),
      ),
    );
    return SizedBox(
      height: 96,
      child: Stack(
        children: [
          Positioned(
            left: 2,
            top: 0,
            bottom: 0,
            child: Center(
              child: SizedBox.square(
                dimension: 20,
                // The row's tap selects it, as in AM; the radio only shows the state.
                child: IgnorePointer(
                  child: RadioGroup<bool>(
                    groupValue: selected,
                    onChanged: (_) {},
                    child: const Radio<bool>(
                      value: true,
                      activeColor: _H.ink,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ),
              ),
            ),
          ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 300),
            left: selecting ? 40 : 0,
            right: selecting ? -40 : 0,
            top: 0,
            bottom: 0,
            child: card,
          ),
        ],
      ),
    );
  }

  /// AM's ratio and resolution labels (row:3183-3204), integer math as in AM.
  static (String?, String) _ratio(int? w, int? h) {
    if (w == null || h == null) return (null, '?');
    if (w == h * 16 ~/ 9) return ('16:9', '${h}p');
    if (w == h * 9 ~/ 16) return ('9:16', '${w}p');
    if (w == h * 4 ~/ 3) return ('4:3', '${h}p');
    if (w == h) return ('1:1', '${w}p');
    return (null, '${w}x$h');
  }
}

/// 2.7: the thumbnail square with its duration tag.
class _Thumb extends StatelessWidget {
  const _Thumb({required this.image, required this.ms, this.xml = false});

  final ui.Image? image;
  final int? ms;

  /// AM's blue "XML" tag on an original imported from XML (PI isXml).
  final bool xml;

  /// hh:mm:ss, always three groups.
  static String durationLabel(int ms) {
    final s = ms ~/ 1000;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(s ~/ 3600)}:${two(s ~/ 60 % 60)}:${two(s % 60)}';
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: Container(
      width: 80,
      height: 80,
      color: _H.thumbBack,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (image != null) RawImage(image: image, fit: BoxFit.contain),
          if (xml)
            Positioned(
              left: 4,
              top: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: const Color(0xff528cfc),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text('XML', style: _sg(10, _m, 10, color: Colors.white)),
              ),
            ),
          if (ms != null)
            Positioned(
              left: 4,
              bottom: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: _H.ink,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  durationLabel(ms!),
                  style: _sg(12, _m, 16, color: Colors.white),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _Detail extends StatelessWidget {
  const _Detail(this.icon, this.text);

  final String icon, text;

  @override
  Widget build(BuildContext context) => Expanded(
    child: SizedBox(
      height: 16,
      child: Row(
        children: [
          AmIcon(icon, width: 16, height: 16, color: _H.grey),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _sg(12, _r, 16, color: _H.detailText),
            ),
          ),
        ],
      ),
    ),
  );
}

/// 2.13: no header, the title, the line and the arrow down to the add button.
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.elements});

  final bool elements;

  @override
  // Centered in the page, and scrolls when the page is too short for it.
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 35),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              elements ? 'No elements... yet!' : 'No projects... yet!',
              textAlign: TextAlign.center,
              style: _sg(24, _b, 30, color: const Color(0xff1f2239)),
            ),
            const SizedBox(height: 8),
            Text.rich(
              TextSpan(
                text: 'Unleash your imagination,\n',
                children: [
                  TextSpan(
                    text: elements ? 'create an element' : 'create a project',
                    style: const TextStyle(fontWeight: _b),
                  ),
                ],
              ),
              textAlign: TextAlign.center,
              style: _sg(16, _r, 20, color: const Color(0xff1f2239)),
            ),
            const SizedBox(height: 30),
            const AmIcon('ic_project_list_empty_state', width: 46, height: 135),
          ],
        ),
      ),
    ),
  );
}

/// A Tools tab row: what the tool does, and a spinner while it gets ready.
class _ToolCard extends StatelessWidget {
  const _ToolCard({
    required this.icon,
    required this.title,
    required this.text,
    required this.busy,
    required this.onTap,
  });

  final IconData icon;
  final String title, text;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      boxShadow: _shadow(),
    ),
    clipBehavior: Clip.antiAlias,
    child: Material(
      color: Colors.white,
      child: InkWell(
        onTap: busy ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: _H.ink,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: busy
                    ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: CircularProgressIndicator(
                          strokeWidth: 3,
                          color: AmColors.accent,
                        ),
                      )
                    : Icon(icon, size: 28, color: AmColors.accent),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(title, style: _sg(16, _b, 20)),
                    Text(
                      text,
                      style: _sg(13, _r, 17, color: const Color(0xff53565e)),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: Color(0xff8c8e93)),
            ],
          ),
        ),
      ),
    ),
  );
}

class _UploadCard extends StatelessWidget {
  const _UploadCard({required this.onUpload});

  final VoidCallback onUpload;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 93,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: _shadow(),
      ),
      child: Row(
        children: [
          const AmIcon('ic_xml_upload', width: 64, height: 64),
          const SizedBox(width: 10),
          Expanded(child: Text(tr('Import project'), style: _sg(18, _b, 24))),
          TextButton(
            onPressed: onUpload,
            style: TextButton.styleFrom(
              backgroundColor: _H.uploadButton,
              foregroundColor: _H.ink,
              shape: const StadiumBorder(),
              minimumSize: const Size(92, 48),
              padding: const EdgeInsets.symmetric(horizontal: 20),
              textStyle: _sg(18, _b, 24),
            ),
            child: Text(tr('Import')),
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard(this.message, {this.onDelete});

  final String message;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) => _Card(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.error_outline, color: _H.error),
        const SizedBox(width: 12),
        Expanded(child: _BodyText(message)),
        if (onDelete != null)
          IconButton(
            tooltip: 'Select',
            onPressed: onDelete,
            icon: const Icon(Icons.check_circle_outline, color: _H.ink),
          ),
      ],
    ),
  );
}

class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
    ),
    child: child,
  );
}

class _BodyText extends StatelessWidget {
  const _BodyText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(text, style: _sg(15, _r, 19.5));
}

// ---- Drawer and About (3.2, 3.3)

/// AM's drawer. Low Quality Preview, Demo Mode and Audio Resampling are left out until
/// Motive has what they switch; the rest of AM's rows need its servers.
class _SettingsDrawer extends StatefulWidget {
  const _SettingsDrawer({required this.store, required this.onRestored});

  final Future<ProjectStore> store;

  /// Reads the project list again, after Restore added projects.
  final VoidCallback onRestored;

  @override
  State<_SettingsDrawer> createState() => _SettingsDrawerState();
}

class _SettingsDrawerState extends State<_SettingsDrawer> {
  // MainActivity:175, the choices of the Default Layer Duration popup, in seconds.
  static const _durations = [
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    15,
    20,
    25,
    30,
    45,
    60,
  ];

  @override
  void initState() {
    super.initState();
    defaultLayerDuration.ready.then((_) => mounted ? setState(() {}) : null);
  }

  /// A settings group row with a value box that opens a menu of [choices].
  Widget _menuRow<T>(
    String label,
    String shown,
    List<(T, String)> choices,
    T current,
    ValueChanged<T> onPick,
  ) => Container(
    height: 44,
    padding: const EdgeInsets.symmetric(horizontal: 15),
    decoration: BoxDecoration(
      color: const Color(0xffeaeaec),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Colors.black,
            ),
          ),
        ),
        Builder(
          builder: (box) => Material(
            color: Colors.white,
            borderRadius: BorderRadius.circular(6),
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () async {
                final r = box.findRenderObject()! as RenderBox;
                final at = r.localToGlobal(Offset.zero);
                final picked = await showMenu<T>(
                  context: context,
                  color: Colors.white,
                  position: RelativeRect.fromLTRB(
                    at.dx,
                    at.dy + r.size.height,
                    at.dx + r.size.width,
                    0,
                  ),
                  items: [
                    for (final (v, text) in choices)
                      CheckedPopupMenuItem(
                        value: v,
                        checked: v == current,
                        child: Text(text),
                      ),
                  ],
                );
                if (picked != null) onPick(picked);
              },
              child: SizedBox(
                width: 130,
                height: 37,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          shown,
                          style: const TextStyle(
                            fontSize: 15,
                            color: Color(0xff1e2239),
                          ),
                        ),
                      ),
                      const AmIcon(
                        'ac_dropdown_indicator',
                        color: Color(0xff1e2239),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  /// Opens a page that works on the projects folder; the in-memory store of tests has none.
  Future<void> _diskPage(
    NavigatorState nav,
    Widget Function(DiskProjectStore s) page,
  ) async {
    final s = await widget.store;
    if (s is DiskProjectStore) {
      await nav.push(MaterialPageRoute<void>(builder: (_) => page(s)));
    }
  }

  /// AM's settings group (round_rect6dp_nor_g1) with the Default Layer Duration row.
  Widget _durationRow() {
    final secs = defaultLayerDuration.value ~/ 1000;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 15),
      decoration: BoxDecoration(
        color: const Color(0xffeaeaec),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              tr('Default Layer Duration'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: Colors.black,
              ),
            ),
          ),
          Builder(
            builder: (box) => Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(6),
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () async {
                  final r = box.findRenderObject()! as RenderBox;
                  final at = r.localToGlobal(Offset.zero);
                  final picked = await showMenu<int>(
                    context: context,
                    color: Colors.white,
                    position: RelativeRect.fromLTRB(
                      at.dx,
                      at.dy + r.size.height,
                      at.dx + r.size.width,
                      0,
                    ),
                    items: [
                      for (final s in _durations)
                        CheckedPopupMenuItem(
                          value: s,
                          checked: s == secs,
                          child: Text('${s}s'),
                        ),
                    ],
                  );
                  if (picked != null) {
                    setState(() => defaultLayerDuration.set(picked * 1000));
                  }
                },
                child: SizedBox(
                  width: 90,
                  height: 37,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${secs}s',
                            style: const TextStyle(
                              fontSize: 15,
                              color: Color(0xff1e2239),
                            ),
                          ),
                        ),
                        const AmIcon(
                          'ac_dropdown_indicator',
                          color: Color(0xff1e2239),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, String label, VoidCallback onTap) =>
      Padding(
        padding: const EdgeInsets.only(top: 15),
        child: Material(
          color: const Color(0xffeaeaec),
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () {
              Navigator.of(context).pop(); // AM closes the drawer first.
              onTap();
            },
            child: SizedBox(
              height: 44,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 15),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.black,
                        ),
                      ),
                    ),
                    const AmIcon('ic_tutorial_cue', width: 24, height: 24),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final nav = Navigator.of(context);
    return Drawer(
      width: 280,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: ListView(
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 5, bottom: 10),
                child: SizedBox(
                  height: 50,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      tr('Settings'),
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: Colors.black,
                      ),
                    ),
                  ),
                ),
              ),
              _durationRow(),
              const SizedBox(height: 15),
              _menuRow(
                tr('Language'),
                appIndonesian.value ? 'Indonesia' : 'English',
                const [(false, 'English'), (true, 'Indonesia')],
                appIndonesian.value,
                setIndonesian,
              ),
              _row(
                context,
                tr('Storage'),
                () => _diskPage(nav, (s) => StoragePage(store: s)),
              ),
              _row(
                context,
                tr('Backup & Restore'),
                () => _diskPage(
                  nav,
                  (s) => BackupPage(store: s, onRestored: widget.onRestored),
                ),
              ),
              _row(
                context,
                tr('Fonts'),
                () => nav.push(
                  MaterialPageRoute<void>(builder: (_) => const FontsPage()),
                ),
              ),
              _row(
                context,
                tr('Usage Stats'),
                () => _diskPage(nav, (s) => UsageStatsPage(store: s)),
              ),
              _row(
                context,
                tr('Error Log'),
                () => nav.push(
                  MaterialPageRoute<void>(builder: (_) => const ErrorLogPage()),
                ),
              ),
              _row(
                context,
                tr('Check for Updates'),
                () => nav.push(
                  MaterialPageRoute<void>(builder: (_) => const UpdatePage()),
                ),
              ),
              _row(
                context,
                tr('Developer'),
                () => nav.push(
                  MaterialPageRoute<void>(
                    builder: (_) => const DeveloperPage(),
                  ),
                ),
              ),
              _row(
                context,
                tr('About'),
                () => nav.push(
                  MaterialPageRoute<void>(builder: (_) => const AboutPage()),
                ),
              ),
              _row(
                context,
                tr('Open Source Libraries'),
                () => nav.push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const LicensePage(applicationName: 'Motive'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// AM's AboutActivity (appendix C.2) with the rows Motive can fill: no website, chipset,
/// codecs or support code.
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  Map<String, Object?>? _info;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid) {
      _info = {'system': Platform.operatingSystemVersion};
      return;
    }
    const MethodChannel('motive/media')
        .invokeMapMethod<String, Object?>('about')
        .then(
          (m) => mounted ? setState(() => _info = m ?? {}) : null,
          onError: (Object e) =>
              mounted ? setState(() => _error = 'Not available: $e') : null,
        );
  }

  @override
  Widget build(BuildContext context) {
    const text = Color(0xff1e2239);
    final i = _info;
    String bytes(String free, String total) =>
        i?[free] is int && i?[total] is int
        ? '${sizeLabel(i![free] as int)} available / ${sizeLabel(i[total] as int)} total'
        : '';
    final rows = [
      ('Version', i?['version'] as String? ?? ''),
      ('Device', i?['device'] as String? ?? ''),
      ('System', i?['system'] as String? ?? ''),
      ('RAM', bytes('ramFree', 'ramTotal')),
      ('Storage', bytes('storageFree', 'storageTotal')),
      (
        'Languages',
        ui.PlatformDispatcher.instance.locales
            .map((l) => l.toLanguageTag())
            .join(','),
      ),
    ];
    return PhoneWidth(
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: Colors.white,
          body: Column(
            children: [
              Container(
                color: text,
                child: SafeArea(
                  bottom: false,
                  child: Column(
                    children: [
                      Row(
                        children: [
                          SizedBox.square(
                            dimension: 50,
                            child: IconButton(
                              tooltip: 'Back',
                              onPressed: () => Navigator.of(context).pop(),
                              icon: const AmIcon(
                                'ac_ic_back',
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                      // AM's logo stands here; Motive has none yet.
                      const SizedBox(
                        height: 166,
                        child: Center(
                          child: Text(
                            'Motive',
                            style: TextStyle(
                              fontFamily: 'SpaceGrotesk',
                              fontSize: 48,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 42),
              if (i == null && _error == null)
                const CircularProgressIndicator()
              else if (_error != null)
                Text(_error!, style: const TextStyle(color: _H.error))
              else
                Padding(
                  padding: const EdgeInsets.only(left: 32, right: 20),
                  child: Table(
                    columnWidths: const {0: IntrinsicColumnWidth()},
                    defaultVerticalAlignment:
                        TableCellVerticalAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      for (final (label, value) in rows)
                        TableRow(
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 5),
                              child: Text(
                                label,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: text,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(
                                left: 20,
                                bottom: 5,
                              ),
                              child: Text(
                                value,
                                maxLines: label == 'Version' ? 1 : null,
                                style: TextStyle(
                                  fontSize: label == 'Version' ? 18 : 12,
                                  color: text,
                                ),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Import: paste a link to an .xml or .amproj file, or choose one on the phone. Pops the link,
/// [file], or null.
class _ImportDialog extends StatefulWidget {
  const _ImportDialog();

  static const file = '\u0000file';

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  final _link = TextEditingController();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  void _go() {
    final url = _link.text.trim();
    if (url.isNotEmpty) Navigator.of(context).pop(url);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: Colors.white,
    surfaceTintColor: Colors.transparent,
    title: Text(tr('Import project'), style: _sg(20, _b, 26)),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Paste a link to a project package (.amproj) or an XML export, or choose a '
          'file on this phone.',
          style: _sg(14, _r, 19, color: _H.detailText),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _link,
          autofocus: true,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _go(),
          onChanged: (_) => setState(() {}),
          style: _sg(15, _r, 20),
          decoration: const InputDecoration(
            hintText: 'https://',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(_ImportDialog.file),
        child: const Text('Choose File'),
      ),
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _link.text.trim().isEmpty ? null : _go,
        child: Text(tr('Import')),
      ),
    ],
  );
}

/// How far a link's download is: the bytes so far against the size, and a bar (moving on its
/// own when the server gives no size).
class _DownloadBar extends StatelessWidget {
  const _DownloadBar({required this.got, required this.total});

  final int got;
  final int? total;

  @override
  Widget build(BuildContext context) {
    final total = this.total;
    final value = total == null || total == 0 ? null : got / total;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _BodyText(
          total == null
              ? 'Downloading… ${sizeLabel(got)}'
              : 'Downloading… ${sizeLabel(got)} / ${sizeLabel(total)}',
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: value,
            minHeight: 6,
            semanticsLabel: 'Download progress',
          ),
        ),
      ],
    );
  }
}
