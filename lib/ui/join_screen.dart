import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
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

  @override
  void dispose() {
    _nameController.dispose();
    _tripNameController.dispose();
    _destinationLabelController.dispose();
    _codeController.dispose();
    super.dispose();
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
                onSelectionChanged: (values) =>
                    setState(() => _creating = values.first),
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
                onSelected: (value) => setState(() => _color = value),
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
                    });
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
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    height: 200,
                    child: FlutterMap(
                      mapController: _mapController,
                      options: MapOptions(
                        initialCenter: _destination ?? _fallbackView,
                        initialZoom: 10,
                        onTap: (_, point) =>
                            setState(() => _destination = point),
                      ),
                      children: [
                        ...buildTileLayers(
                          dark: Theme.of(context).brightness == Brightness.dark,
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
                  ),
                ),
              ] else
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
                ),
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
