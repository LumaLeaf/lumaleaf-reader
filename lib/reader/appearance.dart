import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import '../platform/windows_pdf_association.dart';
import 'recents.dart';
import 'system_settings.dart';
import 'update_dialog.dart';
import 'update_schedule.dart';

enum _Desk {
  auto('自动', null),
  light('浅灰', Color(0xFFE8E9EB)),
  dark('深灰', Color(0xFF303134)),
  beige('米色', Color(0xFFE6E2D4));

  const _Desk(this.label, this.color);
  final String label;
  final Color? color;
}

enum _SettingsTab { appearance, system, update }

class Appearance extends ChangeNotifier with WidgetsBindingObserver {
  Appearance({
    File? file,
    PdfAssociationService? association,
    bool? installed,
    bool? windows,
  }) : _file =
           file ??
           File.fromUri(RecentsStore.directory.uri.resolve('appearance.json')),
       _association = association,
       _installed = installed,
       _windows = windows {
    WidgetsBinding.instance.addObserver(this);
  }

  final File _file;
  PdfAssociationService? _association;
  final bool? _installed;
  final bool? _windows;
  late final updates = UpdateSchedule(_changed);
  var _mode = ThemeMode.light;
  var _palette = InkPalette.graphite;
  var _density = 1.0;
  var _desk = _Desk.auto;
  var _motion = true;
  var _grid = false;
  bool _forced = false;
  bool _disposed = false;
  bool _edited = false;
  bool _showing = false;
  Future<void> _pending = Future.value();

  /// Injected in tests; the real channel is only created when the System page
  /// actually needs it.
  PdfAssociationService get association =>
      _association ??= WindowsPdfAssociationService();

  bool get installed => _installed ?? ReaderBuild.current.installed;

  bool get windows => _windows ?? Platform.isWindows;

  Future<void> get saved => _pending;
  double get density => _density;
  bool get motion => _motion;
  bool get grid => _grid;
  set grid(bool value) {
    if (_grid == value) return;
    _grid = value;
    _changed();
  }

  ThemeMode get _activeMode => _forced ? ThemeMode.dark : _mode;
  bool get dark => switch (_activeMode) {
    ThemeMode.dark => true,
    ThemeMode.light => false,
    ThemeMode.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark,
  };

  InkColors get colors => InkColors.graphite(
    isDark: dark,
    palette: _palette,
    background: _desk.color,
  );

  @override
  void didChangePlatformBrightness() {
    if (_activeMode == ThemeMode.system) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    updates.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // The command-line flag only overrides the current session.
  void forceDark() {
    _forced = true;
    notifyListeners();
  }

  void _selectMode(ThemeMode mode) {
    _forced = false;
    _mode = mode;
    _changed();
  }

  void toggleDark() => _selectMode(dark ? ThemeMode.light : ThemeMode.dark);

  void _reset() {
    _palette = InkPalette.graphite;
    _density = 1;
    _desk = _Desk.auto;
    _motion = true;
    _selectMode(ThemeMode.light);
  }

  Future<void> load() async {
    try {
      if (!await _file.exists()) return;
      final data = jsonDecode(await _file.readAsString());
      if (_disposed || _edited || data is! Map<String, dynamic>) return;
      E choice<E extends Enum>(String key, List<E> options, E fallback) =>
          options.firstWhere(
            (e) => e.name == data[key],
            orElse: () => fallback,
          );
      _mode = choice('mode', ThemeMode.values, _mode);
      _palette = choice('theme', InkPalette.values, _palette);
      _desk = choice('desk', _Desk.values, _desk);
      if (const [.85, 1.0, 1.15].contains(data['density'])) {
        _density = (data['density'] as num).toDouble();
      }
      if (data['motion'] is bool) _motion = data['motion'];
      if (data['grid'] is bool) _grid = data['grid'];
      updates.restore(data['updates']);
      notifyListeners();
    } on FileSystemException catch (error) {
      debugPrint('Appearance unavailable: $error');
    } on FormatException {
      debugPrint('Ignoring malformed appearance preferences.');
    }
  }

  void _changed() {
    _edited = true;
    final snapshot = jsonEncode({
      'theme': _palette.name,
      'mode': _mode.name,
      'density': _density,
      'desk': _desk.name,
      'motion': _motion,
      'grid': _grid,
      'updates': updates,
    });
    // Preserve ordering when dragging through several choices in quick succession.
    _pending = _pending.then((_) async {
      try {
        await _file.parent.create(recursive: true);
        final temp = File('${_file.path}.$pid.tmp');
        await temp.writeAsString(snapshot, flush: true);
        await temp.rename(_file.path);
      } on FileSystemException catch (error) {
        debugPrint('Could not save appearance: $error');
      }
    });
    notifyListeners();
  }

  Future<void> showSettings(
    BuildContext context, {
    Future<void> Function()? beforeInstall,
  }) async {
    if (_showing) return;
    _showing = true;
    try {
      await showDialog<void>(
        context: context,
        barrierColor: const Color(0x4611151e),
        animationStyle: motion ? null : AnimationStyle.noAnimation,
        builder: (context) => BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 3, sigmaY: 3),
          child: ListenableBuilder(
            listenable: this,
            builder: (_, _) =>
                _AppearanceDialog(prefs: this, beforeInstall: beforeInstall),
          ),
        ),
      );
    } finally {
      _showing = false;
    }
  }
}

