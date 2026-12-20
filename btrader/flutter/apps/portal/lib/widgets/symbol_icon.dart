import 'package:flutter/material.dart';
import 'package:btrader_core/btrader_core.dart';

/// The round icon in front of a symbol (Quotes list, market movers), chosen from the symbol itself:
///
/// - Forex pair (EURUSD): the two currencies' flags, the base on top, the quote below and to the right.
/// - Metal (XAUUSD, XAGUSD, XPTUSD, XPDUSD): a gold / silver / platinum / palladium coin.
/// - Crypto (BTCUSD, ETHUSD ...): the coin's own logo.
/// - Energy (USOIL, UKOIL, XTIUSD, XNGUSD ...): an oil drop or a gas flame.
/// - Index (US30, NAS100, GER40, UK100, JP225 ...): the flag of the index's country.
/// - Anything else (stocks ...): the first letters on a coloured disc.
///
/// The flags are bundled pictures (flag-icons, MIT) and the coin logos too (cryptocurrency-icons, CC0): nothing is
/// downloaded, so the icons are there at once and offline. See assets/symbols/LICENSES.txt.
class SymbolIcon extends StatelessWidget {
  const SymbolIcon(this.symbol, {super.key, this.size = 36, this.klass});

  /// The symbol as shown (any broker suffix such as ".m", "#" or "_pro" is ignored).
  final String symbol;
  final double size;

  /// The symbol's class from the server, when known (FOREX, METALS, CRYPTO, INDICES, ENERGIES ...): a hint only.
  final String? klass;

  @override
  Widget build(BuildContext context) {
    final kind = symbolIconKind(symbol, klass: klass);
    return SizedBox(width: size, height: size, child: _build(context, kind));
  }

  Widget _build(BuildContext context, SymbolIconKind k) {
    final border = Theme.of(context).scaffoldBackgroundColor;
    switch (k.type) {
      case SymbolIconType.pair:
        final d = size * 0.7;
        return Stack(children: [
          Positioned(left: 0, top: 0, child: _disc(_asset('flags/${k.a}'), d, null)),
          Positioned(right: 0, bottom: 0, child: _disc(_asset('flags/${k.b}'), d, border)),
        ]);
      case SymbolIconType.flag:
        return _disc(_asset('flags/${k.a}'), size, null);
      case SymbolIconType.crypto:
        return Image.asset('assets/symbols/crypto/${k.a}.png', width: size, height: size, filterQuality: FilterQuality.medium,
            errorBuilder: (_, __, ___) => _letters(k.a!.toUpperCase()));
      case SymbolIconType.metal:
        return _Coin(metal: k.a!, size: size);
      case SymbolIconType.energy:
        return Container(
          decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFF1F2937)),
          alignment: Alignment.center,
          child: Icon(k.a == 'gas' ? Icons.local_fire_department_rounded : Icons.water_drop_rounded,
              size: size * 0.56, color: k.a == 'gas' ? const Color(0xFF60A5FA) : const Color(0xFFF59E0B)),
        );
      case SymbolIconType.letters:
        return _letters(k.a!);
    }
  }

  Widget _asset(String name) => Image.asset('assets/symbols/$name.png',
      fit: BoxFit.cover, filterQuality: FilterQuality.medium, errorBuilder: (_, __, ___) => const ColoredBox(color: Color(0xFF94A3B8)));

  Widget _disc(Widget child, double d, Color? ring) => Container(
        width: d,
        height: d,
        padding: EdgeInsets.all(ring == null ? 0 : d * 0.05),
        decoration: BoxDecoration(shape: BoxShape.circle, color: ring),
        child: ClipOval(child: child),
      );

  Widget _letters(String text) {
    const palette = [Color(0xFF2563EB), Color(0xFF7C3AED), Color(0xFF0891B2), Color(0xFFDB2777), Color(0xFF059669), Color(0xFFEA580C), Color(0xFF4F46E5)];
    final c = palette[text.codeUnits.fold<int>(0, (a, b) => (a * 31 + b) & 0x7fffffff) % palette.length];
    final t = text.length > 3 ? text.substring(0, 3) : text;
    return Container(
      decoration: BoxDecoration(shape: BoxShape.circle, color: c),
      alignment: Alignment.center,
      child: Text(t, style: TextStyle(color: Colors.white, fontWeight: appW800, fontSize: size * (t.length > 2 ? 0.3 : 0.38))),
    );
  }
}

