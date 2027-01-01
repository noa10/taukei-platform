import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import 'release_profile.dart';

const openingIntentTable =
    'CREATE TABLE opening_intent(slot INTEGER PRIMARY KEY CHECK(slot=1), record TEXT NOT NULL)';

const int openingSchemaVersion = 1;

final RegExp _identifier = RegExp(r'^[a-zA-Z0-9_-]{1,100}$');
final RegExp _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);
final RegExp _fingerprint = RegExp(r'^[0-9A-F]{2}(:[0-9A-F]{2}){31}$');
final RegExp _host = RegExp(
  r'^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$',
);
final RegExp _timestamp = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,9})?(Z|[+-](\d{2}):(\d{2}))$',
);

Never _invalid(String message) => throw FormatException(message);

void _exact(Map<String, dynamic> data, Set<String> keys, String message) {
  if (data.length != keys.length || !keys.every(data.containsKey)) {
    _invalid(message);
  }
}

bool _validTimestamp(Object? value) {
  if (value is! String) return false;
  final parts = _timestamp.firstMatch(value);
  if (parts == null || DateTime.tryParse(value) == null) return false;
  final year = int.parse(parts[1]!);
  final month = int.parse(parts[2]!);
  final day = int.parse(parts[3]!);
  return year > 0 &&
      month >= 1 &&
      month <= 12 &&
      day >= 1 &&
      day <= DateTime.utc(year, month + 1, 0).day &&
      int.parse(parts[4]!) < 24 &&
      int.parse(parts[5]!) < 60 &&
      int.parse(parts[6]!) < 60 &&
      (parts[9] == null || int.parse(parts[9]!) < 24) &&
      (parts[10] == null || int.parse(parts[10]!) < 60);
}

/// Authenticated, read-only opening scope supplied by the server. Every bound
/// field is server-derived; the client never invents identity from local data.
class OpeningScope {
  const OpeningScope({
    required this.schemaVersion,
    required this.installationId,
    required this.outletId,
    required this.staffId,
    required this.sessionVersion,
    required this.deviceFingerprint,
    required this.openingEvidenceEligible,
  });

  static const _keys = {
    'schemaVersion',
    'installationId',
    'outletId',
    'staffId',
    'sessionVersion',
    'deviceFingerprint',
    'openingEvidenceEligible',
  };

  final int schemaVersion;
  final String installationId;
  final String outletId;
  final String staffId;
  final int sessionVersion;
  final String deviceFingerprint;
  final bool openingEvidenceEligible;

  factory OpeningScope.parse(Object? raw, ReleaseProfile profile) {
    final scope = OpeningScope.fromMap(raw);
    if (scope.installationId != profile.installation ||
        scope.outletId != 'outlet-${profile.installation}') {
      _invalid('Opening scope belongs to another installation');
    }
    if (!scope.openingEvidenceEligible) {
      _invalid('Opening evidence is not permitted');
    }
    return scope;
  }

  factory OpeningScope.fromMap(Object? raw) {
    if (raw is! Map<String, dynamic>) _invalid('Invalid opening scope');
    _exact(raw, _keys, 'Invalid opening scope');
    final schemaVersion = raw['schemaVersion'];
    final installationId = raw['installationId'];
    final outletId = raw['outletId'];
    final staffId = raw['staffId'];
    final sessionVersion = raw['sessionVersion'];
    final deviceFingerprint = raw['deviceFingerprint'];
    final eligible = raw['openingEvidenceEligible'];
    if (schemaVersion is! int ||
        schemaVersion != openingSchemaVersion ||
        installationId is! String ||
        !_identifier.hasMatch(installationId) ||
        outletId is! String ||
        outletId != 'outlet-$installationId' ||
        staffId is! String ||
        !_identifier.hasMatch(staffId) ||
        sessionVersion is! int ||
        sessionVersion <= 0 ||
        sessionVersion > 2147483647 ||
        deviceFingerprint is! String ||
        deviceFingerprint.length != 95 ||
        !_fingerprint.hasMatch(deviceFingerprint) ||
        eligible is! bool ||
        !eligible) {
      _invalid('Invalid opening scope');
    }
    return OpeningScope(
      schemaVersion: schemaVersion,
      installationId: installationId,
      outletId: outletId,
      staffId: staffId,
      sessionVersion: sessionVersion,
      deviceFingerprint: deviceFingerprint,
      openingEvidenceEligible: eligible,
    );
  }

