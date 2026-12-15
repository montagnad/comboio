import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import '../providers.dart';
import '../services/location_once.dart';
import '../services/route_service.dart';
import 'place_search_field.dart';
import 'widgets.dart';

class JoinScreen extends ConsumerStatefulWidget {
  const JoinScreen({super.key});

  @override
  ConsumerState<JoinScreen> createState() => _JoinScreenState();
}

class _JoinScreenState extends ConsumerState<JoinScreen> {
  final _nameController = TextEditingController(text: 'Eu');
  final _tripNameController = TextEditingController(text: 'Comboio praia');
  final _destinationLabelController = TextEditingController();
  final _codeController = TextEditingController();
  final _mapController = MapController();

  /// Centro inicial apenas da *vista* do mapa, enquanto nenhum destino
  /// foi definido — não é um destino escolhido.
  static const _fallbackView = LatLng(-29.7508278, -50.0210729);

  /// Nulo até o usuário pesquisar/confirmar um endereço ou tocar no mapa.
  LatLng? _destination;
  int _destinationRadius = 200;
  int _color = memberColors.first;
  bool _creating = true;
  bool _busy = false;
  bool _colorTouched = false;
  Timer? _previewDebounce;
  TripSnapshot? _preview;
  bool _previewBusy = false;
  String? _previewError;

  final RouteService _routeService = RouteService();
  List<RouteInfo> _alternatives = const [];
  int? _selectedAlternative;
  int _alternativesRequest = 0;
  bool _loadingAlternatives = false;
  bool _locationChecked = false;
  LatLng? _routeOrigin;

