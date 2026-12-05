"""CRM admin: Cashback settings, rules and history."""

from __future__ import annotations

import logging
from datetime import timedelta
from decimal import Decimal, InvalidOperation

from django.contrib import messages
from django.contrib.auth.decorators import login_required
from django.core.paginator import Paginator
from django.db.models import Q, Sum
from django.http import JsonResponse
from django.shortcuts import get_object_or_404, redirect, render
from django.utils import timezone
from django.views.decorators.http import require_http_methods

from accounts.models import User
from accounts.permissions import role_required
from cashback import services
from cashback.models import CashbackLedger, CashbackRule, CashbackSettings

logger = logging.getLogger(__name__)

ADMIN = [User.Roles.ADMIN]
STAFF = [User.Roles.ADMIN, User.Roles.BANKER]


def _btrader_groups() -> tuple[bool, list[str]]:
    from btrader_integration.services import fetch_btrader_groups

    try:
        return fetch_btrader_groups()
    except Exception:
        logger.exception("Cashback: group list failed")
        return False, []


@login_required
@role_required(ADMIN)
@require_http_methods(["GET", "POST"])
def cashback_settings(request):
    obj = CashbackSettings.get_solo()
    if request.method == "POST":
        try:
            min_transfer = Decimal((request.POST.get("min_transfer") or "1").strip())
            hold_minutes = Decimal((request.POST.get("min_hold_minutes") or "1").strip())
        except InvalidOperation:
            messages.error(request, "Enter numbers for the minimum transfer and the hold time.")
            return redirect("admin-cashback-settings")
        if min_transfer < 0 or hold_minutes < 0:
            messages.error(request, "Values cannot be negative.")
            return redirect("admin-cashback-settings")
        obj.enabled = request.POST.get("enabled") == "on"
        obj.min_transfer = min_transfer.quantize(Decimal("0.01"))
        obj.min_hold_seconds = int(hold_minutes * 60)
        obj.updated_by = request.user
        obj.save()
        messages.success(request, f"Cashback settings saved. Cashback is {'ON' if obj.enabled else 'OFF'}.")
        return redirect("admin-cashback-settings")
    return render(
        request,
        "admin_panel/cashback/settings.html",
        {"title": "Cashback Settings", "obj": obj, "hold_minutes": Decimal(obj.min_hold_seconds) / 60, "rules": CashbackRule.objects.filter(is_active=True).count()},
    )


def _group_symbols(group: str) -> dict:
    """The group's symbols with an estimate of what one lot pays (at the Min spread), for the rule form."""
    from btrader_integration.services import _client_from_settings

    data = _client_from_settings().list_group_symbols(group)
    g_type = str(data.get("commissionType") or "NONE").upper()
    g_value = float(data.get("commissionValue") or 0)
    out = []
    for s in data.get("symbols") or []:
        method = str(s.get("pricingMethod") or "SPREAD_ONLY").upper()
        digits = int(s.get("digits") or 5)
        contract = float(s.get("contractSize") or 0)
        point = 10 ** (-digits)
        usd = str(s.get("quoteCurrency") or "USD").upper() == "USD"
        lo, hi = int(s.get("minSpreadPoints") or 0), int(s.get("maxSpreadPoints") or 0)
        no_spread = method == "COMMISSION_ONLY"
        spread_min = None if no_spread or not usd else round(lo * point * contract, 2)
        spread_max = None if no_spread or not usd or not hi else round(hi * point * contract, 2)
        c_type = str(s.get("commissionType") or "NONE").upper()
        c_value = float(s.get("commissionValue") or 0)
        if method == "SPREAD_ONLY":
            c_type, c_value = "NONE", 0.0
        elif c_type == "NONE":
            c_type, c_value = g_type, g_value
        commission = {"PER_LOT": c_value, "ROUND_TURN": c_value, "PER_SIDE": c_value * 2}.get(c_type, 0.0 if c_type == "NONE" else None)
        charges = "Commission" if no_spread else ("Spread + commission" if commission else "Spread")
        out.append(
            {
                "symbol": s.get("symbol"),
                "method": method,
                "charges": charges,
                "min_points": 0 if no_spread else lo,
                "max_points": 0 if no_spread else hi,
                "spread_min": 0.0 if no_spread else spread_min,
                "spread_max": 0.0 if no_spread else spread_max,
                "commission": commission,
                "quote": s.get("quoteCurrency"),
            }
        )
    return {"group": data.get("group") or group, "symbols": out}


