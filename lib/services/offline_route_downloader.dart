import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import 'tile_cache.dart';

/// Resolve os placeholders `{z}`, `{x}` e `{y}` de um template de tile.
String resolveTileUrl(String template, int z, int x, int y) =>
    template.replaceAll('{z}', '$z').replaceAll('{x}', '$x').replaceAll(
      '{y}',
      '$y',
    );

/// Converte latitude/longitude na coordenada de tile Web Mercator.
({int x, int y}) latLngToTile(LatLng point, int zoom) {
  final n = 1 << zoom;
  final latRad = point.latitude * math.pi / 180;
  final x = ((point.longitude + 180) / 360 * n).floor().clamp(0, n - 1);
  final y =
      ((1 - math.log(math.tan(latRad) + 1 / math.cos(latRad)) / math.pi) / 2 *
              n)
          .floor()
          .clamp(0, n - 1);
  return (x: x, y: y);
}

double _distanceMeters(LatLng a, LatLng b) {
  const earthRadius = 6371000.0;
  final lat1 = a.latitude * math.pi / 180;
  final lat2 = b.latitude * math.pi / 180;
  final dLat = (b.latitude - a.latitude) * math.pi / 180;
  final dLng = (b.longitude - a.longitude) * math.pi / 180;
  final h =
      math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1) *
          math.cos(lat2) *
          math.sin(dLng / 2) *
          math.sin(dLng / 2);
  return 2 * earthRadius * math.asin(math.min(1.0, math.sqrt(h)));
}

double _tileSpanMeters(int zoom, double latitude) {
  final latRad = latitude * math.pi / 180;
  final cosLat = math.max(0.01, math.cos(latRad));
  return 40075016.686 * cosLat / (1 << zoom);
}

/// Coordenadas `(z, x, y)` dos tiles que cobrem a polilinha da rota.
///
/// Cada ponto amostrado ao longo da rota adiciona o tile central e os 8
/// vizinhos (3x3), o que dá uma margem de aproximadamente um tile para cada
/// lado — ~1 km no zoom 15 — em torno do trajeto.
Set<(int, int, int)> routeTileCoordinates(
  List<LatLng> points, {
  int minZoom = offlineMinZoom,
  int maxZoom = offlineMaxZoom,
}) {
  final tiles = <(int, int, int)>{};
  if (points.isEmpty) return tiles;

  for (var zoom = minZoom; zoom <= maxZoom; zoom++) {
    final maxIndex = (1 << zoom) - 1;

    void addAround(LatLng point) {
      final center = latLngToTile(point, zoom);
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          final x = (center.x + dx).clamp(0, maxIndex);
          final y = (center.y + dy).clamp(0, maxIndex);
          tiles.add((zoom, x, y));
        }
      }
    }

    if (points.length == 1) {
      addAround(points.first);
      continue;
    }

    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      final midLat = (a.latitude + b.latitude) / 2;
      final span = _tileSpanMeters(zoom, midLat);
      final distance = _distanceMeters(a, b);
      final steps = math.max(1, (distance / (span / 2)).ceil());
      for (var step = 0; step <= steps; step++) {
        final t = step / steps;
        addAround(
          LatLng(
            a.latitude + (b.latitude - a.latitude) * t,
            a.longitude + (b.longitude - a.longitude) * t,
          ),
        );
      }
    }
  }
  return tiles;
}

/// O que o download offline vai baixar (ou já tem em cache) para uma rota.
class OfflineRoutePlan {
  const OfflineRoutePlan({
    required this.layers,
    required this.totalTiles,
    required this.cachedTiles,
    required this.pendingUrls,
    required this.minZoom,
    required this.maxZoom,
  });

  final int layers;
  final int totalTiles;
  final int cachedTiles;
  final List<String> pendingUrls;
  final int minZoom;
  final int maxZoom;

  int get pendingTiles => pendingUrls.length;
  bool get upToDate => pendingUrls.isEmpty;

  /// Estimativa conservadora (~30 KB por tile @2x do CARTO/OSM).
  int get estimatedBytes => pendingUrls.length * 30 * 1024;
}

class OfflineRouteResult {
  const OfflineRouteResult({
    required this.total,
    required this.downloaded,
    required this.failed,
    required this.cancelled,
    required this.alreadyCached,
  });