  @override
  void dispose() {
    _previewDebounce?.cancel();
    _nameController.dispose();
    _tripNameController.dispose();
    _destinationLabelController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  /// Consulta o código digitado (com debounce) para mostrar nome, destino e
  /// status antes de entrar na viagem.
  void _schedulePreview() {
    _previewDebounce?.cancel();
    if (_creating) {
      if (_preview != null || _previewBusy || _previewError != null) {
        setState(() {
          _preview = null;
          _previewBusy = false;
          _previewError = null;
        });
      }
      return;
    }
    final code = _codeController.text.trim();
    if (code.length != 6) {
      setState(() {
        _preview = null;
        _previewBusy = false;
        _previewError = null;
      });
      _clearAlternatives();
      return;
    }
    setState(() {
      _previewBusy = true;
      _previewError = null;
    });
    _previewDebounce = Timer(const Duration(milliseconds: 400), () async {
      try {
        final preview = await ref.read(repositoryProvider).previewTrip(code);
        if (!mounted || _creating || _codeController.text.trim() != code) {
          return;
        }
        setState(() {
          _preview = preview;
          _previewBusy = false;
          _previewError = preview == null ? 'Código não encontrado.' : null;
          if (preview != null && !_colorTouched && preview.members.isNotEmpty) {
            final used = preview.members.map((member) => member.color).toSet();
            _color = memberColors.firstWhere(
              (color) => !used.contains(color),
              orElse: () => memberColors.first,
            );
          }
        });
        if (preview != null && !preview.ended) {
          _loadAlternatives();
        } else {
          _clearAlternatives();
        }
      } catch (_) {
        if (!mounted || _creating || _codeController.text.trim() != code) {
          return;
        }
        setState(() {
          _preview = null;
          _previewBusy = false;
          _previewError = 'Não foi possível verificar o código agora.';
        });
        _clearAlternatives();
      }
    });
  }

  /// Busca alternativas de rota a partir da posição deste aparelho até o
  /// destino (da viagem que está sendo criada ou do código pré-visualizado).
  Future<void> _loadAlternatives() async {
    final to = _creating ? _destination : _preview?.destination;
    if (to == null || (_preview?.ended ?? false)) {
      _clearAlternatives();
      return;
    }
    final id = ++_alternativesRequest;
    if (_routeOrigin == null && !_locationChecked) {
      _locationChecked = true;
      _routeOrigin = await currentLatLng();
      if (!mounted || id != _alternativesRequest) return;
    }
    final from = _routeOrigin;
    if (from == null) {
      _clearAlternatives();
      return;
    }
    setState(() => _loadingAlternatives = true);
    final routes = await _routeService.fetchAlternatives(from, to);
    if (!mounted || id != _alternativesRequest) return;
    setState(() {
      _alternatives = routes;
      _selectedAlternative = routes.isEmpty ? null : 0;
      _loadingAlternatives = false;
    });
    if (_creating) _fitAlternatives();
  }

  void _clearAlternatives() {
    if (_alternatives.isEmpty && !_loadingAlternatives) return;
    ++_alternativesRequest;
    setState(() {
      _alternatives = const [];
      _selectedAlternative = null;
      _loadingAlternatives = false;
    });
  }

  void _fitAlternatives() {
    final selected = _selectedAlternative;
    final points = selected != null
        ? _alternatives[selected].points
        : [for (final route in _alternatives) ...route.points];
    if (points.length < 2) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        _mapController.fitCamera(
          CameraFit.coordinates(
            coordinates: points,
            padding: const EdgeInsets.all(24),
            maxZoom: 15,
          ),
        );
      } catch (_) {
        // Mapa ainda não montado.
      }
    });
  }

  Widget _buildAlternatives() {
    if (_loadingAlternatives) {
      return const Padding(
        padding: EdgeInsets.only(top: 8),
        child: Row(
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 8),
            Text('Buscando rotas...'),
          ],
        ),
      );
    }
    if (_alternatives.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Text('Rotas sugeridas', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (var i = 0; i < _alternatives.length; i++)
              ChoiceChip(
                label: Text(
                  '${i == 0 ? 'Rápida' : 'Alt. ${i + 1}'} • ${_alternatives[i].summary}',
                ),
                selected: i == _selectedAlternative,
                onSelected: (_) {
                  setState(() => _selectedAlternative = i);
                  if (_creating) _fitAlternatives();
                },
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Cada carro escolhe a sua: a rota vale só para este aparelho.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Future<void> _submit() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      _message('Escreva seu nome para o grupo te identificar.');
      return;
    }
    if (!_creating && _codeController.text.trim().length != 6) {
      _message('Digite os 6 dígitos do código da viagem.');
      return;
    }
    if (!_creating && _preview?.ended == true) {
      _message('Essa viagem já foi encerrada pelo organizador.');
      return;
    }
    if (_creating && _destination == null) {
      _message('Pesquise e confirme o endereço do destino primeiro.');
      return;
    }

    setState(() => _busy = true);
    try {
      final repository = ref.read(repositoryProvider);
      if (_creating) {
        await repository.createTrip(
          tripName: _tripNameController.text.trim().isEmpty
              ? 'Comboio praia'
              : _tripNameController.text.trim(),
          destinationLabel: _destinationLabelController.text.trim().isEmpty
              ? 'Destino'
              : _destinationLabelController.text.trim(),
          destination: _destination!,
          memberName: name,
          color: _color,
          destinationRadius: _destinationRadius,
        );
      } else {
        await repository.joinTrip(
          _codeController.text,
          memberName: name,
          color: _color,
        );
      }
      ref
          .read(preferredRouteProvider.notifier)
          .set(
            _selectedAlternative == null
                ? null
                : _alternatives[_selectedAlternative!],
          );
      ref.invalidate(sessionProvider);
    } catch (error) {
      if (mounted) _message('$error'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  Widget _buildPreviewCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_previewBusy) {
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Text(
              'Procurando viagem...',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      );
    }
    final preview = _preview;
    if (preview == null) {
      final error = _previewError;
      if (error == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          error,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: scheme.error),
        ),
      );
    }
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.beach_access, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  preview.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              if (preview.ended)
                const StatusPill(label: 'encerrada', color: Colors.grey),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            preview.destinationLabel.isEmpty
                ? 'Destino não informado'
                : preview.destinationLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 2),
          Text(
            '${preview.members.length} carro(s) no comboio',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (preview.ended) ...[
            const SizedBox(height: 6),
            Text(
              'Essa viagem foi encerrada pelo organizador.',
              style: TextStyle(
                color: scheme.error,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final demo = ref.watch(isDemoProvider);

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 24),
              Icon(
                Icons.directions_car_rounded,
                size: 64,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                'Comboio',
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                'Todo mundo no mesmo caminho, em tempo real.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              if (demo) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade100,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'Modo demonstração ativo — 3 carros simulados. Configure o Firebase para usar de verdade.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
              const SizedBox(height: 28),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(
                    value: true,
                    label: Text('Criar viagem'),
                    icon: Icon(Icons.add),
                  ),
                  ButtonSegment(
                    value: false,
                    label: Text('Entrar'),
                    icon: Icon(Icons.login),
                  ),
                ],
                selected: {_creating},
                onSelectionChanged: (values) {
                  setState(() {
                    _creating = values.first;
                    _alternatives = const [];
                    _selectedAlternative = null;
                  });
                  _schedulePreview();
                  _loadAlternatives();
                },
              ),
              const SizedBox(height: 24),
              TextField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'Seu nome',
                  prefixIcon: Icon(Icons.person_outline),
                  border: OutlineInputBorder(),
                ),
                textCapitalization: TextCapitalization.words,
              ),
              const SizedBox(height: 16),
              Text(
                'Sua cor no mapa',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              ColorPicker(
                colors: memberColors,
                selected: _color,
                onSelected: (value) => setState(() {
                  _color = value;
                  _colorTouched = true;
                }),
              ),
              const SizedBox(height: 24),
              if (_creating) ...[
                TextField(
                  controller: _tripNameController,
                  decoration: const InputDecoration(
                    labelText: 'Nome da viagem',
                    prefixIcon: Icon(Icons.label_outline),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                PlaceSearchField(
                  label: 'Para onde vamos? (pesquise o endereço exato)',
                  hint: 'Pesquise o endereço completo',
                  controller: _destinationLabelController,
                  near: _destination,
                  onSelected: (result) {
                    setState(() {
                      _destination = result.position;
                      _mapController.move(result.position, 15);
                      _alternatives = const [];
                      _selectedAlternative = null;
                    });
                    _loadAlternatives();
                  },
                ),
                const SizedBox(height: 12),
                Text(
                  _destination == null
                      ? 'Nenhum destino definido: pesquise, confirme no mapa '
                            'ou toque no mapa para marcar o destino. Escolha '
                            'também o raio de chegada:'
                      : 'Destino marcado — ajuste o pino no mapa se quiser '
                            'e escolha o raio de chegada:',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [100, 200, 500].map((radius) {
                    return ChoiceChip(
                      label: Text('${radius}m'),
                      selected: _destinationRadius == radius,
                      onSelected: (_) =>
                          setState(() => _destinationRadius = radius),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                const SizedBox(height: 8),
                _buildAlternatives(),
                if (_alternatives.isNotEmpty) const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    height: 200,
                    child: Stack(
                      children: [
                        FlutterMap(
                          mapController: _mapController,
                          options: MapOptions(
                            initialCenter: _destination ?? _fallbackView,
                            initialZoom: 10,
                            onTap: (_, point) {
                              setState(() {
                                _destination = point;
                                _alternatives = const [];
                                _selectedAlternative = null;
                              });
                              _loadAlternatives();
                            },
                          ),
                          children: [
                            ...buildTileLayers(
                              dark:
                                  Theme.of(context).brightness ==
                                  Brightness.dark,
                            ),
                            if (_alternatives.isNotEmpty)
                              PolylineLayer(
                                polylines: [
                                  for (var i = 0; i < _alternatives.length; i++)
                                    if (i != _selectedAlternative)
                                      Polyline(
                                        points: _alternatives[i].points,
                                        color: Colors.blueGrey.withValues(
                                          alpha: 0.45,
                                        ),
                                        strokeWidth: 3,
                                      ),
                                  if (_selectedAlternative != null)
                                    Polyline(
                                      points: _alternatives[_selectedAlternative!]
                                          .points,
                                      color: const Color(0xFF2962FF),
                                      strokeWidth: 5,
                                      borderColor: Colors.white,
                                      borderStrokeWidth: 1.5,
                                    ),
                                ],
                              ),
                            if (_destination != null)
                              MarkerLayer(
                                markers: [
                                  Marker(
                                    point: _destination!,
                                    width: 40,
                                    height: 40,
                                    child: const Icon(
                                      Icons.flag,
                                      color: Colors.red,
                                      size: 40,
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                        const MapAttribution(),
                      ],
                    ),
                  ),
                ),
              ] else ...[
                TextField(
                  controller: _codeController,
                  decoration: const InputDecoration(
                    labelText: 'Código da viagem (6 dígitos)',
                    prefixIcon: Icon(Icons.key_outlined),
                    border: OutlineInputBorder(),
                    counterText: '',
                  ),
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(6),
                  ],
                  maxLength: 6,
                  onChanged: (_) => _schedulePreview(),
                ),
                _buildPreviewCard(context),
                _buildAlternatives(),
              ],
              const SizedBox(height: 28),
              FilledButton.icon(
                onPressed: _busy ? null : _submit,
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(_creating ? Icons.rocket_launch : Icons.login),
                label: Text(
                  _creating ? 'Criar e começar' : 'Entrar no comboio',
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'O app pede localização "sempre" e mantém uma notificação para continuar acompanhando com a tela desligada.',
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
