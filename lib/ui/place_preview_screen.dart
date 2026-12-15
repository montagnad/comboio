import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models.dart';
import '../services/route_service.dart';
import 'widgets.dart';

/// Tela cheia de prévia de um lugar encontrado na busca: mostra o lugar
/// buscado ao lado da rota atual da viagem, para confirmar visualmente se
/// é o ponto que o grupo queria antes de criar a parada.
/// Retorna `true` ao usar o local, `false`/`null` ao voltar.
class PlacePreviewScreen extends StatefulWidget {
  const PlacePreviewScreen({
    super.key,
    required this.title,
    this.subtitle,
    required this.position,
    required this.type,
    this.routePoints,
    this.distanceToRouteMeters,
    this.nearestPoint,
    this.aheadMeters,
    this.myPosition,
    this.myHeading,
    this.destination,
  });

  final String title;
  final String? subtitle;
  final LatLng position;
  final StopType type;

  /// Geometria completa da rota atual (null enquanto a rota não calculou).
  final List<LatLng>? routePoints;

  /// Distância do lugar até a pista da rota, em metros.
  final double? distanceToRouteMeters;

  /// Ponto da rota mais próximo do lugar.
  final LatLng? nearestPoint;

  /// Quanto falta andar pela rota até o ponto mais próximo do lugar
  /// (negativo = lugar já ficou para trás).
  final double? aheadMeters;

  final LatLng? myPosition;
  final double? myHeading;
  final LatLng? destination;

  @override
  State<PlacePreviewScreen> createState() => _PlacePreviewScreenState();
}

