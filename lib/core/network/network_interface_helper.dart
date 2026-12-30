import 'dart:io';

/// Enumerated local IPv4 interface metadata used for QR multi-IP encoding
/// and UDP LAN / Mobile Hotspot discovery.
final class NetworkInterfaceEndpoint {
  final String interfaceName;
  final String ipAddress;
  final String broadcastAddress;
  final String gatewayCandidate;
  final bool isVirtual;

  const NetworkInterfaceEndpoint({
    required this.interfaceName,
    required this.ipAddress,
    required this.broadcastAddress,
    required this.gatewayCandidate,
    required this.isVirtual,
  });
}

abstract interface class NetworkInterfaceHelper {
  Future<List<NetworkInterfaceEndpoint>> getActiveIpv4Endpoints();
  Future<List<String>> getLocalIpv4Addresses();
  Future<String?> getPrimaryMacAddress();
}

/// Pure-Dart implementation enumerating active IPv4 adapters with physical
/// Wi-Fi / Ethernet / Hotspot interfaces sorted ahead of virtual adapters.
final class SystemNetworkInterfaceHelper implements NetworkInterfaceHelper {
  static const List<String> _virtualKeywords = [
    'vethernet',
    'wsl',
    'docker',
    'vmware',
    'virtualbox',
    'vbox',
    'tailscale',
    'zerotier',
    'hyper-v',
    'loopback',
    'tun',
    'tap',
  ];

  static final RegExp _macRegex = RegExp(
    r'([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}',
  );

  const SystemNetworkInterfaceHelper();

  @override
  Future<List<NetworkInterfaceEndpoint>> getActiveIpv4Endpoints() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLinkLocal: false,
      includeLoopback: false,
    );

    final endpoints = <NetworkInterfaceEndpoint>[];
    for (final iface in interfaces) {
      final lowerName = iface.name.toLowerCase();
      final isVirtual = _virtualKeywords.any(lowerName.contains);

      for (final addr in iface.addresses) {
        final ip = addr.address;
        if (addr.isLoopback || ip.startsWith('169.254.')) continue;

        final octets = ip.split('.');
        if (octets.length != 4) continue;
        final prefix = '${octets[0]}.${octets[1]}.${octets[2]}';

        endpoints.add(
          NetworkInterfaceEndpoint(
            interfaceName: iface.name,
            ipAddress: ip,
            broadcastAddress: '$prefix.255',
            gatewayCandidate: '$prefix.1',
            isVirtual: isVirtual,
          ),
        );
      }
    }

    endpoints.sort((a, b) {
      if (a.isVirtual != b.isVirtual) return a.isVirtual ? 1 : -1;
      return a.ipAddress.compareTo(b.ipAddress);
    });

    return endpoints;
  }

  @override
  Future<List<String>> getLocalIpv4Addresses() async {
    final endpoints = await getActiveIpv4Endpoints();
    final unique = <String>{};
    for (final ep in endpoints) {
      unique.add(ep.ipAddress);
    }
    if (unique.isEmpty) return const ['127.0.0.1'];
    return unique.toList(growable: false);
  }

  @override
  Future<String?> getPrimaryMacAddress() async {
    if (!Platform.isWindows) return null;
    try {
      final result = await Process.run(
        'getmac',
        const ['/fo', 'csv', '/nh'],
      ).timeout(const Duration(seconds: 3));
      if (result.exitCode != 0) return null;
      final output = result.stdout.toString();
      final match = _macRegex.firstMatch(output);
      if (match == null) return null;
      return match.group(0)?.replaceAll('-', ':').toUpperCase();
    } catch (_) {
      return null;
    }
  }
}
