import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import '../providers.dart';
import 'widgets.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _nameController = TextEditingController();
  int _color = memberColors.first;
  bool _loaded = false;
  bool _busy = false;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _load(Member? me, Session? session) {
    if (_loaded || me == null || session == null) return;
    _loaded = true;
    _nameController.text = me.name;
    _color = me.color;
  }

  Future<void> _save(Session session) async {
    final name = _nameController.text.trim();
    if (name.isEmpty) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(repositoryProvider)
          .renameMember(session.tripId, session.uid, name, _color);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Dados atualizados.')));
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Erro ao salvar: $error')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _leave() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sair da viagem?'),
        content: const Text(
          'Seu carro desaparece do mapa para o grupo. Você pode entrar de novo com o código.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sair'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(trackerProvider).stop();
    await ref.read(repositoryProvider).clearSession();
    ref.invalidate(sessionProvider);
    if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Future<void> _endTrip(Session session) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Encerrar viagem?'),
        content: const Text(
          'Todos param de acompanhar e os dados da viagem ficam marcados como encerrados.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Encerrar'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(repositoryProvider).endTrip(session.tripId);
    await ref.read(trackerProvider).stop();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final trip = ref.watch(tripProvider).value ?? TripSnapshot.empty;
    final session = ref.read(sessionProvider).value;
    final demo = ref.watch(isDemoProvider);
    final tracker = ref.watch(trackerProvider);
    Member? me;
    if (session != null) {
      for (final member in trip.members) {
        if (member.uid == session.uid) me = member;
      }
    }
    _load(me, session);

    return Scaffold(
      appBar: AppBar(title: const Text('Ajustes')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (demo)
            Container(
              margin: const EdgeInsets.only(bottom: 20),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.amber.shade100,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                'Modo demonstração: as mudanças valem só neste aparelho.',
                textAlign: TextAlign.center,
              ),
            ),
          Text(
            'Seu perfil no comboio',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: 'Nome',
              prefixIcon: Icon(Icons.person_outline),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Text('Cor no mapa', style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 8),
          ColorPicker(
            colors: memberColors,
            selected: _color,
            onSelected: (value) => setState(() => _color = value),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _busy || session == null ? null : () => _save(session),
            icon: const Icon(Icons.save_outlined),
            label: const Text('Salvar'),
          ),
          const Divider(height: 40),
          Text('Aparência', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          SegmentedButton<ThemeMode>(
            segments: const [
              ButtonSegment(value: ThemeMode.system, label: Text('Sistema')),
              ButtonSegment(value: ThemeMode.light, label: Text('Claro')),
              ButtonSegment(value: ThemeMode.dark, label: Text('Escuro')),
            ],
            selected: {ref.watch(themeModeProvider)},
            onSelectionChanged: (values) {
              ref.read(themeModeProvider.notifier).set(values.first);
            },
          ),
          const SizedBox(height: 8),
          Text(
            'No modo escuro o mapa também usa os tiles escuros, mais confortáveis para viagens de madrugada.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const Divider(height: 40),
          Text('Localização', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          SwitchListTile(
            title: const Text('Acompanhar posição'),
            subtitle: Text(
              tracker.isRunning
                  ? 'Enviando a cada 10 s andando / 60 s parado'
                  : 'Desligado — você não aparece para o grupo',
            ),
            value: tracker.isRunning,
            onChanged: (value) async {
              if (value) {
                final result = await tracker.start();
                if (result != 'ok' && mounted && context.mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(result)));
                }
              } else {
                await tracker.stop();
              }
              setState(() {});
            },
          ),
          ListTile(
            leading: const Icon(Icons.settings_overscan),
            title: const Text('Permissões do Android'),
            subtitle: const Text('Localização sempre, notificação e bateria'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openAppSettings(),
          ),
          ListTile(
            leading: const Icon(Icons.gps_fixed),
            title: const Text('Ativar GPS'),
            subtitle: const Text('Abrir configurações de localização'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Geolocator.openLocationSettings(),
          ),
          const SizedBox(height: 8),
          Text(
            'Com internet intermitente, o app guarda as posições no celular e envia tudo assim que a conexão volta. O estado "sem sinal" aparece para os outros carros.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const Divider(height: 40),
          if (session?.isOwner ?? false)
            ListTile(
              leading: const Icon(Icons.stop_circle, color: Colors.red),
              title: const Text('Encerrar viagem'),
              subtitle: const Text('Apenas o criador pode fazer isso'),
              onTap: () => _endTrip(session!),
            ),
          ListTile(
            leading: const Icon(Icons.logout, color: Colors.orange),
            title: const Text('Sair da viagem'),
            onTap: _leave,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
