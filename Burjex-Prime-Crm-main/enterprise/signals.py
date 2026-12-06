from django.contrib.auth.signals import user_logged_in, user_login_failed
from django.core.cache import cache
from django.dispatch import receiver
from django.utils import timezone

from .models import EnterpriseSecuritySettings, LoginChannel, LoginEvent
from .audit import get_client_ip
from .risk import adjust_risk_score, flag_suspicious_ip_failures
from .tasks import send_security_alert_email_task


def _login_channel(request) -> str:
    path = (getattr(request, "path", "") or "").lower()
    if "/admin/login" in path:
        return LoginChannel.ADMIN
    return LoginChannel.CLIENT


def _ua_short(request) -> str:
    return (request.META.get("HTTP_USER_AGENT") or "")[:512]


@receiver(user_logged_in)
def on_user_logged_in(sender, request, user, **kwargs):
    if not request:
        return
    ip = get_client_ip(request)
    channel = _login_channel(request)
    ua = _ua_short(request)
    suspicious = False
    sec = EnterpriseSecuritySettings.get_solo()
    if ip:
        prev = (
            LoginEvent.objects.filter(user=user, success=True, channel=channel)
            .exclude(user_agent=ua)
            .order_by("-created_at")
            .first()
        )
        if prev and sec.login_new_device_alert and sec.email_security_alerts:
            suspicious = True
            from django.conf import settings

            # Eager Celery + broken SMTP must not block Flutter/API login in DEBUG.
            if not getattr(settings, "DEBUG", False):
                send_security_alert_email_task.delay(
                    user.id,
                    "Security alert: new sign-in",
                    f"A new sign-in to your account was detected from IP {ip}. If this was not you, change your password and contact support.",
                )
    LoginEvent.objects.create(
        user=user,
        username_attempt=user.username,
        success=True,
        channel=channel,
        ip=ip,
        user_agent=ua,
        suspicious=suspicious,
        notes="",
    )
    if ip:
        cache.delete(f"enterprise_login_fail_{ip}")
    from .staff_lock import clear

    clear(user)


@receiver(user_login_failed)
def on_user_login_failed(sender, credentials, request, **kwargs):
    if not request:
        return
    ip = get_client_ip(request) or "unknown"
    channel = _login_channel(request)
    username = ""
    if isinstance(credentials, dict):
        username = (credentials.get("username") or credentials.get("email") or "")[:254]
    sec = EnterpriseSecuritySettings.get_solo()
    max_fails = sec.failed_login_max_attempts
    lock_seconds = sec.failed_login_lockout_seconds
    if channel == LoginChannel.ADMIN:
        # The admin sign-in page is a brute-force target: 3 wrong tries from one IP block that IP for an hour,
        # whatever username it tries (a made-up "admin" included).
        from .staff_lock import STAFF_LOCK_SECONDS, STAFF_MAX_FAILS

        max_fails, lock_seconds = min(max_fails, STAFF_MAX_FAILS), max(lock_seconds, STAFF_LOCK_SECONDS)
    fail_key = f"enterprise_login_fail_{ip}"
    n = cache.get(fail_key, 0) + 1
    cache.set(fail_key, n, timeout=3600)
    if n >= max_fails:
        cache.set(f"enterprise_login_lock_{ip}", 1, timeout=lock_seconds)
    ev = LoginEvent.objects.create(
        user=None,
        username_attempt=username,
        success=False,
        channel=channel,
        ip=ip if ip != "unknown" else None,
        user_agent=_ua_short(request),
        suspicious=False,
        notes="Failed credentials",
    )
    suspicious = flag_suspicious_ip_failures(ip)
    if suspicious:
        ev.suspicious = True
        ev.save(update_fields=["suspicious"])
    # One alert per IP per hour (every further failure used to send another round of emails).
    if suspicious and sec.email_security_alerts and cache.add(f"enterprise_ip_alert_{ip}", 1, timeout=3600):
        from django.conf import settings

        if not getattr(settings, "DEBUG", False):
            from accounts.models import User

            for admin in User.objects.filter(
                role__in=[User.Roles.ADMIN, User.Roles.BANKER],
                is_active=True,
            ).exclude(email="")[:20]:
                send_security_alert_email_task.delay(
                    admin.id,
                    "Suspicious login activity",
                    f"Multiple failed logins from IP {ip}" + (f" (last account tried: {username})." if username else "."),
                )
    if username:
        from .staff_lock import STAFF_LOCK_SECONDS, STAFF_MAX_FAILS, find_user, record_failure

        u = find_user(username)
        if u and u.is_client():
            adjust_risk_score(u, 2, "Repeated failed login attempts")
        elif u and record_failure(u):
            # A staff account was just locked: tell the admins once, with the real IP and the account.
            from django.conf import settings

            if sec.email_security_alerts and not getattr(settings, "DEBUG", False):
                from accounts.models import User

                for admin in User.objects.filter(
                    role__in=[User.Roles.ADMIN, User.Roles.BANKER],
                    is_active=True,
                ).exclude(email="")[:20]:
                    send_security_alert_email_task.delay(
                        admin.id,
                        "Staff account locked",
                        f"The account {u.email or u.username} was locked for {STAFF_LOCK_SECONDS // 60} minutes after "
                        f"{STAFF_MAX_FAILS} wrong passwords. Last attempt from IP {ip}.",
                    )
