import 'package:flutter/foundation.dart';

/// App Store guideline 3.1.5(iii): the iPhone / iPad app must not offer or give access to cryptocurrency funding
/// (the Match2Pay gateway, crypto deposits, crypto payouts and the crypto wallet addresses they use) until the
/// provider's licences are on file with Apple. Bank transfer stays everywhere. Android and the website are unchanged.
///
/// This is a visibility rule on the app only: the server, its payment methods and every existing crypto record are
/// untouched. Tests switch it with `debugDefaultTargetPlatformOverride`.
///
/// To offer crypto on iPhone / iPad again, set [kHideCryptoFundingOnIos] to false (one line) and build the iOS app.
const bool kHideCryptoFundingOnIos = true;

bool get hideCryptoFunding => kHideCryptoFundingOnIos && !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// App Store guideline 3.2.2(viii): the iPhone / iPad app has no deposit or withdrawal at all - no Deposit / Withdraw
/// buttons or menu entries, no wallet or internal transfer, no IB payout, no payout bank details, and their routes lead
/// Home. Clients fund and withdraw on the website. Balances, pending withdrawals and history stay visible.
///
/// Built into the iOS app on purpose, never switched from the server: a feature that could be turned on after review
/// is a hidden feature (guideline 2.5.19). Android and the website are unchanged.
const bool kNoFundingOnIos = true;

bool get hideFunding => kNoFundingOnIos && !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// Internal transfers stay on the iPhone / iPad app (client's request, 2026-12-05): money moving between the client's
/// own balances - cashback, wallet, IB wallet and trading accounts - is not a deposit or a withdrawal. Deposit,
/// withdraw, the wallet page (it has Deposit / Withdraw) and IB payouts stay off ([hideFunding]).
const bool kInternalTransferOnIos = true;

/// Whether this app may move money between the client's own balances (everywhere but an iPhone without
/// [kInternalTransferOnIos]).
bool get allowInternalTransfer => !hideFunding || kInternalTransferOnIos;

/// Routes that move money in or out; on the iPhone / iPad app they lead Home ([hideFunding]).
const kFundingRoutes = {'/deposit', '/withdraw', '/wallet', '/ib/withdraw', if (!kInternalTransferOnIos) '/transfer'};

/// Pages that only report money moved in or out - the transactions list, the deposit / withdrawal / transfer reports
/// and the IB team's deposits / withdrawals. On the iPhone / iPad app they lead Home too, so no deposit or withdrawal
/// wording is left in the app ([hideFunding]).
const kFundingHistoryRoutes = {
  '/p/transactions',
  '/p/report-deposits',
  '/p/report-withdrawals',
  if (!kInternalTransferOnIos) '/p/report-transfers',
  '/ib/team-deposits',
  '/ib/team-withdrawals',
};

/// Where [location] leads instead on this platform: Home for a funding route on the iPhone / iPad app, else null.
String? fundingRedirect(String location) =>
    hideFunding && (kFundingRoutes.contains(location) || kFundingHistoryRoutes.contains(location)) ? '/home' : null;

/// A CRM report field about deposits, withdrawals, transfers or payouts (e.g. the summary's `total_deposits`): left
/// out of the reports on the iPhone / iPad app ([hideFunding]).
bool isFundingField(String key) => hideFunding && _fundingWords.hasMatch(key);

final _fundingWords = RegExp(r'deposit|withdraw|transfer|payout|wallet', caseSensitive: false);
