// The update state (pending marker, rolled-back versions, last update): plain
// data, written by the native updater and read by the app's update notices.
// The file lives in the install's state directory; reading and writing it is
// the platform side (`platform/io/update_state_io.dart`).
/// The marker written when an update has been swapped in and is not yet known
/// to work.
class PendingUpdate {
  final String version;
  final String previous;
  final DateTime startedAt;
  final bool confirmed;

  const PendingUpdate({
    required this.version,
    required this.previous,
    required this.startedAt,
    this.confirmed = false,
  });

  PendingUpdate confirm() =>
      PendingUpdate(version: version, previous: previous, startedAt: startedAt, confirmed: true);

  Map<String, Object?> toJson() => {
        'version': version,
        'previous': previous,
        'started_at': startedAt.toUtc().toIso8601String(),
        'confirmed': confirmed,
      };

  static PendingUpdate? fromJson(Object? json) {
    if (json is! Map) return null;
    final version = json['version'];
    final previous = json['previous'];
    final startedAt = DateTime.tryParse('${json['started_at']}');
    if (version is! String || previous is! String || startedAt == null) return null;
    return PendingUpdate(
      version: version,
      previous: previous,
      startedAt: startedAt,
      confirmed: json['confirmed'] == true,
    );
  }
}

/// The last successful update, kept so the app can tell the user once what
/// changed: the version it moved from and to, and the changelog (the release
/// body, already sanitised and truncated, plain text).
class LastUpdate {
  final String version;
  final String previous;
  final String notes;
  final DateTime installedAt;

  const LastUpdate({required this.version, required this.previous, required this.notes, required this.installedAt});

  Map<String, Object?> toJson() => {
        'version': version,
        'previous': previous,
        'notes': notes,
        'installed_at': installedAt.toUtc().toIso8601String(),
      };

  static LastUpdate? fromJson(Object? json) {
    if (json is! Map) return null;
    final version = json['version'];
    final previous = json['previous'];
    final at = DateTime.tryParse('${json['installed_at']}');
    if (version is! String || previous is! String || at == null) return null;
    final notes = json['notes'];
    return LastUpdate(version: version, previous: previous, notes: notes is String ? notes : '', installedAt: at);
  }
}

/// state.json: the pending marker, the versions that were rolled back (never
/// offered again; a newer release is tried normally) and the last update.
class UpdateState {
  final PendingUpdate? pending;
  final Set<String> failed;
  final LastUpdate? lastUpdate;
  const UpdateState({this.pending, this.failed = const {}, this.lastUpdate});

  UpdateState copyWith({
    PendingUpdate? pending,
    bool clearPending = false,
    Set<String>? failed,
    LastUpdate? lastUpdate,
    bool clearLastUpdate = false,
  }) =>
      UpdateState(
        pending: clearPending ? null : (pending ?? this.pending),
        failed: failed ?? this.failed,
        lastUpdate: clearLastUpdate ? null : (lastUpdate ?? this.lastUpdate),
      );

  /// The stored JSON: the pending marker, the failed versions (sorted) and the
  /// last update.
  Map<String, Object?> toJson() => {
        'pending': pending?.toJson(),
        'failed': failed.toList()..sort(),
        'last_update': lastUpdate?.toJson(),
      };

  /// Parses the stored JSON; anything malformed yields an empty state (never an
  /// error: the update machinery must not stop the app from starting).
  static UpdateState fromJson(Object? json) {
    if (json is! Map) return const UpdateState();
    final failed = json['failed'];
    return UpdateState(
      pending: PendingUpdate.fromJson(json['pending']),
      failed: failed is List ? failed.whereType<String>().toSet() : const {},
      lastUpdate: LastUpdate.fromJson(json['last_update']),
    );
  }
}
