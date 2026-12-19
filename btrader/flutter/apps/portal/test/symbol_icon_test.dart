import 'package:burjex_portal/widgets/symbol_icon.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  SymbolIconKind k(String s, [String? klass]) => symbolIconKind(s, klass: klass);

  test('forex pairs get both flags, suffixes ignored', () {
    expect(k('EURUSD'), const SymbolIconKind(SymbolIconType.pair, 'eu', 'us'));
    expect(k('USDJPY.m'), const SymbolIconKind(SymbolIconType.pair, 'us', 'jp'));
    expect(k('usdcnh#'), const SymbolIconKind(SymbolIconType.pair, 'us', 'cn'));
    expect(k('GBPAUD_pro'), const SymbolIconKind(SymbolIconType.pair, 'gb', 'au'));
  });

  test('metals, energies, crypto, indices', () {
    expect(k('XAUUSD').type, SymbolIconType.metal);
    expect(k('XAGUSD').a, 'xag');
    expect(k('GOLD').a, 'xau');
    expect(k('USOIL'), const SymbolIconKind(SymbolIconType.energy, 'oil'));
    expect(k('XBRUSD').a, 'oil');
    expect(k('XNGUSD').a, 'gas');
    expect(k('BTCUSD'), const SymbolIconKind(SymbolIconType.crypto, 'btc'));
    expect(k('ETHUSDT').a, 'eth');
    expect(k('DOGEUSD').a, 'doge');
    expect(k('US30'), const SymbolIconKind(SymbolIconType.flag, 'us'));
    expect(k('NAS100.cash').a, 'us');
    expect(k('GER40').a, 'de');
    expect(k('UK100').a, 'gb');
    expect(k('JP225').a, 'jp');
  });

  test('anything else: its letters', () {
    expect(k('AAPL'), const SymbolIconKind(SymbolIconType.letters, 'AAPL'));
    expect(k('CLX').type, SymbolIconType.letters);
  });
}
