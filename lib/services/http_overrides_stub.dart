/// Web stub: browsers enforce CORS and manage TLS certificates natively.
void setupHttpOverrides() {}

/// No-op on Web; browser manages TLS trust directly.
void registerTrustedIptvUrl(String? url) {}

/// No-op on Web; browser manages TLS trust directly.
void registerTrustedIptvHost(String host) {}

/// No-op on Web.
void clearTrustedIptvHosts() {}

/// Always returns false on Web since browsers handle TLS validation.
bool isHostAllowedForSelfSignedCert(String host) => false;
