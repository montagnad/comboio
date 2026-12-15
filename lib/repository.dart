import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'services/route_service.dart';

abstract class TripRepository {
  Future<Session?> readSession();
  Future<void> clearSession();
  Future<Session> createTrip({
    required String tripName,
    required String destinationLabel,
    required LatLng destination,
    required String memberName,
    required int color,
    int destinationRadius = 200,
  });
  Future<Session> joinTrip(
    String code, {
    required String memberName,
    required int color,
  });

  /// Consulta a viagem de um código sem entrar nela. Retorna `null` se o
  /// código não existir. Usado para mostrar nome/destino antes do join.
  Future<TripSnapshot?> previewTrip(String code);
  Stream<TripSnapshot> watchTrip(String tripId);
  Stream<bool> watchConnection();
  Future<void> updatePosition({
    required String tripId,
    required String uid,
    required LatLng position,
    required double heading,
    required double speedKmh,
    int? battery,
  });
  Future<String> addStop({
    required String tripId,
    required String uid,
    required LatLng position,
    required String label,
    required StopType type,
    int radius = 80,
  });
  Future<void> markArrival(String tripId, String stopId, String uid);
  Future<void> markDestinationArrival(String tripId, String uid);
  Future<void> sendMessage(String tripId, String uid, String name, String text);
  Future<void> appendTrackPoint(String tripId, String uid, LatLng position);
  Future<Map<String, List<TrackPoint>>> loadTracks(String tripId);
  Future<void> setActiveStop(String tripId, String? stopId);
  Future<void> removeStop(String tripId, String stopId);
  Future<void> endTrip(String tripId);
  Future<void> renameMember(String tripId, String uid, String name, int color);
}

// ---------------------------------------------------------------------------
// Firebase
// ---------------------------------------------------------------------------

class FirebaseTripRepository implements TripRepository {
  FirebaseTripRepository(this._prefs);

  final SharedPreferences _prefs;
  final FirebaseDatabase _db = FirebaseDatabase.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  static const _sessionKey = 'comboio.session';

  @override
  Future<Session?> readSession() async {
    final raw = _prefs.getString(_sessionKey);
    return raw == null ? null : Session.fromStorage(raw);
  }

  Future<void> _saveSession(Session session) =>
      _prefs.setString(_sessionKey, session.toStorage());

  @override
  Future<void> clearSession() async {
    final session = await readSession();
    if (session != null) {
      final memberRef = _db.ref(
        'trips/${session.tripId}/members/${session.uid}',
      );
      try {
        await memberRef.onDisconnect().cancel();
      } catch (_) {
        // Não havia presença pendente — sem problema.
      }
      await memberRef.remove();
      final trip = await _db.ref('trips/${session.tripId}').once();
      final code = trip.snapshot.child('code').value as String?;
      if (code != null) await _db.ref('codes/$code').remove();
    }
    await _prefs.remove(_sessionKey);
  }

  Future<String> _ensureUid() async {
    final user = _auth.currentUser;
    if (user != null) return user.uid;
    final credential = await _auth.signInAnonymously();
    return credential.user!.uid;
  }

  String _newCode() {
    final random = math.Random.secure();
    return List.generate(6, (_) => random.nextInt(10)).join();
  }

  Future<String> _uniqueCode() async {
    for (var attempt = 0; attempt < 10; attempt++) {
      final code = _newCode();
      final result = await _db.ref('codes/$code').once();
      if (result.snapshot.value == null) return code;
    }
    return _newCode();
  }

  Future<void> _registerMember(
    DatabaseReference memberRef,
    String uid,
    String name,
    int color,
  ) async {
    await memberRef.set({
      'name': name,
      'color': color,
      'connected': true,
      'lastSeen': ServerValue.timestamp,
      'speedKmh': 0,
      'heading': 0,
    });
    await memberRef.onDisconnect().update({
      'connected': false,
      'lastSeen': ServerValue.timestamp,
    });
  }

