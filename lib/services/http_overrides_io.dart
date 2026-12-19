import 'dart:io';

/// Hosts that must ALWAYS enforce strict TLS certificate validation
/// (e.g., app update endpoints and public package/API infrastructure).
const List<String> _strictTlsDomainSuffixes = [
  'github.com',
  'githubusercontent.com',
  'pub.dev',
  'googleapis.com',
];

final Set<String> _trustedIptvHosts = <String>{};

/// Registers the host from an IPTV playlist, channel, or EPG URL so
/// self-hosted servers with self-signed certificates can connect securely
/// without disabling TLS verification globally.
void registerTrustedIptvUrl(String? url) {
  if (url == null || url.trim().isEmpty) return;
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty) return;
  registerTrustedIptvHost(uri.host);
}

/// Registers an IPTV/EPG host for self-signed certificate allowance,
/// unless it belongs to a strict-TLS public domain.
void registerTrustedIptvHost(String host) {
  final normalized = host.trim().toLowerCase();
  if (normalized.isEmpty || _isStrictTlsHost(normalized)) return;
  _trustedIptvHosts.add(normalized);
}

/// Clears dynamically registered IPTV hosts (primarily useful in tests).
void clearTrustedIptvHosts() {
  _trustedIptvHosts.clear();
}

bool _isStrictTlsHost(String normalizedHost) {
  for (final suffix in _strictTlsDomainSuffixes) {
    if (normalizedHost == suffix || normalizedHost.endsWith('.$suffix')) {
      return true;
    }
  }
  return false;
}

bool _isPrivateOrLocalHost(String normalizedHost) {
  if (normalizedHost == 'localhost' ||
      normalizedHost == '127.0.0.1' ||
      normalizedHost == '::1' ||
      normalizedHost == '10.0.2.2' ||
      normalizedHost.endsWith('.local') ||
      normalizedHost.endsWith('.lan') ||
      normalizedHost.endsWith('.home') ||
      !normalizedHost.contains('.')) {
    return true;
  }

  final addr = InternetAddress.tryParse(normalizedHost);
  if (addr == null) return false;

  if (addr.isLoopback || addr.isLinkLocal) return true;

  if (addr.type == InternetAddressType.IPv4) {
    final bytes = addr.rawAddress;
    if (bytes.length == 4) {
      final b0 = bytes[0];
      final b1 = bytes[1];
      // 10.0.0.0/8
      if (b0 == 10) return true;
      // 172.16.0.0/12
      if (b0 == 172 && b1 >= 16 && b1 <= 31) return true;
      // 192.168.0.0/16
      if (b0 == 192 && b1 == 168) return true;
      // 100.64.0.0/10 (CGNAT / Tailscale)
      if (b0 == 100 && b1 >= 64 && b1 <= 127) return true;
    }
  } else if (addr.type == InternetAddressType.IPv6) {
    final bytes = addr.rawAddress;
    if (bytes.isNotEmpty) {
      // Unique local addresses fc00::/7
      if ((bytes[0] & 0xfe) == 0xfc) return true;
    }
  }
  return false;
}

/// Returns true only when [host] is permitted to use a self-signed certificate.
/// Strict-TLS domains (such as GitHub release servers) always return false.
bool isHostAllowedForSelfSignedCert(String host) {
  final normalized = host.trim().toLowerCase();
  if (normalized.isEmpty) return false;
  if (_isStrictTlsHost(normalized)) return false;
  if (_isPrivateOrLocalHost(normalized)) return true;
  return _trustedIptvHosts.contains(normalized);
}

/// Scoped [HttpOverrides] that permits self-signed certificates only for
/// private LAN hosts and explicitly configured IPTV/EPG server hosts, while
/// enforcing strict TLS verification on GitHub and general public HTTPS hosts.
class AppHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..badCertificateCallback = (X509Certificate cert, String host, int port) {
        return isHostAllowedForSelfSignedCert(host);
      };
  }
}

/// Applies scoped HTTP certificate overrides on native platforms (Mobile & Desktop).
void setupHttpOverrides() {
  try {
    HttpOverrides.global = AppHttpOverrides();
  } catch (_) {}
}