  Map<String, dynamic> toJson() => {
    'schemaVersion': schemaVersion,
    'installationId': installationId,
    'outletId': outletId,
    'staffId': staffId,
    'sessionVersion': sessionVersion,
    'deviceFingerprint': deviceFingerprint,
    'openingEvidenceEligible': openingEvidenceEligible,
  };

  /// The exact equality precondition for the typed POSTs. This is not an
  /// authority to act; the server independently authenticates every request.
  Map<String, dynamic> toExpectedScope() => {
    'installationId': installationId,
    'outletId': outletId,
    'staffId': staffId,
    'sessionVersion': sessionVersion,
    'deviceFingerprint': deviceFingerprint,
  };

  bool sameBinding(OpeningScope other) =>
      installationId == other.installationId &&
      outletId == other.outletId &&
      staffId == other.staffId &&
      sessionVersion == other.sessionVersion &&
      deviceFingerprint == other.deviceFingerprint;
}

/// The exact tokenless payload persisted before the opening submission.
class OpeningIntent {
  const OpeningIntent({
    required this.intentId,
    required this.shiftId,
    required this.openingSen,
  });

  static const _keys = {'intentId', 'shiftId', 'openingSen'};

  final String intentId;
  final String shiftId;
  final int openingSen;

  factory OpeningIntent.create(String shiftId, int openingSen) => OpeningIntent(
    intentId: const Uuid().v4(),
    shiftId: shiftId,
    openingSen: openingSen,
  ).._validate();

  factory OpeningIntent.fromMap(Object? raw) {
    if (raw is! Map<String, dynamic>) _invalid('Invalid opening intent');
    _exact(raw, _keys, 'Invalid opening intent');
    final intentId = raw['intentId'];
    final shiftId = raw['shiftId'];
    final openingSen = raw['openingSen'];
    if (intentId is! String || shiftId is! String || openingSen is! int) {
      _invalid('Invalid opening intent');
    }
    return OpeningIntent(
      intentId: intentId,
      shiftId: shiftId,
      openingSen: openingSen,
    ).._validate();
  }

  void _validate() {
    if (!_uuid.hasMatch(intentId) ||
        !_identifier.hasMatch(shiftId) ||
        openingSen < 0 ||
        openingSen > 99999999) {
      _invalid('Invalid opening intent');
    }
  }

  Map<String, dynamic> toJson() => {
    'intentId': intentId,
    'shiftId': shiftId,
    'openingSen': openingSen,
  };
}

/// Typed opening disposition returned only for exact authenticated bindings.
class OpeningEvidence {
  const OpeningEvidence({
    required this.installationId,
    required this.outletId,
    required this.staffId,
    required this.sessionVersion,
    required this.deviceFingerprint,
    required this.intentId,
    required this.shiftId,
    required this.openingSen,
    required this.openedAt,
    required this.practice,
    required this.decision,
    required this.status,
  });

  static const decisionCommitted = 'COMMITTED';
  static const decisionFenced = 'FENCED_NO_OPENING';
  static const statusOpen = 'open';
  static const statusClosed = 'closed';

  static const _keys = {
    'installationId',
    'outletId',
    'staffId',
    'sessionVersion',
    'deviceFingerprint',
    'intentId',
    'shiftId',
    'openingSen',
    'openedAt',
    'practice',
    'decision',
    'status',
  };