  @override
  Future<Session> createTrip({
    required String tripName,
    required String destinationLabel,
    required LatLng destination,
    required String memberName,
    required int color,
    int destinationRadius = 200,
  }) async {
    final uid = await _ensureUid();
    final tripRef = _db.ref('trips').push();
    final tripId = tripRef.key!;
    final code = await _uniqueCode();

    await tripRef.set({
      'code': code,
      'name': tripName,
      'destinationLat': destination.latitude,
      'destinationLng': destination.longitude,
      'destinationLabel': destinationLabel,
      'destinationRadius': destinationRadius,
      'ownerId': uid,
      'createdAt': ServerValue.timestamp,
      'ended': false,
    });
    await _db.ref('codes/$code').set(tripId);
    await _registerMember(
      tripRef.child('members/$uid'),
      uid,
      memberName,
      color,
    );

    final session = Session(
      tripId: tripId,
      uid: uid,
      name: memberName,
      color: color,
      isOwner: true,
    );
    await _saveSession(session);
    return session;
  }

  @override
  Future<Session> joinTrip(
    String code, {
    required String memberName,
    required int color,
  }) async {
    final normalized = code.trim().toUpperCase();
    final result = await _db.ref('codes/$normalized').once();
    final tripId = result.snapshot.value as String?;
    if (tripId == null) {
      throw Exception(
        'Código "$normalized" não encontrado. Confira com quem criou a viagem.',
      );
    }
    final uid = await _ensureUid();
    await _registerMember(
      _db.ref('trips/$tripId/members/$uid'),
      uid,
      memberName,
      color,
    );

    final session = Session(
      tripId: tripId,
      uid: uid,
      name: memberName,
      color: color,
      isOwner: false,
    );
    await _saveSession(session);
    return session;
  }

  @override
  Future<TripSnapshot?> previewTrip(String code) async {
    final normalized = code.trim().toUpperCase();
    if (normalized.length != 6) return null;
    // As regras de `trips` exigem auth; o anônimo é criado já aqui para a
    // prévia funcionar antes de o usuário confirmar o join.
    await _ensureUid();
    final codeResult = await _db.ref('codes/$normalized').once();
    final tripId = codeResult.snapshot.value as String?;
    if (tripId == null) return null;
    final trip = await _db.ref('trips/$tripId').once();
    if (trip.snapshot.value == null) return null;
    return _mapTrip(tripId, trip.snapshot);
  }

  @override
  Stream<TripSnapshot> watchTrip(String tripId) => _db
      .ref('trips/$tripId')
      .onValue
      .map((event) => _mapTrip(tripId, event.snapshot));

  @override
  Stream<bool> watchConnection() => _db
      .ref('.info/connected')
      .onValue
      .map((event) => event.snapshot.value == true);

  @override
  Future<void> updatePosition({
    required String tripId,
    required String uid,
    required LatLng position,
    required double heading,
    required double speedKmh,
    int? battery,
  }) {
    return _db.ref('trips/$tripId/members/$uid').update({
      'lat': position.latitude,
      'lng': position.longitude,
      'heading': heading,
      'speedKmh': speedKmh.clamp(0, 300),
      'battery': ?battery,
      'lastSeen': ServerValue.timestamp,
      'connected': true,
    });
  }

  @override
  Future<String> addStop({
    required String tripId,
    required String uid,
    required LatLng position,
    required String label,
    required StopType type,
    int radius = 80,
  }) async {
    final ref = _db.ref('trips/$tripId/stops').push();
    final stopId = ref.key!;
    await ref.set({
      'lat': position.latitude,
      'lng': position.longitude,
      'label': label,
      'type': type.name,
      'radius': radius,
      'createdBy': uid,
      'createdAt': ServerValue.timestamp,
    });
    await _db.ref('trips/$tripId').update({'activeStopId': stopId});
    return stopId;
  }

  @override
  Future<void> markArrival(String tripId, String stopId, String uid) => _db
      .ref('trips/$tripId/stops/$stopId/arrivals/$uid')
      .set(ServerValue.timestamp);

  @override
  Future<void> markDestinationArrival(String tripId, String uid) => _db
      .ref('trips/$tripId/destinationArrivals/$uid')
      .set(ServerValue.timestamp);

