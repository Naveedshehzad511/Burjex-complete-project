import 'account.dart';

class Client {
  final String id;
  final String email;
  final String? firstName;
  final String? lastName;
  final bool isActive;

  /// Disabled and never logged in: a sign-up that has not verified its email yet.
  final bool neverLoggedIn;
  final DateTime createdAt;
  final List<Account> accounts;

  const Client({
    required this.id,
    required this.email,
    this.firstName,
    this.lastName,
    required this.isActive,
    this.neverLoggedIn = false,
    required this.createdAt,
    required this.accounts,
  });

  bool get awaitingEmail => !isActive && neverLoggedIn;

  String get name => [firstName, lastName].where((e) => e != null && e.isNotEmpty).join(' ');

  factory Client.fromJson(Map<String, dynamic> j) => Client(
        id: j['id'],
        email: j['email'],
        firstName: j['firstName'],
        lastName: j['lastName'],
        isActive: j['isActive'] ?? true,
        neverLoggedIn: (j['_count']?['sessions'] ?? 1) == 0,
        createdAt: DateTime.tryParse(j['createdAt'] ?? '') ?? DateTime.now(),
        accounts: ((j['accounts'] ?? []) as List).map((a) => Account.fromJson(a)).toList(),
      );
}
