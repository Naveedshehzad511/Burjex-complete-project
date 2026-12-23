"""Emails to the company's own staff mailbox: the daily report and new money requests.

* Daily report, every morning (Pakistan time, see settings): the top IBs by commission earned and the top real
  clients by closed-trade P/L over the last 24 hours, with the overall totals.
* An alert when a client sends a withdrawal request, or a deposit that waits for approval (PENDING).

Recipients are the addresses in the CRM_STAFF_REPORT_EMAILS setting (comma separated). With none set nothing is sent.

Read-only: this only reads the CRM tables and B-Trader's deal history (the existing GET /crm/accounts/<login>/deals
endpoint) and sends email. It never changes a balance, a transaction or a trade, and a failure here is only logged,
so it can never block or undo a deposit or a withdrawal.
"""

from __future__ import annotations

import html
import logging
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from decimal import Decimal
from zoneinfo import ZoneInfo

from django.conf import settings
from django.db.models import Count, Sum
from django.utils import timezone

logger = logging.getLogger(__name__)

PKT = ZoneInfo("Asia/Karachi")
TOP_N = 15
_ZERO = Decimal("0")
_CENT = Decimal("0.01")

# Deal types that are a trade closing (B-Trader's DealType); their profit + swap + commission is the client's P/L.
CLOSE_DEAL_TYPES = {"CLOSE", "PARTIAL_CLOSE"}


def recipients() -> list[str]:
    raw = getattr(settings, "CRM_STAFF_REPORT_EMAILS", "") or ""
    if isinstance(raw, (list, tuple)):
        raw = ",".join(raw)
    return [e.strip() for e in str(raw).replace(";", ",").split(",") if e.strip()]


def _send(subject: str, body_html: str, event_key: str) -> int:
    """Send one HTML email to every staff recipient; returns how many went out."""
    from admin_panel.email_service import send_dynamic_email

    sent = 0
    for to in recipients():
        try:
            ok, err = send_dynamic_email(to, subject, body_html, event_key=event_key, html=True)
        except Exception as exc:  # noqa: BLE001 - a mail problem must never reach the caller
            ok, err = False, str(exc)
        if ok:
            sent += 1
        else:
            logger.warning("Staff email %s to %s failed: %s", event_key, to, err)
    return sent


def _d(v) -> Decimal:
    try:
        return Decimal(str(v if v is not None else 0))
    except Exception:  # noqa: BLE001
        return _ZERO


def _money(v: Decimal, currency: str = "USD") -> str:
    v = _d(v).quantize(_CENT)
    sign = "-" if v < 0 else ""
    return f"{sign}{abs(v):,.2f} {currency}"


def _pkt(dt: datetime) -> str:
    return timezone.localtime(dt, PKT).strftime("%d %b %Y, %I:%M %p PKT")


def _e(s) -> str:
    return html.escape(str(s or ""))


# ── Daily report: data ───────────────────────────────────────────────────────────────────────────


@dataclass
class IbRow:
    name: str
    email: str
    commission: Decimal
    trades: int
    lots: Decimal


@dataclass
class ClientRow:
    name: str
    email: str
    logins: list[str] = field(default_factory=list)
    trades: int = 0
    profit: Decimal = _ZERO  # sum of the winning trades
    loss: Decimal = _ZERO  # sum of the losing trades (negative)

    @property
    def net(self) -> Decimal:
        return self.profit + self.loss


@dataclass
class DailyReport:
    start: datetime
    end: datetime
    ibs: list[IbRow]
    ib_total: Decimal
    ib_count: int
    clients: list[ClientRow]  # top N in profit (net P/L above zero)
    losers: list[ClientRow]  # top N in loss (net P/L below zero)
    total_profit: Decimal
    total_loss: Decimal
    total_trades: int
    traders: int
    accounts_checked: int
    accounts_failed: list[str]

    @property
    def total_net(self) -> Decimal:
        return self.total_profit + self.total_loss