  @override
  Future<void> sendMessage(
    String tripId,
    String uid,
    String name,
    String text,
  ) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    await _db.ref('trips/$tripId/messages').push().set({
      'uid': uid,
      'name': name,
      'text': trimmed.length > 120 ? trimmed.substring(0, 120) : trimmed,
      'createdAt': ServerValue.timestamp,
    });
  }

  @override
  Future<void> appendTrackPoint(String tripId, String uid, LatLng position) {
    return _db.ref('trips/$tripId/tracks/$uid').push().set({
      'lat': position.latitude,
      'lng': position.longitude,
      'ts': ServerValue.timestamp,
    });
  }

  @override
  Future<Map<String, List<TrackPoint>>> loadTracks(String tripId) async {
    final result = await _db.ref('trips/$tripId/tracks').once();
    final value = result.snapshot.value;
    if (value is! Map) return const {};
    final tracks = <String, List<TrackPoint>>{};
    for (final memberEntry in value.entries) {
      final rawPoints = memberEntry.value;
      if (rawPoints is! Map) continue;
      final points = <TrackPoint>[];
      for (final raw in rawPoints.values) {
        if (raw is! Map) continue;
        final lat = _asDouble(raw['lat']);
        final lng = _asDouble(raw['lng']);
        final ts = _asInt(raw['ts']);
        if (lat == null || lng == null || ts == null) continue;
        points.add(TrackPoint(position: LatLng(lat, lng), timestamp: ts));
      }
      points.sort((a, b) => a.timestamp.compareTo(b.timestamp));
      tracks['${memberEntry.key}'] = points;
    }
    return tracks;
  }

  @override
  Future<void> setActiveStop(String tripId, String? stopId) =>
      _db.ref('trips/$tripId').update({'activeStopId': stopId});

  @override
  Future<void> removeStop(String tripId, String stopId) async {
    final tripRef = _db.ref('trips/$tripId');
    final active = await tripRef.child('activeStopId').once();
    if (active.snapshot.value == stopId) {
      await tripRef.update({'activeStopId': null});
    }
    await tripRef.child('stops/$stopId').remove();
  }

  @override
  Future<void> endTrip(String tripId) =>
      _db.ref('trips/$tripId').update({'ended': true});

  @override
  Future<void> renameMember(
    String tripId,
    String uid,
    String name,
    int color,
  ) => _db.ref('trips/$tripId/members/$uid').update({
    'name': name,
    'color': color,
  });

  TripSnapshot _mapTrip(String tripId, DataSnapshot snap) {
    final value = snap.value;
    if (value == null) return _emptyTrip(tripId);

    final data = Map<String, dynamic>.from(value as Map);
    final membersMap = Map<String, dynamic>.from(
      (data['members'] as Map?) ?? const {},
    );
    final stopsMap = Map<String, dynamic>.from(
      (data['stops'] as Map?) ?? const {},
    );

    final members = membersMap.entries.map((entry) {
      final raw = Map<String, dynamic>.from(entry.value as Map);
      final lat = _asDouble(raw['lat']);
      final lng = _asDouble(raw['lng']);
      return Member(
        uid: entry.key,
        name: raw['name'] as String? ?? 'Sem nome',
        color: _asInt(raw['color']) ?? 0xFF2962FF,
        position: lat != null && lng != null ? LatLng(lat, lng) : null,
        heading: _asDouble(raw['heading']) ?? 0,
        speedKmh: _asDouble(raw['speedKmh']) ?? 0,
        battery: _asInt(raw['battery']),
        lastSeen: _asInt(raw['lastSeen']) ?? 0,
        connected: raw['connected'] == true,
      );
    }).toList();

    final stops = stopsMap.entries.map((entry) {
      final raw = Map<String, dynamic>.from(entry.value as Map);
      final lat = _asDouble(raw['lat']) ?? 0;
      final lng = _asDouble(raw['lng']) ?? 0;
      final arrivalsMap = Map<String, dynamic>.from(
        (raw['arrivals'] as Map?) ?? const {},
      );
      return StopPoint(
        id: entry.key,
        position: LatLng(lat, lng),
        label: raw['label'] as String? ?? 'Parada',
        type: StopTypeX.fromString(raw['type'] as String?),
        createdBy: raw['createdBy'] as String? ?? '',
        createdAt: _asInt(raw['createdAt']) ?? 0,
        arrivals: arrivalsMap.map(
          (key, value) => MapEntry(key, _asInt(value) ?? 0),
        ),
        radius: _asInt(raw['radius']) ?? 80,
      );
    }).toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    final destinationLat = _asDouble(data['destinationLat']);
    final destinationLng = _asDouble(data['destinationLng']);
    final destinationArrivals = Map<String, dynamic>.from(
      (data['destinationArrivals'] as Map?) ?? const {},
    );
    final messagesMap = Map<String, dynamic>.from(
      (data['messages'] as Map?) ?? const {},
    );
    final messages = messagesMap.entries.map((entry) {
      final raw = Map<String, dynamic>.from(entry.value as Map);
      return MemberMessage(
        id: entry.key,
        uid: raw['uid'] as String? ?? '',
        name: raw['name'] as String? ?? 'Alguém',
        text: raw['text'] as String? ?? '',
        createdAt: _asInt(raw['createdAt']) ?? 0,
      );
    }).toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    return TripSnapshot(
      id: tripId,
      code: data['code'] as String? ?? '',
      name: data['name'] as String? ?? 'Viagem',
      destination: destinationLat != null && destinationLng != null
          ? LatLng(destinationLat, destinationLng)
          : null,
      destinationLabel: data['destinationLabel'] as String? ?? 'Destino',
      activeStopId: data['activeStopId'] as String?,
      members: members,
      stops: stops,
      ended: data['ended'] == true,
      destinationRadius: _asInt(data['destinationRadius']) ?? 200,
      destinationArrivals: destinationArrivals.map(
        (key, value) => MapEntry(key, _asInt(value) ?? 0),
      ),
      messages: messages.length > 30
          ? messages.sublist(messages.length - 30)
          : messages,
    );
  }

  TripSnapshot _emptyTrip(String tripId) => TripSnapshot(
    id: tripId,
    code: '',
    name: '',
    destination: null,
    destinationLabel: '',
    activeStopId: null,
    members: const [],
    stops: const [],
    ended: false,
  );

  static double? _asDouble(Object? value) => switch (value) {
    num() => value.toDouble(),
    String() => double.tryParse(value),
    _ => null,
  };

  static int? _asInt(Object? value) => switch (value) {
    num() => value.toInt(),
    String() => int.tryParse(value),
    _ => null,
  };
}