  final String installationId;
  final String outletId;
  final String staffId;
  final int sessionVersion;
  final String deviceFingerprint;
  final String intentId;
  final String shiftId;
  final int openingSen;
  final String openedAt;
  final bool practice;
  final String decision;
  final String status;

  factory OpeningEvidence.verify(
    Object? raw, {
    required OpeningScope scope,
    required OpeningIntent intent,
  }) {
    if (raw is! Map<String, dynamic>) _invalid('Invalid opening evidence');
    _exact(raw, _keys, 'Invalid opening evidence');
    final installationId = raw['installationId'];
    final outletId = raw['outletId'];
    final staffId = raw['staffId'];
    final sessionVersion = raw['sessionVersion'];
    final deviceFingerprint = raw['deviceFingerprint'];
    final intentId = raw['intentId'];
    final shiftId = raw['shiftId'];
    final openingSen = raw['openingSen'];
    final openedAt = raw['openedAt'];
    final practice = raw['practice'];
    final decision = raw['decision'];
    final status = raw['status'];
    if (installationId != scope.installationId ||
        outletId != scope.outletId ||
        staffId != scope.staffId ||
        sessionVersion is! int ||
        sessionVersion != scope.sessionVersion ||
        deviceFingerprint != scope.deviceFingerprint) {
      _invalid('Opening evidence belongs to another scope');
    }
    if (intentId != intent.intentId ||
        shiftId != intent.shiftId ||
        openingSen != intent.openingSen ||
        openingSen is! int) {
      _invalid('Opening evidence belongs to another intent');
    }
    if (practice != true || !_validTimestamp(openedAt)) {
      _invalid('Invalid opening evidence');
    }
    if (decision == decisionCommitted) {
      if (status != statusOpen && status != statusClosed) {
        _invalid('Invalid opening evidence');
      }
    } else if (decision == decisionFenced) {
      if (status != decisionFenced) _invalid('Invalid opening evidence');
    } else {
      _invalid('Invalid opening evidence');
    }
    return OpeningEvidence(
      installationId: scope.installationId,
      outletId: scope.outletId,
      staffId: scope.staffId,
      sessionVersion: scope.sessionVersion,
      deviceFingerprint: scope.deviceFingerprint,
      intentId: intent.intentId,
      shiftId: intent.shiftId,
      openingSen: intent.openingSen,
      openedAt: openedAt as String,
      practice: true,
      decision: decision as String,
      status: status as String,
    );
  }

  bool get isCommitted => decision == decisionCommitted;
  bool get enablesCheckout => isCommitted && status == statusOpen;

  /// A fence timestamp is a decision time, never an opening time.
  String? get openingTime => isCommitted ? openedAt : null;
  String? get fenceTime => decision == decisionFenced ? openedAt : null;
}

/// Versioned, tokenless durable opening record. Pending records are written
/// before the submission; resolved records hold only the exact typed decision.
class OpeningRecord {
  const OpeningRecord({
    required this.origin,
    required this.scope,
    required this.intent,
    required this.state,
    this.decision,
    this.status,
    this.decidedAt,
    this.openedAt,
  });

  static const statePending = 'pending';
  static const stateResolved = 'resolved';

  final String origin;
  final OpeningScope scope;
  final OpeningIntent intent;
  final String state;
  final String? decision;
  final String? status;
  final String? decidedAt;
  final String? openedAt;

  bool get isResolved => state == stateResolved;
  bool get isPending => state == statePending;
  bool get enablesCheckout =>
      isResolved &&
      decision == OpeningEvidence.decisionCommitted &&
      status == OpeningEvidence.statusOpen;
  String? get openingTime =>
      decision == OpeningEvidence.decisionCommitted ? openedAt : null;
  String? get fenceTime =>
      decision == OpeningEvidence.decisionFenced ? decidedAt : null;

