"""Account lock for staff sign-in (CRM admin panel and every non-client account).

After STAFF_MAX_FAILS wrong passwords in a row the account is locked for STAFF_LOCK_SECONDS: no sign-in at all,
not even with the right password, from any IP. A successful sign-in clears the count. Clients are not affected
(their own limits stay as they are).

Kept in the shared cache (Redis in production), so every web worker sees the same lock.
"""

from __future__ import annotations

import time

from django.contrib.auth import get_user_model
from django.core.cache import cache

STAFF_MAX_FAILS = 3
STAFF_LOCK_SECONDS = 3600


def find_user(identifier: str):
    ident = (identifier or "").strip()
    if not ident:
        return None
    User = get_user_model()
    return User.objects.filter(username__iexact=ident).first() or User.objects.filter(email__iexact=ident).first()


def is_staff_account(user) -> bool:
    return bool(user) and not user.is_client()


def _fail_key(user) -> str:
    return f"enterprise_staff_fail_{user.pk}"


def _lock_key(user) -> str:
    return f"enterprise_staff_lock_{user.pk}"


def lock_seconds_left(user) -> int:
    """Seconds until the account may sign in again, 0 when it is not locked."""
    if not is_staff_account(user):
        return 0
    until = cache.get(_lock_key(user))
    if not until:
        return 0
    return max(0, int(until - time.time()))


def record_failure(user) -> bool:
    """Counts one wrong password; True when this one locks the account."""
    if not is_staff_account(user):
        return False
    n = cache.get(_fail_key(user), 0) + 1
    if n >= STAFF_MAX_FAILS:
        cache.set(_lock_key(user), time.time() + STAFF_LOCK_SECONDS, timeout=STAFF_LOCK_SECONDS)
        cache.delete(_fail_key(user))
        return True
    cache.set(_fail_key(user), n, timeout=STAFF_LOCK_SECONDS)
    return False


def clear(user) -> None:
    if user is not None:
        cache.delete(_fail_key(user))


def locked_message(seconds: int) -> str:
    minutes = max(1, (seconds + 59) // 60)
    return (
        f"This account is locked after {STAFF_MAX_FAILS} wrong passwords. "
        f"Try again in {minutes} minute{'s' if minutes != 1 else ''}."
    )