/// A metal coin: a shaded disc with the element's symbol.
class _Coin extends StatelessWidget {
  const _Coin({required this.metal, required this.size});
  final String metal; // xau / xag / xpt / xpd
  final double size;

  @override
  Widget build(BuildContext context) {
    final (light, dark, label) = switch (metal) {
      'xau' => (const Color(0xFFFDE68A), const Color(0xFFB7791F), 'Au'),
      'xag' => (const Color(0xFFF1F5F9), const Color(0xFF94A3B8), 'Ag'),
      'xpt' => (const Color(0xFFE2E8F0), const Color(0xFF64748B), 'Pt'),
      _ => (const Color(0xFFE7E5E4), const Color(0xFF78716C), 'Pd'),
    };
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [light, dark]),
        border: Border.all(color: dark, width: size * 0.06),
      ),
      alignment: Alignment.center,
      child: Text(label,
          style: TextStyle(fontSize: size * 0.36, fontWeight: appW900, color: metal == 'xau' ? const Color(0xFF7C4A03) : const Color(0xFF334155))),
    );
  }
}

enum SymbolIconType { pair, flag, crypto, metal, energy, letters }

class SymbolIconKind {
  const SymbolIconKind(this.type, [this.a, this.b]);
  final SymbolIconType type;
  final String? a;
  final String? b;

  @override
  bool operator ==(Object other) => other is SymbolIconKind && other.type == type && other.a == a && other.b == b;
  @override
  int get hashCode => Object.hash(type, a, b);
  @override
  String toString() => 'SymbolIconKind($type, $a, $b)';
}

/// Currency -> the flag picture bundled for it.
const Map<String, String> kCurrencyFlag = {
  'USD': 'us', 'EUR': 'eu', 'GBP': 'gb', 'JPY': 'jp', 'CHF': 'ch', 'AUD': 'au', 'NZD': 'nz', 'CAD': 'ca',
  'CNH': 'cn', 'CNY': 'cn', 'RUB': 'ru', 'RUR': 'ru', 'SEK': 'se', 'NOK': 'no', 'DKK': 'dk', 'SGD': 'sg', 'HKD': 'hk',
  'ZAR': 'za', 'TRY': 'tr', 'MXN': 'mx', 'PLN': 'pl', 'HUF': 'hu', 'CZK': 'cz', 'ILS': 'il', 'INR': 'in', 'THB': 'th',
  'KRW': 'kr', 'BRL': 'br', 'AED': 'ae', 'SAR': 'sa', 'PKR': 'pk', 'KWD': 'kw', 'QAR': 'qa', 'IDR': 'id', 'MYR': 'my',
  'PHP': 'ph', 'TWD': 'tw', 'CLP': 'cl', 'COP': 'co', 'ARS': 'ar', 'EGP': 'eg', 'NGN': 'ng', 'KES': 'ke', 'BHD': 'bh',
  'OMR': 'om', 'JOD': 'jo', 'RON': 'ro', 'ISK': 'is', 'BGN': 'bg', 'HRK': 'hr',
};

/// Coins with a bundled logo.
const Set<String> kCryptoLogos = {
  'btc', 'eth', 'ltc', 'xrp', 'bch', 'ada', 'dot', 'sol', 'doge', 'bnb', 'link', 'xlm', 'trx', 'eos', 'avax', 'matic',
  'uni', 'atom', 'etc', 'xmr', 'dash', 'usdt',
};