class _PlacePreviewScreenState extends State<PlacePreviewScreen> {
  final _mapController = MapController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fit());
  }

  void _fit() {
    if (!mounted) return;
    final points = <LatLng>[widget.position];
    final route = widget.routePoints;
    final nearest = widget.nearestPoint;
    if (route != null && route.length >= 2 && nearest != null) {
      final distance = widget.distanceToRouteMeters ?? 0;
      // Trecho da rota em volta do ponto mais próximo: grande o bastante
      // para entender onde o lugar fica em relação à pista.
      final windowRadius = (distance * 1.1).clamp(900.0, 20000.0);
      const projection = Distance();
      for (final point in route) {
        if (projection.as(LengthUnit.Meter, point, widget.position) <=
            windowRadius) {
          points.add(point);
        }
      }
      points.add(nearest);
    } else if (widget.myPosition != null) {
      points.add(widget.myPosition!);
    }
    try {
      if (points.length == 1) {
        _mapController.move(widget.position, 16);
      } else {
        _mapController.fitCamera(
          CameraFit.coordinates(
            coordinates: points,
            padding: const EdgeInsets.fromLTRB(48, 120, 48, 240),
            maxZoom: 16,
            minZoom: 3,
          ),
        );
      }
    } catch (_) {
      // Mapa ainda não montado; o centro inicial já é o lugar buscado.
    }
  }

  String _fmt(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    final km = meters / 1000;
    return km >= 10
        ? '${km.round()} km'
        : '${km.toStringAsFixed(1).replaceAll('.', ',')} km';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final route = widget.routePoints;
    final hasRoute = route != null && route.length >= 2;
    final nearest = widget.nearestPoint;
    final showConnector =
        nearest != null &&
        (widget.distanceToRouteMeters ?? 0) > 40 &&
        widget.distanceToRouteMeters != null;

    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: widget.position,
              initialZoom: 15,
              minZoom: 3,
              maxZoom: 19,
            ),
            children: [
              ...buildTileLayers(
                dark: Theme.of(context).brightness == Brightness.dark,
              ),
              if (hasRoute)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: route,
                      color: const Color(0xFF2962FF),
                      strokeWidth: 5,
                      borderColor: Colors.white,
                      borderStrokeWidth: 1.5,
                    ),
                  ],
                ),
              // Linha ligando o lugar ao ponto mais próximo da pista:
              // é a distância que o desvio até a parada vai custar.
              if (showConnector)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: [nearest, widget.position],
                      color: Colors.orange.shade800,
                      strokeWidth: 2.5,
                    ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  if (nearest != null && showConnector)
                    Marker(
                      point: nearest,
                      width: 16,
                      height: 16,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFF2962FF),
                            width: 3,
                          ),
                        ),
                      ),
                    ),
                  if (widget.destination != null)
                    Marker(
                      point: widget.destination!,
                      width: 36,
                      height: 36,
                      alignment: Alignment.bottomCenter,
                      child: const Icon(
                        Icons.beach_access,
                        color: Colors.teal,
                        size: 30,
                      ),
                    ),
                  if (widget.myPosition != null)
                    Marker(
                      point: widget.myPosition!,
                      width: 44,
                      height: 44,
                      child: Transform.rotate(
                        angle: (widget.myHeading ?? 0) * math.pi / 180,
                        child: CircleAvatar(
                          radius: 20,
                          backgroundColor: scheme.primary,
                          child: const Icon(
                            Icons.navigation,
                            color: Colors.white,
                            size: 22,
                          ),
                        ),
                      ),
                    ),
                  Marker(
                    point: widget.position,
                    width: 190,
                    height: 96,
                    alignment: Alignment.bottomCenter,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          constraints: const BoxConstraints(maxWidth: 180),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: Colors.orange,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2.5),
                            boxShadow: const [
                              BoxShadow(color: Colors.black38, blurRadius: 6),
                            ],
                          ),
                          child: Center(
                            child: Text(
                              widget.type.emoji,
                              style: const TextStyle(fontSize: 24),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),

          // Topo: voltar + título
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                child: Row(
                  children: [
                    Material(
                      color: scheme.surface,
                      shape: const CircleBorder(),
                      elevation: 4,
                      child: IconButton(
                        tooltip: 'Voltar',
                        icon: const Icon(Icons.arrow_back),
                        onPressed: () => Navigator.pop(context, false),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surface,
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: const [
                            BoxShadow(color: Colors.black26, blurRadius: 8),
                          ],
                        ),
                        child: const Text(
                          'Conferir o local na rota',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Cartão inferior: informações + confirmar/voltar
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                decoration: BoxDecoration(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black26,
                      blurRadius: 18,
                      offset: Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CircleAvatar(
                          backgroundColor: Colors.orange.withValues(
                            alpha: 0.18,
                          ),
                          child: Text(
                            widget.type.emoji,
                            style: const TextStyle(fontSize: 20),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              if (widget.subtitle != null &&
                                  widget.subtitle!.isNotEmpty)
                                Text(
                                  widget.subtitle!,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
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
                    const SizedBox(height: 10),
                    _statusRow(),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(context, false),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(46),
                            ),
                            child: const Text('Voltar e buscar outro'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () => Navigator.pop(context, true),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(46),
                            ),
                            icon: const Icon(Icons.check),
                            label: const Text('Usar este local'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      mapAttribution,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 9,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusRow() {
    final scheme = Theme.of(context).colorScheme;
    final distance = widget.distanceToRouteMeters;
    final (Color color, IconData icon, String text) = switch (distance) {
      null => (
        scheme.onSurfaceVariant,
        Icons.route,
        'Rota ainda não calculada — confira no mapa',
      ),
      <= kOnRouteThresholdMeters => (
        const Color(0xFF2E7D32),
        Icons.check_circle,
        'Na rota • a ${_fmt(distance)} da pista',
      ),
      _ => (
        const Color(0xFFEF6C00),
        Icons.warning_amber_rounded,
        'Fora da rota • ${_fmt(distance)} da pista mais próxima',
      ),
    };

    final ahead = widget.aheadMeters;
    final detail = ahead == null
        ? null
        : ahead.abs() <= 300
        ? 'ao lado da gente pela rota'
        : ahead > 0
        ? 'a ~${_fmt(ahead)} pela rota a partir daqui'
        : 'já ficou ~${_fmt(ahead.abs())} para trás da gente';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 6),
              Flexible(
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
          ),
        ),
        if (detail != null) ...[
          const SizedBox(height: 6),
          Text(
            detail,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}
