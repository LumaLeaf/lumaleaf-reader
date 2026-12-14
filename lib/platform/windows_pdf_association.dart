import 'dart:async';

import 'package:flutter/services.dart';

/// How this copy relates to the effective Windows `.pdf` handler.
///
/// Only these four values cross the platform channel. No other application's
/// path or command is ever returned to Dart.
enum PdfAssociationStatus { current, other, unknown, unregistered }

/// Result of asking Windows to show its default-apps page.
enum DefaultAppsLaunch { appPageRequested, generalPageRequested, failed }

/// Read-only association queries and a fixed settings jump.
abstract interface class PdfAssociationService {
  /// Queries the effective handler and whether this copy owns the registration.
  Future<PdfAssociationStatus> queryPdfAssociation();

  /// Opens the per-app default page, falling back to the general page once.
  Future<DefaultAppsLaunch> openDefaultApps();
}

/// Windows implementation over the fixed `lumaleaf/windows_pdf_association`
/// channel. Failures end the wait as `unknown` or `failed`; they never block
/// the rest of the application.
class WindowsPdfAssociationService implements PdfAssociationService {
  WindowsPdfAssociationService({
    MethodChannel? channel,
    this.timeout = const Duration(seconds: 5),
  }) : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'lumaleaf/windows_pdf_association';

  final MethodChannel _channel;
  final Duration timeout;

  @override
  Future<PdfAssociationStatus> queryPdfAssociation() async {
    try {
      final value = await _channel
          .invokeMethod<String>('queryPdfAssociation')
          .timeout(timeout);
      return PdfAssociationStatus.values.firstWhere(
        (status) => status.name == value,
        orElse: () => PdfAssociationStatus.unknown,
      );
    } on TimeoutException {
      return PdfAssociationStatus.unknown;
    } on MissingPluginException {
      return PdfAssociationStatus.unknown;
    } on PlatformException {
      return PdfAssociationStatus.unknown;
    } on FormatException {
      return PdfAssociationStatus.unknown;
    }
  }

  @override
  Future<DefaultAppsLaunch> openDefaultApps() async {
    try {
      final value = await _channel
          .invokeMethod<String>('openDefaultApps')
          .timeout(timeout);
      return DefaultAppsLaunch.values.firstWhere(
        (launch) => launch.name == value,
        orElse: () => DefaultAppsLaunch.failed,
      );
    } on TimeoutException {
      return DefaultAppsLaunch.failed;
    } on MissingPluginException {
      return DefaultAppsLaunch.failed;
    } on PlatformException {
      return DefaultAppsLaunch.failed;
    } on FormatException {
      return DefaultAppsLaunch.failed;
    }
  }
}