/// Index names (letters only, as they start the symbol) -> the country's flag.
const List<(String, String)> _kIndexFlags = [
  ('US30', 'us'), ('DJ30', 'us'), ('DJI', 'us'), ('WS30', 'us'), ('NAS100', 'us'), ('NAS', 'us'), ('USTEC', 'us'),
  ('US100', 'us'), ('NDX', 'us'), ('SPX', 'us'), ('SP500', 'us'), ('US500', 'us'), ('US2000', 'us'), ('USDX', 'us'),
  ('DXY', 'us'), ('VIX', 'us'), ('GER', 'de'), ('DE30', 'de'), ('DE40', 'de'), ('DAX', 'de'), ('UK100', 'gb'),
  ('FTSE', 'gb'), ('JP225', 'jp'), ('JPN225', 'jp'), ('NIKKEI', 'jp'), ('AUS200', 'au'), ('AU200', 'au'),
  ('FRA40', 'fr'), ('FR40', 'fr'), ('CAC', 'fr'), ('ESP35', 'es'), ('ES35', 'es'), ('IT40', 'it'), ('ITA40', 'it'),
  ('NL25', 'nl'), ('HK50', 'hk'), ('HSI', 'hk'), ('EU50', 'eu'), ('STOXX50', 'eu'), ('ESTX50', 'eu'),
  ('CHINA50', 'cn'), ('CN50', 'cn'), ('CHINAA50', 'cn'), ('SWI20', 'ch'), ('CH20', 'ch'), ('SG30', 'sg'),
  ('IND50', 'in'), ('NIFTY', 'in'), ('SA40', 'za'),
];

/// Which icon a symbol gets. Pure (no Flutter), so it can be checked in tests.
SymbolIconKind symbolIconKind(String symbol, {String? klass}) {
  // Letters and digits only, upper case: "EURUSD.m" -> "EURUSDM" is avoided by cutting at the first separator.
  var s = symbol.toUpperCase().trim();
  final cut = s.indexOf(RegExp(r'[^A-Z0-9]'));
  if (cut > 0) s = s.substring(0, cut);
  final k = (klass ?? '').toUpperCase();

  // Metals.
  for (final m in const ['XAU', 'XAG', 'XPT', 'XPD']) {
    if (s.startsWith(m)) return SymbolIconKind(SymbolIconType.metal, m.toLowerCase());
  }
  if (s.startsWith('GOLD')) return const SymbolIconKind(SymbolIconType.metal, 'xau');
  if (s.startsWith('SILVER')) return const SymbolIconKind(SymbolIconType.metal, 'xag');

  // Energies.
  if (s.startsWith('XNG') || s.startsWith('NGAS') || s.startsWith('NATGAS') || s == 'NG') {
    return const SymbolIconKind(SymbolIconType.energy, 'gas');
  }
  if (const ['USOIL', 'UKOIL', 'XTI', 'XBR', 'WTI', 'BRENT', 'CRUDE'].any(s.startsWith) || s == 'OIL' || s == 'CL' || k.contains('ENERG')) {
    return const SymbolIconKind(SymbolIconType.energy, 'oil');
  }

  // Crypto: a known coin at the start (BTCUSD, ETHUSDT, XRPUSD ...).
  for (final len in const [5, 4, 3]) {
    if (s.length >= len && kCryptoLogos.contains(s.substring(0, len).toLowerCase())) {
      final base = s.substring(0, len);
      // "ETCUSD" is Ethereum Classic, but a 3-letter currency pair must not be taken for a coin (none overlap today).
      if (!kCurrencyFlag.containsKey(base)) return SymbolIconKind(SymbolIconType.crypto, base.toLowerCase());
    }
  }

  // Forex: two known currencies.
  if (s.length >= 6) {
    final a = kCurrencyFlag[s.substring(0, 3)], b = kCurrencyFlag[s.substring(3, 6)];
    if (a != null && b != null) return SymbolIconKind(SymbolIconType.pair, a, b);
  }

  // Indices.
  for (final (name, flag) in _kIndexFlags) {
    if (s.startsWith(name)) return SymbolIconKind(SymbolIconType.flag, flag);
  }

  final letters = s.replaceAll(RegExp(r'[^A-Z]'), '');
  return SymbolIconKind(SymbolIconType.letters, letters.isEmpty ? (s.isEmpty ? '?' : s) : letters);
}
