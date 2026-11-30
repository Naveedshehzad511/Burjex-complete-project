"""Public: does this app build have to be updated? (Admin panel -> App Update.)"""

from __future__ import annotations

from rest_framework.permissions import AllowAny
from rest_framework.views import APIView

from api.responses import error_response, success_response
from api.services import app_update


class AppVersionAPIView(APIView):
    """``GET /api/v1/app/version/?platform=android|ios&build=26111305``"""

    authentication_classes = []
    permission_classes = [AllowAny]

    def get(self, request):
        platform = (request.query_params.get("platform") or "").strip().lower()
        if platform not in app_update.PLATFORMS:
            return error_response("platform must be android or ios.", status=400)
        try:
            build = int(request.query_params.get("build") or "")
        except ValueError:
            build = None
        return success_response(app_update.decide(platform, build), message="App version policy.")
