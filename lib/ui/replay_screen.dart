import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models.dart';
import '../providers.dart';
import 'widgets.dart';

class ReplayScreen extends ConsumerStatefulWidget {
  const ReplayScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<ReplayScreen> createState() => _ReplayScreenState();
}

class _ReplayScreenState extends ConsumerState<ReplayScreen> {
  Timer? _timer;
  double _progress = 0;
  bool _playing = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _togglePlay() {
    if (_playing) {
      _timer?.cancel();
      setState(() => _playing = false);
      return;
    }
    if (_progress >= 1) _progress = 0;
    setState(() => _playing = true);
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      setState(() {
        _progress = (_progress + 1 / 120).clamp(0.0, 1.0);
        if (_progress >= 1) {
          _playing = false;
          _timer?.cancel();
        }
      });
    });
  }

  static TrackPoint? _pointAt(List<TrackPoint> points, int timestamp) {
    if (points.isEmpty) return null;
    var result = points.first;
    for (final point in points) {
      if (point.timestamp <= timestamp) {
        result = point;
      } else {
        break;
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final tracksAsync = ref.watch(tracksProvider(widget.tripId));
    final trip = ref.watch(tripProvider).value;
    final tracks = tracksAsync.value ?? const <String, List<TrackPoint>>{};

    final allPoints = tracks.values.expand((list) => list).toList();
    final minTs = allPoints.isEmpty
        ? 0
        : allPoints.map((p) => p.timestamp).reduce((a, b) => a < b ? a : b);
    final maxTs = allPoints.isEmpty
        ? 0
        : allPoints.map((p) => p.timestamp).reduce((a, b) => a > b ? a : b);
    final currentTs = minTs + ((maxTs - minTs) * _progress).round();

    final colors = <String, Color>{
      for (final member in trip?.members ?? <Member>[])
        member.uid: Color(member.color),
    };
    const fallback = [
      Color(0xFF2962FF),
      Color(0xFF00A86B),
      Color(0xFFE65100),
      Color(0xFFC2185B),
    ];

    final polylines = <Polyline>[];
    for (var i = 0; i < tracks.length; i++) {
      final entry = tracks.entries.elementAt(i);
      if (entry.value.length < 2) continue;
      polylines.add(
        Polyline(
          points: entry.value.map((point) => point.position).toList(),
          color: (colors[entry.key] ?? fallback[i % fallback.length])
              .withValues(alpha: 0.8),
          strokeWidth: 4,
          borderColor: Colors.white,
          borderStrokeWidth: 1,
        ),
      );
    }

    final markers = <Marker>[];
    for (var i = 0; i < tracks.length; i++) {
      final entry = tracks.entries.elementAt(i);
      final point = _pointAt(entry.value, currentTs);
      if (point == null) continue;
      final color = colors[entry.key] ?? fallback[i % fallback.length];
      String? name;
      for (final member in trip?.members ?? <Member>[]) {
        if (member.uid == entry.key) {
          name = member.name;
          break;
        }
      }
      markers.add(
        Marker(
          point: point.position,
          width: 120,
          height: 56,
          rotate: true,
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  name ?? 'Carro',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              CircleAvatar(
                radius: 14,
                backgroundColor: color,
                child: const Icon(
                  Icons.directions_car,
                  size: 16,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final timeLabel = allPoints.isEmpty
        ? ''
        : DateFormat(
            'dd/MM HH:mm',
          ).format(DateTime.fromMillisecondsSinceEpoch(currentTs));

    return Scaffold(
      appBar: AppBar(
        title: Text('Replay${trip == null ? '' : ' — ${trip.name}'}'),
      ),
      body: tracksAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text('Erro ao carregar: $error')),
        data: (_) {
          if (allPoints.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Ainda não há histórico desta viagem. '
                  'O app grava um ponto a cada 30 s em movimento.',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          return Column(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    FlutterMap(
                      options: MapOptions(
                        initialCameraFit: CameraFit.coordinates(
                          coordinates: allPoints
                              .map((point) => point.position)
                              .toList(),
                          padding: const EdgeInsets.all(40),
                          maxZoom: 15,
                        ),
                        interactionOptions: const InteractionOptions(
                          flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                        ),
                      ),
                      children: [
                        ...buildTileLayers(
                          dark: Theme.of(context).brightness == Brightness.dark,
                        ),
                        PolylineLayer(polylines: polylines),
                        MarkerLayer(markers: markers),
                      ],
                    ),
                    const MapAttribution(),
                  ],
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Row(
                    children: [
                      IconButton.filled(
                        tooltip: _playing ? 'Pausar' : 'Reproduzir',
                        icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
                        onPressed: _togglePlay,
                      ),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Slider(
                              value: _progress,
                              onChanged: (value) {
                                setState(() {
                                  _progress = value;
                                  _playing = false;
                                  _timer?.cancel();
                                });
                              },
                            ),
                            Text(
                              timeLabel,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
