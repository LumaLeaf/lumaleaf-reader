import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';
import 'package:quirewise_pdf/quirewise_pdf.dart';

import '../document_contract.dart';
import '../file_operations.dart';
import 'document_properties.dart';

Future<void> showDocumentProperties(
  BuildContext context, {
  required DocumentInfo? document,
  required PageGeometry? page,
  required int pageIndex,
  Future<PageGeometry?> Function(int page)? pageLoader,
  DocumentFileService? fileService,
  required InkColors colors,
  required bool motion,
}) async {
  final previous = FocusManager.instance.primaryFocus;
  await showDialog<void>(
    context: context,
    barrierColor: const Color(0x4611151e),
    animationStyle: motion ? null : AnimationStyle.noAnimation,
    builder: (_) => DocumentPropertiesDialog(
      document: document,
      page: page,
      pageIndex: pageIndex,
      pageLoader: pageLoader,
      fileService: fileService,
      colors: colors,
      motion: motion,
    ),
  );
  if (previous != null && previous.context != null) {
    previous.requestFocus();
  }
}

class DocumentPropertiesDialog extends StatefulWidget {
  const DocumentPropertiesDialog({
    super.key,
    required this.document,
    required this.page,
    required this.pageIndex,
    this.pageLoader,
    this.fileService,
    required this.colors,
    required this.motion,
  });

  final DocumentInfo? document;
  final PageGeometry? page;
  final int pageIndex;
  final Future<PageGeometry?> Function(int page)? pageLoader;
  final DocumentFileService? fileService;
  final InkColors colors;
  final bool motion;

  @override
  State<DocumentPropertiesDialog> createState() =>
      _DocumentPropertiesDialogState();
}

class _DocumentPropertiesDialogState extends State<DocumentPropertiesDialog> {
  late final DocumentPropertiesController _properties;
  String? _message;

  InkColors get c => widget.colors;

  @override
  void initState() {
    super.initState();
    _properties = DocumentPropertiesController(
      document: widget.document,
      page: widget.page,
      pageIndex: widget.pageIndex,
      pageLoader: widget.pageLoader,
      fileService: widget.fileService,
    );
  }

  @override
  void dispose() {
    _properties.dispose();
    super.dispose();
  }

  Future<void> _copy(String text, String message) async {
    var next = message;
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException {
      next = '未能访问剪贴板';
    } on MissingPluginException {
      next = '未能访问剪贴板';
    }
    if (mounted) setState(() => _message = next);
  }