// ---------------------------------------------------------------------------
// Modo demonstração — permite testar o app sem Firebase (flutter run -t lib/main.dart --dart-define=DEMO=true)
// ---------------------------------------------------------------------------

class DemoTripRepository implements TripRepository {
  final StreamController<TripSnapshot> _controller =
      StreamController<TripSnapshot>.broadcast();
  Timer? _timer;
  Session? _session;
  TripSnapshot _trip = TripSnapshot.empty;
  final math.Random _random = math.Random();
  final RouteService _routeService = RouteService();
  final Map<String, List<TrackPoint>> _tracks = {};
  List<LatLng>? _routePoints;
  List<double>? _routeCumulative;
  LatLng _simulationStart = const LatLng(-28.85, -51.89);
  final Map<String, double> _progress = {};
  static const _demoTick = Duration(seconds: 2);
  static const _progressPerTick = 1 / 120;

  static const _sessionKey = 'comboio.demo.session';
  SharedPreferences? _prefs;

  Future<void> bind(SharedPreferences prefs) async {
    _prefs = prefs;
    if (const bool.fromEnvironment('SHOWCASE')) {
      _session = const Session(
        tripId: 'demo-trip',
        uid: 'demo-me',
        name: 'Danrlei',
        color: 0xFF2962FF,
        isOwner: true,
      );
      _trip = _showcaseTrip();
      return;
    }
    final raw = prefs.getString(_sessionKey);
    if (raw != null) {
      _session = Session.fromStorage(raw);
      if (_session != null) {
        _trip = _demoTrip(_session!);
        if (_trip.destination != null) {
          await _loadRoute(_trip.destination!);
        }
        _startTicking();
      }
    }
  }

