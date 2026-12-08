import 'dart:convert';

import 'package:pochi/pochi.dart' as pochi;

import '../screens/token_helper.dart';
import '../utils/app_config.dart';
import '../utils/net.dart' as http;
import 'install_id.dart';

/// My Wallet Diary's shared wallet names, through Aluta's server
/// (/pochi/wallet-names). Only a name, its type and colour ever travel —
/// never balances, numbers or entries, which stay on the device and in the
/// encrypted backup.
class AlutaWalletNames implements pochi.WalletNameDirectory {
  const AlutaWalletNames();

  Future<Map<String, String>?> _headers() async {
    final token = await getToken();
    if (token == null) return null;
    return {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'};
  }

  @override
  Future<List<Map<String, dynamic>>> fetch() async {
    final h = await _headers();
    if (h == null) return const [];
    final resp = await http
        .get(Uri.parse('${await AppConfig.baseUrl}/pochi/wallet-names'), headers: h)
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) throw StateError('names ${resp.statusCode}');
    final d = jsonDecode(resp.body);
    final list = d is Map ? d['names'] : null;
    if (list is! List) return const [];
    return [for (final n in list) if (n is Map) n.cast<String, dynamic>()];
  }

  @override
  Future<void> share(Map<String, dynamic> name) async {
    final h = await _headers();
    if (h == null) return;
    await http
        .post(Uri.parse('${await AppConfig.baseUrl}/pochi/wallet-names'),
            headers: h, body: jsonEncode(name))
        .timeout(const Duration(seconds: 8));
  }
}

/// My Wallet Diary's shared category names, through Aluta's server
/// (/pochi/categories): offered to everyone only once 5 people made the same
/// one on their own, its keywords once 5 gave the same word. Only names,
/// icon, colour and keywords travel — never entries or amounts.
class AlutaCategoryNames implements pochi.CategoryDirectory {
  const AlutaCategoryNames();

  Future<Map<String, String>?> _headers() async {
    final token = await getToken();
    if (token == null) return null;
    return {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
      // One person however many accounts on this install (server trust.py).
      'X-Aluta-Install': ?await InstallId.load(),
    };
  }

  @override
  Future<List<Map<String, dynamic>>> fetch() async {
    final h = await _headers();
    if (h == null) return const [];
    final resp = await http
        .get(Uri.parse('${await AppConfig.baseUrl}/pochi/categories'), headers: h)
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) throw StateError('categories ${resp.statusCode}');
    final d = jsonDecode(resp.body);
    final list = d is Map ? d['categories'] : null;
    if (list is! List) return const [];
    return [for (final c in list) if (c is Map) c.cast<String, dynamic>()];
  }

  @override
  Future<void> share(Map<String, dynamic> category) async {
    final h = await _headers();
    if (h == null) return;
    await http
        .post(Uri.parse('${await AppConfig.baseUrl}/pochi/categories'),
            headers: h, body: jsonEncode(category))
        .timeout(const Duration(seconds: 8));
  }

  @override
  Future<void> report(int id) async {
    final h = await _headers();
    if (h == null) return;
    await http
        .post(Uri.parse('${await AppConfig.baseUrl}/pochi/categories/report'),
            headers: h, body: jsonEncode({'id': id}))
        .timeout(const Duration(seconds: 8));
  }
}