  factory OpeningRecord.pending({
    required ReleaseProfile profile,
    required OpeningScope scope,
    required OpeningIntent intent,
  }) {
    OpeningScope.parse(scope.toJson(), profile);
    OpeningIntent.fromMap(intent.toJson());
    if (!_host.hasMatch(profile.origin.host)) {
      _invalid('Invalid opening record');
    }
    return OpeningRecord(
      origin: profile.origin.host,
      scope: scope,
      intent: intent,
      state: statePending,
    );
  }

  String encode() => jsonEncode({
    'v': openingSchemaVersion,
    'origin': origin,
    'scope': scope.toJson(),
    'intent': intent.toJson(),
    'state': state,
    if (decision != null) 'decision': decision,
    if (status != null) 'status': status,
    if (decidedAt != null) 'decidedAt': decidedAt,
    if (openedAt != null) 'openedAt': openedAt,
  });

  factory OpeningRecord.decode(Object? raw) {
    if (raw is! String) _invalid('Invalid opening record');
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      _invalid('Invalid opening record');
    }
    if (decoded is! Map<String, dynamic>) _invalid('Invalid opening record');
    final state = decoded['state'];
    final resolved = state == stateResolved;
    final keys = {
      'v',
      'origin',
      'scope',
      'intent',
      'state',
      if (resolved) ...{'decision', 'status', 'decidedAt'},
      if (resolved && decoded['decision'] == OpeningEvidence.decisionCommitted)
        'openedAt',
    };
    _exact(decoded, keys, 'Invalid opening record');
    if (decoded['v'] != openingSchemaVersion ||
        (state != statePending && state != stateResolved)) {
      _invalid('Invalid opening record');
    }
    final origin = decoded['origin'];
    if (origin is! String || !_host.hasMatch(origin)) {
      _invalid('Invalid opening record');
    }
    final scope = OpeningScope.fromMap(decoded['scope']);
    final intent = OpeningIntent.fromMap(decoded['intent']);
    if (state == statePending) {
      final record = OpeningRecord(
        origin: origin,
        scope: scope,
        intent: intent,
        state: statePending,
      );
      if (record.encode() != raw) _invalid('Invalid opening record');
      return record;
    }
    final decision = decoded['decision'];
    final status = decoded['status'];
    final decidedAt = decoded['decidedAt'];
    final openedAt = decoded['openedAt'];
    if (decision is! String || status is! String || decidedAt is! String) {
      _invalid('Invalid opening record');
    }
    if (decision == OpeningEvidence.decisionCommitted) {
      if ((status != OpeningEvidence.statusOpen &&
              status != OpeningEvidence.statusClosed) ||
          openedAt is! String ||
          !_validTimestamp(decidedAt) ||
          !_validTimestamp(openedAt) ||
          decidedAt != openedAt) {
        _invalid('Invalid opening record');
      }
    } else if (decision == OpeningEvidence.decisionFenced) {
      if (status != OpeningEvidence.decisionFenced ||
          !_validTimestamp(decidedAt)) {
        _invalid('Invalid opening record');
      }
    } else {
      _invalid('Invalid opening record');
    }
    final record = OpeningRecord(
      origin: origin,
      scope: scope,
      intent: intent,
      state: stateResolved,
      decision: decision,
      status: status,
      decidedAt: decidedAt,
      openedAt: openedAt is String ? openedAt : null,
    );
    if (record.encode() != raw) _invalid('Invalid opening record');
    return record;
  }

  /// Compare evidence against an existing record. Contradictory terminal
  /// history is rejected rather than overwritten.
  OpeningRecord resolve(OpeningEvidence evidence) {
    if (evidence.installationId != scope.installationId ||
        evidence.outletId != scope.outletId ||
        evidence.staffId != scope.staffId ||
        evidence.sessionVersion != scope.sessionVersion ||
        evidence.deviceFingerprint != scope.deviceFingerprint ||
        evidence.intentId != intent.intentId ||
        evidence.shiftId != intent.shiftId ||
        evidence.openingSen != intent.openingSen ||
        !evidence.practice ||
        !_validTimestamp(evidence.openedAt)) {
      _invalid('Opening evidence belongs to another record');
    }
    final committed = evidence.decision == OpeningEvidence.decisionCommitted;
    final next = OpeningRecord(
      origin: origin,
      scope: scope,
      intent: intent,
      state: stateResolved,
      decision: evidence.decision,
      status: evidence.status,
      decidedAt: evidence.openedAt,
      openedAt: committed ? evidence.openedAt : null,
    );
    // Closure is monotonic. A stale open read can never reopen a closed
    // local record, even if its immutable opening timestamp still matches.
    if (isResolved &&
        (decision != next.decision ||
            decidedAt != next.decidedAt ||
            (status == OpeningEvidence.statusClosed &&
                next.status != OpeningEvidence.statusClosed))) {
      _invalid('Conflicting opening evidence');
    }
    return OpeningRecord.decode(next.encode());
  }

  bool sameBinding(OpeningScope fresh) => scope.sameBinding(fresh);
}

