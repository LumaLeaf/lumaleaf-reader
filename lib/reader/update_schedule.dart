import 'update_service.dart';

enum UpdateFrequency {
  manual('仅手动', null),
  daily('每天', Duration(days: 1)),
  weekly('每周', Duration(days: 7));

  const UpdateFrequency(this.label, this.interval);
  final String label;
  final Duration? interval;
}

/// An opt-in startup check. Downloads remain entirely user initiated.
class UpdateSchedule {
  UpdateSchedule(this._save);

  final void Function() _save;
  UpdateFrequency _frequency = UpdateFrequency.manual;
  DateTime? _lastCheck;
  UpdateService? _active;
  bool _disposed = false;

  UpdateFrequency get frequency => _frequency;
  DateTime? get lastCheck => _lastCheck;

  void select(UpdateFrequency value) {
    if (_frequency == value) return;
    cancel();
    _frequency = value;
    _save();
  }

  void restore(Object? data) {
    if (data is! Map<String, dynamic>) return;
    _frequency = UpdateFrequency.values.firstWhere(
      (f) => f.name == data['frequency'],
      orElse: () => UpdateFrequency.manual,
    );
    final stamp = data['lastCheck'];
    _lastCheck = stamp is String ? DateTime.tryParse(stamp)?.toUtc() : null;
  }

  Map<String, dynamic> toJson() => {
    'frequency': _frequency.name,
    if (_lastCheck != null) 'lastCheck': _lastCheck!.toIso8601String(),
  };

  void checked({DateTime? now}) {
    if (_disposed) return;
    _lastCheck = (now ?? DateTime.now()).toUtc();
    _save();
  }

  void cancel() {
    _active?.close();
    _active = null;
  }

  void dispose() {
    _disposed = true;
    cancel();
  }

  Future<UpdateRelease?> checkOnStartup(
    String? version, {
    DateTime? now,
    UpdateService Function() createService = UpdateService.new,
  }) async {
    final interval = frequency.interval;
    if (_disposed || _active != null || interval == null || version == null) {
      return null;
    }
    final last = _lastCheck;
    final time = (now ?? DateTime.now()).toUtc();
    // A clock correction should not suppress checks for months.
    if (last != null &&
        !last.isAfter(time) &&
        time.difference(last) < interval) {
      return null;
    }
    final service = _active = createService();
    try {
      final release = await service.check(version);
      if (_active != service) return null;
      checked(now: time);
      return release;
    } on Exception {
      // No startup error dialogs. Keep the last successful timestamp so the
      // next launch can retry. Explicit checks report errors in the dialog.
      return null;
    } finally {
      if (_active == service) cancel();
    }
  }
}