def top_ibs(start: datetime, end: datetime, limit: int = TOP_N) -> tuple[list[IbRow], Decimal, int]:
    """IB commission earned in [start, end): B-Trader and MT5 rebates, per IB, highest first."""
    from accounts.models import User
    from ib.models import ProcessedBTraderDeal, ProcessedMT5Deal

    per: dict[int, dict] = {}
    for qs in (
        ProcessedBTraderDeal.objects.filter(created_at__gte=start, created_at__lt=end),
        ProcessedMT5Deal.objects.filter(created_at__gte=start, created_at__lt=end),
    ):
        for r in qs.values("ib_user_id").annotate(amount=Sum("rebate_amount"), n=Count("id"), lots=Sum("volume_lots")):
            row = per.setdefault(r["ib_user_id"], {"amount": _ZERO, "n": 0, "lots": _ZERO})
            row["amount"] += _d(r["amount"])
            row["n"] += r["n"] or 0
            row["lots"] += _d(r["lots"])
    total = sum((v["amount"] for v in per.values()), _ZERO)
    users = {u.id: u for u in User.objects.filter(id__in=per.keys())}
    rows = [
        IbRow(
            name=users[uid].display_name() if uid in users else f"User #{uid}",
            email=getattr(users.get(uid), "email", "") or "",
            commission=v["amount"],
            trades=v["n"],
            lots=v["lots"],
        )
        for uid, v in per.items()
    ]
    rows.sort(key=lambda r: r.commission, reverse=True)
    return rows[:limit], total, len(rows)


def _real_btrader_accounts():
    """Active, real (not demo) B-Trader accounts with their owners."""
    from django.db.models import Q

    from accounts.models import MT5Account

    return (
        MT5Account.objects.select_related("user")
        .filter(status=MT5Account.Status.ACTIVE)
        .exclude(account_type=MT5Account.AccountType.DEMO)
        .filter(Q(group__platform="BTRADER") | Q(server__icontains="btrader") | Q(account_label__icontains="btrader"))
    )


def _utc_iso(dt: datetime) -> str:
    return dt.astimezone(ZoneInfo("UTC")).strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


def _fetch_deals(client, login: str, start: datetime, end: datetime) -> list[dict]:
    from urllib.parse import quote, urlencode

    query = urlencode({"from": _utc_iso(start), "to": _utc_iso(end)})
    data = client.request("GET", f"/crm/accounts/{quote(login, safe='')}/deals?{query}")
    if isinstance(data, dict):
        data = data.get("deals") or data.get("items") or []
    return data if isinstance(data, list) else []


def client_pnl(start: datetime, end: datetime, *, fetch=None) -> tuple[dict[int, ClientRow], int, list[str]]:
    """Closed-trade P/L per client (all their real accounts) in [start, end), from B-Trader's deal history.

    Returns (rows by user id, accounts checked, logins that could not be read)."""
    if fetch is None:
        from btrader_integration.services import _client_from_settings

        api = _client_from_settings()
        fetch = lambda login: _fetch_deals(api, login, start, end)  # noqa: E731

    rows: dict[int, ClientRow] = {}
    failed: list[str] = []
    checked = 0
    for acct in _real_btrader_accounts().iterator():
        login = str(acct.login_id)
        checked += 1
        try:
            deals = fetch(login)
        except Exception as exc:  # noqa: BLE001 - one account must not stop the report
            logger.warning("Daily report: deals for %s not read: %s", login, exc)
            failed.append(login)
            continue
        for d in deals:
            if not isinstance(d, dict) or str(d.get("type") or "").upper() not in CLOSE_DEAL_TYPES:
                continue
            pnl = _d(d.get("profit")) + _d(d.get("swap")) + _d(d.get("commission"))
            user = acct.user
            row = rows.get(acct.user_id)
            if row is None:
                row = rows[acct.user_id] = ClientRow(name=user.display_name() if user else login, email=getattr(user, "email", "") or "")
            if login not in row.logins:
                row.logins.append(login)
            row.trades += 1
            if pnl >= 0:
                row.profit += pnl
            else:
                row.loss += pnl
    return rows, checked, failed


