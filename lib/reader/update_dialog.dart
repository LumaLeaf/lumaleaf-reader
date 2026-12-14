import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:window_manager/window_manager.dart';

import 'update_schedule.dart';
import 'update_service.dart';

class ReaderBuild {
  const ReaderBuild(this.version, {required this.installed});
  final String? version;
  final bool installed;

  static final current = read(File(Platform.resolvedExecutable).parent);

  static ReaderBuild read(Directory root) {
    File file(String name) => File.fromUri(root.uri.resolve(name));
    String? version;
    try {
      final text = file('data/reader-version.txt').readAsStringSync().trim();
      if (RegExp(r'^\d+\.\d+\.\d+$').hasMatch(text)) version = text;
    } on FileSystemException {
      // A partial bundle or Flutter test runner has no reliable version.
    }
    return ReaderBuild(
      version,
      installed: file('lumaleaf-installed.marker').existsSync(),
    );
  }

  String get label => version == null
      ? '版本信息不可用'
      : 'v$version${readerPreview ? ' 预览版' : ''}  ·  ${installed ? '安装版' : '便携版'}';
}

class UpdateRow extends StatelessWidget {
  const UpdateRow({
    super.key,
    required this.colors,
    required this.motion,
    required this.schedule,
    this.beforeInstall,
  });
  final UpdateSchedule schedule;
  final InkColors colors;
  final bool motion;
  final Future<void> Function()? beforeInstall;

  @override
  Widget build(BuildContext context) {
    final build = ReaderBuild.current;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 15),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.chromeLine)),
      ),
      child: Row(
        children: [
          BrandMark.onSurface(size: 29, surface: colors.surface),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'LumaLeaf Reader',
                  style: T.ui14.copyWith(
                    color: colors.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  build.label,
                  style: T.ui12.copyWith(color: colors.textSecondary),
                ),
              ],
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: colors.text,
              textStyle: T.ui13,
              backgroundColor: colors.chrome,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
                side: BorderSide(color: colors.chromeLine),
              ),
            ),
            onPressed: build.version == null
                ? null
                : () {
                    schedule.cancel();
                    showDialog<void>(
                      context: context,
                      barrierDismissible: false,
                      animationStyle: motion
                          ? null
                          : AnimationStyle.noAnimation,
                      builder: (_) => UpdateDialog(
                        colors: colors,
                        buildInfo: build,
                        beforeInstall: beforeInstall,
                        onChecked: schedule.checked,
                      ),
                    );
                  },
            child: const Text('检查更新'),
          ),
        ],
      ),
    );
  }
}

enum _Phase {
  checking,
  current,
  available,
  downloading,
  ready,
  applying,
  saved,
  failed,
}

class UpdateDialog extends StatefulWidget {
  const UpdateDialog({
    super.key,
    required this.colors,
    required this.buildInfo,
    this.beforeInstall,
    this.service,
    this.available,
    this.onChecked,
    this.launchInstaller = _launch,
    this.saveZip = _save,
  });
  final InkColors colors;
  final ReaderBuild buildInfo;
  final UpdateService? service;
  final UpdateRelease? available;
  final VoidCallback? onChecked;
  final Future<void> Function()? beforeInstall;
  final Future<void> Function(File) launchInstaller;
  final Future<String?> Function(File) saveZip;

  static Future<void> _launch(File file) async {
    await Process.start(file.path, const [], mode: ProcessStartMode.detached);
    await windowManager.close();
  }

  static Future<String?> _save(File file) async {
    final location = await getSaveLocation(
      suggestedName: file.uri.pathSegments.last,
      acceptedTypeGroups: const [
        XTypeGroup(label: 'ZIP', extensions: ['zip']),
      ],
    );
    if (location == null) return null;
    await file.copy(location.path);
    return location.path;
  }

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  late final _service = widget.service ?? UpdateService();
  var _phase = _Phase.checking;
  UpdateRelease? _release;
  File? _file;
  double _progress = 0;
  String _message = '';
  bool get _install =>
      widget.buildInfo.installed && _release?.installer != null;
  UpdateAsset get _asset =>
      _install ? _release!.installer! : _release!.portable;

  @override
  void initState() {
    super.initState();
    _release = widget.available;
    if (_release != null) {
      _phase = _Phase.available;
    } else {
      _check();
    }
  }

  @override
  void dispose() {
    _service.close();
    if (_file != null) unawaited(_discard(_file!));
    super.dispose();
  }

  Future<void> _discard(File file) async {
    try {
      await file.delete();
      await file.parent.delete();
    } on FileSystemException {
      // The Windows installer may still be holding the file open.
    }
  }

  void _fail(Object error) {
    if (!mounted) return;
    setState(() {
      _message = switch (error) {
        FormatException() => '更新信息或文件未通过校验，已停止更新。请稍后重试。',
        FileSystemException() => '无法写入文件，请检查磁盘空间和目录权限。',
        _ when _phase == _Phase.applying =>
          _install ? '无法启动安装程序，请重试。' : '无法保存压缩包，请重试。',
        _ => '无法连接 GitHub，请检查网络后重试。',
      };
      _phase = _Phase.failed;
    });
  }