  /// Cenário fixo para gerar capturas de divulgação: três carros na metade
  /// do trajeto Guaporé → Capão da Canoa.
  TripSnapshot _showcaseTrip() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return TripSnapshot(
      id: 'demo-trip',
      code: '428731',
      name: 'Comboio praia',
      destination: const LatLng(-29.7508278, -50.0210729),
      destinationLabel: 'Capão da Canoa',
      activeStopId: null,
      destinationRadius: 200,
      members: [
        Member(
          uid: 'demo-me',
          name: 'Danrlei',
          color: 0xFF2962FF,
          position: const LatLng(-29.818143, -51.382892),
          heading: 93.9,
          speedKmh: 88,
          battery: 74,
          lastSeen: now,
          connected: true,
        ),
        Member(
          uid: 'demo-2',
          name: 'Sadi',
          color: 0xFF00A86B,
          position: const LatLng(-29.818343, -51.381273),
          heading: 89.7,
          speedKmh: 92,
          battery: 61,
          lastSeen: now,
          connected: true,
        ),
        Member(
          uid: 'demo-3',
          name: 'Marga',
          color: 0xFFE65100,
          position: const LatLng(-29.81841, -51.37987),
          heading: 87.9,
          speedKmh: 84,
          battery: 43,
          lastSeen: now,
          connected: true,
        ),
      ],
      stops: const [],
      ended: false,
    );
  }

  @override
  Future<Session?> readSession() async => _session;

  Future<void> _saveSession(Session session) async {
    _session = session;
    await _prefs?.setString(_sessionKey, session.toStorage());
  }

  @override
  Future<void> clearSession() async {
    _timer?.cancel();
    _timer = null;
    _session = null;
    await _prefs?.remove(_sessionKey);
  }

  TripSnapshot _demoTrip(Session session) {
    const destination = LatLng(-29.7508278, -50.0210729);
    final base = LatLng(
      destination.latitude - 0.35,
      destination.longitude - 0.5,
    );
    _simulationStart = base;
    _progress
      ..clear()
      ..['demo-2'] = 0.30
      ..['demo-3'] = 0.12
      ..[session.uid] = 0.20;
    return TripSnapshot(
      id: 'demo-trip',
      code: '123456',
      name: 'Comboio praia (demo)',
      destination: destination,
      destinationLabel: 'Capão da Canoa',
      activeStopId: null,
      members: [
        Member(
          uid: session.uid,
          name: session.name,
          color: session.color,
          position: base,
          heading: 160,
          speedKmh: 88,
          battery: 74,
          lastSeen: DateTime.now().millisecondsSinceEpoch,
          connected: true,
        ),
        Member(
          uid: 'demo-2',
          name: 'Rui',
          color: 0xFF00A86B,
          position: base,
          heading: 158,
          speedKmh: 91,
          battery: 58,
          lastSeen: 0,
          connected: true,
        ),
        Member(
          uid: 'demo-3',
          name: 'Inês',
          color: 0xFFE65100,
          position: base,
          heading: 152,
          speedKmh: 0,
          battery: 31,
          lastSeen: 0,
          connected: true,
        ),
      ],
      stops: const [],
      ended: false,
    );
  }

  Future<void> _loadRoute(LatLng destination) async {
    final info = await _routeService.fetch(_simulationStart, destination);
    if (info == null || info.points.length < 2) return;
    final points = info.points;
    final cumulative = <double>[0];
    for (var i = 1; i < points.length; i++) {
      cumulative.add(
        cumulative.last +
            const Distance().as(LengthUnit.Meter, points[i - 1], points[i]),
      );
    }
    _routePoints = points;
    _routeCumulative = cumulative;
  }

  ({LatLng position, double heading}) _positionAt(double progress) {
    final points = _routePoints;
    final cumulative = _routeCumulative;
    if (points == null || cumulative == null || points.length < 2) {
      final destination = _trip.destination ?? const LatLng(-29.75, -50.02);
      return (
        position: LatLng(
          _simulationStart.latitude +
              (destination.latitude - _simulationStart.latitude) * progress,
          _simulationStart.longitude +
              (destination.longitude - _simulationStart.longitude) * progress,
        ),
        heading: 0,
      );
    }

    final target = cumulative.last * progress.clamp(0.0, 1.0);
    var i = 1;
    while (i < cumulative.length - 1 && cumulative[i] < target) {
      i++;
    }
    final a = points[i - 1];
    final b = points[i];
    final segment = cumulative[i] - cumulative[i - 1];
    final t = segment == 0
        ? 0.0
        : ((target - cumulative[i - 1]) / segment).clamp(0.0, 1.0);
    return (
      position: LatLng(
        a.latitude + (b.latitude - a.latitude) * t,
        a.longitude + (b.longitude - a.longitude) * t,
      ),
      heading:
          (math.atan2(b.longitude - a.longitude, b.latitude - a.latitude) *
                  180 /
                  math.pi +
              360) %
          360,
    );
  }

  void _startTicking() {
    _timer?.cancel();
    _timer = Timer.periodic(_demoTick, (_) {
      if (_session == null) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      final members = _trip.members.map((member) {
        final stopped = member.uid == 'demo-3';
        final step = stopped
            ? 0.0
            : _progressPerTick * (member.uid == 'demo-2' ? 1.0 : 0.92);
        final progress = ((_progress[member.uid] ?? 0.15) + step).clamp(
          0.0,
          1.0,
        );
        _progress[member.uid] = progress;
        final location = _positionAt(progress);
        final speed = stopped ? 0.0 : 85 + _random.nextDouble() * 12;
        return member.copyWith(
          position: location.position,
          heading: location.heading,
          speedKmh: speed,
          lastSeen: now,
          connected: true,
        );
      }).toList();

      for (final member in members) {
        if (member.position == null) continue;
        final track = _tracks.putIfAbsent(member.uid, () => <TrackPoint>[]);
        track.add(TrackPoint(position: member.position!, timestamp: now));
        if (track.length > 6000) track.removeRange(0, track.length - 6000);
      }

      final destinationArrivals = Map<String, int>.from(
        _trip.destinationArrivals,
      );
      final arrivalsByStop = <String, Map<String, int>>{
        for (final stop in _trip.stops)
          stop.id: Map<String, int>.from(stop.arrivals),
      };
      for (final member in members) {
        if ((_progress[member.uid] ?? 0) >= 0.999) {
          destinationArrivals.putIfAbsent(member.uid, () => now);
        }
        for (final stop in _trip.stops) {
          final arrivals = arrivalsByStop[stop.id]!;
          if (arrivals.containsKey(member.uid)) continue;
          final distance = const Distance().as(
            LengthUnit.Meter,
            member.position!,
            stop.position,
          );
          if (distance <= stop.radius) arrivals[member.uid] = now;
        }
      }
      final stops = _trip.stops
          .map((stop) => stop.copyWith(arrivals: arrivalsByStop[stop.id]))
          .toList();

      _trip = TripSnapshot(
        id: _trip.id,
        code: _trip.code,
        name: _trip.name,
        destination: _trip.destination,
        destinationLabel: _trip.destinationLabel,
        activeStopId: _trip.activeStopId,
        members: members,
        stops: stops,
        ended: _trip.ended,
        destinationRadius: _trip.destinationRadius,
        destinationArrivals: destinationArrivals,
        messages: _trip.messages,
      );
      _emit();
    });
  }

  void _emit() {
    if (!_controller.isClosed) _controller.add(_trip);
  }

  @override
  Future<Session> createTrip({
    required String tripName,
    required String destinationLabel,
    required LatLng destination,
    required String memberName,
    required int color,
    int destinationRadius = 200,
  }) async {
    final session = Session(
      tripId: 'demo-trip',
      uid: 'demo-me',
      name: memberName,
      color: color,
      isOwner: true,
    );
    await _saveSession(session);
    _trip = _demoTrip(
      session,
    ).copyWithDestination(destination, destinationLabel, destinationRadius);
    _simulationStart = LatLng(
      destination.latitude - 0.35,
      destination.longitude - 0.5,
    );
    _progress
      ..clear()
      ..['demo-2'] = 0.30
      ..['demo-3'] = 0.12
      ..[session.uid] = 0.20;
    await _loadRoute(destination);
    _startTicking();
    _emit();
    return session;
  }

  @override
  Future<Session> joinTrip(
    String code, {
    required String memberName,
    required int color,
  }) async {
    final session = Session(
      tripId: 'demo-trip',
      uid: 'demo-me',
      name: memberName,
      color: color,
      isOwner: false,
    );
    await _saveSession(session);
    _trip = _demoTrip(session);
    if (_trip.destination != null) {
      await _loadRoute(_trip.destination!);
    }
    _startTicking();
    _emit();
    return session;
  }

  @override
  Future<TripSnapshot?> previewTrip(String code) async {
    final normalized = code.trim().toUpperCase();
    if (normalized.length != 6) return null;
    if (_trip.id.isNotEmpty) return _trip;
    return TripSnapshot(
      id: 'demo-trip',
      code: normalized,
      name: 'Comboio praia (demo)',
      destination: const LatLng(-29.7508278, -50.0210729),
      destinationLabel: 'Capão da Canoa',
      activeStopId: null,
      members: const [],
      stops: const [],
      ended: false,
    );
  }

  @override
  Stream<TripSnapshot> watchTrip(String tripId) async* {
    yield _trip;
    yield* _controller.stream;
  }

  @override
  Stream<bool> watchConnection() {
    if (const bool.fromEnvironment('SHOWCASE')) {
      return Stream<bool>.value(true);
    }
    return Stream.periodic(const Duration(seconds: 1), (i) => i % 17 < 14);
  }

  @override
  Future<void> updatePosition({
    required String tripId,
    required String uid,
    required LatLng position,
    required double heading,
    required double speedKmh,
    int? battery,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    _trip = TripSnapshot(
      id: _trip.id,
      code: _trip.code,
      name: _trip.name,
      destination: _trip.destination,
      destinationLabel: _trip.destinationLabel,
      activeStopId: _trip.activeStopId,
      members: _trip.members
          .map(
            (m) => m.uid == uid
                ? m.copyWith(
                    position: position,
                    heading: heading,
                    speedKmh: speedKmh,
                    battery: battery ?? m.battery,
                    lastSeen: now,
                    connected: true,
                  )
                : m,
          )
          .toList(),
      stops: _trip.stops,
      ended: _trip.ended,
      destinationRadius: _trip.destinationRadius,
      destinationArrivals: _trip.destinationArrivals,
      messages: _trip.messages,
    );
    _emit();
  }

  @override
  Future<String> addStop({
    required String tripId,
    required String uid,
    required LatLng position,
    required String label,
    required StopType type,
    int radius = 80,
  }) async {
    final id = 'demo-stop-${_trip.stops.length + 1}';
    final stop = StopPoint(
      id: id,
      position: position,
      label: label,
      type: type,
      createdBy: uid,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      arrivals: const {},
      radius: radius,
    );
    _trip = TripSnapshot(
      id: _trip.id,
      code: _trip.code,
      name: _trip.name,
      destination: _trip.destination,
      destinationLabel: _trip.destinationLabel,
      activeStopId: id,
      members: _trip.members,
      stops: [..._trip.stops, stop],
      ended: _trip.ended,
      destinationRadius: _trip.destinationRadius,
      destinationArrivals: _trip.destinationArrivals,
      messages: _trip.messages,
    );
    _emit();
    return id;
  }

  @override
  Future<void> markArrival(String tripId, String stopId, String uid) async {
    final session = _session;
    if (session == null) return;
    _trip = TripSnapshot(
      id: _trip.id,
      code: _trip.code,
      name: _trip.name,
      destination: _trip.destination,
      destinationLabel: _trip.destinationLabel,
      activeStopId: _trip.activeStopId,
      members: _trip.members,
      stops: _trip.stops
          .map(
            (s) => s.id == stopId
                ? s.copyWith(
                    arrivals: {
                      ...s.arrivals,
                      uid: DateTime.now().millisecondsSinceEpoch,
                    },
                  )
                : s,
          )
          .toList(),
      ended: _trip.ended,
      destinationRadius: _trip.destinationRadius,
      destinationArrivals: _trip.destinationArrivals,
      messages: _trip.messages,
    );
    _emit();
  }

  @override
  Future<void> markDestinationArrival(String tripId, String uid) async {
    final session = _session;
    if (session == null) return;
    _trip = TripSnapshot(
      id: _trip.id,
      code: _trip.code,
      name: _trip.name,
      destination: _trip.destination,
      destinationLabel: _trip.destinationLabel,
      activeStopId: _trip.activeStopId,
      members: _trip.members,
      stops: _trip.stops,
      ended: _trip.ended,
      destinationRadius: _trip.destinationRadius,
      destinationArrivals: {
        ..._trip.destinationArrivals,
        uid: DateTime.now().millisecondsSinceEpoch,
      },
      messages: _trip.messages,
    );
    _emit();
  }

  @override
  Future<void> sendMessage(
    String tripId,
    String uid,
    String name,
    String text,
  ) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _trip = TripSnapshot(
      id: _trip.id,
      code: _trip.code,
      name: _trip.name,
      destination: _trip.destination,
      destinationLabel: _trip.destinationLabel,
      activeStopId: _trip.activeStopId,
      members: _trip.members,
      stops: _trip.stops,
      ended: _trip.ended,
      destinationRadius: _trip.destinationRadius,
      destinationArrivals: _trip.destinationArrivals,
      messages: [
        ..._trip.messages,
        MemberMessage(
          id: 'demo-msg-${DateTime.now().millisecondsSinceEpoch}',
          uid: uid,
          name: name,
          text: trimmed,
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      ],
    );
    _emit();
  }

  @override
  Future<void> appendTrackPoint(
    String tripId,
    String uid,
    LatLng position,
  ) async {
    final track = _tracks.putIfAbsent(uid, () => <TrackPoint>[]);
    track.add(
      TrackPoint(
        position: position,
        timestamp: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (track.length > 6000) track.removeRange(0, track.length - 6000);
  }

  @override
  Future<Map<String, List<TrackPoint>>> loadTracks(String tripId) async {
    return {
      for (final entry in _tracks.entries)
        entry.key: List<TrackPoint>.from(entry.value),
    };
  }

  @override
  Future<void> setActiveStop(String tripId, String? stopId) async {
    _trip = TripSnapshot(
      id: _trip.id,
      code: _trip.code,
      name: _trip.name,
      destination: _trip.destination,
      destinationLabel: _trip.destinationLabel,
      activeStopId: stopId,
      members: _trip.members,
      stops: _trip.stops,
      ended: _trip.ended,
      destinationRadius: _trip.destinationRadius,
      destinationArrivals: _trip.destinationArrivals,
      messages: _trip.messages,
    );
    _emit();
  }

  @override
  Future<void> removeStop(String tripId, String stopId) async {
    _trip = TripSnapshot(
      id: _trip.id,
      code: _trip.code,
      name: _trip.name,
      destination: _trip.destination,
      destinationLabel: _trip.destinationLabel,
      activeStopId: _trip.activeStopId == stopId ? null : _trip.activeStopId,
      members: _trip.members,
      stops: _trip.stops.where((stop) => stop.id != stopId).toList(),
      ended: _trip.ended,
      destinationRadius: _trip.destinationRadius,
      destinationArrivals: _trip.destinationArrivals,
      messages: _trip.messages,
    );
    _emit();
  }

  @override
  Future<void> endTrip(String tripId) async {
    _trip = TripSnapshot(
      id: _trip.id,
      code: _trip.code,
      name: _trip.name,
      destination: _trip.destination,
      destinationLabel: _trip.destinationLabel,
      activeStopId: _trip.activeStopId,
      members: _trip.members,
      stops: _trip.stops,
      ended: true,
      destinationRadius: _trip.destinationRadius,
      destinationArrivals: _trip.destinationArrivals,
      messages: _trip.messages,
    );
    _emit();
  }

  @override
  Future<void> renameMember(
    String tripId,
    String uid,
    String name,
    int color,
  ) async {
    _trip = TripSnapshot(
      id: _trip.id,
      code: _trip.code,
      name: _trip.name,
      destination: _trip.destination,
      destinationLabel: _trip.destinationLabel,
      activeStopId: _trip.activeStopId,
      members: _trip.members
          .map((m) => m.uid == uid ? m.copyWith(name: name, color: color) : m)
          .toList(),
      stops: _trip.stops,
      ended: _trip.ended,
      destinationRadius: _trip.destinationRadius,
      destinationArrivals: _trip.destinationArrivals,
      messages: _trip.messages,
    );
    _emit();
  }
}

extension _TripSnapshotDemoExt on TripSnapshot {
  TripSnapshot copyWithDestination(
    LatLng destination,
    String label,
    int radius,
  ) => TripSnapshot(
    id: id,
    code: code,
    name: name,
    destination: destination,
    destinationLabel: label,
    activeStopId: activeStopId,
    members: members,
    stops: stops,
    ended: ended,
    destinationRadius: radius,
    destinationArrivals: destinationArrivals,
  );
}