def build_daily_report(end: datetime | None = None, *, fetch=None) -> DailyReport:
    end = end or timezone.now()
    start = end - timedelta(hours=24)
    ibs, ib_total, ib_count = top_ibs(start, end)
    rows, checked, failed = client_pnl(start, end, fetch=fetch)
    ranked = sorted(rows.values(), key=lambda r: r.net, reverse=True)
    return DailyReport(
        start=start,
        end=end,
        ibs=ibs,
        ib_total=ib_total,
        ib_count=ib_count,
        clients=[r for r in ranked if r.net > 0][:TOP_N],
        losers=[r for r in reversed(ranked) if r.net < 0][:TOP_N],
        total_profit=sum((r.profit for r in rows.values()), _ZERO),
        total_loss=sum((r.loss for r in rows.values()), _ZERO),
        total_trades=sum(r.trades for r in rows.values()),
        traders=len(rows),
        accounts_checked=checked,
        accounts_failed=failed,
    )


# ── Daily report: email ──────────────────────────────────────────────────────────────────────────

_GREEN, _RED, _INK, _GREY = "#0B7A4B", "#D92D20", "#111827", "#6B7280"
_TABLE = "width:100%;border-collapse:collapse;font-size:13px;margin:6px 0 18px"
_TH = f"text-align:left;padding:7px 8px;background:#F3F4F6;color:{_GREY};font-weight:600;border-bottom:1px solid #E5E7EB"
_TD = "padding:7px 8px;border-bottom:1px solid #F0F1F3;vertical-align:top"


def _pl(v: Decimal) -> str:
    v = _d(v)
    color = _GREEN if v > 0 else (_RED if v < 0 else _INK)
    sign = "+" if v > 0 else ""
    return f'<span style="color:{color};font-weight:600">{sign}{_money(v)}</span>'


def _th(*cols: str, right: set[int] = frozenset()) -> str:
    return "<tr>" + "".join(f'<th style="{_TH}{";text-align:right" if i in right else ""}">{c}</th>' for i, c in enumerate(cols)) + "</tr>"


def _td(v: str, right: bool = False) -> str:
    return f'<td style="{_TD}{";text-align:right;white-space:nowrap" if right else ""}">{v}</td>'


def _who(name: str, email: str) -> str:
    return f'<b>{_e(name)}</b><br><span style="color:{_GREY};font-size:12px">{_e(email)}</span>'


def _client_table(rows: list[ClientRow]) -> str:
    out = [f'<table style="{_TABLE}">', _th("#", "Client", "Account", "Trades", "Profit", "Loss", "Net P/L", right={3, 4, 5, 6})]
    for i, r in enumerate(rows, 1):
        out.append(
            "<tr>"
            + _td(str(i))
            + _td(_who(r.name, r.email))
            + _td(_e(", ".join(r.logins)))
            + _td(str(r.trades), True)
            + _td(_pl(r.profit), True)
            + _td(_pl(r.loss), True)
            + _td(_pl(r.net), True)
            + "</tr>"
        )
    out.append("</table>")
    return "".join(out)


