import 'dart:async';
import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'repository.dart';
import 'services/position_filter.dart';
import 'services/route_service.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError('Sobrescrito no bootstrap');
});

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

class ThemeModeController extends Notifier<ThemeMode> {
  @override
  ThemeMode build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return switch (prefs.getString('comboio.themeMode')) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  void set(ThemeMode mode) {
    state = mode;
    ref.read(sharedPreferencesProvider).setString(
      'comboio.themeMode',
      switch (mode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        _ => 'system',
      },
    );
  }
}

final repositoryProvider = Provider<TripRepository>((ref) {
  throw UnimplementedError('Sobrescrito no bootstrap');
});

final isDemoProvider = Provider<bool>((ref) => false);
final isShowcaseProvider = Provider<bool>((ref) => false);

/// Rota escolhida entre as alternativas na tela de entrada. Vale só para este
/// aparelho: cada membro parte de um lugar e escolhe a própria rota.
final preferredRouteProvider =
    NotifierProvider<PreferredRouteController, RouteInfo?>(
      PreferredRouteController.new,
    );

class PreferredRouteController extends Notifier<RouteInfo?> {
  @override
  RouteInfo? build() => null;

  void set(RouteInfo? route) => state = route;
}

final sessionProvider = FutureProvider<Session?>((ref) async {
  return ref.watch(repositoryProvider).readSession();
});

final tripProvider = StreamProvider<TripSnapshot>((ref) {
  final session = ref.watch(sessionProvider).value;
  if (session == null) return Stream.value(TripSnapshot.empty);
  return ref.watch(repositoryProvider).watchTrip(session.tripId);
});

final connectionProvider = StreamProvider<bool>((ref) {
  return ref.watch(repositoryProvider).watchConnection();
});

final tracksProvider =
    FutureProvider.family<Map<String, List<TrackPoint>>, String>((
      ref,
      tripId,
    ) async {
      return ref.watch(repositoryProvider).loadTracks(tripId);
    });

final trackerProvider = Provider<TripTracker>((ref) {
  final tracker = TripTracker(ref);
  ref.onDispose(tracker.dispose);
  return tracker;
});

class TripTracker {
  TripTracker(this._ref);

  final Ref _ref;
  final PositionFilter _filter = PositionFilter();
  final Battery _batterySensor = Battery();
  StreamSubscription<Position>? _positionSub;
  DateTime _lastWrite = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastTrackWrite = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastBatteryRead;
  int? _battery;
  bool _wasMoving = false;
  bool _sending = false;
  final Set<String> _announcedStops = {};
  bool _destinationAnnounced = false;
  bool _running = false;

  /// Posição filtrada do GPS, atualizada a cada amostra aceita. A UI usa isso
  /// para desenhar a câmera própria sem esperar o round-trip do Firebase.
  final ValueNotifier<Position?> livePosition = ValueNotifier<Position?>(null);

  bool get isRunning => _running;

  Future<String> start() async {
    if (_running) return 'Já está acompanhando sua posição.';
    final problem = await _checkPermissions();
    if (problem != null) return problem;

    final settings = AndroidSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 1,
      intervalDuration: const Duration(seconds: 1),
      foregroundNotificationConfig: const ForegroundNotificationConfig(
        notificationTitle: 'Comboio em execução',
        notificationText: 'Compartilhando sua posição com o grupo',
        notificationChannelName: 'Comboio',
        enableWakeLock: true,
        setOngoing: true,
      ),
    );

