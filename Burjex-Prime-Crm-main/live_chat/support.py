"""Shared support logic for Support Tickets and Support Chat (used by the app API and the CRM admin pages).

Everything here reads its settings from the database (ChatSettings, ChatBusinessHours, ChatAISettings), so the
behaviour is changed from Admin > Chat settings, never in code.
"""

from __future__ import annotations

import logging
from datetime import datetime
from uuid import uuid4
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from asgiref.sync import async_to_sync
from channels.layers import get_channel_layer
from django.db import transaction
from django.urls import reverse
from django.utils import timezone

from .models import (
    ChatAgent,
    ChatAISettings,
    ChatBusinessHours,
    ChatConversation,
    ChatMessage,
    ChatSettings,
    SupportTicket,
    SupportTicketReply,
)

logger = logging.getLogger(__name__)

OPEN_CHAT = (ChatConversation.Status.QUEUED, ChatConversation.Status.ACTIVE)
CLIENT_SIDE = (ChatMessage.SenderType.CLIENT, ChatMessage.SenderType.GUEST)
MAX_ATTACHMENT_BYTES = 10 * 1024 * 1024
ALLOWED_ATTACHMENT_EXT = {".jpg", ".jpeg", ".png", ".gif", ".webp", ".heic", ".pdf", ".txt", ".doc", ".docx"}


# ── Notifications ─────────────────────────────────────────────────────────────


def notify_user(user, title: str, message: str) -> None:
    """In-app notification (and push to the user's phones) - never breaks the caller."""
    if not user:
        return
    try:
        from accounts.models import ClientNotification

        ClientNotification.objects.create(
            user=user,
            title=title[:255],
            message=message[:1000],
            notification_type=ClientNotification.NotificationType.SUPPORT,
        )
    except Exception:
        logger.exception("support notification failed user=%s", getattr(user, "id", None))


def notify_staff(title: str, body: str, action_url: str, token: str) -> None:
    try:
        from enterprise.staff_notify import broadcast_staff_notification

        broadcast_staff_notification(title, f"{token} {body}", action_url=action_url, dedupe_body_contains=token)
    except Exception:
        logger.exception("staff notification failed: %s", title)


# ── Attachments ───────────────────────────────────────────────────────────────


def attachment_error(f) -> str:
    """'' when the upload is acceptable, else a message for the user."""
    if not f:
        return ""
    name = (getattr(f, "name", "") or "").lower()
    ext = name[name.rfind(".") :] if "." in name else ""
    if ext not in ALLOWED_ATTACHMENT_EXT:
        return "This file type is not allowed. Use an image, PDF or document."
    if (getattr(f, "size", 0) or 0) > MAX_ATTACHMENT_BYTES:
        return "The file is too large (maximum 10 MB)."
    return ""


# ── Tickets ───────────────────────────────────────────────────────────────────


def new_ticket_number() -> str:
    return f"TKT-{timezone.now().strftime('%Y%m%d')}-{uuid4().hex[:8].upper()}"


def ticket_admin_url(ticket: SupportTicket) -> str:
    return f"{reverse('admin-tickets')}?tab={ticket.status}&ticket_id={ticket.id}"


def set_ticket_status(ticket: SupportTicket, status: str, *, by_admin: bool) -> bool:
    """Moves a ticket to any valid status, keeping resolved_at / closed_at right. Returns True when it changed."""
    valid = {k for k, _ in SupportTicket.Status.choices}
    if status not in valid or status == ticket.status:
        return False
    now = timezone.now()
    ticket.status = status
    ticket.resolved_at = now if status == SupportTicket.Status.RESOLVED else (
        ticket.resolved_at if status == SupportTicket.Status.CLOSED else None
    )
    ticket.closed_at = now if status == SupportTicket.Status.CLOSED else None
    fields = ["status", "resolved_at", "closed_at", "updated_at"]
    if by_admin:
        ticket.read_by_admin = True
        fields.append("read_by_admin")
    ticket.save(update_fields=fields)
    if by_admin:
        notify_user(
            ticket.user,
            f"Ticket {ticket.ticket_number}: {ticket.get_status_display()}",
            f"Your ticket \"{ticket.subject}\" is now {ticket.get_status_display()}.",
        )
    return True


def admin_reply_to_ticket(ticket: SupportTicket, admin_user, text: str, attachment=None) -> SupportTicketReply:
    reply = SupportTicketReply.objects.create(
        ticket=ticket, sender=admin_user, is_admin=True, message=(text or "")[:5000], attachment=attachment
    )
    if ticket.status == SupportTicket.Status.PENDING:
        ticket.status = SupportTicket.Status.OPEN
    elif ticket.status == SupportTicket.Status.OPEN:
        ticket.status = SupportTicket.Status.IN_PROGRESS
    ticket.read_by_admin = True
    ticket.save(update_fields=["status", "read_by_admin", "updated_at"])
    notify_user(
        ticket.user,
        f"New reply on ticket {ticket.ticket_number}",
        (text or "Support sent you a file.")[:300],
    )
    return reply