def render_daily_report(r: DailyReport) -> tuple[str, str]:
    day = timezone.localtime(r.end, PKT).strftime("%d %b %Y")
    subject = f"Burjex Prime daily report - {day}"
    p = [
        f'<div style="font-family:Arial,Helvetica,sans-serif;color:{_INK};max-width:860px">',
        '<h2 style="margin:0 0 4px">Daily report</h2>',
        f'<div style="color:{_GREY};font-size:13px;margin-bottom:16px">{_e(_pkt(r.start))} &ndash; {_e(_pkt(r.end))} (last 24 hours). Real accounts only.</div>',
        # Summary
        f'<table style="{_TABLE}">',
        _th("Overall (all real clients)", "", right={1}),
        "<tr>" + _td("Net client P/L") + _td(_pl(r.total_net), True) + "</tr>",
        "<tr>" + _td("Total profit (winning trades)") + _td(_pl(r.total_profit), True) + "</tr>",
        "<tr>" + _td("Total loss (losing trades)") + _td(_pl(r.total_loss), True) + "</tr>",
        "<tr>" + _td("Closed trades / clients who traded") + _td(f"{r.total_trades} / {r.traders}", True) + "</tr>",
        "<tr>" + _td("IB commission earned / IBs paid") + _td(f"{_money(r.ib_total)} / {r.ib_count}", True) + "</tr>",
        "</table>",
        f'<h3 style="margin:18px 0 0">Top {TOP_N} IBs by commission</h3>',
    ]
    if r.ibs:
        p += [f'<table style="{_TABLE}">', _th("#", "IB", "Trades", "Lots", "Commission", right={2, 3, 4})]
        for i, b in enumerate(r.ibs, 1):
            p.append(
                "<tr>" + _td(str(i)) + _td(_who(b.name, b.email)) + _td(str(b.trades), True) + _td(f"{b.lots.normalize():f}", True) + _td(_pl(b.commission), True) + "</tr>"
            )
        p.append("</table>")
    else:
        p.append(f'<p style="color:{_GREY}">No IB commission in this period.</p>')
    p.append(f'<h3 style="margin:18px 0 0">Top {TOP_N} clients by profit</h3>')
    p.append(_client_table(r.clients) if r.clients else f'<p style="color:{_GREY}">No client closed the period in profit.</p>')
    if r.losers:
        p.append(f'<h3 style="margin:18px 0 0">Top {TOP_N} losing clients</h3>')
        p.append(_client_table(r.losers))
    p.append(
        f'<p style="color:{_GREY};font-size:12px">P/L = profit + swap + commission of the trades closed in the period (B-Trader real accounts). '
        f"{r.accounts_checked} accounts checked.</p>"
    )
    if r.accounts_failed:
        shown = ", ".join(r.accounts_failed[:30]) + (" ..." if len(r.accounts_failed) > 30 else "")
        p.append(f'<p style="color:{_RED};font-size:12px">History could not be read for {len(r.accounts_failed)} account(s): {_e(shown)}. Their trades are not in the totals above.</p>')
    p.append("</div>")
    return subject, "".join(p)


def send_daily_report(end: datetime | None = None, *, force: bool = False) -> dict:
    """Build and send the daily report, once per Pakistan day (a second run the same day is skipped unless forced)."""
    from admin_panel.models import EmailLog

    if not recipients():
        logger.info("Daily report: CRM_STAFF_REPORT_EMAILS not set; nothing sent")
        return {"sent": 0, "reason": "no_recipients"}
    end = end or timezone.now()
    key = "staff_daily_report:" + timezone.localtime(end, PKT).strftime("%Y-%m-%d")
    if not force and EmailLog.objects.filter(event_key=key, status=EmailLog.Status.SENT).exists():
        return {"sent": 0, "reason": "already_sent"}
    report = build_daily_report(end)
    subject, body = render_daily_report(report)
    return {"sent": _send(subject, body, key), "clients": report.traders, "ibs": report.ib_count}


# ── New money requests ───────────────────────────────────────────────────────────────────────────


def _request_kind(tx) -> str | None:
    """'Withdrawal' / 'Deposit' for a new request the staff should hear about, else None."""
    from transactions.models import Transaction

    T, S = Transaction.TxType, Transaction.Status
    if getattr(tx, "is_demo_ledger", False) or tx.status != S.PENDING:
        return None
    if tx.tx_type in (T.CLIENT_WITHDRAW, T.WALLET_WITHDRAW, T.PENDING_WITHDRAW):
        return "Withdrawal"
    if tx.tx_type in (T.IB_WITHDRAW, T.PENDING_IB_WITHDRAW):
        return "IB withdrawal"
    if tx.tx_type in (T.CLIENT_DEPOSIT, T.WALLET_DEPOSIT, T.PENDING_DEPOSIT):
        return "Deposit"
    return None


