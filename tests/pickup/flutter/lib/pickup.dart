import 'package:flutter/material.dart';

import 'guest.dart';

class Pickup extends StatefulWidget {
  final Future<Data> Function(String?) request;
  const Pickup(this.request, {super.key});
  @override
  State<Pickup> createState() => _PickupState();
}

class _PickupState extends State<Pickup> {
  Data? data;
  bool busy = false;
  bool lost = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([String? path]) async {
    if (busy) return;
    setState(() {
      busy = true;
      data = null;
    });
    try {
      data = await widget.request(path);
    } on SessionLost {
      lost = true;
    } catch (_) {
      data = null;
    } finally {
      if (mounted)
        setState(() {
          busy = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = data;
    return Scaffold(
      appBar: AppBar(title: const Text('Pickup · Test outlet')),
      body: lost
          ? const Center(
              child: Text(
                'Session changed. Contact the outlet before booking again.',
              ),
            )
          : busy
          ? const Center(child: CircularProgressIndicator())
          : result == null
          ? Center(
              child: FilledButton(
                onPressed: () => load(),
                child: const Text('Check original request'),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if ([
                  'full',
                  'elapsed',
                  'late',
                  'repeat',
                  'conflict',
                  'hidden',
                  'denied',
                  'invalid',
                  'manual',
                ].contains(result['outcome']))
                  Text('Request declined · ${result['outcome']}'),
                const Text('Available slots'),
                for (final s in result['slots'])
                  ListTile(
                    title: Text('Slot ${s['id']}'),
                    subtitle: Text("${s['remaining']} left"),
                    trailing: FilledButton(
                      onPressed: s['remaining'] == 0
                          ? null
                          : () => load("/book/${s['id']}"),
                      child: const Text('Reserve'),
                    ),
                  ),
                const Divider(),
                const Text('Your bookings'),
                for (final b in result['history'])
                  ListTile(
                    title: Text("Slot ${b['slot']} · #${b['id']}"),
                    trailing: b['cancelled']
                        ? const Text('Cancelled')
                        : TextButton(
                            onPressed: () => load("/cancel/${b['id']}"),
                            child: const Text('Cancel'),
                          ),
                  ),
              ],
            ),
    );
  }
}
