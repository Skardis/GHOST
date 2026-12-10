class PairedGhostDevice {
  const PairedGhostDevice({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;
}

class DiscoveredGhostDevice {
  const DiscoveredGhostDevice({
    required this.id,
    required this.name,
    required this.rssi,
  });

  final String id;
  final String name;
  final int rssi;
}
