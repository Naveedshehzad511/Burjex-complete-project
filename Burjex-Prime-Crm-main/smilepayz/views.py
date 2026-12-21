"""HTTP entry points: the SmilePayz callback (server to server) and the client portal API."""

from __future__ import annotations

import logging

from django.http import HttpResponse
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_POST
from rest_framework.parsers import JSONParser
from rest_framework.views import APIView

from api.permissions import IsAuthenticatedClient
from api.responses import error_response, success_response

from . import services
from .models import SmilePayzDeposit

logger = logging.getLogger(__name__)

MAX_CALLBACK_BYTES = 64 * 1024


@csrf_exempt
@require_POST
def smilepayz_callback(request):
    """SmilePayz posts the order's result here. The answer is plain text: "SUCCESS" stops their retries."""
    from enterprise.audit import get_client_ip

    raw = request.body[: MAX_CALLBACK_BYTES + 1]
    if len(raw) > MAX_CALLBACK_BYTES:
        return HttpResponse("INVALID_BODY", status=413, content_type="text/plain")
    try:
        res = services.handle_callback(
            raw_body=raw,
            timestamp=request.headers.get("X-TIMESTAMP", ""),
            signature=request.headers.get("X-SIGNATURE", ""),
            remote_ip=get_client_ip(request) or "",
        )
    except Exception:
        logger.exception("SmilePayz callback crashed")
        return HttpResponse("RETRY", status=500, content_type="text/plain")
    return HttpResponse(res.body, status=res.http_status, content_type="text/plain")


def serialize_deposit(dep: SmilePayzDeposit) -> dict:
    return {
        "order_no": dep.order_no,
        "status": dep.status,
        "status_label": dep.get_status_display(),
        "requested_amount_inr": str(dep.requested_amount_inr),
        "credited_amount_inr": None if dep.credited_amount_inr is None else str(dep.credited_amount_inr),
        "credited_amount_usd": None if dep.credited_amount_usd is None else str(dep.credited_amount_usd),
        "inr_per_usd": str(dep.inr_per_usd),
        "trading_account": dep.trading_account or "",
        "payment_url": dep.payment_url if dep.status == SmilePayzDeposit.Status.PENDING else "",
        "created_at": dep.created_at.isoformat(),
        "credited_at": dep.credited_at.isoformat() if dep.credited_at else None,
    }


class SmilePayzDepositCreateAPIView(APIView):
    permission_classes = [IsAuthenticatedClient]
    parser_classes = [JSONParser]

    def post(self, request):
        res = services.create_deposit(
            request.user,
            amount_inr=request.data.get("amount_inr"),
            trading_account=str(request.data.get("trading_account") or ""),
        )
        if not res.ok:
            return error_response(res.message, status=400)
        return success_response(serialize_deposit(res.deposit), message=res.message, status=201)


class SmilePayzDepositStatusAPIView(APIView):
    """What the portal polls after the client returns from the payment page. Reading only: never credits."""

    permission_classes = [IsAuthenticatedClient]

    def get(self, request, order_no: str):
        dep = SmilePayzDeposit.objects.filter(user=request.user, order_no=order_no).first()
        if not dep:
            return error_response("Order not found.", status=404)
        return success_response(serialize_deposit(dep), message="Order status.")