  Future<void> _check() async {
    setState(() => _phase = _Phase.checking);
    try {
      final release = await _service.check(widget.buildInfo.version!);
      if (!mounted) return;
      widget.onChecked?.call();
      setState(() {
        _release = release;
        _phase = release == null ? _Phase.current : _Phase.available;
      });
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _download() async {
    setState(() {
      _phase = _Phase.downloading;
      _progress = 0;
    });
    try {
      final file = await _service.download(_asset, (received, total) {
        if (mounted) setState(() => _progress = received / total);
      });
      if (!mounted) {
        await _discard(file);
        return;
      }
      setState(() {
        _file = file;
        _phase = _Phase.ready;
      });
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _apply() async {
    setState(() => _phase = _Phase.applying);
    final file = _file!;
    try {
      if (_install) {
        await widget.beforeInstall?.call();
        // The user can leave this dialog open indefinitely after downloading.
        if ((await sha256.bind(file.openRead()).single).toString() !=
            _asset.sha256) {
          _file = null;
          await _discard(file);
          throw const FormatException('Installer changed');
        }
        if (!mounted) return;
        await widget.launchInstaller(file);
        _file = null;
      } else {
        final path = await widget.saveZip(file);
        if (!mounted) return;
        setState(() {
          _phase = path == null ? _Phase.ready : _Phase.saved;
          _message = path ?? '';
        });
      }
    } catch (error) {
      if (error is FileSystemException && !await file.exists()) _file = null;
      _fail(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final locked = _phase == _Phase.applying;
    final downloading = _phase == _Phase.downloading;
    final checking = _phase == _Phase.checking;
    final (title, detail) = switch (_phase) {
      _Phase.checking => ('正在检查更新', '正在获取 GitHub 上的最新稳定版。'),
      _Phase.current => ('暂无可用更新', '当前版本已是最新或高于已发布的稳定版。'),
      _Phase.available => (
        '发现新版本 ${_release!.version}',
        '${_install ? 'Windows 安装包' : '便携版 ZIP'}  ·  ${(_asset.size / 1048576).toStringAsFixed(1)} MB\n${_install
            ? '下载后可选择何时退出并安装。'
            : widget.buildInfo.installed
            ? '此版本仅提供便携包，请解压到新目录使用。'
            : '下载后请将整个压缩包解压到新目录。'}',
      ),
      _Phase.downloading => (
        _progress == 1 ? '正在校验文件' : '正在下载更新',
        '${_release!.version}  ·  ${(_progress * 100).floor()}%',
      ),
      _Phase.ready => (
        '更新包已通过校验',
        _install ? '安装前将保存阅读位置和设置，并关闭当前窗口。' : '选择保存位置，然后将 ZIP 完整解压到新目录。',
      ),
      _Phase.applying => (_install ? '正在准备安装' : '正在保存压缩包', '请稍候…'),
      _Phase.saved => ('便携包已保存', '请将以下文件完整解压到新目录。\n$_message'),
      _Phase.failed => ('更新未完成', _message),
    };
    final (action, callback) = switch (_phase) {
      _Phase.available => (_install ? '下载安装包' : '下载便携包', _download),
      _Phase.ready => (_install ? '退出并安装' : '另存为 ZIP', _apply),
      _Phase.failed => (
        '重试',
        _file != null
            ? _apply
            : _release != null
            ? _download
            : _check,
      ),
      _ => ('', null),
    };
    return PopScope(
      canPop: !locked,
      child: Dialog(
        backgroundColor: c.surface,
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.chromeLine),
        ),
        child: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    BrandMark.onSurface(size: 22, surface: c.surface),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        'LumaLeaf Reader  ·  ${widget.buildInfo.label}',
                        style: T.ui12.copyWith(color: c.textSecondary),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    title,
                    style: T.ui20.copyWith(
                      color: c.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  detail,
                  style: T.ui13.copyWith(color: c.textSecondary, height: 1.6),
                ),
                if (checking || downloading) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(
                    value: checking ? null : _progress,
                    color: c.accent,
                    backgroundColor: c.chromeLine,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ],
                const SizedBox(height: 20),
                Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    spacing: 8,
                    children: [
                      if (!locked)
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          style: TextButton.styleFrom(
                            foregroundColor: c.textSecondary,
                            textStyle: T.ui13,
                          ),
                          child: Text(checking || downloading ? '取消' : '关闭'),
                        ),
                      if (callback != null)
                        FilledButton(
                          onPressed: callback,
                          style: FilledButton.styleFrom(
                            backgroundColor: c.solid,
                            foregroundColor: Colors.white,
                            textStyle: T.ui13,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ),
                          child: Text(action),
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
}
