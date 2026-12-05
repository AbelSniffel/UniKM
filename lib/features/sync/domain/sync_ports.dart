/// Shared by discovery, TCP transfer, and platform firewall rules.
///
/// Both sit below 32768, outside the ephemeral range that Linux and Android
/// (32768–60999) and Windows and macOS (49152–65535) hand to outgoing
/// connections. A port inside it can be taken at random by another app's
/// client connection, which no listener list shows, and the sync server then
/// fails to bind. 28241–28588 is unassigned in the IANA registry.
abstract final class SyncPorts {
  static const int discovery = 28471;
  static const int transfer = 28472;
}
