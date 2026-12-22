import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'crm/crm.dart';
import 'screens/report_screens.dart';
import 'screens/terminal_screen.dart';
import 'screens/account_pages.dart';
import 'screens/crm_pages.dart';
import 'screens/chart_settings_screen.dart';
import 'screens/charts_screen.dart';
import 'screens/content_screens.dart';
import 'screens/forgot_password_screen.dart';
import 'screens/deposit_screen.dart';
import 'screens/withdraw_screen.dart';
import 'screens/cashback_screen.dart';
import 'screens/kyc_screen.dart';
import 'screens/history_screen.dart';
import 'screens/home_screen.dart';
import 'screens/ib_screens.dart';
import 'screens/login_screen.dart';
import 'screens/markets_screen.dart';
import 'screens/new_order_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/register_screen.dart';
import 'screens/reset_password_screen.dart';
import 'screens/security_screens.dart';
import 'screens/support_screens.dart';
import 'security/app_lock.dart';
import 'screens/desktop_terminal_screen.dart';
import 'screens/trade_screen.dart';
import 'screens/verify_email_screen.dart';
import 'screens/verify_otp_screen.dart';
import 'shell.dart';
import 'state/crypto_policy.dart';
import 'state/start_route.dart';

const _authRoutes = {
  '/',
  '/login',
  '/register',
  '/forgot-password',
  '/reset-password',
  '/verify-email',
  '/verify-otp',
};

