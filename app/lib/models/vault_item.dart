class VaultLoginItem {
  const VaultLoginItem({
    required this.id,
    required this.name,
    this.username,
    this.password,
    this.uris = const [],
  });

  final String id;
  final String name;
  final String? username;
  final String? password;
  final List<String> uris;
}
