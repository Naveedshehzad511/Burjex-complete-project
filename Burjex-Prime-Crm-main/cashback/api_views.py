"""Client API: /api/v1/cashback/..."""

from __future__ import annotations

import uuid

from rest_framework.views import APIView

from api.permissions import IsAuthenticatedClient
from api.responses import error_response, success_response
from cashback import services


class CashbackSummaryAPIView(APIView):
    permission_classes = [IsAuthenticatedClient]

    def get(self, request):
        return success_response(services.summary(request.user), message="Cashback retrieved successfully.")


class CashbackHistoryAPIView(APIView):
    permission_classes = [IsAuthenticatedClient]

    def get(self, request):
        q = request.query_params

        def num(name, default):
            try:
                return int(q.get(name) or default)
            except (TypeError, ValueError):
                return default

        data = services.history(
            request.user,
            kind=(q.get("type") or "all").strip().lower(),
            login=(q.get("login") or "").strip(),
            days=max(num("days", 0), 0),
            page=max(num("page", 1), 1),
            size=min(max(num("size", 20), 1), 100),
        )
        return success_response(data, message="Cashback history retrieved successfully.")


class CashbackTransferAPIView(APIView):
    permission_classes = [IsAuthenticatedClient]

    def post(self, request):
        d = request.data
        dest = str(d.get("destination") or "").strip().lower()
        amount = services._dec(d.get("amount"), None)
        uid = str(d.get("request_uid") or "").strip()[:64] or uuid.uuid4().hex
        if amount is None:
            return error_response("Enter a valid amount.")
        try:
            if dest == "wallet":
                entry = services.transfer_to_wallet(request.user, amount, uid)
                where = "your wallet"
            elif dest == "account":
                entry = services.transfer_to_account(request.user, str(d.get("login") or ""), amount, uid)
                where = f"account #{entry.login}"
            else:
                return error_response("Choose where to transfer: wallet or account.")
        except services.CashbackError as exc:
            return error_response(str(exc))
        if entry.status == entry.Status.FAILED:
            return error_response("The trading account could not be credited. Nothing was moved.")
        return success_response(
            {"entry": services.entry_json(entry), "summary": services.summary(request.user)},
            message=f"{-entry.amount:.2f} USD moved to {where}.",
            status=201,
        )