@login_required
@role_required(ADMIN)
def cashback_group_symbols(request):
    group = (request.GET.get("group") or "").strip()
    if not group:
        return JsonResponse({"ok": False, "error": "Choose a group."}, status=400)
    try:
        return JsonResponse({"ok": True, **_group_symbols(group)})
    except Exception as exc:
        logger.warning("Cashback: group symbols failed for %s: %s", group, exc)
        return JsonResponse({"ok": False, "error": "B-Trader did not answer. Try again in a moment."}, status=502)


@login_required
@role_required(ADMIN)
@require_http_methods(["GET", "POST"])
def cashback_rules(request):
    edit = None
    if request.GET.get("edit"):
        edit = get_object_or_404(CashbackRule, pk=request.GET["edit"])
    if request.method == "POST":
        action = request.POST.get("action") or "save"
        if action in ("pause", "resume", "delete"):
            rule = get_object_or_404(CashbackRule, pk=request.POST.get("rule_id"))
            if action == "delete":
                if rule.entries.exists():
                    rule.is_active = False
                    rule.updated_by = request.user
                    rule.save(update_fields=["is_active", "updated_by", "updated_at"])
                    messages.success(request, "The rule has history, so it was paused instead of deleted.")
                else:
                    rule.delete()
                    messages.success(request, "Rule deleted.")
            else:
                rule.is_active = action == "resume"
                rule.updated_by = request.user
                rule.save(update_fields=["is_active", "updated_by", "updated_at"])
                messages.success(request, f"Rule {'resumed' if rule.is_active else 'paused'}.")
            return redirect("admin-cashback-rules")

        group = (request.POST.get("group_name") or "").strip()
        all_symbols = request.POST.get("symbols_mode") != "choose"
        symbols = sorted({s.strip() for s in request.POST.getlist("symbols") if s.strip()})
        try:
            percent = Decimal((request.POST.get("percent") or "").strip())
        except InvalidOperation:
            percent = Decimal("-1")
        error = None
        if not group:
            error = "Choose an account group."
        elif not all_symbols and not symbols:
            error = "Choose at least one symbol, or All symbols."
        elif percent <= 0 or percent > 100:
            error = "The cashback percentage must be more than 0 and at most 100."
        if error:
            messages.error(request, error)
            return redirect(f"{request.path}?edit={request.POST['rule_id']}" if request.POST.get("rule_id") else request.path)
        # A new rule posts an empty rule_id: filtering the numeric id on "" raised (Server Error 500 on Save).
        rule_id = (request.POST.get("rule_id") or "").strip()
        rule = (CashbackRule.objects.filter(pk=int(rule_id)).first() if rule_id.isdigit() else None) or CashbackRule()
        rule.group_name = group
        rule.all_symbols = all_symbols
        rule.symbols = [] if all_symbols else symbols
        rule.percent = percent
        rule.is_active = request.POST.get("is_active", "on") == "on"
        rule.updated_by = request.user
        rule.save()
        messages.success(request, "Rule published. It applies to trades closed from now on.")
        return redirect("admin-cashback-rules")

    connected, groups = _btrader_groups()
    rules = list(CashbackRule.objects.all().order_by("group_name", "all_symbols", "-updated_at"))
    # "Cost used" per rule: what the group's symbols (or the rule's own symbols) charge, read live from B-Trader.
    charges_by_group: dict[str, dict[str, str]] = {}
    for g in {r.group_name for r in rules}:
        try:
            charges_by_group[g.lower()] = {str(x["symbol"]).upper(): x["charges"] for x in _group_symbols(g)["symbols"]}
        except Exception:
            charges_by_group[g.lower()] = {}
    for r in rules:
        sym_charges = charges_by_group.get(r.group_name.lower(), {})
        picked = sym_charges.values() if r.all_symbols else [sym_charges.get(str(x).upper()) for x in r.symbols or []]
        kinds = sorted({k for k in picked if k})
        r.cost_used = kinds[0] if len(kinds) == 1 else ("Mixed" if kinds else "")
    return render(
        request,
        "admin_panel/cashback/rules.html",
        {
            "title": "Cashback Rules",
            "rules": rules,
            "groups": groups,
            "connected": connected,
            "edit": edit,
            "show_form": bool(edit or request.GET.get("new") or not rules),
            "enabled": CashbackSettings.get_solo().enabled,
        },
    )


