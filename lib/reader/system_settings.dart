import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import '../platform/windows_pdf_association.dart';

/// Presentation states of the System settings page. The portable copy is
/// decided before any native query so it can never claim an installed copy's
/// registration.
enum SystemAssociationView {
  checking,
  other,
  current,
  unknown,
  unregistered,
  portable,
}

/// Centralized copy for the System page. The rest of the application keeps its
/// existing Chinese interface; these strings are the only new user-visible
/// text for the association flow.
abstract final class SystemSettingsText {
  static const String hint = '搜索 .pdf，选择 LumaLeaf Reader，再确认。';
  static const String manualSteps =
      '请在 Windows 设置中打开「应用 → 默认应用」，搜索 .pdf，然后选择 LumaLeaf Reader。';
  static const String registeredExplanation =
      '重新运行安装程序，并勾选「在 Windows 中注册为 PDF 阅读器」。注册前不会显示成功。';
  static const String portableExplanation =
      '安装版可以按你的选择出现在「打开方式」中，不会自动更改当前默认应用。'
      '与安装版并存时，这个状态只描述当前这份便携副本。';

  static String title(SystemAssociationView view) => switch (view) {
    SystemAssociationView.checking => '正在检查默认应用…',
    SystemAssociationView.other => '还未设为默认 PDF 阅读器',
    SystemAssociationView.current => '已是默认 PDF 阅读器',
    SystemAssociationView.unknown => '无法确认当前默认应用',
    SystemAssociationView.unregistered => '此副本尚未注册为 PDF 阅读器',
    SystemAssociationView.portable => '此副本不会注册到 Windows',
  };

  static bool showsHint(SystemAssociationView view) => switch (view) {
    SystemAssociationView.other ||
    SystemAssociationView.current ||
    SystemAssociationView.unknown => true,
    _ => false,
  };
}