# ── Chat ──────────────────────────────────────────────────────────────────────


def business_hours_open(now: datetime | None = None) -> bool:
    """True when support is inside its business hours (Admin > Chat settings). Always open when detection is off."""
    bh = ChatBusinessHours.singleton()
    if not bh.offline_detection:
        return True
    try:
        tz = ZoneInfo((bh.timezone or "UTC").strip())
    except (ZoneInfoNotFoundError, ValueError):
        tz = ZoneInfo("UTC")
    local = (now or timezone.now()).astimezone(tz)
    day = ("mon", "tue", "wed", "thu", "fri", "sat", "sun")[local.weekday()]
    if not getattr(bh, f"{day}_enabled", False):
        return False
    start = getattr(bh, f"{day}_start_time", None) or bh.start_time
    end = getattr(bh, f"{day}_end_time", None) or bh.end_time
    if isinstance(start, str):
        start = datetime.strptime(start[:5], "%H:%M").time()
    if isinstance(end, str):
        end = datetime.strptime(end[:5], "%H:%M").time()
    t = local.time()
    if start <= end:
        return start <= t < end
    return t >= start or t < end  # overnight window, e.g. 22:00-06:00


def broadcast(conversation_id: int, payload: dict) -> None:
    try:
        layer = get_channel_layer()
        if layer:
            async_to_sync(layer.group_send)(
                f"chat_conversation_{conversation_id}", {"type": "chat.event", "payload": payload}
            )
    except Exception:
        logger.warning("chat broadcast failed conv=%s", conversation_id, exc_info=True)


def agent_label(user) -> str:
    """What a client sees for a staff member: their first name, else "Support" - never an email address."""
    first = (getattr(user, "first_name", "") or "").strip() if user else ""
    return first or "Support"


def message_payload(msg: ChatMessage) -> dict:
    name = ""
    if msg.sender_type == ChatMessage.SenderType.AGENT and msg.sender_user:
        name = agent_label(msg.sender_user)
    return {
        "id": msg.id,
        "sender_type": msg.sender_type,
        "sender_name": name,
        "text": msg.text,
        "attachment_url": msg.attachment.url if msg.attachment else "",
        "attachment_name": (msg.attachment.name.rsplit("/", 1)[-1] if msg.attachment else ""),
        "created_at": msg.created_at.isoformat(),
    }


def conversation_payload(conv: ChatConversation) -> dict:
    agent = agent_label(conv.assigned_agent.user) if conv.assigned_agent_id and conv.assigned_agent.user else ""
    return {
        "id": conv.id,
        "status": conv.status,
        "is_open": conv.status in OPEN_CHAT,
        "agent_name": agent,
        "ticket_number": conv.ticket_number,
        "unread_for_client": conv.unread_for_client,
        "started_at": conv.started_at.isoformat() if conv.started_at else None,
        "updated_at": conv.updated_at.isoformat() if conv.updated_at else None,
    }


def open_conversation_for(user) -> ChatConversation | None:
    return (
        ChatConversation.objects.filter(user=user, status__in=OPEN_CHAT)
        .select_related("assigned_agent__user")
        .order_by("-updated_at")
        .first()
    )


def start_conversation(user, *, source: str = "app") -> tuple[ChatConversation, bool]:
    """The user's open conversation, or a new one. Returns (conversation, created)."""
    with transaction.atomic():
        conv = open_conversation_for(user)
        if conv:
            return conv, False
        conv = ChatConversation.objects.create(
            user=user,
            source=(source or "app")[:80],
            status=ChatConversation.Status.QUEUED,
            unread_for_admin=True,
        )
    s = ChatSettings.singleton()
    if s.enable_welcome_message and (s.welcome_message_text or "").strip():
        _system(conv, s.welcome_message_text.strip())
    return conv, True


def _system(conv: ChatConversation, text: str, kind=ChatMessage.SenderType.SYSTEM) -> ChatMessage:
    msg = ChatMessage.objects.create(conversation=conv, sender_type=kind, text=text[:5000])
    broadcast(conv.id, {"type": "new_message", "message": message_payload(msg)})
    return msg