  Future<void> _reveal() async {
    final opened = await _properties.revealInFolder();
    if (!mounted) return;
    setState(() => _message = opened ? '已打开所在的文件夹' : '未能打开文件夹');
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final width = math.min(560.0, media.width - 24);
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      backgroundColor: c.surface,
      elevation: 20,
      shadowColor: const Color(0x5512161c),
      shape: RoundedRectangleBorder(
        side: BorderSide(color: c.chromeLine),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            Navigator.of(context).pop();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: width,
            maxHeight: media.height - 48,
          ),
          child: SizedBox(
            width: width,
            child: ListenableBuilder(
              listenable: _properties,
              builder: (context, _) => SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '文档属性',
                            style: T.ui16.copyWith(
                              color: c.text,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭文档属性',
                          onPressed: () => Navigator.of(context).pop(),
                          constraints: const BoxConstraints.tightFor(
                            width: 32,
                            height: 32,
                          ),
                          padding: EdgeInsets.zero,
                          icon: Icon(Icons.close, size: 18, color: c.text),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SelectableText(
                      _properties.fileName,
                      style: T.ui14.copyWith(
                        color: c.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (!_properties.hasDocument) ...[
                      const SizedBox(height: 16),
                      Text(
                        '未打开文档',
                        style: T.ui13.copyWith(color: c.textSecondary),
                      ),
                    ] else ...[
                      _sectionTitle('打开的文档'),
                      _field(
                        context,
                        '总页数',
                        _properties.totalPagesLabel,
                        copyText: _properties.totalPagesLabel,
                        copyTooltip: '复制总页数',
                        copyMessage: '已复制总页数',
                        maxLines: 2,
                      ),
                      _field(
                        context,
                        '当前页',
                        (_properties.document?.pageCount ?? 0) == 0
                            ? '不可用'
                            : _properties.page == null
                            ? (_properties.pageLoading ? '正在读取当前页…' : '不可用')
                            : '第 ${_properties.currentPageIndex + 1} 页'
                                  ' / 共 ${_properties.document!.pageCount} 页',
                        maxLines: 2,
                      ),
                      _field(
                        context,
                        '当前页尺寸',
                        _properties.page == null
                            ? (_properties.pageLoading ? '正在读取当前页…' : '不可用')
                            : _properties.pageSizeLabel,
                        copyText: _properties.page == null
                            ? null
                            : _properties.pageSizeLabel,
                        copyTooltip: '复制当前页尺寸',
                        copyMessage: '已复制当前页尺寸',
                        maxLines: 2,
                      ),
                      _field(
                        context,
                        '修复',
                        _properties.repairLabel,
                        copyText: _properties.repairLabel,
                        copyTooltip: '复制修复状态',
                        copyMessage: '已复制修复状态',
                        maxLines: 3,
                      ),
                      if (_properties.encryptionLabel case final label?)
                        _field(context, '加密状态', label),
                      if (_properties.printLabel case final label?)
                        _field(context, '打印权限', label),
                      if (_properties.title != null)
                        _field(
                          context,
                          '标题',
                          _properties.title!,
                          copyText: _properties.title,
                          copyTooltip: '复制标题',
                          copyMessage: '已复制标题',
                          maxLines: 4,
                        ),
                      if (_properties.author != null)
                        _field(
                          context,
                          '作者',
                          _properties.author!,
                          copyText: _properties.author,
                          copyTooltip: '复制作者',
                          copyMessage: '已复制作者',
                          maxLines: 4,
                        ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            '尺寸单位',
                            style: T.ui12.copyWith(color: c.textSecondary),
                          ),
                          _unitButton(
                            '毫米',
                            _properties.units == PropertyUnits.millimeters,
                            () {
                              if (_properties.units !=
                                  PropertyUnits.millimeters) {
                                _properties.toggleUnits();
                              }
                            },
                          ),
                          _unitButton(
                            '英寸',
                            _properties.units == PropertyUnits.inches,
                            () {
                              if (_properties.units != PropertyUnits.inches) {
                                _properties.toggleUnits();
                              }
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Divider(height: 1, color: c.chromeLine),
                      _sectionTitle('磁盘文件'),
                      if (_properties.fileStatus == PropertyFileStatus.loading)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Text(
                            '正在读取文件信息…',
                            style: T.ui12.copyWith(color: c.textSecondary),
                          ),
                        )
                      else if (_properties.fileStatus ==
                          PropertyFileStatus.unavailable)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Text(
                            '原文件已移动或当前不可访问',
                            style: T.ui12.copyWith(color: c.textSecondary),
                          ),
                        )
                      else ...[
                        _field(
                          context,
                          '大小',
                          _properties.file == null
                              ? '不可用'
                              : formatFileSize(_properties.file!.size),
                          copyText: _properties.file == null
                              ? null
                              : formatFileSize(_properties.file!.size),
                          copyTooltip: '复制文件大小',
                          copyMessage: '已复制文件大小',
                          maxLines: 2,
                        ),
                        _field(
                          context,
                          '文件系统修改时间',
                          _properties.file == null
                              ? '不可用'
                              : formatModifiedTime(_properties.file!.modified),
                          copyText: _properties.file == null
                              ? null
                              : formatModifiedTime(_properties.file!.modified),
                          copyTooltip: '复制文件系统修改时间',
                          copyMessage: '已复制文件系统修改时间',
                          maxLines: 2,
                        ),
                      ],
                      _location(),
                    ],
                    const SizedBox(height: 12),
                    if (_message != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          _message!,
                          style: T.ui11.copyWith(color: c.textSecondary),
                        ),
                      ),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (_properties.hasDocument)
                          TextButton.icon(
                            onPressed: () =>
                                _copy(_properties.summary, '已复制摘要'),
                            style: _buttonStyle(c.text),
                            icon: const Icon(Icons.copy_outlined, size: 15),
                            label: const Text('复制摘要'),
                          ),
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          style: _buttonStyle(
                            Colors.white,
                            fill: c.solid,
                            selected: true,
                          ),
                          child: const Text('关闭'),
                        ),
                      ],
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

  Widget _sectionTitle(String title) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 4),
    child: Text(
      title,
      style: T.ui12.copyWith(
        color: c.textSecondary,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.3,
      ),
    ),
  );

  Widget _field(
    BuildContext context,
    String label,
    String value, {
    String? copyText,
    String? copyTooltip,
    String? copyMessage,
    int? maxLines,
  }) {
    final stacked =
        MediaQuery.textScalerOf(context).scale(1) > 1.35 ||
        MediaQuery.sizeOf(context).width < 460;
    final labelWidget = Text(
      label,
      style: T.ui12.copyWith(color: c.textSecondary, height: 1.4),
    );
    final valueWidget = Text(
      value,
      style: T.ui13.copyWith(color: c.text, height: 1.45),
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
    );
    final copy = copyText == null
        ? null
        : IconButton(
            tooltip: copyTooltip ?? '复制$label',
            onPressed: () => _copy(copyText, copyMessage ?? '已复制$label'),
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            padding: EdgeInsets.zero,
            icon: Icon(Icons.copy_outlined, size: 15, color: c.textSecondary),
          );
    if (stacked) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: labelWidget),
                ?copy,
              ],
            ),
            Padding(
              padding: EdgeInsets.only(top: 2, right: copy == null ? 0 : 28),
              child: valueWidget,
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 132, child: labelWidget),
          Expanded(child: valueWidget),
          ?copy,
        ],
      ),
    );
  }

  Widget _location() {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('位置', style: T.ui12.copyWith(color: c.textSecondary)),
              TextButton(
                onPressed: _properties.togglePath,
                style: _buttonStyle(c.text, padding: 6),
                child: Text(_properties.pathExpanded ? '收起路径' : '展开路径'),
              ),
              if (_properties.pathExpanded) ...[
                TextButton(
                  onPressed: () => _copy(_properties.filePath, '已复制完整路径'),
                  style: _buttonStyle(c.text, padding: 6),
                  child: const Text('复制完整路径'),
                ),
                TextButton(
                  onPressed: _reveal,
                  style: _buttonStyle(c.text, padding: 6),
                  child: const Text('在文件夹中定位'),
                ),
              ],
            ],
          ),
          if (_properties.pathExpanded)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: SelectableText(
                _properties.filePath,
                style: T.ui12.copyWith(color: c.text, height: 1.5),
              ),
            ),
        ],
      ),
    );
  }

  Widget _unitButton(String label, bool selected, VoidCallback onPressed) =>
      Semantics(
        selected: selected,
        button: true,
        child: TextButton(
          onPressed: onPressed,
          style: _buttonStyle(
            selected ? c.text : c.textSecondary,
            fill: selected ? c.accentSoft : null,
            selected: selected,
          ),
          child: Text(label),
        ),
      );

  ButtonStyle _buttonStyle(
    Color ink, {
    double width = 32,
    double padding = 10,
    Color? fill,
    bool selected = false,
  }) => TextButton.styleFrom(
    backgroundColor: fill,
    foregroundColor: ink,
    textStyle: T.ui13.copyWith(
      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
    ),
    minimumSize: Size(width, 32),
    animationDuration: widget.motion
        ? const Duration(milliseconds: 140)
        : Duration.zero,
    padding: EdgeInsets.symmetric(horizontal: padding, vertical: 4),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
}
