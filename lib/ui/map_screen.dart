import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../models.dart';
import '../providers.dart';
import '../services/alert_service.dart';
import '../services/place_search.dart';
import '../services/route_service.dart';
import '../services/tile_cache.dart';
import 'offline_map_sheet.dart';
import 'place_preview_screen.dart';
import 'place_search_field.dart';
import 'replay_screen.dart';
import 'settings_screen.dart';
import 'widgets.dart';

typedef _NavInfo = ({
  RouteStep? next,
  double nextMeters,
  double nextSeconds,
  double remainingMeters,
  double remainingSeconds,
  String street,
});

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen>
    with SingleTickerProviderStateMixin {
  final _mapController = MapController();
  final RouteService _routeService = RouteService();
  bool _initialized = false;
  bool _routeBusy = false;
  bool _autoZoom = true;
  bool _includeDestination = false;
  bool _firstPerson = false;
  DateTime _lastAutoFit = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastCameraTargetAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _offRouteSince;
  DateTime _lastForcedRoute = DateTime.fromMillisecondsSinceEpoch(0);
  bool _recalculating = false;
  bool _usingPreferredRoute = false;
  List<int>? _stepIndexes;
  String? _lastShownMessageId;
  bool _messagesInitialized = false;
  final Map<String, DateTime> _gapSince = {};
  final Map<String, DateTime> _stoppedSince = {};
  final Map<String, DateTime> _lastAlertAt = {};
  LatLng? _myPosition;
  Member? _lastMe;
  RouteInfo? _route;
  Position? _livePosition;
  double _myHeading = 0;
  double _mySpeedKmh = 0;
  double _myAccuracy = 0;
  double _smoothedHeading = 0;
  bool _hasHeading = false;
  late final AnimationController _cameraAnim;
  ({LatLng center, double zoom, double rotation})? _cameraFrom;
  ({LatLng center, double zoom, double rotation})? _cameraTo;

  // Movimento exibido dos outros carros: cada snapshot do RTDB vira uma
  // animação linear de `from` até `to` ao longo do intervalo esperado entre
  // pacotes (e uma extrapolação curta por velocidade/rumo se o próximo atrasar).
  Timer? _smoothTimer;
  final Map<String, _MarkerMotion> _motions = {};
  final Map<String, LatLng> _lastTargets = {};
  final Map<String, DateTime> _lastTargetAt = {};

  @override
  void initState() {
    super.initState();
    _cameraAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..addListener(_applyCameraAnimation);
    ref.read(trackerProvider).livePosition.addListener(_onLivePosition);
    _startSmoothing();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startTracker());
  }

  @override
  void dispose() {
    _smoothTimer?.cancel();
    ref.read(trackerProvider).livePosition.removeListener(_onLivePosition);
    _cameraAnim.dispose();
    super.dispose();
  }

  /// Mantém os marcadores dos outros carros em movimento contínuo. Para cada
  /// carro guarda uma animação linear entre a posição exibida e a última
  /// recebida, com duração igual ao intervalo observado entre pacotes.
  void _startSmoothing() {
    _smoothTimer ??= Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      final now = DateTime.now();
      final active = _motions.values.any(
        (motion) =>
            now.difference(motion.startedAt) <
            motion.duration + const Duration(seconds: 6),
      );
      if (active) setState(() {});
    });
  }

  void _updateMotions(List<Member> members) {
    final now = DateTime.now();
    for (final member in members) {
      final target = member.position;
      if (target == null) continue;
      final previousTarget = _lastTargets[member.uid];
      if (previousTarget != null && _distance(previousTarget, target) < 0.5) {
        continue;
      }
      final previousAt = _lastTargetAt[member.uid];
      final previousMotion = _motions[member.uid];
      var duration = const Duration(seconds: 3);
      var from = previousMotion == null
          ? target
          : _positionOf(previousMotion, now);
      if (previousAt != null) {
        final gap = now.difference(previousAt);
        if (gap > const Duration(seconds: 10)) {
          // Ficou muito tempo sem enviar (parado/offline): encaixa direto.
          from = target;
          duration = const Duration(seconds: 1);
        } else {
          // Pequena folga para o próximo pacote normalmente chegar antes do
          // fim da animação, evitando a extrapolação e a correção seguinte.
          duration = Duration(
            milliseconds: (gap.inMilliseconds * 1.15).round().clamp(1000, 6000),
          );
        }
      }
      _motions[member.uid] = _MarkerMotion(
        from: from,
        to: target,
        startedAt: now,
        duration: duration,
        speedKmh: member.speedKmh,
        heading: member.heading,
      );
      _lastTargets[member.uid] = target;
      _lastTargetAt[member.uid] = now;
    }
  }

  static LatLng _positionOf(_MarkerMotion motion, DateTime now) {
    final elapsed = now.difference(motion.startedAt).inMilliseconds / 1000.0;
    final seconds = motion.duration.inMilliseconds / 1000.0;
    final t = seconds <= 0 ? 1.0 : (elapsed / seconds).clamp(0.0, 1.0);
    var position = LatLng(
      motion.from.latitude + (motion.to.latitude - motion.from.latitude) * t,
      motion.from.longitude + (motion.to.longitude - motion.from.longitude) * t,
    );
    // Se o próximo pacote atrasa, segue um pouco além do alvo usando a
    // velocidade/rumo do último pacote — limitado para não fugir da estrada.
    if (t >= 1 && motion.speedKmh > 2 && motion.heading >= 0) {
      final extra = (elapsed - seconds).clamp(0.0, 6.0);
      if (extra > 0) {
        final meters = (motion.speedKmh / 3.6 * extra).clamp(0.0, 120.0);
        position = _offsetMeters(position, motion.heading, meters);
      }
    }
    return position;
  }

  static LatLng _offsetMeters(LatLng from, double bearing, double meters) {
    final radians = bearing * math.pi / 180;
    return LatLng(
      from.latitude + math.cos(radians) * meters / 111320.0,
      from.longitude +
          math.sin(radians) *
              meters /
              (111320.0 * math.cos(from.latitude * math.pi / 180)),
    );
  }

  Future<void> _startTracker() async {
    // No modo demo os três carros são simulados, incluindo "você".
    if (ref.read(isDemoProvider)) return;
    final session = ref.read(sessionProvider).value;
    if (session == null) return;
    final result = await ref.read(trackerProvider).start();
    if (result != 'ok' && mounted) _message(result);
  }

  void _message(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  void _onMapEvent(MapEvent event) {
    final programmatic =
        event.source == MapEventSource.mapController ||
        event.source == MapEventSource.fitCamera ||
        event.source == MapEventSource.nonRotatedSizeChange ||
        event.source == MapEventSource.interactiveFlagsChanged;
    if (!programmatic && _autoZoom && mounted) {
      setState(() => _autoZoom = false);
    }
  }

  void _fitMembers(TripSnapshot trip, [List<Member>? members]) {
    try {
      if (!_firstPerson && _mapController.camera.rotation != 0) {
        _mapController.rotate(0);
      }
    } catch (_) {
      // Mapa ainda não está montado.
    }
    final visible = members ?? trip.members;
    final recent = visible
        .where(
          (member) =>
              member.position != null &&
              member.status(offlineAfter: const Duration(minutes: 10)) !=
                  MemberStatus.offline,
        )
        .toList();
    final withPosition = visible
        .where((member) => member.position != null)
        .toList();
    final included = recent.isNotEmpty ? recent : withPosition;
    final points = <LatLng>[
      ...included.map((member) => member.position!),
      if (_includeDestination && trip.destination != null) trip.destination!,
    ];
    if (points.isEmpty) return;
    if (points.length == 1) {
      _mapController.move(points.first, 15);
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastAutoFit) < const Duration(seconds: 8)) return;
    _lastAutoFit = now;
    _mapController.fitCamera(
      CameraFit.coordinates(
        coordinates: points,
        padding: const EdgeInsets.fromLTRB(110, 300, 80, 250),
        maxZoom: 16,
        minZoom: 4,
      ),
    );
  }

  void _onLivePosition() {
    final position = ref.read(trackerProvider).livePosition.value;
    if (position == null || !mounted) return;
    _livePosition = position;
    _myPosition = LatLng(position.latitude, position.longitude);
    _mySpeedKmh = (position.speed * 3.6).clamp(0.0, 300.0).toDouble();
    _myAccuracy = position.accuracy;
    if (position.heading >= 0 && _mySpeedKmh >= 6) {
      _myHeading = _wrapAngle(position.heading);
    }
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    // A câmera em primeira pessoa é atualizada no build, depois que
    // `_updateMotions` já criou a animação desta amostra.
    setState(() {});
  }

  void _scheduleFirstPersonCamera() {
    if (!_firstPerson) return;
    final now = DateTime.now();
    if (now.difference(_lastCameraTargetAt) <
        const Duration(milliseconds: 500)) {
      return;
    }

    final myUid = ref.read(sessionProvider).value?.uid;
    final ownMotion = myUid == null ? null : _motions[myUid];
    final ownMotionFresh =
        ownMotion != null &&
        now.difference(ownMotion.startedAt) <=
            ownMotion.duration + const Duration(seconds: 2);
    final from = ownMotionFresh
        ? _positionOf(ownMotion, now)
        : _livePosition != null
        ? LatLng(_livePosition!.latitude, _livePosition!.longitude)
        : _lastMe?.position;
    if (from == null) return;

    final ahead = _routeAhead(from);
    var targetHeading =
        ahead?.bearing ??
        (_livePosition != null ? _myHeading : _lastMe?.heading) ??
        _myHeading;
    if (ahead != null && _livePosition != null && _mySpeedKmh > 25) {
      final difference = ((ahead.bearing - _myHeading + 540) % 360) - 180;
      if (difference.abs() > 120) targetHeading = _myHeading;
    }
    if (!_hasHeading) {
      _smoothedHeading = targetHeading;
      _hasHeading = true;
    } else {
      _smoothedHeading = _smoothAngle(_smoothedHeading, targetHeading, 0.6);
    }
    _lastCameraTargetAt = now;

    final LatLng center;
    if (ahead != null) {
      center = ahead.point;
    } else {
      final radians = _smoothedHeading * math.pi / 180;
      const lookAheadKm = 0.0012;
      final latitude = from.latitude;
      final longitude = from.longitude;
      center = LatLng(
        latitude + math.cos(radians) * lookAheadKm,
        longitude +
            math.sin(radians) *
                lookAheadKm /
                math.cos(latitude * math.pi / 180),
      );
    }
    // No flutter_map, rotation positiva gira o mapa no sentido horário.
    // Para manter o rumo do carro "para cima", usamos o negativo.
    _animateCameraTo(center, 17, _wrapAngle(-_smoothedHeading));
  }

  void _animateCameraTo(LatLng center, double zoom, double rotation) {
    late final MapCamera camera;
    try {
      camera = _mapController.camera;
    } catch (_) {
      return;
    }
    _cameraFrom = (
      center: camera.center,
      zoom: camera.zoom,
      rotation: camera.rotation,
    );
    _cameraTo = (center: center, zoom: zoom, rotation: rotation);
    _cameraAnim
      ..stop()
      ..reset()
      ..forward();
  }

  void _applyCameraAnimation() {
    final from = _cameraFrom;
    final to = _cameraTo;
    if (from == null || to == null) return;
    final t = Curves.easeInOutCubic.transform(_cameraAnim.value);
    final center = LatLng(
      from.center.latitude + (to.center.latitude - from.center.latitude) * t,
      from.center.longitude + (to.center.longitude - from.center.longitude) * t,
    );
    final zoom = from.zoom + (to.zoom - from.zoom) * t;
    final delta = ((to.rotation - from.rotation + 540) % 360) - 180;
    final rotation = _wrapAngle(from.rotation + delta * t);
    _mapController.moveAndRotate(center, zoom, rotation);
  }

  static int _nearestIndex(List<LatLng> points, LatLng from) {
    var nearest = 0;
    var best = double.infinity;
    for (var i = 0; i < points.length; i++) {
      final distance = _distance(points[i], from);
      if (distance < best) {
        best = distance;
        nearest = i;
      }
    }
    return nearest;
  }

  List<LatLng>? _routeFrom(LatLng from) {
    final points = _route?.points;
    if (points == null || points.isEmpty) return null;
    final nearest = _nearestIndex(points, from);
    return points.sublist(nearest);
  }

  List<int> _indexSteps(RouteInfo route) {
    return route.steps
        .map((step) => _nearestIndex(route.points, step.location))
        .toList();
  }

  ({
    RouteStep? next,
    double nextMeters,
    double nextSeconds,
    double remainingMeters,
    double remainingSeconds,
    String street,
  })?
  _navigationInfo(RouteInfo route, LatLng from) {
    if (route.points.length < 2 || route.cumulative.isEmpty) return null;
    final current = _nearestIndex(route.points, from);
    final remaining = math.max(
      0.0,
      route.cumulative.last - route.cumulative[current],
    );
    final averageSpeed = route.durationSeconds > 0 && route.distanceMeters > 0
        ? route.distanceMeters / route.durationSeconds
        : 0.0;
    final remainingSeconds = averageSpeed > 0 ? remaining / averageSpeed : 0.0;
    final indexes = _stepIndexes ??= _indexSteps(route);

    var street = '';
    for (var i = 0; i < route.steps.length; i++) {
      if (indexes[i] <= current) street = route.steps[i].name;
    }

    RouteStep? next;
    var nextMeters = 0.0;
    for (var i = 0; i < route.steps.length; i++) {
      if (indexes[i] > current + 1) {
        next = route.steps[i];
        nextMeters = _distance(from, next.location);
        break;
      }
    }
    if (next == null && route.steps.isNotEmpty) {
      next = route.steps.last;
      nextMeters = _distance(from, next.location);
    }
    if (street.isEmpty) street = next?.name ?? '';
    final nextSeconds = averageSpeed > 0 ? nextMeters / averageSpeed : 0.0;
    return (
      next: next,
      nextMeters: nextMeters,
      nextSeconds: nextSeconds,
      remainingMeters: remaining,
      remainingSeconds: remainingSeconds,
      street: street,
    );
  }

  static String _fmtDistance(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    final km = meters / 1000;
    return km >= 10
        ? '${km.round()} km'
        : '${km.toStringAsFixed(1).replaceAll('.', ',')} km';
  }

  static String _fmtGap(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    return '${(meters / 1000).toStringAsFixed(1).replaceAll('.', ',')} km';
  }

  static String _fmtTime(double seconds) {
    final minutes = (seconds / 60).round();
    if (minutes < 1) return 'agora';
    if (minutes < 60) return '$minutes min';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return '${hours}h${rest.toString().padLeft(2, '0')}';
  }

  static IconData _maneuverIcon(RouteStep step) {
    if (step.type == 'arrive') return Icons.flag;
    if (step.type == 'roundabout' || step.type == 'rotary') {
      return Icons.roundabout_left;
    }
    final modifier = step.modifier;
    if (modifier == 'uturn') return Icons.u_turn_left;
    if (modifier.contains('sharp')) {
      return modifier.contains('left')
          ? Icons.turn_sharp_left
          : Icons.turn_sharp_right;
    }
    if (modifier.contains('slight')) {
      return modifier.contains('left')
          ? Icons.turn_slight_left
          : Icons.turn_slight_right;
    }
    if (modifier.contains('left')) return Icons.turn_left;
    if (modifier.contains('right')) return Icons.turn_right;
    return Icons.straight;
  }

  ({LatLng point, double bearing})? _routeAhead(LatLng from) {
    final points = _route?.points;
    if (points == null || points.length < 2) return null;
    var nearest = 0;
    var best = double.infinity;
    for (var i = 0; i < points.length; i++) {
      final distance = _distance(points[i], from);
      if (distance < best) {
        best = distance;
        nearest = i;
      }
    }
    if (best > 800) return null;

    // Direção do segmento da rua onde o carro está (não a corda até um ponto
    // distante, que ficava diagonal quando a rota curva logo em seguida).
    final double bearing;
    if (nearest >= points.length - 1 && points.length >= 2) {
      bearing = _bearingBetween(points[points.length - 2], points.last);
    } else {
      bearing = _bearingBetween(points[nearest], points[nearest + 1]);
    }

    // Centro ~180 m à frente: deixa o carro mais para baixo na tela e
    // mostra menos estrada atrás dele no modo navegação.
    const aheadDegrees = 0.0016;
    final radians = bearing * math.pi / 180;
    final latitude = from.latitude;
    final center = LatLng(
      latitude + math.cos(radians) * aheadDegrees,
      from.longitude +
          math.sin(radians) * aheadDegrees / math.cos(latitude * math.pi / 180),
    );
    return (point: center, bearing: bearing);
  }

  static double _bearingBetween(LatLng a, LatLng b) {
    final lat1 = a.latitude * math.pi / 180;
    final lat2 = b.latitude * math.pi / 180;
    final dLon = (b.longitude - a.longitude) * math.pi / 180;
    final y = math.sin(dLon) * math.cos(lat2);
    final x =
        math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    return _wrapAngle(math.atan2(y, x) * 180 / math.pi);
  }

  static double _wrapAngle(double value) => (value + 360) % 360;

  static double _smoothAngle(double current, double target, double factor) {
    final delta = ((target - current + 540) % 360) - 180;
    return _wrapAngle(current + delta * factor);
  }

  void _toggleFirstPerson(TripSnapshot trip, Session? session) {
    setState(() {
      _firstPerson = !_firstPerson;
      if (_firstPerson) {
        _autoZoom = false;
        _hasHeading = false;
      } else {
        _autoZoom = true;
        _lastAutoFit = DateTime.fromMillisecondsSinceEpoch(0);
      }
    });
    if (_firstPerson) {
      _lastCameraTargetAt = DateTime.fromMillisecondsSinceEpoch(0);
      _scheduleFirstPersonCamera();
    } else {
      _cameraAnim.stop();
      _mapController.rotate(0);
      _fitMembers(trip);
    }
  }

  Future<void> _updateRoute(LatLng from, LatLng to, {bool force = false}) async {
    if (_usingPreferredRoute || _routeBusy) return;
    _routeBusy = true;
    final info = await _routeService.fetch(from, to, force: force);
    _routeBusy = false;
    if (!mounted) return;
    if (_recalculating) {
      _recalculating = false;
      setState(() {});
    }
    if (info == null || identical(info, _route)) return;
    setState(() {
      _route = info;
      _stepIndexes = _indexSteps(info);
    });
  }

  /// Se o carro sair da rota (mais de 80 m por alguns segundos, ou um salto
  /// grande), pede uma rota nova imediatamente em vez de esperar os 3 km/5 min
  /// do cache. Limitado a 1 recálculo a cada 20 s para não martelar o OSRM.
  void _checkRouteDeviation(LatLng from, LatLng to) {
    final route = _route;
    if (route == null || route.points.length < 2) return;
    final now = DateTime.now();
    final distance = nearestOnRoute(route.points, from).distanceMeters;
    if (distance <= 80) {
      _offRouteSince = null;
      return;
    }
    _offRouteSince ??= distance > 250
        ? now.subtract(const Duration(seconds: 5))
        : now;
    if (now.difference(_offRouteSince!) < const Duration(seconds: 4)) return;
    if (now.difference(_lastForcedRoute) < const Duration(seconds: 20)) return;
    _lastForcedRoute = now;
    _offRouteSince = null;
    _recalculating = true;
    _usingPreferredRoute = false;
    _updateRoute(from, to, force: true);
  }

  static double _distance(LatLng a, LatLng b) => Geolocator.distanceBetween(
    a.latitude,
    a.longitude,
    b.latitude,
    b.longitude,
  );

  void _checkProximityAlerts(TripSnapshot trip) {
    final session = ref.read(sessionProvider).value;
    if (session == null) return;
    final leader = _leader(trip, trip.members);
    if (leader == null || leader.position == null) return;
    final now = DateTime.now();
    final leaderMoving = leader.status() == MemberStatus.moving;

    for (final member in trip.members) {
      if (member.uid == session.uid || member.position == null) continue;
      final status = member.status();
      if (status == MemberStatus.offline) {
        _gapSince.remove(member.uid);
        _stoppedSince.remove(member.uid);
        continue;
      }
      final gap = leader.uid == member.uid
          ? 0.0
          : _distance(member.position!, leader.position!);
      final behind = gap > 3000;
      final stopped = status == MemberStatus.stopped && leaderMoving;

      if (behind) {
        _gapSince.putIfAbsent(member.uid, () => now);
      } else {
        _gapSince.remove(member.uid);
      }
      if (stopped) {
        _stoppedSince.putIfAbsent(member.uid, () => now);
      } else {
        _stoppedSince.remove(member.uid);
      }

      String? body;
      if (behind &&
          now.difference(_gapSince[member.uid]!) >=
              const Duration(minutes: 2)) {
        body = 'está ${_fmtGap(gap)} atrás do líder';
      } else if (stopped &&
          now.difference(_stoppedSince[member.uid]!) >=
              const Duration(minutes: 5)) {
        body = 'está parado há mais de 5 min no caminho';
      }
      if (body == null) continue;

      final last = _lastAlertAt[member.uid];
      if (last != null && now.difference(last) < const Duration(minutes: 10)) {
        continue;
      }
      _lastAlertAt[member.uid] = now;

      final title = '${member.name} ficou para trás';
      final text = '${member.name} $body.';
      final inBackground =
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;
      if (inBackground) {
        AlertService.show(
          id: member.uid.hashCode & 0x7fffffff,
          title: title,
          body: text,
        );
      } else if (mounted) {
        _message('$title — $body');
      }
    }
  }

  Member? _leader(TripSnapshot trip, List<Member> members) {
    if (trip.destination == null) return null;
    final candidates = members
        .where((m) => m.position != null && m.status() != MemberStatus.offline)
        .toList();
    if (candidates.isEmpty) return null;
    candidates.sort(
      (a, b) => _distance(
        a.position!,
        trip.destination!,
      ).compareTo(_distance(b.position!, trip.destination!)),
    );
    return candidates.first;
  }

  Member? _findMember(TripSnapshot trip, String uid) {
    for (final member in trip.members) {
      if (member.uid == uid) return member;
    }
    return null;
  }

  Member _withLive(Member member) {
    final live = _livePosition;
    if (live == null) return member;
    return member.copyWith(
      position: LatLng(live.latitude, live.longitude),
      heading: _firstPerson && _hasHeading ? _smoothedHeading : _myHeading,
      speedKmh: _mySpeedKmh,
      lastSeen: DateTime.now().millisecondsSinceEpoch,
      connected: true,
    );
  }

  StopPoint? _findStop(TripSnapshot trip, String? id) {
    if (id == null) return null;
    for (final stop in trip.stops) {
      if (stop.id == id) return stop;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final tripAsync = ref.watch(tripProvider);
    final connected = ref.watch(connectionProvider).value ?? true;
    final demo = ref.watch(isDemoProvider);
    final session = ref.read(sessionProvider).value;

    ref.listen<AsyncValue<TripSnapshot>>(tripProvider, (previous, next) {
      final live = next.value;
      if (live == null) return;
      _checkProximityAlerts(live);
      if (live.messages.isEmpty) return;
      final last = live.messages.last;
      if (!_messagesInitialized) {
        _messagesInitialized = true;
        _lastShownMessageId = last.id;
        return;
      }
      if (last.id == _lastShownMessageId) return;
      _lastShownMessageId = last.id;
      if (last.uid == session?.uid) return;
      final inBackground =
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;
      if (inBackground) {
        AlertService.show(
          id: 9000 + (last.id.hashCode & 0x3ff),
          title: 'Mensagem de ${last.name}',
          body: last.text,
        );
      } else if (mounted) {
        _message('${last.name}: ${last.text}');
      }
    });

    return Scaffold(
      body: tripAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text('Erro: $error')),
        data: (trip) => _buildMap(trip, connected, demo, session),
      ),
    );
  }

  Future<void> _copyCode(TripSnapshot? trip) async {
    if (trip == null || trip.code.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: trip.code));
    if (mounted) _message('Código ${trip.code} copiado!');
  }

  Future<void> _showCodeSheet(TripSnapshot trip) async {
    final scheme = Theme.of(context).colorScheme;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Convite para o comboio',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                'Quem receber o código entra na viagem "${trip.name}".',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              Center(
                child: SelectableText(
                  trip.code,
                  style: TextStyle(
                    fontSize: 40,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 8,
                    color: scheme.primary,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () {
                  final destination = trip.destinationLabel.trim();
                  SharePlus.instance.share(
                    ShareParams(
                      text:
                          'Bora pro comboio! Código da viagem: ${trip.code}'
                          '${destination.isEmpty ? '' : ' (destino: $destination)'}',
                    ),
                  );
                },
                icon: const Icon(Icons.share),
                label: const Text('Compartilhar convite'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.pop(sheetContext);
                  _copyCode(trip);
                },
                icon: const Icon(Icons.copy_all_outlined),
                label: const Text('Copiar código'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showOfflineMapSheet(TripSnapshot trip) async {
    final myPosition = _myPosition;
    final points = (myPosition != null ? _routeFrom(myPosition) : null) ??
        _route?.points ??
        const <LatLng>[];
    if (points.length < 2) {
      _message(
        'A rota até o destino ainda não está pronta. Tente de novo em instantes.',
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => OfflineMapSheet(
        routePoints: points,
        dark: Theme.of(context).brightness == Brightness.dark,
        destinationLabel: trip.destinationLabel,
      ),
    );
  }

  Future<void> _leaveTrip() async {
    await ref.read(trackerProvider).stop();
    await ref.read(repositoryProvider).clearSession();
    ref.invalidate(sessionProvider);
  }

  Widget _buildEndedCard(TripSnapshot trip) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(26),
        boxShadow: const [
          BoxShadow(
            color: Colors.black26,
            blurRadius: 20,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.flag_circle, color: scheme.primary, size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Viagem encerrada',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
                      ),
                    ),
                    Text(
                      'O organizador encerrou o comboio.',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ReplayScreen(tripId: trip.id),
                    ),
                  ),
                  icon: const Icon(Icons.history),
                  label: const Text('Ver replay'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _leaveTrip,
                  icon: const Icon(Icons.logout),
                  label: const Text('Sair'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            mapAttribution,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 9, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildMap(
    TripSnapshot trip,
    bool connected,
    bool demo,
    Session? session,
  ) {
    final showcase = ref.watch(isShowcaseProvider);
    final scheme = Theme.of(context).colorScheme;
    final storedMe = session == null ? null : _findMember(trip, session.uid);
    final me = storedMe == null ? null : _withLive(storedMe);
    _lastMe = me;
    if (me?.position case final position?) _myPosition = position;

    final members = <Member>[
      for (final member in trip.members)
        member.uid == session?.uid ? (me ?? member) : member,
    ];

    _updateMotions(members);

    final center =
        _myPosition ?? trip.destination ?? const LatLng(38.72, -9.14);
    if (_route == null && _myPosition != null) {
      final preferred = ref.read(preferredRouteProvider);
      if (preferred != null &&
          preferred.points.length >= 2 &&
          nearestOnRoute(preferred.points, _myPosition!).distanceMeters <
              3000) {
        _route = preferred;
        _stepIndexes = _indexSteps(preferred);
        _usingPreferredRoute = true;
      }
    }
    if (_myPosition != null && trip.destination != null) {
      _checkRouteDeviation(_myPosition!, trip.destination!);
      _updateRoute(_myPosition!, trip.destination!);
    }
    if (!_initialized) {
      _initialized = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _lastAutoFit = DateTime.fromMillisecondsSinceEpoch(0);
        if (_firstPerson) {
          _scheduleFirstPersonCamera();
        } else {
          _fitMembers(trip, members);
        }
      });
    } else if (_firstPerson) {
      _scheduleFirstPersonCamera();
    } else if (_autoZoom && !showcase) {
      _fitMembers(trip, members);
    }

    final leader = _leader(trip, members);
    final activeStop = _findStop(trip, trip.activeStopId);

    // Desenhamos a geometria real da rota a partir do ponto mais próximo.
    // Nada de linha reta de fallback: enquanto a rota não chega, não há linha.
    final routePoints = _myPosition == null ? null : _routeFrom(_myPosition!);

    // Rótulo do pin: endereço completo de Airbnb estoura o marcador —
    // só mostra o nome quando ele é curto; senão, apenas "Destino".
    final pinLabelRaw = trip.destinationLabel.trim();
    final pinLabel = pinLabelRaw.isNotEmpty && pinLabelRaw.length <= 22
        ? pinLabelRaw
        : 'Destino';
    final destinationMarker = trip.destination == null
        ? <Marker>[]
        : [
            Marker(
              point: trip.destination!,
              width: 140,
              height: 64,
              rotate: true,
              alignment: Alignment.bottomCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.beach_access, color: Colors.teal, size: 30),
                  Container(
                    constraints: const BoxConstraints(maxWidth: 124),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white70,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      pinLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ];

    final nav = _route == null || _myPosition == null
        ? null
        : _navigationInfo(_route!, _myPosition!);

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: center,
            initialZoom: 11,
            minZoom: 4,
            maxZoom: 19,
            onMapEvent: _onMapEvent,
          ),
          children: [
            ...buildTileLayers(
              labels: !_firstPerson,
              dark: Theme.of(context).brightness == Brightness.dark,
              // Offline, amplia os tiles do zoom 15 já baixados em vez de
              // pedir zooms mais altos que ficariam em branco.
              maxNativeZoom: connected || demo ? null : offlineMaxZoom,
            ),
            if (routePoints != null && routePoints.length >= 2)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: routePoints,
                    color: const Color(0xFF2962FF),
                    strokeWidth: 4,
                    borderColor: Colors.white,
                    borderStrokeWidth: 1,
                  ),
                ],
              ),
            CircleLayer(
              circles: [
                if (trip.destination != null)
                  CircleMarker(
                    point: trip.destination!,
                    radius: trip.destinationRadius.toDouble(),
                    useRadiusInMeter: true,
                    color: Colors.teal.withValues(alpha: 0.12),
                    borderColor: Colors.teal,
                    borderStrokeWidth: 2,
                  ),
                ...trip.stops.map(
                  (stop) => CircleMarker(
                    point: stop.position,
                    radius: stop.radius.toDouble(),
                    useRadiusInMeter: true,
                    color: Colors.orange.withValues(alpha: 0.15),
                    borderColor: Colors.orange,
                    borderStrokeWidth: 1,
                  ),
                ),
                if (_livePosition != null && _myAccuracy > 10)
                  CircleMarker(
                    point: LatLng(
                      _livePosition!.latitude,
                      _livePosition!.longitude,
                    ),
                    radius: _myAccuracy,
                    useRadiusInMeter: true,
                    color: const Color(0x292962FF),
                    borderColor: const Color(0x882962FF),
                    borderStrokeWidth: 1,
                  ),
              ],
            ),
            MarkerLayer(
              markers: [
                ...destinationMarker,
                ...trip.stops.map((stop) => _stopMarker(stop, trip, session)),
                ...members
                    .where((member) => member.position != null)
                    .map((member) => _memberMarker(member, leader, session)),
              ],
            ),
          ],
        ),

        // Cabeçalho inspirado no Konvoyage: destino + próxima curva
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildNavHeader(
                  trip,
                  connected,
                  demo && !showcase,
                  session,
                  nav,
                ),
                if (nav?.next != null && !trip.ended)
                  Container(
                    width: MediaQuery.of(context).size.width * 0.66,
                    padding: const EdgeInsets.fromLTRB(18, 8, 16, 10),
                    decoration: const BoxDecoration(
                      color: Color(0xFF0A3A63),
                      borderRadius: BorderRadius.only(
                        bottomRight: Radius.circular(26),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'DEPOIS',
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 1,
                                ),
                              ),
                              Text(
                                nav!.next!.instruction,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  height: 1.15,
                                ),
                              ),
                              Text(
                                'em ${_fmtDistance(nav.nextMeters)} • ${_fmtTime(nav.nextSeconds)}',
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          _maneuverIcon(nav.next!),
                          color: Colors.white,
                          size: 32,
                        ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Row(
                    children: [
                      _fitControl(trip, members),
                      const SizedBox(width: 10),
                      _convoyControl(trip, members, leader, session),
                      const Spacer(),
                      _gpsControl(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),

        // Controles e barra de ETA (layout inspirado no Konvoyage)
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _speedometer(),
                      const SizedBox(height: 8),
                      _recenterControl(),
                    ],
                  ),
                  const Spacer(),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FloatingActionButton(
                        heroTag: 'first-person',
                        tooltip: _firstPerson
                            ? 'Sair do modo navegação'
                            : 'Modo navegação (primeira pessoa)',
                        backgroundColor: _firstPerson
                            ? scheme.primary
                            : scheme.surface,
                        foregroundColor: _firstPerson
                            ? scheme.onPrimary
                            : scheme.primary,
                        onPressed: () => _toggleFirstPerson(trip, session),
                        child: const Icon(Icons.navigation),
                      ),
                      const SizedBox(height: 8),
                      FloatingActionButton.small(
                        heroTag: 'add-stop',
                        tooltip: 'Nova parada',
                        backgroundColor: scheme.surface,
                        foregroundColor: scheme.primary,
                        onPressed: () => _showAddStopDialog(trip, session),
                        child: const Icon(Icons.add_location_alt),
                      ),
                      const SizedBox(height: 8),
                      FloatingActionButton.small(
                        heroTag: 'messages',
                        tooltip: 'Mensagens rápidas',
                        backgroundColor: scheme.surface,
                        foregroundColor: scheme.primary,
                        onPressed: () => _showMessagesSheet(trip, session),
                        child: const Icon(Icons.forum_outlined),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (trip.ended)
                _buildEndedCard(trip)
              else
                _buildEtaCard(trip, nav, activeStop, members, session),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNavHeader(
    TripSnapshot trip,
    bool connected,
    bool demo,
    Session? session,
    _NavInfo? nav,
  ) {
    final destination = trip.destinationLabel.isEmpty
        ? 'Destino'
        : trip.destinationLabel;
    final remaining = nav?.remainingMeters ?? _route?.distanceMeters ?? 0;
    final seconds = nav?.remainingSeconds ?? _route?.durationSeconds ?? 0;
    final arrived =
        session != null && trip.destinationArrivals.containsKey(session.uid);
    final subtitle = arrived
        ? 'Você chegou ao destino!'
        : trip.ended
        ? 'Viagem encerrada'
        : _recalculating
        ? 'Recalculando rota...'
        : nav == null
        ? 'Calculando rota...'
        : '${_fmtDistance(remaining)} • ${_fmtTime(seconds)} • chega ${_arrivalClock(seconds)}';

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 16),
      decoration: const BoxDecoration(
        color: Color(0xFF0D4F8B),
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(28),
          topRight: Radius.circular(28),
          bottomRight: Radius.circular(28),
        ),
        boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 18)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: connected
                      ? const Color(0xFF66E29B)
                      : const Color(0xFFFF8A80),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '${trip.name} • ${trip.code}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (demo) ...[
                const SizedBox(width: 6),
                const Text(
                  'DEMO',
                  style: TextStyle(
                    color: Colors.white60,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
              const Spacer(),
              _headerIcon(
                Icons.download_for_offline_outlined,
                'Baixar mapa da rota',
                () => _showOfflineMapSheet(trip),
              ),
              _headerIcon(
                Icons.history,
                'Replay da viagem',
                () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ReplayScreen(tripId: trip.id),
                  ),
                ),
              ),
              _headerIcon(
                Icons.share,
                'Compartilhar código',
                () => _showCodeSheet(trip),
              ),
              _headerIcon(
                Icons.settings_outlined,
                'Ajustes',
                () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SettingsScreen()),
                ),
              ),
            ],
          ),
          Row(
            children: [
              const Icon(Icons.navigation, color: Colors.white, size: 46),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'em direção a',
                      style: TextStyle(color: Colors.white60, fontSize: 11),
                    ),
                    Text(
                      destination,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                        height: 1.1,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _headerIcon(IconData icon, String tooltip, VoidCallback onPressed) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, color: Colors.white, size: 20),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      visualDensity: VisualDensity.compact,
      onPressed: onPressed,
    );
  }

  Widget _fitControl(TripSnapshot trip, List<Member> members) {
    final active = _autoZoom && !_firstPerson;
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: 'Toque: enquadrar carros\nSegure: carros + destino',
      child: GestureDetector(
        onTap: () {
          setState(() {
            _autoZoom = true;
            _includeDestination = false;
            _firstPerson = false;
            _lastAutoFit = DateTime.fromMillisecondsSinceEpoch(0);
          });
          _fitMembers(trip, members);
        },
        onLongPress: () {
          setState(() {
            _autoZoom = true;
            _includeDestination = true;
            _firstPerson = false;
            _lastAutoFit = DateTime.fromMillisecondsSinceEpoch(0);
          });
          _fitMembers(trip, members);
        },
        child: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: scheme.surface,
            shape: BoxShape.circle,
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 10)],
          ),
          child: Icon(
            _includeDestination ? Icons.flag : Icons.zoom_out_map,
            color: active ? scheme.primary : scheme.onSurfaceVariant,
            size: 24,
          ),
        ),
      ),
    );
  }

  Widget _convoyControl(
    TripSnapshot trip,
    List<Member> members,
    Member? leader,
    Session? session,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: () => _showMembersSheet(trip, members, leader, session, _route),
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(999),
          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 10)],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.people, size: 20, color: scheme.primary),
            const SizedBox(width: 8),
            Text(
              '${members.length}',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: scheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _gpsControl() {
    final accuracy = _myAccuracy > 0 ? _myAccuracy.round() : 8;
    final weak = _myAccuracy > 30;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(999),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 10)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.gps_fixed,
            size: 16,
            color: weak ? const Color(0xFFEF6C00) : const Color(0xFF2E7D32),
          ),
          const SizedBox(width: 6),
          Text(
            'GPS ±$accuracy m',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _speedometer() {
    final scheme = Theme.of(context).colorScheme;
    final speed = _livePosition != null
        ? _mySpeedKmh
        : (_lastMe?.speedKmh ?? 0);
    final rounded = speed.round();
    final color = rounded >= 110
        ? const Color(0xFFD32F2F)
        : rounded >= 80
        ? const Color(0xFFEF6C00)
        : scheme.primary;
    return Container(
      width: 64,
      height: 64,
      decoration: BoxDecoration(
        color: scheme.surface,
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 3),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 10)],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '$rounded',
            style: TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w800,
              height: 1,
              color: scheme.onSurface,
            ),
          ),
          Text(
            'km/h',
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _recenterControl() {    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(999),
      elevation: 4,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () {
          final position = _myPosition;
          if (position != null) {
            setState(() => _autoZoom = false);
            _mapController.move(position, 14);
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.my_location, color: scheme.primary, size: 20),
              const SizedBox(width: 8),
              Text(
                'Centralizar',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _arrivalClock(double seconds) {
    final time = DateTime.now().add(Duration(seconds: seconds.round()));
    return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  }

  Widget _buildEtaCard(
    TripSnapshot trip,
    _NavInfo? nav,
    StopPoint? activeStop,
    List<Member> members,
    Session? session,
  ) {
    final arrived =
        session != null && trip.destinationArrivals.containsKey(session.uid);
    final remaining = nav?.remainingMeters ?? _route?.distanceMeters ?? 0;
    final seconds = nav?.remainingSeconds ?? _route?.durationSeconds ?? 0;
    final big = arrived
        ? 'Chegou!'
        : nav == null
        ? '--'
        : _fmtTime(seconds);
    final subtitle = nav == null
        ? 'Calculando rota...'
        : '${_fmtDistance(remaining)} • chega ${_arrivalClock(seconds)}';
    final destination = trip.destinationLabel.isEmpty
        ? 'Destino'
        : trip.destinationLabel;
    final stopArrived =
        session != null &&
        activeStop != null &&
        activeStop.arrivals.containsKey(session.uid);
    final scheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(26),
        boxShadow: const [
          BoxShadow(
            color: Colors.black26,
            blurRadius: 20,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    big,
                    style: TextStyle(
                      fontSize: 38,
                      fontWeight: FontWeight.w800,
                      color: scheme.primary,
                      height: 1,
                      letterSpacing: -1,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const Spacer(),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      destination,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      mapAttribution,
                      style: TextStyle(
                        fontSize: 9,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (activeStop != null) ...[
            const SizedBox(height: 10),
            const Divider(height: 1),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  activeStop.type.emoji,
                  style: const TextStyle(fontSize: 18),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        activeStop.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '${activeStop.arrivals.length}/${members.length} chegaram',
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                FilledButton(
                  onPressed: stopArrived
                      ? null
                      : () => _markArrival(activeStop),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  child: Text(stopArrived ? 'Chegou ✓' : 'Cheguei'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Marker _memberMarker(Member member, Member? leader, Session? session) {
    final scheme = Theme.of(context).colorScheme;
    final status = member.status();
    final isMe = member.uid == session?.uid;
    final motion = _motions[member.uid];
    final point = motion == null
        ? member.position!
        : _positionOf(
            motion,
            status == MemberStatus.offline
                ? motion.startedAt.add(motion.duration)
                : DateTime.now(),
          );
    final gap = leader != null && leader.uid != member.uid
        ? '${_fmtGap(_distance(member.position!, leader.position!))} do líder'
        : (leader?.uid == member.uid ? 'Líder' : '—');
    // A câmera em primeira pessoa gira o mapa por -_smoothedHeading; a seta
    // precisa compensar para continuar apontando no rumo relativo correto.
    final cameraRotation = _firstPerson ? -_smoothedHeading : 0.0;
    final screenHeading = _wrapAngle(member.heading + cameraRotation);

    return Marker(
      point: point,
      width: 180,
      height: 104,
      rotate: true,
      alignment: Alignment.center,
      child: Opacity(
        opacity: status == MemberStatus.offline ? 0.55 : 1,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              top: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: status == MemberStatus.offline
                      ? Colors.grey.shade700
                      : Color(member.color),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${member.name}${isMe ? ' (você)' : ''}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        batteryIconFor(member.battery),
                        size: 13,
                        color: member.battery != null && member.battery! <= 20
                            ? const Color(0xFFFFD54F)
                            : Colors.white,
                      ),
                      Text(
                        '${member.battery ?? '?'}%',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Transform.rotate(
              angle: screenHeading * math.pi / 180,
              child: CircleAvatar(
                radius: 20,
                backgroundColor: status == MemberStatus.offline
                    ? Colors.grey.shade500
                    : Color(member.color),
                child: Icon(
                  status == MemberStatus.stopped
                      ? Icons.pause_circle
                      : Icons.navigation,
                  color: Colors.white,
                  size: 22,
                ),
              ),
            ),
            Positioned(
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.surface.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  gap,
                  style: TextStyle(fontSize: 9, color: scheme.onSurface),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Marker _stopMarker(StopPoint stop, TripSnapshot trip, Session? session) {
    final active = stop.id == trip.activeStopId;
    return Marker(
      point: stop.position,
      width: 44,
      height: 44,
      rotate: true,
      child: GestureDetector(
        onTap: () => _showStopSheet(stop, trip, session),
        child: Container(
          decoration: BoxDecoration(
            color: active
                ? Colors.orange
                : Theme.of(context).colorScheme.surface,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.orange.shade800, width: 2),
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
          ),
          child: Center(
            child: Text(stop.type.emoji, style: const TextStyle(fontSize: 20)),
          ),
        ),
      ),
    );
  }

  Future<void> _markArrival(StopPoint stop) async {
    final session = ref.read(sessionProvider).value;
    if (session == null) return;
    try {
      await ref
          .read(repositoryProvider)
          .markArrival(session.tripId, stop.id, session.uid);
      if (mounted) _message('Chegada registrada. O grupo foi avisado!');
    } catch (error) {
      if (mounted) _message('Não deu para registrar agora: $error');
    }
  }

  void _showMessagesSheet(TripSnapshot trip, Session? session) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _MessagesSheet(trip: trip, session: session),
    );
  }

  String _etaLabel(TripSnapshot trip, Member member, RouteInfo? route) {
    if (trip.destinationArrivals.containsKey(member.uid)) {
      return '🏁 chegou ao destino';
    }
    if (route == null || member.position == null || route.points.length < 2) {
      return '';
    }
    final index = _nearestIndex(route.points, member.position!);
    final remaining = math.max(
      0.0,
      route.cumulative.last - route.cumulative[index],
    );
    if (remaining <= 150) return '🏁 chegando ao destino';
    final averageSpeed = route.durationSeconds > 0 && route.distanceMeters > 0
        ? route.distanceMeters / route.durationSeconds
        : 0.0;
    if (averageSpeed <= 0) return '';
    final seconds = remaining / averageSpeed;
    final arrival = DateTime.now().add(Duration(seconds: seconds.round()));
    return '🕒 chega ${_hour(arrival.millisecondsSinceEpoch)} • faltam ${_fmtTime(seconds)}';
  }

  void _showMembersSheet(
    TripSnapshot trip,
    List<Member> members,
    Member? leader,
    Session? session,
    RouteInfo? route,
  ) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Row(
                children: [
                  Text(
                    'Carros na viagem',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Spacer(),
                  Text(
                    '${members.length} no grupo',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: members.map((member) {
                  final status = member.status();
                  final gap =
                      leader != null &&
                          leader.uid != member.uid &&
                          member.position != null
                      ? '${_fmtGap(_distance(member.position!, leader.position!))} atrás do líder'
                      : (leader?.uid == member.uid ? 'Líder do comboio' : '—');
                  final age = DateTime.now()
                      .difference(
                        DateTime.fromMillisecondsSinceEpoch(member.lastSeen),
                      )
                      .inMinutes;
                  final eta = _etaLabel(trip, member, route);
                  return ListTile(
                    isThreeLine: eta.isNotEmpty,
                    leading: CircleAvatar(
                      backgroundColor: status == MemberStatus.offline
                          ? Colors.grey
                          : Color(member.color),
                      child: Text(
                        member.name.isNotEmpty
                            ? member.name[0].toUpperCase()
                            : '?',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                    title: Row(
                      children: [
                        Expanded(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  member.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (member.battery != null) ...[
                                const SizedBox(width: 5),
                                Icon(
                                  batteryIconFor(member.battery),
                                  size: 14,
                                  color: member.battery! <= 20
                                      ? Colors.red
                                      : null,
                                ),
                                Text(
                                  '${member.battery}%',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (status == MemberStatus.offline)
                          const StatusPill(
                            label: 'sem sinal',
                            color: Colors.grey,
                          ),
                        if (status == MemberStatus.stopped)
                          const StatusPill(
                            label: 'parado',
                            color: Colors.orange,
                          ),
                        if (status == MemberStatus.moving)
                          const StatusPill(
                            label: 'andando',
                            color: Color(0xFF2E7D32),
                          ),
                      ],
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '$gap  •  🚗 ${member.speedKmh.round()} km/h'
                          '  •  ${age <= 1 ? "agora" : "há $age min"}',
                        ),
                        if (eta.isNotEmpty) Text(eta),
                      ],
                    ),
                    onTap: () {
                      if (member.position != null) {
                        _mapController.move(member.position!, 14);
                        Navigator.pop(context);
                      }
                    },
                  );
                }).toList(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showStopSheet(StopPoint stop, TripSnapshot trip, Session? session) {
    final distance = _myPosition == null
        ? null
        : _distance(_myPosition!, stop.position) / 1000;
    final arrived = session != null && stop.arrivals.containsKey(session.uid);

    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(stop.type.emoji, style: const TextStyle(fontSize: 32)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          stop.label,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(
                          '${stop.type.label} • ${distance == null ? '—' : '${distance.toStringAsFixed(1)} km de você'}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (session?.isOwner ?? false)
                    IconButton(
                      tooltip: 'Remover parada',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (dialogContext) => AlertDialog(
                            title: const Text('Remover parada?'),
                            content: Text(
                              '"${stop.label}" some para todo o grupo.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () =>
                                    Navigator.pop(dialogContext, false),
                                child: const Text('Cancelar'),
                              ),
                              FilledButton(
                                onPressed: () =>
                                    Navigator.pop(dialogContext, true),
                                child: const Text('Remover'),
                              ),
                            ],
                          ),
                        );
                        if (confirmed != true) return;
                        await ref
                            .read(repositoryProvider)
                            .removeStop(trip.id, stop.id);
                        if (context.mounted) Navigator.pop(context);
                        if (mounted) {
                          _message('Parada "${stop.label}" removida.');
                        }
                      },
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                'Quem chegou (${stop.arrivals.length})',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              if (stop.arrivals.isEmpty)
                const Text('Ninguém ainda. Pode ser o primeiro!')
              else
                Column(
                  children: stop.arrivals.entries.map((entry) {
                    final member = _findMember(trip, entry.key);
                    return ListTile(
                      dense: true,
                      leading: CircleAvatar(
                        radius: 14,
                        backgroundColor: member == null
                            ? Colors.grey
                            : Color(member.color),
                        child: Text(
                          member?.name.substring(0, 1).toUpperCase() ?? '?',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      title: Text(member?.name ?? entry.key),
                      trailing: Text(
                        _hour(entry.value),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    );
                  }).toList(),
                ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: SmallButton(
                      label: arrived ? 'Você chegou ✓' : 'Cheguei',
                      filled: !arrived,
                      onPressed: arrived
                          ? null
                          : () {
                              Navigator.pop(context);
                              _markArrival(stop);
                            },
                    ),
                  ),
                  if (session?.isOwner ?? false) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: SmallButton(
                        label: trip.activeStopId == stop.id
                            ? 'Remover destaque'
                            : 'Destacar',
                        filled: false,
                        onPressed: () async {
                          await ref
                              .read(repositoryProvider)
                              .setActiveStop(
                                trip.id,
                                trip.activeStopId == stop.id ? null : stop.id,
                              );
                          if (context.mounted) Navigator.pop(context);
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _selectedPlaceRouteLine(LatLng position) {
    final route = _route;
    if (route == null || route.points.length < 2) {
      return Text(
        'Rota ainda não calculada — toque em "Ver no mapa" para conferir.',
        style: Theme.of(context).textTheme.bodySmall,
      );
    }
    final info = nearestOnRoute(route.points, position);
    final onRoute = info.distanceMeters <= kOnRouteThresholdMeters;
    final color = onRoute ? const Color(0xFF2E7D32) : const Color(0xFFEF6C00);
    final text = onRoute
        ? 'Na rota • a ${_fmtDistance(info.distanceMeters)} da pista'
        : 'Fora da rota • ${_fmtDistance(info.distanceMeters)} da pista mais próxima';
    return Row(
      children: [
        Icon(
          onRoute ? Icons.check_circle : Icons.warning_amber_rounded,
          size: 16,
          color: color,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
  }

  Future<bool> _openPlacePreview({
    required PlaceResult result,
    required StopType type,
    required String title,
    required TripSnapshot trip,
  }) async {
    final route = _route;
    double? distanceToRoute;
    LatLng? nearestPoint;
    double? aheadMeters;
    if (route != null && route.points.length >= 2) {
      final info = nearestOnRoute(route.points, result.position);
      distanceToRoute = info.distanceMeters;
      nearestPoint = info.nearestPoint;
      final my = _myPosition;
      if (my != null) {
        aheadMeters =
            info.alongMeters - nearestOnRoute(route.points, my).alongMeters;
      }
    }
    final confirmed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PlacePreviewScreen(
          title: title,
          subtitle: result.subtitle,
          position: result.position,
          type: type,
          routePoints: route?.points,
          distanceToRouteMeters: distanceToRoute,
          nearestPoint: nearestPoint,
          aheadMeters: aheadMeters,
          myPosition: _myPosition,
          myHeading: _hasHeading ? _smoothedHeading : _myHeading,
          destination: trip.destination,
        ),
      ),
    );
    return confirmed ?? false;
  }

  void _showAddStopDialog(TripSnapshot trip, Session? session) {
    final labelController = TextEditingController();
    LatLng? selectedPosition;
    PlaceResult? selectedResult;
    StopType type = StopType.custom;
    int radius = 150;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('Nova parada'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PlaceSearchField(
                  label: 'Pesquise o lugar (posto, paradouro, endereço...)',
                  hint: 'Ex: Rosinha, Posto da A2',
                  controller: labelController,
                  near: _myPosition,
                  routePoints: _route?.points,
                  // A confirmação da parada é a prévia sobre a rota
                  // ("Ver no mapa com a rota"), não a tela genérica.
                  confirmOnMap: false,
                  onSelected: (result) {
                    setState(() {
                      selectedResult = result;
                      selectedPosition = result.position;
                      type = result.suggestedType;
                    });
                  },
                ),
                const SizedBox(height: 6),
                if (selectedResult == null)
                  Text(
                    'Sem resultado: a parada será criada na sua posição atual.',
                    style: Theme.of(context).textTheme.bodySmall,
                  )
                else ...[
                  _selectedPlaceRouteLine(selectedResult!.position),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final result = selectedResult!;
                      final typed = labelController.text.trim();
                      final confirmed = await _openPlacePreview(
                        result: result,
                        type: type,
                        title: typed.isNotEmpty ? typed : result.title,
                        trip: trip,
                      );
                      if (!context.mounted) return;
                      if (!confirmed) {
                        // Não era este lugar: limpa a seleção para buscar outro.
                        setState(() {
                          selectedResult = null;
                          selectedPosition = null;
                          type = StopType.custom;
                        });
                        labelController.clear();
                      }
                    },
                    icon: const Icon(Icons.map_outlined),
                    label: const Text('Ver no mapa com a rota'),
                  ),
                ],
                const SizedBox(height: 16),
                Text('Tipo', style: Theme.of(context).textTheme.labelLarge),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: StopType.values.map((value) {
                    return ChoiceChip(
                      label: Text('${value.emoji} ${value.label}'),
                      selected: type == value,
                      onSelected: (_) => setState(() => type = value),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),
                Text(
                  'Raio de chegada (geofence)',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [80, 150, 300, 500].map((value) {
                    return ChoiceChip(
                      label: Text('${value}m'),
                      selected: radius == value,
                      onSelected: (_) => setState(() => radius = value),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () async {
                final position = selectedPosition ?? _myPosition;
                final sessionNow = ref.read(sessionProvider).value;
                if (position == null || sessionNow == null) {
                  Navigator.pop(context);
                  _message('Não há uma posição para criar a parada.');
                  return;
                }
                final label = labelController.text.trim().isEmpty
                    ? type.label
                    : labelController.text.trim();
                await ref
                    .read(repositoryProvider)
                    .addStop(
                      tripId: trip.id,
                      uid: sessionNow.uid,
                      position: position,
                      label: label,
                      type: type,
                      radius: radius,
                    );
                if (context.mounted) Navigator.pop(context);
                if (mounted) _message('Parada "$label" enviada ao grupo!');
              },
              child: const Text('Criar'),
            ),
          ],
        ),
      ),
    );
  }

}

String _hour(int millis) {
  if (millis <= 0) return '';
  final time = DateTime.fromMillisecondsSinceEpoch(millis);
  return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
}

/// Animação de um marcador entre dois snapshots do RTDB.
class _MarkerMotion {
  const _MarkerMotion({
    required this.from,
    required this.to,
    required this.startedAt,
    required this.duration,
    required this.speedKmh,
    required this.heading,
  });

  final LatLng from;
  final LatLng to;
  final DateTime startedAt;
  final Duration duration;
  final double speedKmh;
  final double heading;
}

class SmallButton extends StatelessWidget {
  const SmallButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.filled = true,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final style = filled
        ? FilledButton.styleFrom(minimumSize: const Size.fromHeight(38))
        : OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(38));
    return SizedBox(
      height: 38,
      child: filled
          ? FilledButton(onPressed: onPressed, style: style, child: Text(label))
          : OutlinedButton(
              onPressed: onPressed,
              style: style,
              child: Text(label),
            ),
    );
  }
}

const _quickMessages = <String>[
  'Vou parar',
  'Preciso de combustível',
  'Pode ir',
  'Estou parado',
  'Buraco na pista',
  'Chegando',
];

/// Folha de mensagens rápidas. É um widget próprio para o
/// [TextEditingController] só ser descartado no `dispose` da árvore: antes ele
/// era descartado ao fechar a rota, ainda durante a animação de saída, o que
/// derrubava o app ("A TextEditingController was used after being disposed").
class _MessagesSheet extends ConsumerStatefulWidget {
  const _MessagesSheet({required this.trip, required this.session});

  final TripSnapshot trip;
  final Session? session;

  @override
  ConsumerState<_MessagesSheet> createState() => _MessagesSheetState();
}

class _MessagesSheetState extends ConsumerState<_MessagesSheet> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send(String text) async {
    final session = widget.session;
    if (session == null || text.trim().isEmpty) return;
    try {
      await ref
          .read(repositoryProvider)
          .sendMessage(session.tripId, session.uid, session.name, text);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Não deu para enviar: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final liveTrip = ref.watch(tripProvider).value ?? widget.trip;
    final messages = liveTrip.messages.reversed.take(12).toList();
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Text(
                    'Mensagens rápidas',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Spacer(),
                  Text(
                    '${liveTrip.messages.length} enviadas',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: _quickMessages.map((text) {
                  return ActionChip(
                    label: Text(text),
                    onPressed: () => _send(text),
                  );
                }).toList(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(
                        hintText: 'Outra mensagem...',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onSubmitted: (value) {
                        _send(value);
                        _controller.clear();
                      },
                    ),
                  ),
                  IconButton(
                    tooltip: 'Enviar',
                    icon: const Icon(Icons.send),
                    onPressed: () {
                      _send(_controller.text);
                      _controller.clear();
                    },
                  ),
                ],
              ),
            ),
            if (messages.isNotEmpty)
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 16),
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final message = messages[index];
                    final mine = message.uid == session?.uid;
                    return ListTile(
                      dense: true,
                      leading: CircleAvatar(
                        radius: 16,
                        backgroundColor: mine
                            ? const Color(0xFF1565C0)
                            : Colors.grey,
                        child: const Icon(
                          Icons.chat,
                          size: 16,
                          color: Colors.white,
                        ),
                      ),
                      title: Text(
                        '${message.name}${mine ? ' (você)' : ''}',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      subtitle: Text(message.text),
                      trailing: Text(
                        _hour(message.createdAt),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
