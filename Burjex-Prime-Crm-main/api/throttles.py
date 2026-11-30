from rest_framework.throttling import SimpleRateThrottle

from enterprise.audit import get_client_ip


class PartnerCodeCheckThrottle(SimpleRateThrottle):
    """Per client address: the public Partner Code check must not be usable to guess codes."""

    scope = "partner_code_check"
    rate = "30/min"

    def get_cache_key(self, request, view):
        return self.cache_format % {"scope": self.scope, "ident": get_client_ip(request) or "unknown"}