    _positionSub = Geolocator.getPositionStream(locationSettings: settings)
        .listen(
          _onPosition,
          onError: (error) {
            debugPrint('Comboio: erro no stream de localização: $error');
          },
        );
    _running = true;
    return 'ok';
  }

  Future<String?> _checkPermissions() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      return 'Ative o GPS do celular para seguir viagem.';
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      return 'Permissão de localização negada. Libere nas configurações do app.';
    }

    if (Platform.isAndroid) {
      if (!await Permission.notification.isGranted) {
        await Permission.notification.request();
      }
      if (!await Permission.locationAlways.isGranted) {
        await Permission.locationAlways.request();
      }
      if (!await Permission.ignoreBatteryOptimizations.isGranted) {
        await Permission.ignoreBatteryOptimizations.request();
      }
    }
    return null;
  }

  Future<void> _onPosition(Position position) async {
    final now = DateTime.now();
    final fix = _filter.add(
      position: LatLng(position.latitude, position.longitude),
      accuracy: position.accuracy,
      speedMs: position.hasSpeed && position.speed >= 0 ? position.speed : 0,
      heading: position.heading,
      hasHeading: position.hasHeading && position.heading >= 0,
      at: now,
    );
    if (fix == null) return;

    livePosition.value = _toPosition(position, fix);

    final session = _ref.read(sessionProvider).value;
    if (session == null) return;

    final trip = _ref.read(tripProvider).value ?? TripSnapshot.empty;
    if (trip.ended) {
      await stop();
      return;
    }

    await _checkArrivals(session, fix.position, trip);
    await _checkDestinationArrival(session, fix.position, trip);

    // Envio adaptativo: rápido anda em 1 Hz, médio a cada 2 s, lento a cada
    // 5 s e parado só manda heartbeat a cada 60 s. Mudanças de estado
    // (parou/voltou a andar) são comunicadas na hora.
    if (_sending) return;
    final interval = _writeInterval(fix.speedKmh, fix.moving);
    final stateChanged = fix.moving != _wasMoving;
    if (!stateChanged && now.difference(_lastWrite) < interval) return;

    _sending = true;
    try {
      final battery = await _readBattery(now);
      await _ref
          .read(repositoryProvider)
          .updatePosition(
            tripId: session.tripId,
            uid: session.uid,
            position: fix.position,
            heading: fix.heading >= 0 ? fix.heading : 0,
            speedKmh: fix.speedKmh,
            battery: battery,
          );
      _lastWrite = now;
      _wasMoving = fix.moving;
      if (fix.moving &&
          now.difference(_lastTrackWrite) >= const Duration(seconds: 30)) {
        _lastTrackWrite = now;
        try {
          await _ref
              .read(repositoryProvider)
              .appendTrackPoint(session.tripId, session.uid, fix.position);
        } catch (_) {
          // O histórico é secundário; a próxima amostra tenta de novo.
        }
      }
    } catch (error) {
      // O RTDB enfileira a escrita quando está offline; se ainda assim falhar,
      // tentamos de novo na próxima amostra.
      debugPrint('Comboio: falha ao enviar posição (será reenviada): $error');
    } finally {
      _sending = false;
    }
  }

  static Duration _writeInterval(double speedKmh, bool moving) {
    if (!moving) return const Duration(seconds: 60);
    if (speedKmh >= 30) return const Duration(seconds: 1);
    if (speedKmh >= 10) return const Duration(seconds: 2);
    return const Duration(seconds: 5);
  }

  Future<int?> _readBattery(DateTime now) async {
    final last = _lastBatteryRead;
    if (last != null &&
        now.difference(last) < const Duration(seconds: 45)) {
      return _battery;
    }
    _lastBatteryRead = now;
    try {
      _battery = await _batterySensor.batteryLevel;
    } catch (_) {
      // Mantém o último valor conhecido.
    }
    return _battery;
  }

  static Position _toPosition(Position raw, PositionFix fix) {
    return Position(
      longitude: fix.position.longitude,
      latitude: fix.position.latitude,
      timestamp: raw.timestamp,
      accuracy: fix.accuracy,
      altitude: raw.altitude,
      altitudeAccuracy: raw.altitudeAccuracy,
      heading: fix.heading,
      headingAccuracy: raw.headingAccuracy,
      speed: fix.speedKmh / 3.6,
      speedAccuracy: raw.speedAccuracy,
      floor: raw.floor,
      isMocked: raw.isMocked,
      verticalSpeed: raw.verticalSpeed,
      verticalSpeedAccuracy: raw.verticalSpeedAccuracy,
      hasAccuracy: true,
      hasAltitude: raw.hasAltitude,
      hasAltitudeAccuracy: raw.hasAltitudeAccuracy,
      hasHeading: fix.heading >= 0,
      hasHeadingAccuracy: raw.hasHeadingAccuracy,
      hasSpeed: true,
      hasSpeedAccuracy: raw.hasSpeedAccuracy,
      hasVerticalSpeed: raw.hasVerticalSpeed,
      hasVerticalSpeedAccuracy: raw.hasVerticalSpeedAccuracy,
    );
  }

  Future<void> _checkArrivals(
    Session session,
    LatLng position,
    TripSnapshot trip,
  ) async {
    for (final stop in trip.stops) {
      if (_announcedStops.contains(stop.id)) continue;
      if (stop.arrivals.containsKey(session.uid)) {
        _announcedStops.add(stop.id);
        continue;
      }
      final distance = Geolocator.distanceBetween(
        position.latitude,
        position.longitude,
        stop.position.latitude,
        stop.position.longitude,
      );
      if (distance <= stop.radius) {
        _announcedStops.add(stop.id);
        await _ref
            .read(repositoryProvider)
            .markArrival(session.tripId, stop.id, session.uid);
      }
    }
  }

  Future<void> _checkDestinationArrival(
    Session session,
    LatLng position,
    TripSnapshot trip,
  ) async {
    if (_destinationAnnounced ||
        trip.destination == null ||
        trip.destinationArrivals.containsKey(session.uid)) {
      if (trip.destinationArrivals.containsKey(session.uid)) {
        _destinationAnnounced = true;
      }
      return;
    }
    final distance = Geolocator.distanceBetween(
      position.latitude,
      position.longitude,
      trip.destination!.latitude,
      trip.destination!.longitude,
    );
    if (distance <= trip.destinationRadius) {
      _destinationAnnounced = true;
      await _ref
          .read(repositoryProvider)
          .markDestinationArrival(session.tripId, session.uid);
    }
  }

  Future<void> stop() async {
    await _positionSub?.cancel();
    _positionSub = null;
    _running = false;
    _filter.reset();
    _lastWrite = DateTime.fromMillisecondsSinceEpoch(0);
    _lastTrackWrite = DateTime.fromMillisecondsSinceEpoch(0);
    _lastBatteryRead = null;
    _battery = null;
    _wasMoving = false;
    _sending = false;
    _announcedStops.clear();
    _destinationAnnounced = false;
    livePosition.value = null;
  }

  void dispose() {
    _positionSub?.cancel();
    _positionSub = null;
    _running = false;
    livePosition.dispose();
  }
}