/// Owns the System page's query state. Queries happen on entering the page and
/// when the application returns to the foreground while the page is visible.
/// Results that arrive after leaving the page are dropped.
class SystemSettingsController extends ChangeNotifier
    with WidgetsBindingObserver {
  SystemSettingsController({
    required PdfAssociationService service,
    required bool installed,
    bool? windows,
  }) : _service = service,
       _installed = installed,
       _windows = windows ?? Platform.isWindows {
    WidgetsBinding.instance.addObserver(this);
  }

  final PdfAssociationService _service;
  final bool _installed;
  final bool _windows;

  SystemAssociationView _view = SystemAssociationView.checking;
  bool _querying = false;
  bool _launching = false;
  bool _launchFailed = false;
  bool _expanded = false;
  bool _visible = false;
  bool _disposed = false;
  int _revision = 0;

  SystemAssociationView get view => _view;
  bool get querying => _querying;
  bool get launching => _launching;
  bool get launchFailed => _launchFailed;
  bool get expanded => _expanded;
  bool get available => _windows;
  bool get installed => _installed;

  /// Marks the page visible or hidden. Leaving invalidates any in-flight query
  /// and clears transient failures so re-entering starts from a clean state.
  void setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    if (!visible) {
      _revision++;
      _querying = false;
      _launching = false;
      _launchFailed = false;
      _expanded = false;
      return;
    }
    unawaited(refresh());
  }

  Future<void> refresh() async {
    if (!_windows || _disposed || !_visible) return;
    if (_installed && _querying) return;
    final revision = ++_revision;
    _launchFailed = false;
    if (!_installed) {
      _view = SystemAssociationView.portable;
      _querying = false;
      notifyListeners();
      return;
    }
    _querying = true;
    notifyListeners();
    final status = await _service.queryPdfAssociation();
    if (_disposed || revision != _revision) return;
    _querying = false;
    _view = switch (status) {
      PdfAssociationStatus.current => SystemAssociationView.current,
      PdfAssociationStatus.other => SystemAssociationView.other,
      PdfAssociationStatus.unknown => SystemAssociationView.unknown,
      PdfAssociationStatus.unregistered => SystemAssociationView.unregistered,
    };
    notifyListeners();
  }

  /// Only a user action calls this. Repeated taps while a launch is pending are
  /// ignored, and a portable copy never opens the system page.
  Future<void> openSettings() async {
    if (!_windows || !_installed || _launching || _disposed) return;
    _launching = true;
    _launchFailed = false;
    notifyListeners();
    final result = await _service.openDefaultApps();
    if (_disposed) return;
    _launching = false;
    _launchFailed = result == DefaultAppsLaunch.failed;
    notifyListeners();
  }

  void toggleExplanation() {
    _expanded = !_expanded;
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _visible && _installed) {
      unawaited(refresh());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _revision++;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// The System tab body. It only asks the controller to query while mounted.
class SystemSettingsPane extends StatefulWidget {
  const SystemSettingsPane({
    super.key,
    required this.controller,
    required this.colors,
    required this.motion,
  });

  final SystemSettingsController controller;
  final InkColors colors;
  final bool motion;

  @override
  State<SystemSettingsPane> createState() => _SystemSettingsPaneState();
}

class _SystemSettingsPaneState extends State<SystemSettingsPane> {
  bool _copied = false;

  InkColors get c => widget.colors;
  SystemSettingsController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.setVisible(true);
  }

  @override
  void dispose() {
    controller.setVisible(false);
    super.dispose();
  }

  Future<void> _copySteps() async {
    var copied = true;
    try {
      await Clipboard.setData(
        const ClipboardData(text: SystemSettingsText.manualSteps),
      );
    } on PlatformException {
      copied = false;
    }
    if (mounted) setState(() => _copied = copied);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final view = controller.view;
      final c = this.c;
      final external =
          view == SystemAssociationView.other ||
          view == SystemAssociationView.current ||
          view == SystemAssociationView.unknown;
      final label = switch (view) {
        SystemAssociationView.current => '管理默认应用',
        SystemAssociationView.unregistered =>
          controller.expanded ? '收起' : '查看注册步骤',
        SystemAssociationView.portable =>
          controller.expanded ? '收起' : '查看安装版说明',
        _ => '打开 Windows 设置',
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 10),
            child: Wrap(
              spacing: 12,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (view == SystemAssociationView.checking)
                  SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: c.accent,
                      semanticsLabel: SystemSettingsText.title(view),
                    ),
                  )
                else
                  Icon(
                    switch (view) {
                      SystemAssociationView.current =>
                        Icons.check_circle_outline_rounded,
                      SystemAssociationView.other =>
                        Icons.radio_button_unchecked_rounded,
                      SystemAssociationView.unknown =>
                        Icons.help_outline_rounded,
                      SystemAssociationView.unregistered =>
                        Icons.link_off_rounded,
                      SystemAssociationView.portable => Icons.computer_outlined,
                      SystemAssociationView.checking =>
                        Icons.hourglass_empty_rounded,
                    },
                    size: 20,
                    color: view == SystemAssociationView.current
                        ? c.accent
                        : c.textSecondary,
                  ),
                Text(
                  SystemSettingsText.title(view),
                  style: T.ui14.copyWith(
                    color: c.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          if (SystemSettingsText.showsHint(view))
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                SystemSettingsText.hint,
                style: T.ui12.copyWith(color: c.textSecondary, height: 1.5),
              ),
            ),
          if (controller.expanded)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.chrome,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  view == SystemAssociationView.portable
                      ? SystemSettingsText.portableExplanation
                      : SystemSettingsText.registeredExplanation,
                  style: T.ui12.copyWith(color: c.textSecondary, height: 1.55),
                ),
              ),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (view == SystemAssociationView.unregistered ||
                  view == SystemAssociationView.portable)
                _link(
                  label: label,
                  icon: null,
                  onPressed: controller.toggleExplanation,
                )
              else
                _link(
                  label: label,
                  icon: external ? Icons.open_in_new_rounded : null,
                  onPressed: view == SystemAssociationView.checking
                      ? null
                      : controller.openSettings,
                ),
              if (view == SystemAssociationView.unknown)
                _link(
                  label: '重新检查',
                  icon: Icons.refresh_rounded,
                  onPressed: controller.querying ? null : controller.refresh,
                ),
            ],
          ),
          if (controller.launchFailed)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.chrome,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      SystemSettingsText.manualSteps,
                      style: T.ui12.copyWith(color: c.text, height: 1.55),
                    ),
                    const SizedBox(height: 6),
                    _link(
                      label: _copied ? '已复制操作步骤' : '复制操作步骤',
                      icon: Icons.copy_outlined,
                      onPressed: _copySteps,
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 16),
        ],
      );
    },
  );

  Widget _link({
    required String label,
    required IconData? icon,
    required VoidCallback? onPressed,
  }) => TextButton.icon(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: c.text,
      disabledForegroundColor: c.textSecondary,
      textStyle: T.ui13,
      minimumSize: const Size(0, 32),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      animationDuration: widget.motion
          ? const Duration(milliseconds: 140)
          : Duration.zero,
    ),
    icon: icon == null ? null : Icon(icon, size: 15),
    label: Text(label),
  );
}
