"""Support Chat for the signed-in client (app and web portal, token login).

The website widget keeps using live_chat/views.py (session based); both write the same ChatConversation /
ChatMessage rows, so the admin live inbox shows every chat in one place.
"""

from __future__ import annotations

import re

from rest_framework.parsers import FormParser, JSONParser, MultiPartParser
from rest_framework.views import APIView

from api.permissions import IsAuthenticatedClient
from api.responses import error_response, not_found_response, success_response
from live_chat import support
from live_chat.models import ChatConversation, ChatSettings

_TAWK_RE = re.compile(r"embed\.tawk\.to/([A-Za-z0-9]+)/([A-Za-z0-9]+)")


def tawk_chat_url() -> str:
    """Direct Tawk.to chat link when Tawk.to is the active support integration (else '')."""
    try:
        from admin_panel.models import SupportIntegration

        s = SupportIntegration.objects.filter(integration_type="TAWK_TO", enabled=True).first()
    except Exception:
        return ""
    m = _TAWK_RE.search((s.embed_code or "") if s else "")
    return f"https://tawk.to/chat/{m.group(1)}/{m.group(2)}" if m else ""


def _settings_payload() -> dict:
    s = ChatSettings.singleton()
    return {
        "enabled": bool(s.enable_live_chat),
        "title": s.widget_title or "Live Chat",
        "subtitle": s.widget_subtitle or "",
        "attachments_enabled": bool(s.enable_attachments),
        "online": support.business_hours_open(),
        "offline_message": (s.offline_message_text or "") if s.enable_offline_message else "",
    }


def _own(request, conversation_id: int) -> ChatConversation | None:
    return (
        ChatConversation.objects.filter(pk=conversation_id, user=request.user)
        .select_related("assigned_agent__user")
        .first()
    )


def _messages(conv: ChatConversation, after_id: int = 0, limit: int = 200) -> list[dict]:
    qs = conv.messages.select_related("sender_user").filter(id__gt=after_id).order_by("-id")[:limit]
    return [support.message_payload(m) for m in reversed(list(qs))]


def _mark_read(conv: ChatConversation) -> None:
    if conv.unread_for_client:
        conv.unread_for_client = False
        conv.save(update_fields=["unread_for_client"])


class SupportChatAPIView(APIView):
    """GET: chat settings, the user's open conversation (or the last one) and its messages."""

    permission_classes = [IsAuthenticatedClient]

    def get(self, request):
        conv = support.open_conversation_for(request.user) or (
            ChatConversation.objects.filter(user=request.user).select_related("assigned_agent__user").order_by("-updated_at").first()
        )
        data = {"settings": _settings_payload(), "conversation": None, "messages": []}
        if conv:
            data["conversation"] = support.conversation_payload(conv)
            data["messages"] = _messages(conv)
            _mark_read(conv)
        return success_response(data, message="Support chat retrieved successfully.")


class SupportChatUnreadAPIView(APIView):
    """GET: whether support has answered and the user has not looked yet (for a badge)."""

    permission_classes = [IsAuthenticatedClient]

    def get(self, request):
        unread = ChatConversation.objects.filter(user=request.user, unread_for_client=True).exists()
        return success_response({"unread": unread, "tawk_url": tawk_chat_url()}, message="OK")


class SupportChatStartAPIView(APIView):
    permission_classes = [IsAuthenticatedClient]
    parser_classes = [JSONParser, FormParser, MultiPartParser]

    def post(self, request):
        if not ChatSettings.singleton().enable_live_chat:
            return error_response("Live chat is not available right now. Please open a support ticket.")
        source = str(request.data.get("source") or "app")
        conv, created = support.start_conversation(request.user, source=source)
        return success_response(
            {"conversation": support.conversation_payload(conv), "messages": _messages(conv), "created": created},
            message="Chat started." if created else "Chat resumed.",
            status=201 if created else 200,
        )


class SupportChatMessagesAPIView(APIView):
    permission_classes = [IsAuthenticatedClient]

    def get(self, request, conversation_id: int):
        conv = _own(request, conversation_id)
        if not conv:
            return not_found_response("Chat not found.")
        try:
            after_id = max(int(request.query_params.get("after_id") or 0), 0)
        except ValueError:
            after_id = 0
        msgs = _messages(conv, after_id)
        _mark_read(conv)
        return success_response(
            {"conversation": support.conversation_payload(conv), "messages": msgs}, message="Messages retrieved."
        )


class SupportChatSendAPIView(APIView):
    permission_classes = [IsAuthenticatedClient]
    parser_classes = [MultiPartParser, FormParser, JSONParser]

    def post(self, request, conversation_id: int):
        conv = _own(request, conversation_id)
        if not conv:
            return not_found_response("Chat not found.")
        if conv.status not in support.OPEN_CHAT:
            return error_response("This chat has ended. Please start a new chat.")
        text = str(request.data.get("text") or "").strip()
        attachment = request.FILES.get("attachment")
        if attachment and not ChatSettings.singleton().enable_attachments:
            return error_response("Attachments are not allowed in chat.")
        bad = support.attachment_error(attachment)
        if bad:
            return error_response(bad)
        if not text and not attachment:
            return error_response("Message or attachment is required.")
        sent = support.client_send(conv, request.user, text, attachment)
        conv.refresh_from_db()
        return success_response(
            {"conversation": support.conversation_payload(conv), "messages": [support.message_payload(m) for m in sent]},
            message="Message sent.",
        )


class SupportChatCloseAPIView(APIView):
    permission_classes = [IsAuthenticatedClient]

    def post(self, request, conversation_id: int):
        conv = _own(request, conversation_id)
        if not conv:
            return not_found_response("Chat not found.")
        support.close_conversation(conv)
        return success_response({"conversation": support.conversation_payload(conv)}, message="Chat ended.")
