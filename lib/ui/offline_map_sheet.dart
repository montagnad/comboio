import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../services/offline_route_downloader.dart';
import '../services/tile_cache.dart';

/// Folha para baixar os tiles do trajeto atual até o destino, para o mapa
/// continuar aparecendo quando o 4G cair.
class OfflineMapSheet extends StatefulWidget {
  const OfflineMapSheet({
    super.key,
    required this.routePoints,
    required this.dark,
    required this.destinationLabel,
  });

  final List<LatLng> routePoints;
  final bool dark;
  final String destinationLabel;

  @override
  State<OfflineMapSheet> createState() => _OfflineMapSheetState();
}

class _OfflineMapSheetState extends State<OfflineMapSheet> {
  final OfflineRouteDownloader _downloader = OfflineRouteDownloader();
  OfflineRoutePlan? _plan;
  OfflineRouteResult? _result;
  String? _error;
  bool _planning = !usingCarto;
  bool _downloading = false;
  bool _cancelRequested = false;
  int _done = 0;
  int _failed = 0;

  @override
  void initState() {
    super.initState();
    if (usingCarto) _prepare();
  }

  @override
  void dispose() {
    _cancelRequested = true;
    _downloader.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    setState(() {
      _planning = true;
      _error = null;
      _result = null;
      _done = 0;
      _failed = 0;
      _cancelRequested = false;
    });
    try {
      final plan = await _downloader.plan(
        routePoints: widget.routePoints,
        dark: widget.dark,
      );
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _planning = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _planning = false;
        _error = 'Não foi possível calcular o mapa da rota: $error';
      });
    }
  }

  Future<void> _startDownload() async {
    final plan = _plan;
    if (plan == null || plan.upToDate || _downloading) return;
    setState(() {
      _downloading = true;
      _cancelRequested = false;
      _result = null;
      _done = 0;
      _failed = 0;
    });
    final result = await _downloader.download(
      plan,
      isCancelled: () => _cancelRequested,
      onProgress: (done, failed) {
        if (!mounted) return;
        setState(() {
          _done = done;
          _failed = failed;
        });
      },
    );
    if (!mounted) return;
    setState(() {
      _downloading = false;
      _result = result;
    });
  }

  static String _formatMegabytes(int bytes) {
    final mb = bytes / (1024 * 1024);
    if (mb >= 100) return '${mb.round()} MB';
    if (mb >= 10) return '${mb.round()} MB';
    return '${mb.toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final destination = widget.destinationLabel.trim();
    return PopScope(
      canPop: !_downloading,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.download_for_offline, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Mapa offline da rota',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                destination.isEmpty
                    ? 'Baixa os tiles do trajeto até o destino para o mapa não ficar em branco quando o 4G cair.'
                    : 'Baixa os tiles do trajeto até $destination para o mapa não ficar em branco quando o 4G cair.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 4),
              Text(
                'Vale para o tema ${widget.dark ? 'escuro' : 'claro'} atual do mapa.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              if (!usingCarto)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    'Este build está usando o OpenStreetMap público (sem CARTO_KEY), '
                    'que não permite baixar tiles em lote. Gere o APK com '
                    '--dart-define=CARTO_KEY=sua_chave para habilitar o download '
                    'do mapa da rota.',
                    style: const TextStyle(fontSize: 13),
                  ),
                )
              else if (_planning)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: CircularProgressIndicator(),
                  ),
                )
              else if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: scheme.error, fontSize: 13),
                )
              else if (_plan != null)
                _buildPlanContent(context, _plan!),
              const SizedBox(height: 12),
              if (!usingCarto ||
                  (!_planning &&
                      (_error != null ||
                          _plan?.upToDate == true ||
                          _result != null)))
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Fechar'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPlanContent(BuildContext context, OfflineRoutePlan plan) {
    final scheme = Theme.of(context).colorScheme;
    if (plan.upToDate && !_downloading && _result == null) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.primaryContainer.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(Icons.offline_pin, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Os ${plan.totalTiles} tiles desta rota já estão salvos neste aparelho.',
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
      );
    }

    final result = _result;
    final total = plan.pendingTiles;
    final progress = total == 0 ? 0.0 : (_done / total).clamp(0.0, 1.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${plan.pendingTiles} tiles para baixar '
                '(~${_formatMegabytes(plan.estimatedBytes)})',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Zoom ${plan.minZoom}–${plan.maxZoom} • margem de ~1 km para cada lado da rota'
                '${plan.cachedTiles > 0 ? ' • ${plan.cachedTiles} já em cache' : ''}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_downloading) ...[
          LinearProgressIndicator(
            value: total > 0 ? progress : null,
            borderRadius: BorderRadius.circular(99),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Baixando $_done de $total'
                  '${_failed > 0 ? ' • $_failed falharam' : ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              Text(
                '${(progress * 100).round()}%',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: scheme.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: _cancelRequested
                ? null
                : () => setState(() => _cancelRequested = true),
            child: Text(_cancelRequested ? 'Cancelando...' : 'Cancelar'),
          ),
        ] else if (result != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: (result.failed > 0
                      ? Colors.orange
                      : const Color(0xFF2E7D32))
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  result.failed > 0
                      ? Icons.warning_amber_rounded
                      : Icons.check_circle,
                  size: 20,
                  color: result.failed > 0
                      ? const Color(0xFFEF6C00)
                      : const Color(0xFF2E7D32),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    result.cancelled
                        ? 'Download cancelado. ${result.downloaded} tiles foram salvos e o restante pode ser baixado depois.'
                        : result.failed > 0
                        ? '${result.downloaded} tiles salvos, ${result.failed} falharam (sem conexão?). O que já baixou ficou guardado.'
                        : 'Mapa da rota salvo: ${result.downloaded} tiles baixados'
                              '${result.alreadyCached > 0 ? ' (${result.alreadyCached} já estavam em cache)' : ''}.',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (result.cancelled || result.failed > 0)
            OutlinedButton.icon(
              onPressed: _prepare,
              icon: const Icon(Icons.refresh),
              label: Text(
                result.cancelled ? 'Continuar download' : 'Tentar novamente',
              ),
            ),
        ] else ...[
          FilledButton.icon(
            onPressed: _startDownload,
            icon: const Icon(Icons.download),
            label: const Text('Baixar mapa da rota'),
          ),
          const SizedBox(height: 6),
          Text(
            'Pode levar alguns minutos. O mapa continua funcionando durante o download.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}