/// go_router with an auth redirect driven by the CRM session.
final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/',
    refreshListenable: _AuthListenable(ref),
    redirect: (context, state) {
      final auth = ref.read(crmSessionProvider);
      if (auth.loading) return null;
      final loc = state.matchedLocation;
      final onAuth = _authRoutes.contains(loc);
      if (!auth.authenticated) return onAuth ? null : '/login';
      if (loc == '/reset-password' || loc == '/verify-email') return null;
      // First sign-in on this phone: the optional PIN / Face Lock screen, once (Skip counts as answered).
      final lock = ref.read(appLockProvider);
      final needsSetup = !kIsWeb && !isDesktopApp && lock.loaded && !lock.promptDone;
      if (needsSetup) return loc == '/security-setup' ? null : '/security-setup';
      if (loc == '/security-setup') return startRouteFor(context);
      if (onAuth) return startRouteFor(context);
      // The Windows / Mac app is the trading terminal only (chart + Buy / Sell): no Home, Quotes, Trade, History,
      // deposits or withdrawals there - those stay in the phone app and on the web portal.
      if (isDesktopApp && loc != '/terminal') return '/terminal';
      return fundingRedirect(loc); // iPhone / iPad: no deposit or withdrawal
    },
    routes: [
      GoRoute(path: '/', builder: (_, __) => const OnboardingScreen()),
      GoRoute(path: '/login', builder: (_, __) => const LoginScreen()),
      GoRoute(
        path: '/register',
        builder: (_, state) => RegisterScreen(
          initialIbId: state.uri.queryParameters['ref'] ?? state.uri.queryParameters['ib'] ?? '',
        ),
      ),
      GoRoute(path: '/forgot-password', builder: (_, __) => const ForgotPasswordScreen()),
      GoRoute(
        path: '/verify-otp',
        builder: (_, state) => VerifyOtpScreen(email: state.uri.queryParameters['email'] ?? ''),
      ),
      GoRoute(
        path: '/reset-password',
        builder: (_, state) => ResetPasswordScreen(
          uid: state.uri.queryParameters['uid'] ?? '',
          token: state.uri.queryParameters['token'] ?? '',
        ),
      ),
      GoRoute(
        path: '/verify-email',
        builder: (_, state) => VerifyEmailScreen(token: state.uri.queryParameters['token'] ?? ''),
      ),
      // Full-screen pages (back arrow, no bottom bar).
      GoRoute(path: '/deposit', builder: (_, state) => DepositScreen(account: state.uri.queryParameters['account'], upiOrder: state.uri.queryParameters['spz'])),
      GoRoute(path: '/withdraw', builder: (_, state) => WithdrawScreen(source: state.uri.queryParameters['source'])),
      GoRoute(path: '/cashback', builder: (_, __) => const CashbackScreen()),
      GoRoute(path: '/cashback/history', builder: (_, __) => const CashbackHistoryScreen()),
      GoRoute(
        path: '/cashback/entry',
        builder: (_, state) => state.extra is CashbackEntry
            ? CashbackEntryScreen(entry: state.extra! as CashbackEntry)
            : const CashbackHistoryScreen(),
      ),
      GoRoute(path: '/open-account', builder: (_, state) => OpenAccountScreen(demo: state.uri.queryParameters['type'] == 'demo')),
      GoRoute(path: '/security-setup', builder: (_, __) => const SecuritySetupScreen()),
      GoRoute(path: '/chart-settings', builder: (_, __) => const ChartSettingsScreen()),
      GoRoute(path: '/profile', builder: (_, __) => const ProfileScreen()),
      GoRoute(path: '/kyc', builder: (_, __) => const KycScreen()),
      GoRoute(path: '/wallet', builder: (_, __) => const WalletScreen()),
      GoRoute(path: '/transfer', builder: (_, __) => const InternalTransferScreen()),
      // IB Programme: purpose-built pages (dashboard cards, level progress, tree,
      // clients table, commission ledger, withdraw form) — NOT the generic
      // label/value dump `/p/:key` falls back to for every other CRM page.
      GoRoute(path: '/ib/dashboard', builder: (_, __) => const IbDashboardScreen()),
      GoRoute(path: '/ib/progress', builder: (_, __) => const IbProgressScreen()),
      GoRoute(path: '/ib/apply', builder: (_, __) => const IbApplyScreen()),
      GoRoute(path: '/ib/clients', builder: (_, __) => const IbClientsScreen()),
      GoRoute(path: '/ib/commission', builder: (_, __) => const IbCommissionScreen()),
      GoRoute(path: '/ib/tree', builder: (_, __) => const IbTreeScreen()),
      GoRoute(path: '/ib/withdraw', builder: (_, __) => const IbWithdrawScreen()),
      GoRoute(path: '/ib/team-deposits', builder: (_, __) => const IbTeamReportScreen(kind: 'deposits')),
      GoRoute(path: '/ib/team-withdrawals', builder: (_, __) => const IbTeamReportScreen(kind: 'withdrawals')),
      GoRoute(path: '/legal', builder: (_, __) => const LegalAgreementsScreen()),
      GoRoute(path: '/trading-platform', builder: (_, __) => const TradingPlatformScreen()),
      GoRoute(path: '/desktop-terminal', builder: (_, __) => const DesktopTerminalScreen()),
      GoRoute(path: '/support', builder: (_, __) => const SupportScreen()),
      GoRoute(path: '/support/new', builder: (_, __) => const NewTicketScreen()),
      GoRoute(path: '/support/chat', builder: (_, __) => const SupportChatScreen()),
      GoRoute(path: '/support/tickets/:number', builder: (_, state) => TicketDetailScreen(number: state.pathParameters['number'] ?? '')),
      // My Data reports have their own screens; every other /p/:key page is the generic CRM one.
      GoRoute(path: '/p/report-deposits', builder: (_, __) => const FundingReportScreen(kind: 'deposits')),
      GoRoute(path: '/p/report-withdrawals', builder: (_, __) => const FundingReportScreen(kind: 'withdrawals')),
      GoRoute(path: '/p/report-deals', builder: (_, __) => const DealReportScreen()),
      GoRoute(path: '/p/report-summary', builder: (_, __) => const SummaryReportScreen()),
      GoRoute(path: '/p/:key', builder: (_, state) => CrmDataScreen(pageKey: state.pathParameters['key'] ?? '')),
      GoRoute(path: '/soon/:title', builder: (_, state) => ComingSoonScreen(title: state.pathParameters['title'] ?? '')),
      ShellRoute(
        builder: (context, state, child) => PortalShell(state: state, child: child),
        routes: [
          GoRoute(path: '/home', builder: (_, __) => const HomeScreen()),
          GoRoute(path: '/quotes', builder: (_, __) => const MarketsScreen()),
          GoRoute(
            path: '/chart',
            builder: (_, state) => ChartsScreen(symbol: state.uri.queryParameters['symbol']),
          ),
          GoRoute(
            path: '/trade',
            builder: (_, state) => TradeScreen(symbol: state.uri.queryParameters['symbol']),
          ),
          GoRoute(
            path: '/new-order',
            builder: (_, state) => NewOrderScreen(symbol: state.uri.queryParameters['symbol']),
          ),
          GoRoute(path: '/history', builder: (_, __) => const HistoryScreen()),
          GoRoute(path: '/terminal', builder: (_, __) => const TerminalScreen()),
        ],
      ),
    ],
  );
});

class _AuthListenable extends ChangeNotifier {
  _AuthListenable(Ref ref) {
    ref.listen(crmSessionProvider, (_, __) => notifyListeners());
    ref.listen(appLockProvider.select((s) => (s.loaded, s.promptDone)), (_, __) => notifyListeners());
  }
}