def render_request_alert(tx, kind: str) -> tuple[str, str]:
    user = tx.actor
    name = user.display_name() if user else ""
    amount = _money(tx.amount, tx.currency or "USD")
    subject = f"New {kind.lower()} request - {amount} - {name}"
    acct = getattr(getattr(tx, "trading_account", None), "mt5_account", None)
    source = f"Trading account {acct.login_id}" if acct else ""
    gateway = getattr(getattr(tx, "payment_gateway", None), "name", "") or ""
    rows = [
        ("Type", f"{kind} ({tx.get_tx_type_display()})"),
        ("Amount", amount),
        ("Status", "Pending approval"),
        ("Client", name),
        ("Email", getattr(user, "email", "") or ""),
        ("From", source),
        ("Method", gateway),
        ("Reference", tx.reference or ""),
        ("Time", _pkt(tx.created_at)),
    ]
    color = _RED if "ithdraw" in kind else _GREEN
    body = (
        f'<div style="font-family:Arial,Helvetica,sans-serif;color:{_INK};max-width:560px">'
        f'<h2 style="margin:0 0 12px;color:{color}">New {_e(kind.lower())} request</h2>'
        f'<table style="{_TABLE}">'
        + "".join("<tr>" + _td(f'<span style="color:{_GREY}">{_e(k)}</span>') + _td(f"<b>{_e(v)}</b>") + "</tr>" for k, v in rows if v)
        + "</table>"
        f'<p style="color:{_GREY};font-size:12px">Review and approve or reject it in the CRM admin panel.</p></div>'
    )
    return subject, body


def send_request_alert(tx_id: int) -> int:
    from transactions.models import Transaction

    if not recipients():
        return 0
    tx = Transaction.objects.select_related("actor", "trading_account__mt5_account", "payment_gateway").filter(id=tx_id).first()
    if tx is None:
        return 0
    kind = _request_kind(tx)
    if kind is None:
        return 0
    subject, body = render_request_alert(tx, kind)
    return _send(subject, body, f"staff_request_alert:{tx.id}")


# ── New KYC documents ────────────────────────────────────────────────────────────────────────────

KYC_KINDS = {"KYCIdentity": "Identity document", "KYCAddress": "Proof of address"}


def render_kyc_alert(record) -> tuple[str, str]:
    user = record.user
    name = user.display_name() if user else ""
    kind = KYC_KINDS.get(type(record).__name__, "KYC document")
    subject = f"New KYC pending - {kind} - {name}"
    rows = [
        ("Document", f"{kind} ({getattr(record, 'document_type', '') or '-'})"),
        ("Status", "Pending review"),
        ("Client", name),
        ("Email", getattr(user, "email", "") or ""),
        ("Phone", getattr(user, "phone", "") or ""),
        ("Time", _pkt(timezone.now())),
    ]
    body = (
        f'<div style="font-family:Arial,Helvetica,sans-serif;color:{_INK};max-width:560px">'
        f'<h2 style="margin:0 0 12px;color:#B45309">New KYC waiting for review</h2>'
        f'<table style="{_TABLE}">'
        + "".join("<tr>" + _td(f'<span style="color:{_GREY}">{_e(k)}</span>') + _td(f"<b>{_e(v)}</b>") + "</tr>" for k, v in rows if v)
        + "</table>"
        f'<p style="color:{_GREY};font-size:12px">Review and approve or reject it in the CRM admin panel (KYC).</p></div>'
    )
    return subject, body


def send_kyc_alert(model_name: str, pk: int) -> int:
    from accounts.models import KYCAddress, KYCIdentity

    if not recipients():
        return 0
    model = {"KYCIdentity": KYCIdentity, "KYCAddress": KYCAddress}.get(model_name)
    record = model.objects.select_related("user").filter(pk=pk).first() if model else None
    if record is None or record.status != model.Status.PENDING:
        return 0
    subject, body = render_kyc_alert(record)
    return _send(subject, body, f"staff_kyc_alert:{model_name}:{pk}")