def client_send(conv: ChatConversation, user, text: str, attachment=None) -> list[ChatMessage]:
    """A client message, plus at most one automatic answer (offline note outside hours, else the auto reply)."""
    msg = ChatMessage.objects.create(
        conversation=conv,
        sender_user=user,
        sender_type=ChatMessage.SenderType.CLIENT,
        text=(text or "")[:5000],
        attachment=attachment,
    )
    if conv.status == ChatConversation.Status.MISSED:
        conv.status = ChatConversation.Status.QUEUED
    conv.unread_for_admin = True
    conv.save(update_fields=["status", "unread_for_admin", "updated_at"])
    broadcast(conv.id, {"type": "new_message", "message": message_payload(msg)})
    out = [msg]

    msgs = conv.messages
    agent_answered = msgs.filter(sender_type=ChatMessage.SenderType.AGENT).exists()
    s = ChatSettings.singleton()
    if not agent_answered:
        if not business_hours_open():
            text_off = (s.offline_message_text or "").strip()
            if s.enable_offline_message and text_off and not msgs.filter(
                sender_type=ChatMessage.SenderType.SYSTEM, text=text_off
            ).exists():
                out.append(_system(conv, text_off))
        else:
            ai = ChatAISettings.singleton()
            if ai.enabled and not msgs.filter(sender_type=ChatMessage.SenderType.AI).exists():
                reply = "Thanks for your message. Our support team will reply here shortly."
                out.append(_system(conv, reply[: ai.max_response_length or 400], kind=ChatMessage.SenderType.AI))

    who = user.display_name() if user else "Guest"
    notify_staff(
        "New chat message",
        f"{who}: {(text or 'sent a file')[:120]}",
        f"{reverse('admin-live-chat')}?c={conv.id}",
        f"[support_chat:{conv.id}]",
    )
    return out


def agent_send(conv: ChatConversation, agent_user, text: str, attachment=None) -> ChatMessage:
    agent, _ = ChatAgent.objects.get_or_create(user=agent_user)
    if not conv.assigned_agent_id:
        conv.assigned_agent = agent
    msg = ChatMessage.objects.create(
        conversation=conv,
        sender_user=agent_user,
        sender_type=ChatMessage.SenderType.AGENT,
        text=(text or "")[:5000],
        attachment=attachment,
    )
    was_unread = conv.unread_for_client
    conv.status = ChatConversation.Status.ACTIVE
    conv.unread_for_admin = False
    conv.unread_for_client = True
    conv.save(update_fields=["assigned_agent", "status", "unread_for_admin", "unread_for_client", "updated_at"])
    broadcast(conv.id, {"type": "new_message", "message": message_payload(msg)})
    if conv.user_id and not was_unread:
        notify_user(conv.user, "Support replied", (text or "Support sent you a file.")[:300])
    return msg


def assign(conv: ChatConversation, agent_user) -> None:
    agent, _ = ChatAgent.objects.get_or_create(user=agent_user)
    conv.assigned_agent = agent
    if conv.status == ChatConversation.Status.QUEUED:
        conv.status = ChatConversation.Status.ACTIVE
    conv.save(update_fields=["assigned_agent", "status", "updated_at"])
    broadcast(conv.id, {"type": "conversation", "conversation": conversation_payload(conv)})


def close_conversation(conv: ChatConversation) -> None:
    if conv.status == ChatConversation.Status.CLOSED:
        return
    conv.status = ChatConversation.Status.CLOSED
    conv.ended_at = timezone.now()
    conv.save(update_fields=["status", "ended_at", "updated_at"])
    s = ChatSettings.singleton()
    if s.enable_end_message and (s.end_message_text or "").strip():
        _system(conv, s.end_message_text.strip())
    broadcast(conv.id, {"type": "conversation_closed"})


def convert_to_ticket(conv: ChatConversation, admin_user) -> SupportTicket | None:
    """Turns a signed-in user's chat into a support ticket (the transcript is the description). Guests: None."""
    if not conv.user_id:
        return None
    if conv.is_ticket and conv.ticket_number:
        existing = SupportTicket.objects.filter(ticket_number=conv.ticket_number).first()
        if existing:
            return existing
    lines = []
    for m in conv.messages.select_related("sender_user").order_by("id"):
        if m.sender_type in (ChatMessage.SenderType.SYSTEM, ChatMessage.SenderType.AI):
            continue
        who = "Support" if m.sender_type == ChatMessage.SenderType.AGENT else "Client"
        body = m.text or ("[file] " + m.attachment.name.rsplit("/", 1)[-1] if m.attachment else "")
        lines.append(f"{who}: {body}")
    first = next((m.text for m in conv.messages.filter(sender_type__in=CLIENT_SIDE).order_by("id") if m.text), "")
    ticket = SupportTicket.objects.create(
        user=conv.user,
        subject=(f"Chat #{conv.id}: {first}" if first else f"Chat #{conv.id}")[:200],
        description="\n".join(lines)[:5000] or f"Chat #{conv.id}",
        status=SupportTicket.Status.OPEN,
        ticket_number=new_ticket_number(),
        read_by_admin=True,
    )
    conv.is_ticket = True
    conv.ticket_number = ticket.ticket_number
    conv.save(update_fields=["is_ticket", "ticket_number", "updated_at"])
    _system(conv, f"This chat is now support ticket {ticket.ticket_number}. We will reply there.")
    notify_user(conv.user, f"Ticket {ticket.ticket_number} created", "Your chat was turned into a support ticket.")
    return ticket
