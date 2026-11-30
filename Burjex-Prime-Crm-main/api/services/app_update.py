"""Force / recommended update of the Android and iPhone apps (``AppUpdatePolicy`` in the admin panel).

The app sends its platform and build number; the answer says "required", "recommended" or "none". An update is only
asked for when there is a store page to send the user to: on iPhone the App Store page is looked up by the bundle id
when the admin left the link empty, and when the app cannot be found there nobody is blocked.
"""

from __future__ import annotations

import logging
import time

import requests
from django.core.cache import cache

from admin_panel.models import AppUpdatePolicy

log = logging.getLogger(__name__)

PLATFORMS = ("android", "ios")

_policy_cache: tuple[float, AppUpdatePolicy] | None = None


def policy() -> AppUpdatePolicy:
    global _policy_cache
    now = time.monotonic()
    if _policy_cache is None or now - _policy_cache[0] > 30:
        _policy_cache = (now, AppUpdatePolicy.get_solo())
    return _policy_cache[1]


def forget_policy() -> None:
    global _policy_cache
    _policy_cache = None


def app_store_info(bundle_id: str, country: str = "pk") -> dict | None:
    """The live App Store listing for a bundle id: {"url", "version", "released"}; None when it is not in the store
    (or Apple cannot be reached). Cached for 6 hours (a miss for 10 minutes)."""
    bundle_id = (bundle_id or "").strip()
    if not bundle_id:
        return None
    key = f"app_update:itunes:{country}:{bundle_id}"
    hit = cache.get(key)
    if hit is not None:
        return hit or None
    info: dict = {}
    try:
        r = requests.get(
            "https://itunes.apple.com/lookup", params={"bundleId": bundle_id, "country": country}, timeout=5
        )
        results = (r.json() or {}).get("results") or []
        if results:
            a = results[0]
            info = {
                "url": a.get("trackViewUrl") or "",
                "version": a.get("version") or "",
                "released": a.get("currentVersionReleaseDate") or "",
            }
    except Exception as e:  # noqa: BLE001 - Apple down: no page, nobody blocked
        log.warning("App Store lookup failed: %s", e)
    cache.set(key, info, 6 * 3600 if info.get("url") else 600)
    return info or None


def store_url(p: AppUpdatePolicy, platform: str) -> str:
    if platform == "android":
        return (p.android_store_url or "").strip()
    url = (p.ios_store_url or "").strip()
    if url:
        return url
    info = app_store_info(p.ios_bundle_id)
    return (info or {}).get("url", "")


def decide(platform: str, build: int | None) -> dict:
    p = policy()
    enabled = getattr(p, f"{platform}_enabled")
    min_build = int(getattr(p, f"{platform}_min_build") or 0) if enabled else 0
    rec_build = int(getattr(p, f"{platform}_recommended_build") or 0) if enabled else 0
    rec_build = max(rec_build, min_build)
    update = "none"
    url = ""
    if enabled and build is not None and build < rec_build:
        url = store_url(p, platform)
        if url:  # no store page: never block or nag
            update = "required" if build < min_build else "recommended"
    required = update == "required"
    return {
        "platform": platform,
        "update": update,
        "min_build": min_build,
        "recommended_build": rec_build,
        "store_url": url,
        "title": p.title if required else p.recommended_title,
        "message": p.message if required else p.recommended_message,
    }