@login_required
@role_required(STAFF)
def cashback_history(request):
    qs = CashbackLedger.objects.select_related("user", "rule", "transaction").all()
    q = (request.GET.get("q") or "").strip()
    kind = (request.GET.get("kind") or "").strip()
    group = (request.GET.get("group") or "").strip()
    status = (request.GET.get("status") or "").strip()
    date_from = (request.GET.get("from") or "").strip()
    date_to = (request.GET.get("to") or "").strip()
    if q:
        qs = qs.filter(
            Q(user__email__icontains=q)
            | Q(user__first_name__icontains=q)
            | Q(user__last_name__icontains=q)
            | Q(login__icontains=q)
            | Q(position_id__icontains=q)
            | Q(deal_id__icontains=q)
            | Q(reference__icontains=q)
        )
    if kind in CashbackLedger.Kind.values:
        qs = qs.filter(kind=kind)
    if status in CashbackLedger.Status.values:
        qs = qs.filter(status=status)
    if group:
        qs = qs.filter(group_name__iexact=group)
    if date_from:
        qs = qs.filter(created_at__date__gte=date_from)
    if date_to:
        qs = qs.filter(created_at__date__lte=date_to)

    now = timezone.localtime()
    earned = CashbackLedger.objects.filter(kind=CashbackLedger.Kind.EARN, status=CashbackLedger.Status.COMPLETED)
    total = lambda x: x.aggregate(s=Sum("amount"))["s"] or Decimal("0")  # noqa: E731
    counted = services._counted(CashbackLedger.objects.all())
    kpis = {
        "today": total(earned.filter(created_at__date=now.date())),
        "month": total(earned.filter(created_at__gte=now.replace(day=1, hour=0, minute=0, second=0, microsecond=0))),
        "available": max(total(counted), Decimal("0")),
        "pending_withdraw": -total(
            CashbackLedger.objects.filter(kind=CashbackLedger.Kind.WITHDRAW, status=CashbackLedger.Status.PENDING)
        ),
    }
    page = Paginator(qs.order_by("-created_at", "-id"), 50).get_page(request.GET.get("page"))
    groups = sorted({g for g in CashbackLedger.objects.exclude(group_name="").values_list("group_name", flat=True).distinct()})
    params = request.GET.copy()
    params.pop("page", None)
    return render(
        request,
        "admin_panel/cashback/history.html",
        {
            "title": "Cashback History",
            "page": page,
            "kpis": kpis,
            "kinds": CashbackLedger.Kind.choices,
            "statuses": CashbackLedger.Status.choices,
            "groups": groups,
            "f": {"q": q, "kind": kind, "group": group, "status": status, "from": date_from, "to": date_to},
            "query": params.urlencode(),
            "week_ago": (now - timedelta(days=7)).date(),
        },
    )