/// Compare-and-swap journal for the single opening record. Never falls back to
/// memory when storage fails.
class OpeningStore {
  OpeningStore(this.db);
  final Database db;

  Future<OpeningRecord?> read() async {
    final rows = await db.query('opening_intent');
    if (rows.isEmpty) return null;
    if (rows.length != 1) _invalid('Invalid opening journal');
    return OpeningRecord.decode(rows.single['record']);
  }

  Future<bool> reserve(OpeningRecord pending) async {
    if (!pending.isPending) _invalid('Invalid opening record');
    return db.transaction((txn) async {
      if ((await txn.query('pending', limit: 1)).isNotEmpty) return false;
      if ((await txn.query('pending_opening', limit: 1)).isNotEmpty) {
        return false;
      }
      if ((await txn.query('opening_intent', limit: 1)).isNotEmpty) {
        return false;
      }
      await txn.insert('opening_intent', {
        'slot': 1,
        'record': pending.encode(),
      });
      return true;
    });
  }

  Future<OpeningRecord> resolve(
    OpeningRecord current,
    OpeningEvidence evidence,
  ) async {
    final next = current.resolve(evidence);
    await db.transaction((txn) async {
      final count = await txn.rawUpdate(
        'UPDATE opening_intent SET record=? WHERE slot=1 AND record=?',
        [next.encode(), current.encode()],
      );
      if (count != 1) throw StateError('Opening changed in another instance');
    });
    return next;
  }

  Future<void> discard(OpeningRecord resolved) async {
    if (!resolved.isResolved || resolved.enablesCheckout) {
      throw StateError(
        'Only a terminal closed or fenced opening can be discarded',
      );
    }
    await db.transaction((txn) async {
      if ((await txn.query('pending', limit: 1)).isNotEmpty ||
          (await txn.query('pending_opening', limit: 1)).isNotEmpty) {
        throw StateError('Another pending record exists');
      }
      final count = await txn.delete(
        'opening_intent',
        where: 'slot=1 AND record=?',
        whereArgs: [resolved.encode()],
      );
      if (count != 1) throw StateError('Opening changed in another instance');
    });
  }

  /// Checkout reservation is allowed only with a resolved COMMITTED/OPEN
  /// record and no unbound legacy opening hold.
  static Future<bool> saleAllowed(
    DatabaseExecutor txn,
    OpeningRecord expected,
  ) async {
    if (!expected.enablesCheckout) return false;
    if ((await txn.query('pending_opening', limit: 1)).isNotEmpty) return false;
    final rows = await txn.query('opening_intent');
    if (rows.length != 1) return false;
    try {
      final retained = OpeningRecord.decode(rows.single['record']);
      return retained.enablesCheckout && retained.encode() == expected.encode();
    } on FormatException {
      return false;
    }
  }
}