  final int total;
  final int downloaded;
  final int failed;
  final bool cancelled;
  final int alreadyCached;

  int get saved => alreadyCached + downloaded;
}

/// Baixa os tiles da rota para o mesmo cache persistente usado pelo mapa.
class OfflineRouteDownloader {
  OfflineRouteDownloader({http.Client? client, MapCachingProvider? cache})
    : _client = client ?? http.Client(),
      _ownsClient = client == null,
      _cache = cache ?? BuiltInMapCachingProvider.getOrCreateInstance();

  final http.Client _client;
  final bool _ownsClient;
  final MapCachingProvider _cache;

  static const Map<String, String> _headers = {
    'User-Agent': 'flutter_map (com.comboio.comboio)',
  };

  Future<OfflineRoutePlan> plan({
    required List<LatLng> routePoints,
    required bool dark,
  }) async {
    final layers = offlineTileLayersFor(dark: dark);
    final coordinates = routeTileCoordinates(routePoints).toList()
      ..sort((a, b) {
        final byZoom = a.$1.compareTo(b.$1);
        if (byZoom != 0) return byZoom;
        final byX = a.$2.compareTo(b.$2);
        if (byX != 0) return byX;
        return a.$3.compareTo(b.$3);
      });

    final allUrls = <String>[];
    for (final layer in layers) {
      for (final coordinate in coordinates) {
        allUrls.add(
          resolveTileUrl(
            layer.urlTemplate,
            coordinate.$1,
            coordinate.$2,
            coordinate.$3,
          ),
        );
      }
    }

    final pending = <String>[];
    var cached = 0;
    for (final url in allUrls) {
      CachedMapTile? hit;
      try {
        hit = await _cache.getTile(url);
      } on CachedMapTileReadFailure {
        hit = null;
      } catch (_) {
        hit = null;
      }
      if (hit != null && !hit.metadata.isStale) {
        cached++;
      } else {
        pending.add(url);
      }
    }

    return OfflineRoutePlan(
      layers: layers.length,
      totalTiles: allUrls.length,
      cachedTiles: cached,
      pendingUrls: pending,
      minZoom: offlineMinZoom,
      maxZoom: offlineMaxZoom,
    );
  }

  Future<OfflineRouteResult> download(
    OfflineRoutePlan plan, {
    void Function(int done, int failed)? onProgress,
    bool Function()? isCancelled,
    int concurrency = 4,
  }) async {
    final pending = plan.pendingUrls;
    var next = 0;
    var done = 0;
    var downloaded = 0;
    var failed = 0;
    var cancelled = false;

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() ?? false) {
          cancelled = true;
          return;
        }
        final index = next++;
        if (index >= pending.length) return;
        final ok = await _downloadOne(
          pending[index],
          isCancelled: isCancelled,
        );
        done++;
        if (ok) {
          downloaded++;
        } else {
          failed++;
        }
        onProgress?.call(done, failed);
      }
    }

    final workers = math.min(concurrency, math.max(1, pending.length));
    await Future.wait([for (var i = 0; i < workers; i++) worker()]);

    return OfflineRouteResult(
      total: pending.length,
      downloaded: downloaded,
      failed: failed,
      cancelled: cancelled,
      alreadyCached: plan.cachedTiles,
    );
  }

  Future<bool> _downloadOne(
    String url, {
    bool Function()? isCancelled,
  }) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      if (isCancelled?.call() ?? false) return false;
      try {
        final response = await _client
            .get(Uri.parse(url), headers: _headers)
            .timeout(const Duration(seconds: 12));
        if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
          await _cache.putTile(
            url: url,
            metadata: CachedMapTileMetadata(
              staleAt: DateTime.timestamp().add(tileFreshAge),
              lastModified: null,
              etag: null,
            ),
            bytes: response.bodyBytes,
          );
          return true;
        }
        if (response.statusCode == 429 || response.statusCode >= 500) {
          await Future<void>.delayed(
            Duration(milliseconds: 350 * (attempt + 1)),
          );
          continue;
        }
        return false;
      } catch (_) {
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          continue;
        }
        return false;
      }
    }
    return false;
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }
}