class _AppearanceDialog extends StatefulWidget {
  const _AppearanceDialog({required this.prefs, this.beforeInstall});

  final Appearance prefs;
  final Future<void> Function()? beforeInstall;

  @override
  State<_AppearanceDialog> createState() => _AppearanceDialogState();
}

class _AppearanceDialogState extends State<_AppearanceDialog> {
  _SettingsTab _tab = _SettingsTab.appearance;
  SystemSettingsController? _system;

  Appearance get prefs => widget.prefs;
  Future<void> Function()? get beforeInstall => widget.beforeInstall;
  InkColors get c => prefs.colors;

  static const _names = {
    InkPalette.graphite: ('石墨', 'Graphite'),
    InkPalette.aurora: ('极光', 'Aurora'),
    InkPalette.nebula: ('星云', 'Nebula'),
    InkPalette.cobalt: ('钴蓝', 'Cobalt'),
    InkPalette.sakura: ('樱霞', 'Sakura'),
    InkPalette.mono: ('单色', 'Mono'),
  };

  @override
  void dispose() {
    _system?.dispose();
    super.dispose();
  }

  void _select(_SettingsTab tab) {
    if (tab == _tab) return;
    setState(() {
      _tab = tab;
      if (tab == _SettingsTab.system && _system == null) {
        _system = SystemSettingsController(
          service: prefs.association,
          installed: prefs.installed,
          windows: prefs.windows,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    void close() => Navigator.of(context).pop();
    final narrow = MediaQuery.sizeOf(context).width < 560;
    final tabs = <_SettingsTab, String>{
      _SettingsTab.appearance: '外观设置',
      if (prefs.windows) _SettingsTab.system: '系统',
      _SettingsTab.update: '软件更新',
    };
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      backgroundColor: c.surface,
      elevation: 20,
      shadowColor: const Color(0x5512161c),
      shape: RoundedRectangleBorder(
        side: BorderSide(color: c.chromeLine),
        borderRadius: BorderRadius.circular(15),
      ),
      child: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: narrow ? 14 : 26),
          child: DefaultTextStyle(
            style: T.ui14.copyWith(color: c.text),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 19, bottom: 9),
                  child: Row(
                    children: [
                      Expanded(
                        child: prefs.windows
                            ? Align(
                                alignment: Alignment.centerLeft,
                                child: _segments(
                                  _tab,
                                  tabs,
                                  _select,
                                  icons: narrow
                                      ? null
                                      : {
                                          _SettingsTab.appearance:
                                              Icons.palette_outlined,
                                          if (prefs.windows)
                                            _SettingsTab.system:
                                                Icons.desktop_windows_outlined,
                                          _SettingsTab.update:
                                              Icons.system_update_alt_rounded,
                                        },
                                ),
                              )
                            : Text(
                                '外观设置',
                                style: T.ui20.copyWith(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: close,
                        constraints: const BoxConstraints.tightFor(
                          width: 32,
                          height: 32,
                        ),
                        padding: EdgeInsets.zero,
                        icon: Icon(Icons.close, size: 18, color: c.text),
                      ),
                    ],
                  ),
                ),
                if (_tab == _SettingsTab.update) ...[
                  UpdateRow(
                    colors: c,
                    motion: prefs.motion,
                    beforeInstall: beforeInstall,
                    schedule: prefs.updates,
                  ),
                  _row(
                    '检查频率',
                    _segments(prefs.updates.frequency, {
                      for (final f in UpdateFrequency.values) f: f.label,
                    }, prefs.updates.select),
                  ),
                  _updateInfo(),
                ] else if (_tab == _SettingsTab.system)
                  SystemSettingsPane(
                    controller: _system!,
                    colors: c,
                    motion: prefs.motion,
                  )
                else ...[
                  _row(
                    '外观模式',
                    _segments(
                      prefs._activeMode,
                      const {
                        ThemeMode.system: '跟随系统',
                        ThemeMode.light: '浅色',
                        ThemeMode.dark: '深色',
                      },
                      prefs._selectMode,
                      icons: narrow
                          ? null
                          : const {
                              ThemeMode.system: Icons.desktop_windows_outlined,
                              ThemeMode.light: Icons.light_mode_outlined,
                              ThemeMode.dark: Icons.dark_mode_outlined,
                            },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 17, bottom: 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('主题配色'),
                        const SizedBox(height: 12),
                        LayoutBuilder(
                          builder: (_, bounds) {
                            final columns = (bounds.maxWidth / 137)
                                .floor()
                                .clamp(1, 3);
                            final width =
                                (bounds.maxWidth - 9 * (columns - 1)) / columns;
                            return Wrap(
                              spacing: 9,
                              runSpacing: 9,
                              children: [
                                for (final entry in _names.entries)
                                  SizedBox(
                                    width: width,
                                    child: _swatch(entry.key, entry.value),
                                  ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  HDivider(color: c.chromeLine),
                  _row(
                    '界面密度',
                    _segments<double>(
                      prefs.density,
                      {.85: '紧凑', 1: '标准', 1.15: '宽松'},
                      (v) {
                        prefs._density = v;
                        prefs._changed();
                      },
                    ),
                  ),
                  _row(
                    '阅读背景',
                    _segments(
                      prefs._desk,
                      {for (final d in _Desk.values) d: d.label},
                      (v) {
                        prefs._desk = v;
                        prefs._changed();
                      },
                    ),
                  ),
                  _row('动画效果', _toggle()),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 17),
                  child: Row(
                    children: [
                      if (_tab == _SettingsTab.appearance)
                        TextButton.icon(
                          onPressed: prefs._reset,
                          style: _button(c.textSecondary, padding: 6),
                          icon: const Icon(Icons.restart_alt, size: 16),
                          label: const Text('恢复默认'),
                        ),
                      const Spacer(),
                      TextButton(
                        onPressed: close,
                        style: _button(
                          Colors.white,
                          width: 82,
                          fill: c.solid,
                          selected: true,
                        ),
                        child: const Text('完成'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _updateInfo() {
    final schedule = prefs.updates;
    final last = schedule.lastCheck?.toLocal();
    String pair(int n) => n.toString().padLeft(2, '0');
    final timestamp = last == null
        ? '尚未检查'
        : '上次检查  ${last.year}-${pair(last.month)}-${pair(last.day)}  ${pair(last.hour)}:${pair(last.minute)}';
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(timestamp, style: T.ui13.copyWith(color: c.text)),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: c.chrome,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.verified_user_outlined, size: 17, color: c.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    schedule.frequency == UpdateFrequency.manual
                        ? '手动检查时才会连接 GitHub 获取稳定版信息。下载和安装均需你确认。'
                        : '到期后首次启动时检查 GitHub 稳定版。发现新版本时仅提醒，下载和安装均需你确认。',
                    style: T.ui12.copyWith(
                      color: c.textSecondary,
                      height: 1.55,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, Widget control) => Container(
    constraints: const BoxConstraints(minHeight: 65),
    padding: const EdgeInsets.symmetric(vertical: 10),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: c.chromeLine)),
    ),
    alignment: Alignment.centerLeft,
    child: SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 10,
        runSpacing: 8,
        children: [Text(label), control],
      ),
    ),
  );

  ButtonStyle _button(
    Color ink, {
    double width = 32,
    double padding = 10,
    Color? fill,
    bool selected = false,
  }) => TextButton.styleFrom(
    backgroundColor: fill,
    foregroundColor: ink,
    iconColor: ink,
    textStyle: T.ui13.copyWith(
      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
    ),
    minimumSize: Size(width, 32),
    animationDuration: prefs.motion
        ? const Duration(milliseconds: 140)
        : Duration.zero,
    padding: EdgeInsets.symmetric(horizontal: padding, vertical: 4),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  Widget _segments<V>(
    V current,
    Map<V, String> labels,
    ValueChanged<V> onSelect, {
    Map<V, IconData>? icons,
  }) => Container(
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: c.chrome,
      border: Border.all(color: c.chromeLine),
      borderRadius: BorderRadius.circular(7),
    ),
    child: Wrap(
      spacing: 2,
      runSpacing: 2,
      children: [
        for (final entry in labels.entries)
          Builder(
            builder: (context) {
              final selected = current == entry.key;
              return Semantics(
                selected: selected,
                child: TextButton(
                  onPressed: () => onSelect(entry.key),
                  style:
                      _button(
                        selected ? c.text : c.textSecondary,
                        width: 62,
                        selected: selected,
                        fill: selected ? c.surface : null,
                      ).copyWith(
                        side: selected
                            ? WidgetStatePropertyAll(
                                BorderSide(color: c.chromeLine),
                              )
                            : null,
                        elevation: WidgetStatePropertyAll(selected ? 1 : 0),
                        shadowColor: const WidgetStatePropertyAll(
                          Color(0x33111111),
                        ),
                      ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (icons != null) ...[
                        Icon(icons[entry.key], size: 15),
                        const SizedBox(width: 6),
                      ],
                      Flexible(child: Text(entry.value)),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    ),
  );

  Widget _swatch(InkPalette palette, (String, String) label) {
    final active = prefs._palette == palette;
    final accent = palette.accent(prefs.dark);
    return Semantics(
      selected: active,
      child: TextButton(
        onPressed: () {
          prefs._palette = palette;
          prefs._changed();
        },
        style: _button(c.text, fill: active ? c.accentSoft : null).copyWith(
          minimumSize: const WidgetStatePropertyAll(Size(0, 64)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 15, vertical: 6),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
          side: WidgetStateProperty.resolveWith(
            (states) => BorderSide(
              color:
                  active ||
                      states.contains(WidgetState.hovered) ||
                      states.contains(WidgetState.focused)
                  ? accent
                  : c.chromeLine,
              width: active ? 1.5 : 1,
            ),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(shape: BoxShape.circle, color: accent),
              child: active
                  ? Icon(
                      Icons.check,
                      color: prefs.dark ? Colors.black : Colors.white,
                      size: 17,
                    )
                  : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label.$1, style: T.ui14),
                  Text(
                    label.$2,
                    style: T.ui11.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toggle() => Semantics(
    label: '动画效果',
    toggled: prefs.motion,
    child: TextButton(
      onPressed: () {
        prefs._motion = !prefs.motion;
        prefs._changed();
      },
      style: _button(c.text, padding: 0),
      child: AnimatedContainer(
        duration: prefs.motion
            ? const Duration(milliseconds: 140)
            : Duration.zero,
        width: 36,
        height: 21,
        decoration: BoxDecoration(
          color: prefs.motion ? c.solid : c.textSecondary,
          borderRadius: BorderRadius.circular(21),
        ),
        alignment: prefs.motion ? Alignment.centerRight : Alignment.centerLeft,
        padding: const EdgeInsets.all(3),
        child: const DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
          ),
          child: SizedBox.square(dimension: 15),
        ),
      ),
    ),
  );
}
